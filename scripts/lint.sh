#!/usr/bin/env bash
# Static checks for the whole repo (plan §11). Run with `make lint`; the CI runs the same.
# Each check prints ✔/✘; the script exits non-zero if any check fails.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
cd "$REPO_ROOT"

failed=0
pass() { printf '  \033[32m✔\033[0m %s\n' "$1"; }
fail() { printf '  \033[31m✘\033[0m %s\n' "$1"; failed=1; }

# Files tracked by Git or new and not ignored (so the check also covers uncommitted work).
repo_files() { git ls-files --cached --others --exclude-standard -- "$@" | sort -u; }

# --- 0. What every later step reads (ADR 0023, lesson 0035) ---------------------
# Later steps read the repo's files, following links, and print lines of them. So, before any
# of them: no symlink (a link into ~/.kruzer would leak), and only the root .gitignore (high)
# may un-ignore files (a nested !.env would bring a local secret in). Stops lint on failure.
# The list is its own command, so a git failure stops lint too (lesson 0003).
lint_files="$(mktemp "${TMPDIR:-/tmp}/kruzer-lint-files.XXXXXX")"
git ls-files -z --cached --others --exclude-standard > "$lint_files" || { rm -f "$lint_files"; exit 1; }
links="" negating=""
while IFS= read -r -d '' f; do
  if [ -L "$f" ]; then links="$links $f"
  elif [ -f "$f" ] && [ "$f" != .gitignore ] && [ "${f##*/}" = .gitignore ] && grep -Eq '^[[:space:]]*!' "$f"; then
    negating="$negating $f"
  fi
done < "$lint_files"
rm -f "$lint_files"
[ -z "$links" ] || { fail "symlinks are not allowed in the repo:$links"; exit 1; }
[ -z "$negating" ] || { fail "only the root .gitignore may un-ignore files (!):$negating"; exit 1; }
pass "no symlinks; no nested .gitignore un-ignores files"

# --- 1. YAML parses ----------------------------------------------------------
# Helm templates (*/templates/*) contain Go templating and are checked by rendering (step 4).
yaml_ok=1
while IFS= read -r f; do
  [ -f "$f" ] || continue
  yq -e 'true' "$f" >/dev/null 2>&1 || { fail "invalid YAML: $f"; yaml_ok=0; }
done < <(repo_files '*.yaml' '*.yml' | grep -v '/templates/')
[ "$yaml_ok" = 1 ] && pass "YAML files parse"

# --- 2. Shell scripts ----------------------------------------------------------
# (no mapfile: macOS ships bash 3.2)
shell_files=()
while IFS= read -r f; do [ -f "$f" ] && shell_files+=("$f"); done \
  < <(repo_files 'scripts/*.sh' 'infra/*.sh' 'bootstrap/*.sh' '.githooks/*')
if [ ${#shell_files[@]} -eq 0 ] || shellcheck -x "${shell_files[@]}"; then
  pass "shellcheck (${#shell_files[@]} files)"
else
  fail "shellcheck"
fi

# --- 2a. Shell habits shellcheck does not flag (lessons 0001, 0003, 0004) --------
# Whole-line comments are skipped, and a line that ends in | or \ is joined with the next.
# The one yq -i allowed writes a generated kubeconfig.
if [ ${#shell_files[@]} -gt 0 ]; then
  sh_code="$(awk '
    FNR == 1 { if (buf != "") print buf; buf = "" }
    /^[[:space:]]*#/ { next }
    { buf = (buf == "") ? FILENAME ":" FNR ":" $0 : buf " " $0 }
    /[|\\]$/ { sub(/\\$/, "", buf); next }
    { print buf; buf = "" }
    END { if (buf != "") print buf }' "${shell_files[@]}")"
  sh_ok=1
  sh_refuse() {   # sh_refuse <extended regex> <why>
    local hits
    hits="$(grep -E -- "$1" <<<"$sh_code" | grep -Ev '^infra/gke/gke\.sh:[0-9]+:  KRUZER_CTX=' | cut -d: -f1,2 | tr '\n' ' ')" || true
    [ -z "$hits" ] || { fail "$2: $hits"; sh_ok=0; }
  }
  sh_start='(^[^:]*:[0-9]+:|[[:space:];&|(])'
  sh_word="('[^']*'|\"[^\"]*\"|[^])|;&'\"[:space:]])+"
  sh_refuse "[^|]\\|&?[[:space:]]*([A-Z_]+=[^[:space:]]*[[:space:]]+)?grep([[:space:]]+$sh_word)*[[:space:]]+(-[a-zA-Z0-9]*q[a-zA-Z]*|--quiet|--silent)([[:space:];)]|\$)" \
    "grep -q after a pipe fails at random with pipefail; use >/dev/null (lesson 0003)"
  sh_refuse "$sh_start(mapfile|readarray|(declare|local|typeset)([[:space:]]+-[a-zA-Z]+)*[[:space:]]+-[a-zA-Z]*A[a-zA-Z]*)([[:space:]]|\$)" \
    "bash 4 only, and macOS ships 3.2 (lesson 0001)"
  sh_refuse "${sh_start}yq([[:space:]]+$sh_word)*[[:space:]]+(-[a-zA-Z]*i[a-zA-Z]*|--inplace)([[:space:];)=]|\$)" \
    "yq -i rewrites the whole file (lesson 0004)"
  [ "$sh_ok" = 1 ] && pass "scripts: no grep -q after a pipe, mapfile, associative arrays or yq -i"
fi

# --- 2b. Terraform: formatted, valid, exact versions (plan §4) ------------------
tf_dirs=""
while IFS= read -r f; do
  d="$(dirname "$f")"
  case " $tf_dirs " in *" $d "*) ;; *) tf_dirs="$tf_dirs $d" ;; esac
done < <(repo_files 'infra/*.tf')
if [ -n "$tf_dirs" ] && ! command -v terraform >/dev/null 2>&1 && [ -z "${CI:-}" ]; then
  # Terraform is a staging tool (infra/gke/tools); CI always runs this step.
  printf '  \033[33m!\033[0m %s\n' "terraform not installed: Terraform checks skipped here (CI runs them)"
elif [ -n "$tf_dirs" ]; then
  require_tools terraform
  tf_ok=1 tf_versions=""
  for d in $tf_dirs; do
    v="$(sed -nE 's/^[[:space:]]*required_version[[:space:]]*=[[:space:]]*"(.*)".*/\1/p' "$d"/*.tf | tr -d ' ')"
    [ -n "$v" ] || { fail "$d: no required_version (CI and the Mac would not agree on Terraform)"; tf_ok=0; }
    tf_versions="$tf_versions $v"
    # Exact pins only: every required_version and provider version, also inside a one-line map,
    # is "= x.y.z".
    if grep -nE '(^|[^_[:alnum:]])(required_version|version)[[:space:]]*=[[:space:]]*"' "$d"/*.tf \
        | grep -vE '(^|[^_[:alnum:]])(required_version|version)[[:space:]]*=[[:space:]]*"= ?[0-9]+\.[0-9]+\.[0-9]+"'; then
      fail "$d: Terraform or provider version not exact (\"= x.y.z\")"; tf_ok=0
    fi
    terraform -chdir="$d" fmt -check >/dev/null || { fail "$d: terraform fmt -check (run terraform fmt)"; tf_ok=0; }
    # The committed lock file decides the providers; no backend, so no cloud access.
    if ! terraform -chdir="$d" init -backend=false -input=false -lockfile=readonly >/dev/null; then
      fail "$d: terraform init (lock file)"; tf_ok=0; continue
    fi
    terraform -chdir="$d" validate -no-color >/dev/null || { fail "$d: terraform validate"; tf_ok=0; }
  done
  # CI installs the version of infra/gke/foundation: every module must ask for the same one.
  [ "$(tr " " "\n" <<<"$tf_versions" | grep -v "^$" | sort -u | wc -l | tr -d " ")" = 1 ] \
    || { fail "Terraform modules ask for different required_version:$tf_versions"; tf_ok=0; }
  [ "$tf_ok" = 1 ] && pass "terraform fmt, validate and exact versions ($(echo "$tf_dirs" | wc -w | tr -d ' ') modules)"
fi

# --- 3. Pinned versions (CLAUDE.md: nothing floating) -------------------------
pin_ok=1
for env_dir in clusters/*/; do
  values="$env_dir/values.yaml"
  [ -f "$values" ] || continue
  # Every component that pulls from an external repo must pin a non-floating version.
  while IFS=$'\t' read -r name version; do
    case "$version" in
      ""|null|latest|HEAD|main|master|"*") fail "$values: component '$name' has no pinned version ('$version')"; pin_ok=0 ;;
    esac
  done < <(yq -r '.components | to_entries[] | select(.value.repo) | [.key, (.value.version // "")] | @tsv' "$values")
done
for infra in clusters/*/infra.yaml; do
  [ -f "$infra" ] || continue
  case "$(yq -r '.rke2.version // "none"' "$infra")" in
    ""|latest|stable|null) fail "$infra: floating RKE2 version"; pin_ok=0 ;;
  esac
  cilium_version="$(yq -r '.cilium.chartVersion // "none"' "$infra")"
  if [ "$cilium_version" != none ] && [[ ! "$cilium_version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    fail "$infra: cilium.chartVersion is not an exact version"; pin_ok=0
  fi
done
# Floating image tags or revisions anywhere in the manifests we own.
if repo_files '*.yaml' '*.yml' | xargs -r grep -nE '(:latest\b|tag:\s*"?latest"?|targetRevision:\s*"?HEAD"?)' 2>/dev/null; then
  fail "floating tag/revision found (see lines above)"; pin_ok=0
fi
[ "$pin_ok" = 1 ] && pass "versions pinned"

# --- 4. Rendered manifests -----------------------------------------------------
# Extended task by task as components are added (apps/ chart, platform/*).
if [ -f scripts/render.sh ]; then
  # A .yaml name: kubeconform skips files without a YAML extension (lesson 0040).
  rendered_dir="$(mktemp -d "${TMPDIR:-/tmp}/kruzer-rendered.XXXXXX")"
  rendered="$rendered_dir/rendered.yaml"
  trap 'rm -rf "$rendered_dir"' EXIT
  "$REPO_ROOT/scripts/render.sh" > "$rendered" || fail "render.sh failed"

  # Every image that would run must have a fixed tag or digest, upstream charts included.
  # Text search (not yq) so images embedded in ConfigMaps (helper pods) are covered too.
  images="$(grep -oE 'image:[[:space:]]*"?[^"[:space:]{}]+' "$rendered" \
    | sed -E 's/^image:[[:space:]]*"?//' | grep -E '[a-z0-9]' | sort -u)"
  floating=""
  while IFS= read -r img; do
    [ -n "$img" ] || continue
    name="${img##*/}"   # last path segment: repo[:tag][@digest]
    case "$img" in
      *@sha256:*) ;;                                   # digest: pinned
      *:latest)   floating="$floating $img" ;;
      *)          [[ "$name" == *:* ]] || floating="$floating $img" ;;   # no tag
    esac
  done <<<"$images"
  if [ -n "$floating" ]; then
    fail "images without a pinned tag:$floating"
  else
    pass "rendered images pinned ($(grep -c . <<<"$images") images)"
  fi

  # Prometheus and Grafana lend nothing to services (ADR 0029). Read from the rendered objects:
  # the values come from three places, and two are medium risk, so without this a pull request
  # could undo it and merge by itself.
  lends="$(yq -o json -I0 'select(.kind == "Prometheus" or .kind == "PrometheusAgent" or (.kind == "Deployment" and .spec.template.spec.containers[].name == "grafana-sc-dashboard"))' "$rendered" | jq -rs '
    (map(select(.kind != "Deployment"))) as $p | (map(select(.kind == "Deployment"))) as $g
    | (if ($p | length) > 0 and all($p[]; .spec.arbitraryFSAccessThroughSMs.deny == true) then empty else "arbitraryFSAccessThroughSMs.deny" end),
      (if ($g | length) > 0 and all($g[]; [.spec.template.spec.containers[] | select(.name == "grafana-sc-dashboard") | .env[] | select(.name == "NAMESPACE") | .value] == ["monitoring,litellm"]) then empty else "sidecar.dashboards.searchNamespace" end)')" || lends="could not read them"
  if [ -n "$lends" ]; then
    fail "Prometheus and Grafana as rendered lend their identity to services (ADR 0029): ${lends//$'\n'/ }"
  else
    pass "Prometheus reads no file for a monitor, and Grafana loads only the platform's dashboards"
  fi

  # What the agents' sandboxes may reach is decided only in platform/agents (phase 2 plan, Q3),
  # which is high tier. Network policies add up, so one from any other component, most of them
  # medium, would widen it with no human approval. The render does not say which file an object
  # comes from, so the rules are closed lists:
  #   - only the Application "agents" deploys to agent-runs, and it and "services" have one source:
  #     their folder of this repo, at the environment's revision, with their own values and
  #     destination;
  #   - no policy names that namespace; the ones of platform/agents must not write it;
  #   - what can change the network beyond its own namespace is known, by kind and name, and rendered as many times
  #     as the Application it belongs to: a second one with the same name is another file.
  #   - an admission rule or its binding is rendered once per environment: a second one could
  #     replace the first; and no Application ignores differences but in a caBundle: Argo CD
  #     would keep the live tracking annotation, which those rules read.
  # A template can still hide an object from this render and show it in the cluster. There, the
  # admission rules of platform/agents refuse a network policy. Nothing refuses one that replaces
  # those rules (Kubernetes exempts them from admission): only make verify sees it.
  own_sources="$(for f in clusters/*/values.yaml; do
      url="$(platform_repo_url "$f")" && rev="$(yq -e -r '.repo.revision' "$f")" && owner="$(yq -e -r '.github.owner' "$f")" &&
        URL="$url" REV="$rev" OWNER="$owner" jq -nc '[env.URL, env.REV, env.OWNER]' || exit 1
    done | jq -cs .)" || own_sources=""
  if [ -z "$own_sources" ] || ! net="$(yq ea -o json -I0 'select((.kind // "") | test("NetworkPolicy$|^Application(Set)?$|^MutatingAdmissionPolicy$|^ValidatingAdmissionPolicy(Binding)?$|^CiliumNodeConfig$|^CiliumLocalRedirectPolicy$"))' "$rendered" | jq -rs --argjson own "$own_sources" '
      def apps(n): map(select(.kind == "Application" and .metadata.name == n));
      def id: "\(.kind) \(.metadata.name)";
      {"CiliumClusterwideNetworkPolicy agent-runtime": (apps("agents") | length),
       "CiliumClusterwideNetworkPolicy agent-runtime-db": (apps("agents") | length),
       "CiliumClusterwideNetworkPolicy service-default": (apps("services") | length),
       "ApplicationSet services": (apps("services") | length),
       "ApplicationSet service-projects": (apps("services") | length),
       "MutatingAdmissionPolicy barman-plugin-roles": (apps("cnpg-barman-plugin") | length)} as $known
      | (map(select(.kind | IN("Application", "NetworkPolicy", "CiliumNetworkPolicy", "ValidatingAdmissionPolicy", "ValidatingAdmissionPolicyBinding") | not) | id)
          | group_by(.) | map({(.[0]): length}) | add // {}) as $got
      | if (apps("agents") | length) == 0 or (apps("services") | length) == 0 then "no Application agents or services rendered" else empty end,
        ((($known + $got) | keys[]) as $k | select(($known[$k] // 0) != ($got[$k] // 0))
          | "\($k) rendered \($got[$k] // 0) times, expected \($known[$k] // 0)"),
        (map(select(.kind | startswith("ValidatingAdmissionPolicy")) | id) | group_by(.)[] | select(length > ($own | length)) | "\(.[0]) rendered \(length) times in \($own | length) environments"),
        (.[] | select(.kind == "Application" and any(.spec.ignoreDifferences[]?; ((keys - ["group", "jqPathExpressions", "kind"]) != [])
            or (((.jqPathExpressions // []) - [".webhooks[]?.clientConfig.caBundle", ".spec.conversion.webhook.clientConfig.caBundle"]) != []))) | "\(id) ignores differences in more than a caBundle"),
        (.[] | select(.kind == "Application" and .spec.destination.namespace == "agent-runs" and .metadata.name != "agents") | "\(id) deploys to agent-runs"),
        (.[] | select((.kind | IN("NetworkPolicy", "CiliumNetworkPolicy")) and .metadata.namespace == "agent-runs") | "\(id) in agent-runs"),
        ((apps("agents") + apps("services"))[] | .metadata.name as $n | .spec.sources as $s
          | select((($s | length) == 1 and ([$s[0].repoURL, $s[0].targetRevision] as $r | any($own[]; .[:2] == $r)) and $s[0].path == "platform/\($n)"
              and (($s[0] | keys) - ["helm", "path", "repoURL", "targetRevision"]) == []
              and (($s[0].helm | keys) - ["releaseName"] - (if $n == "services" then ["valuesObject"] else [] end)) == []
              and (($s[0].helm.valuesObject // {} | keys) - ["applicationSets", "domain", "env", "owner", "platformRepo", "systemNamespaces"]) == []
              and .spec.destination.namespace == {agents: "agent-runs", services: "argocd"}[$n]
              and ($n == "agents" or ($s[0] as $o | $o.helm.valuesObject | .platformRepo == {url: $o.repoURL, revision: $o.targetRevision}
                and ([$o.repoURL, $o.targetRevision, .owner] | IN($own[]))))) | not)
          | "Application \($n) has another source, destination or values than its own")')"; then
    fail "could not read the rendered network policies"
  elif [ -n "$net" ]; then
    fail "the network of the agents' sandboxes is decided only in platform/agents: $(sort -u <<<"$net" | tr '\n' ';')"
  else
    pass "as rendered, only platform/agents decides the network of the agents' sandboxes"
  fi

  # Helm turns large integers from values.yaml into floats: "6016921" renders as
  # "6.016921e+06" unless the template casts it (| int64). Go consumers reject it
  # (lesson 0031). Upstream charts are not ours to fix, so only our apps are checked.
  # grep exits 1 when nothing matches (the good case): do not let set -e stop here.
  sci="$(grep -nE '(:|value:)[[:space:]]*"?[0-9]\.[0-9]+e\+[0-9]+"?[[:space:]]*$' "$rendered" | head -5 || true)"
  if [ -n "$sci" ]; then
    fail "numbers rendered in scientific notation (cast them with | int64): $sci"
  else
    pass "no number rendered in scientific notation"
  fi

  # kubeconform puts kind and apiVersion into the schema URL and resolves the schema's $ref:
  # only plain values, and both schema locations pinned to a commit (ADR 0023, lesson 0035).
    # No *List kinds: kubeconform validates their items, whose kinds this does not check.
  bad_gvk="$(yq ea -r 'select(.kind != null) | select((.kind | test("^[A-Za-z][A-Za-z0-9]*$") | not) or (.kind | test("List$")) or ((.apiVersion // "") | test("^(([a-z0-9]([a-z0-9-]*[a-z0-9])?\\.)*[a-z0-9]([a-z0-9-]*[a-z0-9])?/)?v[0-9a-z]+$") | not)) | (.kind | tostring) + " " + (.apiVersion // "" | tostring)' "$rendered")" ||
    bad_gvk="(could not read the rendered kinds)"
  [ -z "$bad_gvk" ] || fail "rendered kind or apiVersion is not plain: $(head -3 <<<"$bad_gvk" | tr '\n' ' ')"
  k8s_schemas="https://raw.githubusercontent.com/yannh/kubernetes-json-schema/8f3a9bddccbbf525cf0ec3580f752659011e1fa8"
  crd_schemas="https://raw.githubusercontent.com/datreeio/CRDs-catalog/c8d113b36f975e6aa942b34a80a2074d242dea08"
  # CustomResourceDefinitions are skipped: they come from upstream charts and the
  # schema catalog has no schema for the CRD object itself.
  # The file by path, never on stdin: kubeconform 0.8.0 splits large stdin input wrongly at
  # random and reports YAML errors in big CRDs (lesson 0040).
  # The summary must count resources: a file kubeconform skips would pass with 0 checked.
  if [ -z "$bad_gvk" ] && kc_out="$(kubeconform -strict -summary -kubernetes-version 1.36.0 \
      -skip CustomResourceDefinition \
      -schema-location "$k8s_schemas/{{.NormalizedKubernetesVersion}}-standalone{{.StrictSuffix}}/{{.ResourceKind}}{{.KindSuffix}}.json" \
      -schema-location "$crd_schemas/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json" \
      "$rendered" 2>&1)"; then
    kc_found="$(grep -oE 'Summary: [0-9]+ resources? found' <<<"$kc_out" | grep -oE '[0-9]+' || echo 0)"
    if [ "$kc_found" -gt 0 ]; then
      pass "rendered manifests validate (kubeconform, $kc_found resources)"
    else
      fail "kubeconform checked no resource (is the rendered file named *.yaml?)"
    fi
  else
    printf '%s\n' "$kc_out" | grep -v '^Summary' | tail -20
    fail "rendered manifests (kubeconform)"
  fi

  # Every namespace a platform app uses is reserved in the services' AppProjects, so no service
  # can deploy into it (GKE plan §7): each Application's destination, each rendered Namespace
  # and each resource's namespace, matched as globs against reservedNamespaces and
  # platformComponents, as platform/service-project does. The patterns are data from a medium
  # file: only plain names and '*' (lesson 0035).
  if ! reserved="$(yq -r '(.reservedNamespaces + .platformComponents)[]' platform/services/values.yaml)" || [ -z "$reserved" ]; then
    fail "could not read the reserved namespaces of platform/services/values.yaml"
  elif bad_pat="$(grep -vxE '[a-z0-9*]([a-z0-9*-]*[a-z0-9*])?' <<<"$reserved")"; then
    fail "reserved namespaces must be plain names or globs with '*': $(tr '\n' ' ' <<<"$bad_pat")"
  elif ! used="$(yq ea -r '(select(.kind == "Application") | .spec.destination.namespace),
      (select(.kind == "Namespace") | .metadata.name),
      (select(.metadata.namespace != null) | .metadata.namespace)' "$rendered" | grep -vx -- '---' | sort -u)" || [ -z "$used" ]; then
    fail "could not read the rendered namespaces"
  else
    unreserved=""
    while IFS= read -r ns; do
      [ -n "$ns" ] || continue
      matched=0
      while IFS= read -r pat; do
        # shellcheck disable=SC2053  # the pattern is a glob on purpose
        [[ "$ns" == $pat ]] && { matched=1; break; }
      done <<<"$reserved"
      [ "$matched" = 1 ] || unreserved="$unreserved $ns"
    done <<<"$used"
    if [ -n "$unreserved" ]; then
      fail "namespaces used by platform apps but not reserved in platform/services/values.yaml:$unreserved"
    else
      pass "every namespace of a platform app is reserved for the platform ($(grep -c . <<<"$used") namespaces)"
    fi
  fi
  # A service's host is <its name>.<domain>: no name may give it a platform host (GKE T7). The
  # hosts come from the Ingresses and from external-dns, in every environment's render.
  if ! hosts="$(yq ea -r '(select(.kind == "Ingress") | .spec.rules[].host),
      (select(.kind == "Service") | .metadata.annotations["external-dns.kubernetes.io/hostname"] // "")' "$rendered" \
        | sed -n 's/^\([a-z0-9-]*\)\.lint\.invalid$/\1/p' | sort -u)" || [ -z "$hosts" ]; then
    fail "could not read the rendered platform hosts"
  else
    free_hosts=""
    while IFS= read -r host; do
      matched=0
      while IFS= read -r pat; do
        # shellcheck disable=SC2053  # the pattern is a glob on purpose
        [[ "$host" == $pat ]] && { matched=1; break; }
      done <<<"$reserved"
      [ "$matched" = 1 ] || free_hosts="$free_hosts $host"
    done <<<"$hosts"
    if [ -n "$free_hosts" ]; then
      fail "platform hosts a service could take by its name; add them to reservedNamespaces in platform/services/values.yaml:$free_hosts"
    else
      pass "every platform host is a reserved name ($(tr '\n' ' ' <<<"$hosts"))"
    fi
  fi
  # A service namespace called "shared" would read services_shared_* as its own keys (ADR 0027).
  if grep -xF shared <<<"$reserved" >/dev/null; then
    pass "the namespace name 'shared' is reserved"
  else
    fail "reservedNamespaces in platform/services/values.yaml must list 'shared' (ADR 0027)"
  fi

  # No service may be called like a platform Application: the ApplicationSets would adopt it
  # (GKE plan §10, D21). Every component is rendered as enabled, in every environment: a name
  # is taken before its component is turned on. root is the bootstrap's.
  # Rendered from a copy without ignored files, as render.sh does: apps/ is medium risk, and a
  # template could read a local secret inside the chart. Only regular files that exist.
  charts="$rendered_dir/charts"; mkdir "$charts"
  git ls-files -z -co --exclude-standard apps platform/service-project > "$rendered_dir/charts.ls"
  while IFS= read -r -d '' f; do
    if [ -f "$f" ] && [ ! -L "$f" ]; then printf '%s\0' "$f"; fi
  done < "$rendered_dir/charts.ls" > "$rendered_dir/charts.list"
  tar -cf - --null -T "$rendered_dir/charts.list" | tar -xf - -C "$charts"
  apps_ok=1 app_names="$(yq -r '.metadata.name' bootstrap/root-app.yaml)" || apps_ok=0
  for values in clusters/*/values.yaml; do
    all_on="$rendered_dir/all-on.yaml"
    yq '.components[].enabled = true' "$values" > "$all_on" || { apps_ok=0; break; }
    more="$(helm template root "$charts/apps" -f "$all_on" --skip-schema-validation \
          --set cluster.domain=lint.invalid --set cluster.ingressIP=192.0.2.10 --set cluster.publicIP=192.0.2.20 --set cluster.tls=true \
          --set cluster.gcp.project=lint-project --set cluster.gcp.location=lint-location-a --set cluster.gcp.cluster=lint-cluster \
          --set cluster.backup.destination=gs://lint --set-string cluster.backup.clusterId=0 \
          --set components.cnpgBarmanPlugin.credentials.lint=true --set components.cnpgBarmanPlugin.egress.lint=true \
        | yq ea -r 'select(.kind == "Application") | .metadata.name' | grep -vx -- '---')" || { apps_ok=0; break; }
    app_names="$app_names"$'\n'"$more"
  done
  # An Application no environment renders would be missed: count them in the templates too.
  app_names="$(sort -u <<<"$app_names")"
  written="$(cat apps/templates/*.yaml | grep -c '^kind: Application$')" || written=0
  if grep -vxE '[a-z0-9]([a-z0-9-]*[a-z0-9])?' <<<"$app_names" >/dev/null; then
    fail "an Application of apps/ has a name that is not plain (not printed)"
  elif [ "$apps_ok" != 1 ] || [ "$(grep -c . <<<"$app_names")" != $((written + 1)) ]; then
    fail "could not render every Application of apps/ ($written written, root aside): $(tr '\n' ' ' <<<"$app_names")"
  elif unlisted_apps="$(comm -23 <(echo "$app_names") <(yq -r '.platformApplications[]' platform/services/values.yaml | sort -u))" && [ -z "$unlisted_apps" ]; then
    pass "every platform Application's name is refused to services ($(grep -c . <<<"$app_names") names)"
  else
    fail "platform Applications missing from platformApplications in platform/services/values.yaml: $(tr '\n' ' ' <<<"$unlisted_apps")"
  fi

  # The project of each service (platform/service-project), with the values the ApplicationSet
  # passes: one destination and never a "!" one (lesson 0043), none for a reserved name, names
  # that look like numbers kept as they are, and no render without its lists.
  sp_values="$rendered_dir/service-project.json" sp_bad=""
  sp_render() { jq "$1" "$sp_values" | helm template service-project "$charts/platform/service-project" --skip-schema-validation -f - 2>/dev/null | yq -o json | jq -c '[.metadata.name, .spec.sourceRepos, [.spec.destinations[].namespace], .metadata.finalizers]'; }
  if ! yq ea -o json 'select(.kind == "ApplicationSet" and .metadata.name == "service-projects") | .spec.template.spec.source.helm.valuesObject' "$rendered" | jq -s 'first // error("none")' > "$sp_values"; then
    fail "could not read the values service-projects passes to platform/service-project"
  else
    sp_owner="$(jq -r .owner "$sp_values")"
    long="a$(printf 'b%.0s' {1..62})"
    for name in some-service 1e3 true "$long"; do
      [ "$(sp_render ".repository = \"$name\"")" = "[\"service-$name\",[\"https://github.com/$sp_owner/$name.git\"],[\"$name\"],[\"resources-finalizer.argocd.argoproj.io\"]]" ] || sp_bad="$sp_bad $name"
    done
    for name in cnpg-system kube-x shared kruzer-agent-runtime gke-x; do
      [ "$(sp_render ".repository = \"$name\" | .systemNamespaces += [\"gke-*\"]" | jq -c '.[2]')" = '[]' ] || sp_bad="$sp_bad reserved:$name"
    done
    for broken in 'del(.reservedNamespaces)' '.reservedNamespaces = []' 'del(.platformComponents)' '.platformComponents = []' \
        'del(.systemNamespaces)' '.systemNamespaces = null' 'del(.refusedKinds)' '.refusedKinds = []' '.repository = 1000' 'del(.owner)'; do
      if jq ".repository = \"some-service\" | $broken" "$sp_values" | helm template service-project "$charts/platform/service-project" --skip-schema-validation -f - >/dev/null 2>&1; then sp_bad="$sp_bad renders-with:${broken// /}"; fi
    done
    if [ -z "$sp_bad" ]; then pass "a service's AppProject allows its own namespace only, none for reserved names"
    else fail "platform/service-project is wrong for:$sp_bad"; fi
  fi

  # Every key an ExternalSecret reads is a catalog target, and every field it picks is one
  # of that key's fields (GKE plan §7): a key outside the catalog would never be loaded.
  # Matched against every environment's keys, not the rendered one's: a key the catalog
  # leaves out of an environment shows as a not-Ready ExternalSecret there (make verify).
  if ! fields="$(catalog_rows | awk -F'\t' '{ print $6 "\t" $7; n = split($8, f, ","); for (i = 1; i <= n; i++) if (f[i] != "-") { split(f[i], kv, "="); print $6 "\t" kv[1] } }' | sort -u)" || [ -z "$fields" ]; then
    fail "could not read the secrets catalog's keys"
  elif ! refs="$(yq ea -r 'select(.kind == "ExternalSecret" or .kind == "ClusterExternalSecret")
      | ((.. | select(tag == "!!map" and has("remoteRef")) | .remoteRef.key + "\t" + (.remoteRef.property // "-")),
         (.. | select(tag == "!!map" and has("extract")) | .extract.key + "\t-"))' "$rendered" | grep -vx -- '---' | sort -u)"; then
    fail "could not read the rendered ExternalSecrets"
  else
    bad_refs=""
    while IFS=$'\t' read -r key prop; do
      [ -n "$key" ] || continue
      if [ "$prop" = - ]; then
        awk -F'\t' -v k="$key" '$1 == k { f = 1 } END { exit !f }' <<<"$fields" || bad_refs="$bad_refs $key"
      else
        grep -qxF -- "$key"$'\t'"$prop" <<<"$fields" || bad_refs="$bad_refs $key.$prop"
      fi
    done <<<"$refs"
    if [ -n "$bad_refs" ]; then
      fail "ExternalSecrets read keys or fields that are not in platform/secret-stores/catalog.yaml:$bad_refs"
    else
      pass "every ExternalSecret key and field is in the secrets catalog ($(grep -c . <<<"$refs") references)"
    fi
  fi

  # services_shared_* is read only through the store shared-secrets, and that store reads
  # nothing else (ADR 0027). An entry's own sourceRef.storeRef wins over spec.secretStoreRef;
  # shared-secrets may not search (find), which names no key.
  if ! es_json="$(yq ea -o json -I0 'select(.kind == "ExternalSecret" or .kind == "ClusterExternalSecret")' "$rendered")" ||
     ! store_refs="$(jq -r '(.spec.externalSecretSpec // .spec) as $s
        | (.kind + "/" + .metadata.name) as $id
        | (($s.data // [])[] | [(.sourceRef.storeRef.name // $s.secretStoreRef.name // "-"), .remoteRef.key]),
          (($s.dataFrom // [])[] | select(.extract or .find)
            | [(.sourceRef.storeRef.name // $s.secretStoreRef.name // "-"), (.extract.key // "(find)")])
        | [$id] + . | @tsv' <<<"$es_json")" || [ -z "$store_refs" ]; then
    fail "could not read the stores of the rendered ExternalSecrets"
  elif bad_stores="$(awk -F'\t' '($3 ~ /^services_shared_/) != ($2 == "shared-secrets") { printf " %s(%s through %s)", $1, $3, $2 }' <<<"$store_refs")" && [ -n "$bad_stores" ]; then
    fail "services_shared_* must be read through shared-secrets, which may read nothing else:$bad_stores"
  else
    pass "services_shared_* is read only through shared-secrets, and shared-secrets reads nothing else"
  fi
fi

# --- 4b. Documentation: relative links in Markdown point to existing files/anchors -
# GitHub-style anchor of a heading: lowercase, drop punctuation, spaces → "-".
heading_anchor() { tr '[:upper:]' '[:lower:]' | sed -E 's/[^a-z0-9 _-]//g; s/ /-/g'; }
links_ok=1
while IFS= read -r md; do
  dir="$(dirname "$md")"
  # Inline links ](target), skipping external URLs and mailto.
  while IFS= read -r target; do
    case "$target" in http*|mailto:*|"") continue ;; esac
    path="${target%%#*}" anchor=""
    [[ "$target" == *"#"* ]] && anchor="${target#*#}"
    file="$md"
    if [ -n "$path" ]; then
      file="$dir/$path"
      [ -e "$file" ] || { fail "$md: broken link → $target"; links_ok=0; continue; }
    fi
    if [ -n "$anchor" ] && [ -f "$file" ]; then
      grep -E '^#{1,6} ' "$file" | sed -E 's/^#+ //' | heading_anchor | grep -x -- "$anchor" >/dev/null \
        || { fail "$md: missing anchor → $target"; links_ok=0; }
    fi
  done < <(grep -oE '\]\([^)]+\)' "$md" | sed -E 's/^\]\(//; s/\)$//; s/ .*//')
done < <(repo_files '*.md')
[ "$links_ok" = 1 ] && pass "Markdown links resolve ($(repo_files '*.md' | grep -c .) files)"

# --- 5. Portability: nothing provider-specific in the platform layer (plan §4) -
platform_paths=(apps bootstrap platform)
for env_dir in clusters/*/; do platform_paths+=("$env_dir/values.yaml" "$env_dir/overrides"); done
existing=()
for p in "${platform_paths[@]}"; do [ -e "$p" ] && existing+=("$p"); done
if [ ${#existing[@]} -gt 0 ] && grep -rnE 'helm\.cattle\.io|multipass|/var/lib/rancher' "${existing[@]}"; then
  fail "provider-specific reference in the platform layer (see lines above; it belongs in infra/)"
else
  pass "platform layer is provider-agnostic"
fi
# GKE (plan §5): its patterns only in infra/gke/ and in the overlay of an environment whose
# infra layer is gke, never in the shared platform layer or another environment's overlay.
gke_paths=(apps bootstrap platform)
for env_dir in clusters/*/; do
  [ "$(yq -r '.provider // ""' "$env_dir/infra.yaml" 2>/dev/null)" = gke ] && continue
  gke_paths+=("$env_dir/values.yaml" "$env_dir/overrides")
done
existing=()
for p in "${gke_paths[@]}"; do [ -e "$p" ] && existing+=("$p"); done
if [ ${#existing[@]} -gt 0 ] && grep -rnE 'networking\.gke\.io|cloud\.google\.com|gke-|standard-rwo' "${existing[@]}"; then
  fail "GKE-specific reference outside infra/gke/ and the gke environments' overlays (see lines above)"
else
  pass "GKE references only in infra/gke/ and the gke environments' overlays"
fi

# --- 6. Configuration in one place: the GitHub owner (plan §5) ------------------
# Code and config never write the owner in a GitHub or GHCR reference: they derive it from
# github.owner in clusters/<env>/values.yaml. Docs and specs may mention it.
owner_ok=1
for env_dir in clusters/*/; do
  [ -f "$env_dir/values.yaml" ] || continue   # infra only so far (its overlay comes later)
  owner="$(yq -r '.github.owner // ""' "$env_dir/values.yaml" 2>/dev/null)"
  [ -n "$owner" ] || { fail "$env_dir/values.yaml: github.owner is missing"; owner_ok=0; continue; }
  while IFS= read -r f; do
    [ -f "$f" ] || continue
    case "$f" in clusters/*/values.yaml) continue ;; esac
    if grep -nE "(github\.com[:/]|ghcr\.io/)$owner/" "$f"; then
      fail "$f writes the owner '$owner' (derive it from github.owner)"; owner_ok=0
    fi
  done < <(repo_files apps bootstrap platform scripts infra clusters Makefile .github .githooks)
done
[ "$owner_ok" = 1 ] && pass "repo owner only in clusters/<env>/values.yaml (github.owner)"

# --- 7. Environment identity: every environment names itself (plan §5.1) --------
ident_ok=1
for env_dir in clusters/*/; do
  [ -f "$env_dir/values.yaml" ] || continue
  for key in .env .cluster.name; do
    [ -n "$(yq -r "$key // \"\"" "$env_dir/values.yaml")" ] || { fail "$env_dir/values.yaml: $key is missing"; ident_ok=0; }
  done
done
[ "$ident_ok" = 1 ] && pass "every environment defines env and cluster.name"

# --- 8. TechDocs: every page in mkdocs.yml's nav exists in docs/ (phase 1, T11) ------
if [ -f mkdocs.yml ]; then
  nav_ok=1
  while IFS= read -r page; do
    [ -f "docs/$page" ] || { fail "mkdocs.yml: nav page docs/$page does not exist"; nav_ok=0; }
  done < <(yq -r '.nav[] | .. | select(tag == "!!str")' mkdocs.yml)
  [ "$nav_ok" = 1 ] && pass "mkdocs.yml nav pages exist ($(yq -r '[.nav[] | .. | select(tag == "!!str")] | length' mkdocs.yml) pages)"
fi

# --- 9. Knowledge base: every lesson and ADR is indexed; lessons have front matter ---
kb_ok=1
# The areas a lesson may have: the template's list in the README, the only place they are written.
kb_areas=" $(sed -n 's/^area: //p' docs/lessons/README.md | tr -d '|' | tr -s ' ') "
[ -n "${kb_areas// /}" ] || { fail "docs/lessons/README.md: the template has no 'area:' list"; kb_ok=0; }
for kind in lessons decisions; do
  [ -d "docs/$kind" ] || continue
  for f in docs/"$kind"/[0-9][0-9][0-9][0-9]-*.md; do
    [ -e "$f" ] || continue
    name="$(basename "$f")"
    grep -F "]($name)" "docs/$kind/README.md" >/dev/null || { fail "$f is not in docs/$kind/README.md's index"; kb_ok=0; }
    if [ "$kind" = lessons ]; then
      for key in title date area tags; do
        awk 'NR==1 && $0!="---"{exit 1} NR>1 && $0=="---"{exit} NR>1{print}' "$f" | grep -E "^$key: " >/dev/null \
          || { fail "$f: front matter has no '$key'"; kb_ok=0; }
      done
      area="$(awk 'NR>1 && $0=="---"{exit} sub(/^area: /, "")' "$f")"
      case "$kb_areas" in
        *" $area "*) ;;
        *) fail "$f: area '$area' is not in the list of docs/lessons/README.md"; kb_ok=0 ;;
      esac
      for section in Symptom 'Root cause' Fix Prevention; do
        grep -x "## $section" "$f" >/dev/null || { fail "$f: no '## $section' section"; kb_ok=0; }
      done
    fi
  done
done
[ "$kb_ok" = 1 ] && pass "knowledge base indexed ($(find docs/lessons docs/decisions -name '[0-9]*.md' 2>/dev/null | grep -c .) entries)"

# --- 9a. No tailnet address in the repo, which is public (GKE plan §17, T12) ------------
# Only here, not in gitleaks: it reads the whole history, where an old one stays. The range itself
# is configuration. The address is not printed: this also runs in the public CI.
tailnet_re='(^|[^0-9.])100\.(6[4-9]|[7-9][0-9]|1[01][0-9]|12[0-7])\.[0-9]{1,3}\.[0-9]{1,3}(/[0-9]+)?|[fF][dD]7[aA]:115[cC]:[aA]1[eE]0:[0-9a-fA-F:]*[0-9a-fA-F]'
if tailnet_out="$(git grep -nIoE --untracked "$tailnet_re")"; then rc=0; else rc=$?; fi
if [ "$rc" -gt 1 ]; then
  fail "git grep failed looking for tailnet addresses"
else
  tailnet_hits="$(grep -vE '[^0-9.]100\.64\.0\.0/10$' <<<"$tailnet_out" | cut -d: -f1,2 | sort -u | tr '\n' ' ')" || true
  if [ -n "${tailnet_hits// /}" ]; then fail "tailnet addresses (write <tailnet IP> instead): $tailnet_hits"
  else pass "no tailnet address in the repo"; fi
fi

# --- 9b. Secrets catalog (GKE plan §7, D16): plain names, valid fields --------------------
catalog_out="$(catalog_problems)"
if [ -n "$catalog_out" ]; then
  while IFS= read -r line; do fail "$line"; done <<<"$catalog_out"
else
  pass "secrets catalog valid ($(yq -r '.secrets | length' "$CATALOG") values, plain names, services_shared_* only clusterWide)"
fi

# --- 9c. Agents: every sandbox agent has a LiteLLM key (phase 2, T7) -------------------
if [ -f platform/agents/values.yaml ] && [ -f platform/litellm/values.yaml ]; then
  # Lists read first: a failing yq inside <(...) would pass silently.
  sandbox_agents="$(yq -r '.agents[].name' platform/agents/values.yaml | sort)"
  sandbox_sa="$(yq -r '.sandbox.serviceAccount // ""' platform/agents/values.yaml)"
  keyed_agents="$(yq -r '.agents[].name' platform/litellm/values.yaml | sort)"
  no_key="$(comm -23 <(printf '%s\n' "$sandbox_agents") <(printf '%s\n' "$keyed_agents"))"
  if [ -z "$sandbox_agents" ] || [ -z "$keyed_agents" ]; then
    fail "could not read the agents of platform/agents or platform/litellm"
  elif ! [[ $sandbox_sa =~ $PLAIN_NAME_RE ]]; then
    # make verify passes it to kubectl as an argument: '--server=…' would be a flag (lesson 0035).
    fail "platform/agents sandbox.serviceAccount must be a plain name (a-z, 0-9, -): '$sandbox_sa'"
  elif bad_names="$(grep -Ev -- "$PLAIN_NAME_RE" <<<"$sandbox_agents
$keyed_agents")"; then
    # make verify puts these names into commands run with the OpenBao root token (ADR 0023).
    fail "agent names must be plain (a-z, 0-9, -): $(tr '\n' ' ' <<<"$bad_names")"
  elif [ -n "$no_key" ]; then
    fail "agents without a LiteLLM key (add them to platform/litellm/values.yaml): $(tr '\n' ' ' <<<"$no_key")"
  elif no_entry="$(comm -23 <(awk '{ print "litellm-key-" $0 }' <<<"$keyed_agents" | sort) <(yq -r '.secrets[].name' "$CATALOG" | sort))" && [ -n "$no_entry" ]; then
    fail "agents without a catalog entry (platform/secret-stores/catalog.yaml): $(tr '\n' ' ' <<<"$no_entry")"
  else
    pass "every sandbox agent has a LiteLLM key; agent and sandbox account names are plain"
  fi
fi

# --- 10. Risk tiers (ADR 0017): fixed cases keep their tier, no tracked file unlisted --
if [ -f .github/risk-tiers ]; then
  rt_ok=1
  while read -r want path; do
    got="$(echo "$path" | scripts/risk-tier.sh .github/risk-tiers | awk 'NR == 1 {print $1}')"
    [ "$got" = "$want" ] || { fail "risk tier of $path: $got (expected $want)"; rt_ok=0; }
  done <<'CASES'
low docs/operations.md
low docs/decisions/README.md
low specs/phase-1/tasks.md
medium scripts/portal-bump.sh
medium platform/backstage/values.yaml
high docs/decisions/0001-two-layers-with-a-contract.md
high specs/phase-1/plan.md
high scripts/lib.sh
high scripts/risk-tier.sh
high scripts/secrets-generate.sh
high scripts/home-backup.sh
high scripts/secrets-layout.sh
high platform/secret-stores/catalog.yaml
high Makefile
high scripts/lint.sh
high scripts/render.sh
high scripts/verify.sh
high platform/backstage/resources/templates/rbac.yaml
high platform/service-project/templates/project.yaml
high platform/litellm/templates/network-policies.yaml
high platform/litellm/templates/postgres.yaml
high platform/litellm/values.yaml
high platform/cloudnative-pg/resources/templates/network-policy.yaml
high platform/cnpg-barman-plugin/templates/admission.yaml
high platform/agents/values.yaml
high platform/agents/templates/admission.yaml
high platform/agents/templates/a-new-file.yaml
high apps/templates/agents.yaml
high platform/agents/templates/runtime-network-policy.yaml
high platform/monitoring/manifests/network-policy.yaml
high apps/templates/services.yaml
high apps/templates/_helpers.tpl
high apps/templates/litellm.yaml
high apps/templates/backstage.yaml
high apps/templates/cnpg-barman-plugin.yaml
high .github/risk-tiers
high CLAUDE.md
high clusters/local/values.yaml
high a-new-folder/anything.yaml
CASES
  # -z: unquoted names; the matched rule is the last field (a path may contain spaces).
  unlisted="$(git ls-files -z | tr '\0' '\n' | scripts/risk-tier.sh .github/risk-tiers | awk '$NF == "(unlisted)"' | sed -E 's/^high (.*) \(unlisted\)$/\1/')"
  [ -z "$unlisted" ] || { fail "tracked files no risk-tier rule covers (they would be high): $(tr '\n' ' ' <<<"$unlisted")"; rt_ok=0; }
  [ "$rt_ok" = 1 ] && pass "risk tiers: fixed cases hold, every tracked file is covered by a rule"
fi

echo
if ((failed)); then echo "lint FAILED"; exit 1; fi
echo "lint OK"
