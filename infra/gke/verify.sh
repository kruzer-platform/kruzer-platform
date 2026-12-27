#!/usr/bin/env bash
# Acceptance checks that need Google Cloud's API (plan §7, §14): scripts/verify.sh runs it on
# the gke environments. Read-only. Prints ✔/✘ per check and exits non-zero if any fails.
#
# Who reads each secret (D17, ADR 0027), as Google has it and not as Terraform's state says.
# The IAM bindings are the real boundary: any pod can call Secret Manager as its own account.
# shellcheck source=infra/gke/gke.sh
source "$(dirname "$0")/gke.sh"
require_tools curl
set +e   # a failing check must not stop the others

failed=0
pass() { printf '  \033[32m✔\033[0m %s\n' "$1"; }
fail() { printf '  \033[31m✘\033[0m %s\n' "$1"; failed=1; }

work="$(mktemp -d "${TMPDIR:-/tmp}/kruzer-iam.XXXXXX")"
trap 'rm -rf "$work"' EXIT

WI_POOL="$PROJECT.svc.id.goog"
# The readers' names live in platform/secret-stores/values.yaml; Terraform's bindings must match.
READER="$(yq -r '.serviceAccounts."shared-secrets" | .namespace + "/" + .name' "$REPO_ROOT/platform/secret-stores/values.yaml")"
PLATFORM_READER="$(yq -r '.serviceAccounts."platform-secrets" | .namespace + "/" + .name' "$REPO_ROOT/platform/secret-stores/values.yaml")"

# Writes $work/<secret>.json, the IAM policy of every secret of the project (not only the
# catalog's), in one parallel curl. The token goes through stdin, never on a command line.
fetch_policies() {
  local token key
  gcloud secrets list --project "$PROJECT" --format='value(name.basename())' > "$work/secrets" || return 1
  [ -s "$work/secrets" ] || return 1
  ! grep -vxE '[A-Za-z0-9_-]+' "$work/secrets" >/dev/null || return 1
  token="$(gcloud auth print-access-token)" && [ -n "$token" ] || return 1
  {
    printf '%s' "$token" | bearer_config
    while IFS= read -r key; do
      printf 'url = "https://secretmanager.googleapis.com/v1/projects/%s/secrets/%s:getIamPolicy?options.requestedPolicyVersion=3"\noutput = "%s/%s.json"\n' \
        "$PROJECT" "$key" "$work" "$key"
    done < "$work/secrets"
  } | curl -sS --fail --max-time 60 --parallel -K - || return 1
}

# Exactly one binding: secretAccessor, without a condition, for the one account of its store.
secret_policy_ok() {   # secret_policy_ok <key> <namespace>/<serviceaccount>
  jq -e --arg m "$PRINCIPAL/ns/${2%%/*}/sa/${2##*/}" \
    '.bindings == [{role: "roles/secretmanager.secretAccessor", members: [$m]}]' "$work/$1.json" >/dev/null 2>&1
}

catalog_require_valid
echo "  Secret Manager's IAM"
number="$(gcloud projects describe "$PROJECT" --format='value(projectNumber)')"
if [[ ! "$number" =~ ^[0-9]+$ ]] || ! fetch_policies; then
  fail "could not read the secrets' IAM policies"
else
  PRINCIPAL="principal://iam.googleapis.com/projects/$number/locations/global/workloadIdentityPools/$WI_POOL/subject"
  bad_shared="" bad="" shared=0 total=0
  # The catalog's keys must exist too: make verify's denied reads rely on real keys (lesson 0006).
  keys="$(catalog_keys)"
  absent="$(comm -23 <(sort -u <<<"$keys") <(sort -u "$work/secrets") | tr '\n' ' ')"
  while IFS= read -r key; do
    total=$((total + 1))
    case "$key" in
      services_shared_*) shared=$((shared + 1)); secret_policy_ok "$key" "$READER" || bad_shared="$bad_shared $key" ;;
      platform_*)        secret_policy_ok "$key" "$PLATFORM_READER" || bad="$bad $key" ;;
      services_*_*)      ns="${key#services_}"; secret_policy_ok "$key" "${ns%%_*}/default" || bad="$bad $key" ;;
      # Not one of ours: nobody may be bound to it.
      *) jq -e '(.bindings // []) == []' "$work/$key.json" >/dev/null 2>&1 || bad="$bad $key" ;;
    esac
  done < "$work/secrets"
  if [ -n "$bad_shared" ] || [ "$shared" = 0 ]; then
    fail "services_shared_* must have exactly one reader, $READER:${bad_shared:- (no such secret)}"
  else
    pass "services_shared_* is bound to $READER and nobody else ($shared secret(s), no principalSet)"
  fi
  if [ -n "$bad" ]; then
    fail "secrets whose only reader is not their store's account:$bad"
  else
    pass "every other secret has exactly one reader, its store's account ($((total - shared)) secrets)"
  fi
  if [ -n "$keys" ] && [ -z "$absent" ]; then
    pass "every catalog key of $ENV exists in Secret Manager"
  else
    fail "catalog keys with no secret in Secret Manager (make infra-up ENV=$ENV): $absent"
  fi
fi

# The project's policy and its ancestors': no ServiceAccount of the cluster, alone or as a set,
# holds any role there; and no other account but a person holds one that can read secrets or
# grant itself that (a project-level secretAccessor opens every secret at once; the nodes' own
# account is one hostNetwork pod away). Custom roles count: what they hold is not known here.
if ! ancestors="$(gcloud projects get-ancestors-iam-policy "$PROJECT" --format=json)" ||
   ! wide="$(jq -r --arg pool "$WI_POOL" '[.[] | (.type + "/" + .id) as $where | .policy.bindings[]? | .role as $r | .members[]
       | select(contains($pool) or . == "allUsers" or . == "allAuthenticatedUsers"
           or ((startswith("user:") | not) and ($r | test("^roles/(owner|secretmanager\\..*|iam\\.securityAdmin|resourcemanager\\..*[aA]dmin)$|^(projects|organizations)/"))))
       | " \($r) for \(sub(".*/workloadIdentityPools/"; "")) on \($where)"] | join(";")' <<<"$ancestors")" ||
   ! jq -e 'any(.[]; .type == "project" and (.policy.bindings | length) > 0)' <<<"$ancestors" >/dev/null; then
  fail "could not read the project's IAM policy"
elif [ -n "$wide" ]; then
  fail "the project's IAM policy opens the secrets, or gives the cluster's ServiceAccounts a role:$wide"
else
  pass "no project-level role for any ServiceAccount of the cluster (nor the principalSet), and none that reads secrets for a service account"
fi

echo "  Google Cloud project"
# GitHub's hook addresses are the only ones the public load balancer lets in (plan §6). They
# change now and then: the fix is loadBalancerSourceRanges in clusters/<env>/overrides/traefik.yaml.
want="$(curl -sf --max-time 20 https://api.github.com/meta | jq -r '.hooks[] | select(contains(":") | not)' | sort)"
have="$(k -n traefik get service traefik -o json | jq -r '.spec.loadBalancerSourceRanges[]?' | sort)"
if [ -z "$want" ] || [ -z "$have" ]; then
  fail "could not read GitHub's hook ranges or the load balancer's"
elif [ "$want" = "$have" ]; then
  pass "the public load balancer lets in exactly GitHub's IPv4 hook ranges ($(wc -l <<<"$want" | tr -d ' '))"
else
  fail "the public load balancer's source ranges are not GitHub's (< GitHub, > ours): $(diff <(echo "$want") <(echo "$have") | grep '^[<>]' | tr '\n' ' ')"
fi

# Every public way in, as Google has it: an Ingress of GKE's own class or a Gateway would make
# a load balancer that no Service of type LoadBalancer shows (plan §6).
public_ip="$(cluster_cfg '.publicIP')"
if ! rules="$(gcloud compute forwarding-rules list --project "$PROJECT" --format=json \
    | jq -r '.[] | select(.loadBalancingScheme | startswith("EXTERNAL")) | "\(.IPAddress):\(.portRange // (.ports // [] | map("\(.)-\(.)") | join(",")))"')"; then
  fail "could not list the project's forwarding rules"
elif [ "$rules" = "$public_ip:443-443" ]; then
  pass "the project's only public forwarding rule is the reserved IP's, on port 443"
else
  fail "the project must have one public forwarding rule, $public_ip on 443; it has: $(tr '\n' ' ' <<<"$rules")"
fi

# A Secret Manager binding names a namespace and an account, not a cluster: it holds in every
# cluster of the project, so there is only this one (plan §7).
if ! clusters="$(gcloud container clusters list --project "$PROJECT" --format='value(name,location)')"; then
  fail "could not list the project's clusters"
elif [ "$clusters" = "$CLUSTER"$'\t'"$ZONE" ]; then
  pass "$CLUSTER is the project's only cluster"
else
  fail "the project must have exactly one cluster, $CLUSTER in $ZONE; it has: $(tr '\t\n' '/ ' <<<"$clusters")"
fi

# The budget (plan §9, D9). The billing account ID is personal data: it goes to curl through
# stdin and is never printed, so only yes or no comes out of here.
budget_ok() {
  local id token usd
  usd="$(infra_cfg '.budget.usd')" || return 1
  id="$(tr -d '[:space:]' < "$ENV_HOME/billing-account")" || return 1
  [[ "$id" =~ ^[A-Z0-9]{6}-[A-Z0-9]{6}-[A-Z0-9]{6}$ ]] || return 1
  token="$(gcloud auth print-access-token)" && [ -n "$token" ] || return 1
  { printf '%s' "$token" | bearer_config
    printf 'header = "x-goog-user-project: %s"\nurl = "https://billingbudgets.googleapis.com/v1/billingAccounts/%s/budgets?pageSize=100"\n' "$PROJECT" "$id"
  } | curl -sf --max-time 20 -K - \
    | jq -e --arg n "$CLUSTER monthly" --arg usd "$usd" 'any(.budgets[]?; .displayName == $n
        and .amount.specifiedAmount.units == $usd and .amount.specifiedAmount.currencyCode == "USD"
        and ([.thresholdRules[]?.thresholdPercent] | sort == [0.5, 0.9, 1, 1]))'
}
if budget_ok >/dev/null 2>&1; then
  pass "the monthly budget exists, with its alerts"
else
  fail "no budget '$CLUSTER monthly' with infra.yaml's amount and its alerts (or it could not be read)"
fi

exit "$failed"
