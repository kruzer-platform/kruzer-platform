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
require_tools helm yq git
cd "$REPO_ROOT"

work="$(mktemp -d "${TMPDIR:-/tmp}/kruzer-render.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# Fake contract values: documentation ranges, never a real host (RFC 2606/5737).
FAKE_DOMAIN="lint.invalid"
FAKE_IP="192.0.2.10"

# apps/ and platform/ are medium tier, and this runs unprompted in make verify-pr (ADR 0023):
# what they name must stay data and stay inside the repo (or the clone), so no file outside
# it (~/.kruzer) reaches the output or the logs. Every failure prints the path, never a file.
unset CDPATH
die() { echo "render.sh: $*" >&2; exit 1; }
plain_name='^[a-z0-9]([a-z0-9-]*[a-z0-9])?$'
# No symlinks at all: with none, a resolved path is the real file (checked here and in clones).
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
root_dir="$(pwd -P)"
no_symlinks . "the repo"

# Render a local Helm chart or a plain manifests directory.
render_path() {
  local dir=$1 name=$2 ns=$3; shift 3
  if [ -f "$dir/Chart.yaml" ]; then
    helm template "$name" "$dir" --namespace "$ns" "$@"
  elif [ -f "$dir/kustomization.yaml" ]; then
    # kustomize keeps local files inside the dir by default; it would fetch remote ones.
    ! grep -Eq '://|github\.com/|git@|^[[:space:]]*-[[:space:]]*ssh:' "$dir/kustomization.yaml" ||
      die "remote resources are not allowed in $dir/kustomization.yaml"
    kubectl kustomize "$dir"
  else
    for f in "$dir"/*.yaml; do [ -f "$f" ] && { cat "$f"; echo "---"; }; done
  fi
}

for env_dir in clusters/*/; do
  env="$(basename "$env_dir")"
  values="$env_dir/values.yaml"
  [ -f "$values" ] || continue
  repo_url="$(platform_repo_url "$values")"

  echo "# ---- env=$env: root chart" >&2
  root="$work/root-$env.yaml"
  helm template root apps -f "$values" \
    --set "cluster.domain=$FAKE_DOMAIN" --set "cluster.ingressIP=$FAKE_IP" > "$root"
  cat "$root"; echo "---"

  # One line per Application: its name.
  for app in $(yq ea -r '[select(.kind == "Application") | .metadata.name] | .[]' "$root"); do
    [[ "$app" =~ $plain_name ]] || die "application name is not plain: $app"
    app_yaml="$work/app-$env-$app.yaml"
    APP="$app" yq 'select(.kind == "Application" and .metadata.name == strenv(APP))' "$root" > "$app_yaml"
    ns="$(yq -r '.spec.destination.namespace' "$app_yaml")"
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
      for vf in $(yq -r "$src.helm.valueFiles[]? // \"\"" "$app_yaml"); do
        case "$vf" in
          ""|null)    continue ;;
          \$values/*) f="${vf#\$values/}" ;;
          *)          f="$path/$vf" ;;
        esac
        [ -e "$f" ] || [ -L "$f" ] || continue   # ignoreMissingValueFiles semantics
        must_be_inside "$f" "$root_dir" "a value file of $app"
        args+=(-f "$f")
      done
      yq "$src.helm.valuesObject // {}" "$app_yaml" > "$work/vo-$env-$app-$i.yaml"
      args+=(-f "$work/vo-$env-$app-$i.yaml")
      release="$(APP="$app" yq -r "$src.helm.releaseName // strenv(APP)" "$app_yaml")"
      # The release is helm's first argument: a name like "--post-renderer=..." would be a flag.
      [[ "$release" =~ $plain_name ]] || die "release name of $app is not plain: $release"

      echo "# ---- env=$env app=$app source=$i ${chart:-$path}@$rev" >&2
      if [ -n "$chart" ]; then
        # A local path here would make helm load a chart from outside the repo.
        [[ "$chart" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || die "chart of $app is not a plain name: $chart"
        [[ "$repo" =~ ^(https|oci):// ]] || die "chart repo of $app must be https:// or oci://: $repo"
        # Retries: chart downloads hit transient network/CDN errors (seen in CI).
        out="$work/out-$env-$app-$i.yaml"
        for attempt in 1 2 3; do
          helm template "$release" "$chart" --repo "$repo" --version "$rev" --namespace "$ns" "${args[@]}" > "$out" && break
          [ "$attempt" = 3 ] && exit 1
          echo "# retrying $chart@$rev (attempt $((attempt + 1))/3)" >&2
          sleep $((attempt * 5))
        done
        cat "$out"
      elif [ "$repo" = "$repo_url" ]; then
        [ -n "$path" ] || die "the source of $app has no path"
        must_be_inside "$path" "$root_dir" "the source path of $app"
        render_path "$path" "$release" "$ns" "${args[@]}"
      else
        # Chart in another Git repo, pinned to a tag.
        clone="$work/git-$app-$i"
        [[ "$repo" =~ ^https:// ]] || die "the Git repo of $app must be https://: $repo"
        git clone -q --depth 1 --branch "$rev" -- "$repo" "$clone" 2>/dev/null
        no_symlinks "$clone" "the clone of $repo"
        [ -n "$path" ] || die "the source of $app has no path"
        must_be_inside "$clone/$path" "$(cd "$clone" && pwd -P)" "the source path of $app"
        render_path "$clone/$path" "$release" "$ns" "${args[@]}"
      fi
      echo "---"
    done
  done
done
