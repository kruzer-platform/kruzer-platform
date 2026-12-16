#!/usr/bin/env bash
# Every check before a PR (CLAUDE.md, "Before opening a PR"), one line per step:
#   OK | SKIP (<why>) | FAIL (exit N; full log: <path>) + the first lines of its output.
# A step's result is its exit code, never its text. The excerpt drops colour codes and
# passing (✔) and blank lines for reading only. Full logs: "$(git rev-parse --git-dir)/verify-pr/".
# The last line is the risk tier the PR is expected to get (.github/risk-tiers on origin/main).
# Usage: make verify-pr [VERIFY_PR_LINES=15]
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
cd "$REPO_ROOT"

lines="${VERIFY_PR_LINES:-15}"
log_dir="$(git rev-parse --absolute-git-dir)/verify-pr"
mkdir -p "$log_dir"
failed=0

# The first $lines lines of a log, without colour codes or ✔ lines (awk: no pipe, lesson 0003).
excerpt() {
  awk -v n="$lines" '{ gsub(/\033\[[0-9;]*[A-Za-z]/, "") } /^[[:space:]]*(✔|$)/ { next }
    { print "      " $0; if (++c >= n) exit }' "$1"
}

# step <name> <command...>: runs the command with its output in the step's log.
step() {
  local name="$1" log="$log_dir/$1.log" rc=0
  shift
  "$@" >"$log" 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then
    printf 'OK    %s\n' "$name"
  else
    printf 'FAIL  %s (exit %s; full log: %s)\n' "$name" "$rc" "$log"
    excerpt "$log"
    failed=$((failed + 1))
  fi
}

# Paths this PR changes: committed on the branch, plus uncommitted and untracked work.
changed="$( { git diff --name-only origin/main...HEAD
              git diff --name-only HEAD
              git ls-files --others --exclude-standard; } | sort -u)"

step lint make --no-print-directory lint
step gitleaks make --no-print-directory scan

# make verify: only when the cluster is up and the change reaches what runs in it.
# (this script is excluded: it does not reach the cluster)
reaches_cluster="$(grep -vx 'scripts/verify-pr.sh' <<<"$changed" || true)"
if ! grep -E '^(apps|platform|clusters|bootstrap)/|^scripts/verify' <<<"$reaches_cluster" >/dev/null; then
  printf 'SKIP  verify (the change does not touch apps/, platform/, clusters/, bootstrap/ or scripts/verify*)\n'
elif ! KUBECONFIG="$KUBECONFIG_FILE" kubectl get --raw /readyz --request-timeout=5s >/dev/null 2>&1; then
  printf 'SKIP  verify (cluster not up: %s does not answer /readyz)\n' "$KUBECONFIG_FILE"
else
  step verify make --no-print-directory verify
fi

# Expected risk tier, with the rules CI uses (from origin/main, ADR 0017).
tier=""
if git show origin/main:.github/risk-tiers >"$log_dir/risk-tiers" 2>/dev/null; then
  tier="$(./scripts/risk-tier.sh "$log_dir/risk-tiers" <<<"$changed" 2>/dev/null | tail -n 1)" || tier=""
fi
case "$tier" in
  "tier: high") printf 'INFO  risk tier: high (security-reviewer required)\n' ;;
  "tier: "*)    printf 'INFO  risk tier: %s\n' "${tier#tier: }" ;;
  *)            printf 'INFO  risk tier: unknown (scripts/risk-tier.sh failed)\n' ;;
esac

if [ "$failed" -eq 0 ]; then
  printf 'verify-pr: all passed\n'
else
  printf 'verify-pr: %s failed\n' "$failed"
  exit 1
fi
