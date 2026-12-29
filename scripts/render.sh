#!/usr/bin/env bash
# Renders what Argo CD would apply, for every environment in clusters/, to stdout
# (multi-document YAML). Used by scripts/lint.sh → kubeconform.
#   1. the root chart (apps/) with fake infra-contract values;
#   2. for each rendered Application, its sources exactly as Argo CD resolves them:
#      upstream Helm chart + $values files + valuesObject, local charts/manifests
#      of this repo, or a chart from another Git repo at its pinned tag.
# Logs go to stderr so stdout stays valid YAML.
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools helm yq git tar
cd "$REPO_ROOT"

work="$(mktemp -d "${TMPDIR:-/tmp}/kruzer-render.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Fake contract values: documentation ranges, never a real host (RFC 2606/5737).
FAKE_DOMAIN="lint.invalid"
FAKE_IP="192.0.2.10"
FAKE_PUBLIC_IP="192.0.2.20"

# apps/ and platform/ are medium tier, and this runs unprompted in make verify-pr (ADR 0023):
# what they name must stay data and stay inside the rendered tree (or the clone), so no other
# file (~/.kruzer, a kubeconfig) reaches the output or the logs. Failures print the path, never
# a file.
unset CDPATH
die() { echo "render.sh: $*" >&2; exit 1; }
plain_name='^[a-z0-9]([a-z0-9-]*[a-z0-9])?$'
# No symlinks in a clone: with none, a resolved path is the real file.
no_symlinks() {
  local links
  links="$(find "$1" -path "$1/.git" -prune -o -type l -print)"
  [ -z "$links" ] || die "symlinks are not allowed in $2: $(tr '\n' ' ' <<<"$links")"
}
# inside <path> <base>: <path> exists and resolves inside <base> (an absolute, resolved dir).
inside() {
  local d r
  [ -e "$1" ] && [ ! -L "$1" ] || return 1
  if [ -d "$1" ]; then
    r="$(cd "$1" 2>/dev/null && pwd -P)" || return 1
  else
    d="$(cd "$(dirname "$1")" 2>/dev/null && pwd -P)" || return 1
    r="$d/$(basename "$1")"
  fi
  case "$r/" in "$2"/*) return 0 ;; *) return 1 ;; esac
}
must_be_inside() { inside "$1" "$2" || die "$3 is missing or outside its base: $1"; }
# Every helm template skips values.schema.json: Helm v4 resolves its $ref, file:// and
# https:// included, so a schema could read any local file. Argo CD still validates in the
# cluster.
# Render from a copy of what Git would track (tracked files, plus untracked ones not ignored),
# so ignored files (.kruzer/, kubeconfig*, .env*) and .git/ do not exist where paths resolve.
# A symlink among those files stops the render: with none, a resolved path is the real file.
tree="$work/tree" list="$work/files" links=""
mkdir "$tree"; : > "$list"
# Its own command, not inside <(...), so a git failure stops the script (lesson 0003).
git ls-files -z -co --exclude-standard > "$work/ls"
# A nested .gitignore (medium tier under apps/ or platform/) could un-ignore a local secret
# (!.env) and bring it into the copy: only the root .gitignore (high) may negate.
negating="$(tr '\0' '\n' < "$work/ls" | { grep -E '/\.gitignore$' || true; } | while IFS= read -r g; do
  if [ -f "$g" ] && [ ! -L "$g" ] && grep -Eq '^[[:space:]]*!' "$g"; then printf '%s ' "$g"; fi; done)"
[ -z "$negating" ] || die "only the root .gitignore may un-ignore files (!): $negating"
while IFS= read -r -d '' f; do
  if [ -L "$f" ]; then links="$links $f"
  elif [ -f "$f" ]; then printf '%s\0' "$f" >> "$list"; fi
done < "$work/ls"
[ -z "$links" ] || die "symlinks are not allowed in the repo:$links"
tar -cf - --null -T "$list" | tar -xf - -C "$tree"
cd "$tree"
# Fail closed: an empty copy would render nothing and every check would pass on it.
ls clusters/*/values.yaml >/dev/null 2>&1 || die "no environment found in the copied tree"
root_dir="$(pwd -P)"
# Argo CD would apply these over an Application's source, the root's included; nothing here reads them.
odd="$(find . -name '.argocd-source*' -print)"
[ -z "$odd" ] || die "files that override an Application's source are not supported: $odd"
# Helm keeps one template per name, the last one it reads. apps/ is medium tier, so another file
# (or a subchart) could redefine what every Application uses: its source, its destination. Only
# _helpers.tpl (high) defines any. Newlines count as spaces inside {{ }}.
[ ! -e apps/charts ] && [ "$(yq '.dependencies // [] | length' apps/Chart.yaml)" = 0 ] || die "apps/ may not have subcharts"
odd="$(find apps -type f ! -path apps/templates/_helpers.tpl | while IFS= read -r f; do
  if tr '\n\r\t' '   ' < "$f" | grep -E '\{\{-? *(define|block)([^a-zA-Z0-9_]|$)' >/dev/null; then echo "$f"; fi; done)"
[ -z "$odd" ] || die "only apps/templates/_helpers.tpl may define templates: $odd"

# Render a local Helm chart or a plain manifests directory.
render_path() {
  local dir=$1 name=$2 ns=$3 odd; shift 3
  # What Argo CD would read and this would not: a file that overrides the source's parameters,
  # and kustomize, under any of its names (they can load bases outside the repo; none is used).
  odd="$(find "$dir/" -maxdepth 1 \( -iname 'kustomization*' -o -name '.argocd-source*' \) -print)"
  [ -z "$odd" ] || die "not supported in a source path: $odd"
  if [ -f "$dir/Chart.yaml" ]; then
    helm template "$name" "$dir" --namespace "$ns" --skip-schema-validation "$@"
  else
    # Argo CD also applies .yml, .json, .jsonnet and hidden files: here, only what is rendered.
    odd="$(find "$dir/" -mindepth 1 -maxdepth 1 \( ! -type f -o ! -name '*.yaml' -o -name '.*' \) -print)"
    [ -z "$odd" ] || die "a folder of manifests holds only *.yaml files: $odd"
    for f in "$dir"/*.yaml; do [ -f "$f" ] && { cat "$f"; echo "---"; }; done
  fi
}

for env_dir in clusters/*/; do
  env="$(basename "$env_dir")"
  values="$env_dir/values.yaml"
  [ -f "$values" ] || continue
  repo_url="$(platform_repo_url "$values")"

  # The contract's tls and publicIP, as each provider's infra layer writes them: only gke
  # (infra/gke/up.sh) serves HTTPS and has a public entrypoint.
  provider="$(yq -r '.provider // ""' "$env_dir/infra.yaml" 2>/dev/null)" || provider=""
  tls=false public_ip=""
  [ "$provider" = gke ] && { tls=true; public_ip="$FAKE_PUBLIC_IP"; }

  echo "# ---- env=$env: root chart (tls=$tls)" >&2
  root="$work/root-$env.yaml"
  helm template root apps -f "$values" --skip-schema-validation \
    --set "cluster.domain=$FAKE_DOMAIN" --set "cluster.ingressIP=$FAKE_IP" \
    --set "cluster.publicIP=$public_ip" --set "cluster.tls=$tls" \
    --set "cluster.gcp.project=lint-project" --set "cluster.gcp.location=lint-location-a" --set "cluster.gcp.cluster=lint-cluster" \
    --set "cluster.backup.destination=gs://lint-bucket" --set-string "cluster.backup.clusterId=0123456789ab" > "$root"
  cat "$root"; echo "---"

  # One line per Application: its name.
  for app in $(yq ea -r '[select(.kind == "Application") | .metadata.name] | .[]' "$root"); do
    [[ "$app" =~ $plain_name ]] || die "application name is not plain: $app"
    app_yaml="$work/app-$env-$app.yaml"
    APP="$app" yq 'select(.kind == "Application" and .metadata.name == strenv(APP))' "$root" > "$app_yaml"
    ns="$(yq -r '.spec.destination.namespace' "$app_yaml")"
    # Only what is resolved below: Argo CD would also apply helm.parameters, kustomize patches
    # or a second spec.source, and lint would check something else than what runs.
    unread="$(yq -o json "$app_yaml" | jq -r '
      ((.spec | keys) - ["destination", "ignoreDifferences", "project", "sources", "syncPolicy"])
      + ([.spec.sources[]? | keys[]] - ["chart", "helm", "path", "ref", "repoURL", "targetRevision"])
      + ([.spec.sources[]?.helm // {} | keys[]] - ["ignoreMissingValueFiles", "releaseName", "valueFiles", "valuesObject"]) | join(" ")')"
    [ -z "$unread" ] || die "$app uses fields this script does not render: $unread"
    count="$(yq '.spec.sources | length' "$app_yaml")"

    for i in $(seq 0 $((count - 1))); do
      src=".spec.sources[$i]"
      [ "$(yq -r "$src.ref // \"\"" "$app_yaml")" = values ] && continue   # $values ref only

      repo="$(yq -r "$src.repoURL" "$app_yaml")"
      rev="$(yq -r "$src.targetRevision" "$app_yaml")"
      chart="$(yq -r "$src.chart // \"\"" "$app_yaml")"
      path="$(yq -r "$src.path // \"\"" "$app_yaml")"

      # Helm args from the source, resolved like Argo CD: "$values/x" → this repo's
      # root; a plain path → relative to the source's own path. Then valuesObject.
      args=()
      # Note: relative value files resolve against this repo's $path for every source; Argo CD
      # resolves them inside the source (none of the Git or chart sources uses one today).
      while IFS= read -r vf; do
        case "$vf" in
          ""|null)    continue ;;
          \$values/*) f="${vf#\$values/}" ;;
          *)          f="$path/$vf" ;;
        esac
        [ -e "$f" ] || [ -L "$f" ] || continue   # ignoreMissingValueFiles semantics
        must_be_inside "$f" "$root_dir" "a value file of $app"
        args+=(-f "$f")
      done < <(yq -r "$src.helm.valueFiles[]? // \"\"" "$app_yaml")
      yq "$src.helm.valuesObject // {}" "$app_yaml" > "$work/vo-$env-$app-$i.yaml"
      args+=(-f "$work/vo-$env-$app-$i.yaml")
      release="$(APP="$app" yq -r "$src.helm.releaseName // strenv(APP)" "$app_yaml")"
      # The release is helm's first argument: a name like "--post-renderer=..." would be a flag.
      [[ "$release" =~ $plain_name ]] || die "release name of $app is not plain: $release"

      echo "# ---- env=$env app=$app source=$i ${chart:-$path}@$rev" >&2
      out="$work/out-$env-$app-$i.yaml"
      if [ -n "$chart" ]; then
        # helm loads a local path before it tries --repo: a plain name that is not a path here.
        [[ "$chart" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || die "chart of $app is not a plain name: $chart"
        [ ! -e "$chart" ] || die "chart of $app names a local path: $chart"
        [[ "$repo" =~ ^https:// ]] || die "chart repo of $app must be https://: $repo"
        # Retries: chart downloads hit transient network/CDN errors (seen in CI).
        for attempt in 1 2 3; do
          helm template "$release" "$chart" --repo "$repo" --version "$rev" --namespace "$ns" \
            --skip-schema-validation "${args[@]}" > "$out" && break
          [ "$attempt" = 3 ] && exit 1
          echo "# retrying $chart@$rev (attempt $((attempt + 1))/3)" >&2
          sleep $((attempt * 5))
        done
      elif [ "$repo" = "$repo_url" ]; then
        [ -n "$path" ] || die "the source of $app has no path"
        [[ "$path" != -* ]] || die "the source path of $app starts with -: $path"
        must_be_inside "$path" "$root_dir" "the source path of $app"
        render_path "$path" "$release" "$ns" "${args[@]}" > "$out"
      else
        # Chart in another Git repo, pinned to a tag.
        clone="$work/git-$app-$i"
        [[ "$repo" =~ ^https:// ]] || die "the Git repo of $app must be https://: $repo"
        git clone -q --depth 1 --branch "$rev" -- "$repo" "$clone" 2>/dev/null
        no_symlinks "$clone" "the clone of $repo"
        [ -n "$path" ] || die "the source of $app has no path"
        [[ "$path" != -* ]] || die "the source path of $app starts with -: $path"
        must_be_inside "$clone/$path" "$(cd "$clone" && pwd -P)" "the source path of $app"
        render_path "$clone/$path" "$release" "$ns" "${args[@]}" > "$out"
      fi
      # Only the root chart's Applications are resolved here: what another one deploys would not
      # be rendered, so no check would see it. "services" (high tier) has the two ApplicationSets.
      nested="$(yq ea -o json -I0 'select((.kind // "") | test("^Application(Set)?$"))' "$out" \
        | jq -r --arg app "$app" 'select(.kind == "Application" or $app != "services") | "\(.kind) \(.metadata.name)"')"
      [ -z "$nested" ] || die "$app deploys an Application of its own, which is not rendered: $nested"
      cat "$out"
      echo "---"
    done
  done
done
