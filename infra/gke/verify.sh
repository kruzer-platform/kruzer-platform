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

echo "  Postgres backups"
# Read from the bucket, not from what the cluster says about them: a backup that is not there
# cannot be restored. For each database of backupWriters, the newest finished backup under the
# path its Cluster archives to now. Its age is the time it ended. After make wake the operator
# runs the one it missed, so this waits up to 2 min for it.
BACKUP_MAX_AGE_H=26
BUCKET="$(cluster_cfg '.backup.destination')" || BUCKET=""
backup_age() {   # backup_age <namespace> <database>: hours since its newest backup, or a reason
  local server infos
  server="$(k -n "$1" get clusters.postgresql.cnpg.io "$2" -o json | jq -er '.spec.plugins[]? | select(.name == "barman-cloud.cloudnative-pg.io" and .isWALArchiver) | .parameters.serverName')" \
    || { echo "its Cluster does not archive through the plugin"; return 1; }
  infos="$(gcloud storage cat "$BUCKET/$1/$server/base/*/backup.info" 2>/dev/null)" || { echo "no backup under $1/$server"; return 1; }
  # One backup.info per backup, key=value lines; only these two keys are read.
  awk -F= '$1 == "status" { s = $2 } $1 == "end_time" { e = $2 }
           /^backup_label=/ { if (NR > 1 && s == "DONE") print e; s = ""; e = "" } END { if (s == "DONE") print e }' <<<"$infos" \
    | sort -u | jq -Rser '[split("\n")[] | select(test("^[0-9-]{10} [0-9:]{8}(\\.[0-9]+)?\\+00:00$")) | .[0:19] | strptime("%Y-%m-%d %H:%M:%S") | mktime] | max
        | if . == null then error("none") else ((now - .) / 360 | floor / 10) end' 2>/dev/null \
    || { echo "no finished backup under $1/$server"; return 1; }
}
for writer in $(infra_cfg '.backupWriters[]'); do
  for try in 1 2 3 4 5 6 7 8 9 10 11 12; do
    if age="$(backup_age "${writer%%/*}" "${writer##*/}")"; then
      if jq -en --argjson a "$age" --argjson m "$BACKUP_MAX_AGE_H" '$a >= 0 and $a < $m' >/dev/null; then
        pass "the last backup of $writer in the bucket is less than $BACKUP_MAX_AGE_H h old ($age h)"; continue 2
      fi
      age="$age h old, the limit is $BACKUP_MAX_AGE_H"
    fi
    [ "$try" = 12 ] || sleep 10
  done
  fail "the last backup of $writer: $age"
done

# Who may use the bucket, as Google has it: each database its own prefix, and nobody else. A
# restore into another namespace is given a grant for a while (docs/operations/postgres-backups.md):
# one left behind shows here, expired or not. project*:… are Google's own defaults.
if ! policy="$(gcloud storage buckets get-iam-policy "$BUCKET" --format=json)" || ! [[ "$number" =~ ^[0-9]+$ ]]; then
  fail "could not read the backup bucket's IAM policy"
else
  extra="$(jq -r --arg p "principal://iam.googleapis.com/projects/$number/locations/global/workloadIdentityPools/$WI_POOL/subject" --arg b "${BUCKET#gs://}" --arg project "$PROJECT" --argjson w "$(infra_cfg '.backupWriters' | yq -o json -I0)" '
    ([$w[] | split("/") as [$ns, $sa] | "\($p)/ns/\($ns)/sa/\($sa)" as $m
      | "roles/storage.legacyBucketReader \($m) ", "roles/storage.objectUser \($m) resource.name.startsWith(\"projects/_/buckets/\($b)/objects/\($ns)/\")"]) as $want
    | ([.bindings[] | .role as $r | (.condition.expression // "") as $c | .members[] | "\($r) \(.) \($c)"
        | select(test("^roles/storage\\.legacy(Bucket|Object)(Owner|Reader) project(Owner|Editor|Viewer):" + $project + " $") | not)]) as $have
    | (($have - $want | map("extra: " + .)) + ($want - $have | map("missing: " + .))) | join("; ")' <<<"$policy")" || extra="unreadable policy"
  if [ -z "$extra" ]; then
    pass "only the databases may use the backup bucket, each its own prefix"
  else
    fail "the backup bucket's IAM policy is not the expected one: $extra"
  fi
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
