#!/usr/bin/env bash
# Protects the default branch of a repo with a GitHub ruleset (plan §10, D1). Idempotent:
# it creates the ruleset "main" or updates it in place, and sets the merge options.
# The rule depends on the repo's kind, read from its topics (phase 2 plan D14, ADR 0018):
#   platform component (topic kruzer-platform-component): the platform rule below, with
#     the risk-tier check (human-approved for high, ADR 0017). One that is also a service
#     (both topics: created from the template) requires "ci" and risk-tier only, since its
#     bump PRs carry no other check;
#   service (topic kruzer-service, without the platform one): a PR, the "ci" check (posted
#     by GitHub Actions only) and 1 approving review from a code owner (CODEOWNERS: Juank),
#     no bypass for anyone. The same rule as kruzer-portal's kruzer:protect-repo, which
#     applies it when the template creates a service; this repairs an existing one;
#   neither topic: refused (set the topic first; only an org admin can).
#   - no deletion, no force push;
#   - changes only through a pull request (platform: 0 approvals, Juank merges his own
#     PRs; service: the code owner's review above);
#   - the given CI checks must pass, plus risk-tier when the repo has that workflow
#     (ADR 0017: auto-merge only waits for required checks);
#   - squash merge only, auto-merge allowed, and the branch is deleted on merge.
# Rulesets are free on public repos (the org is on the Free plan).
# Usage: protect-main.sh <owner/repo> ["<check name>" ...]
#   Without check names, a repo with the kruzer-service topic requires "ci"; any other
#   platform repo, every job of the latest successful "ci" run of a pull request (so the
#   list follows the repo's CI, and jobs that only run on main, such as publishing an
#   image, are not required to merge).
# shellcheck source=scripts/lib.sh
source "$(dirname "$0")/lib.sh"
require_tools gh jq

[ $# -ge 1 ] || die "usage: $0 <owner/repo> [\"<required check>\" ...]"
SLUG=$1; shift
EXPLICIT_CHECKS=$#
RULESET_NAME=main

topics="$(gh api "repos/$SLUG/topics" --jq '.names[]')"
if grep -qx kruzer-platform-component <<<"$topics"; then
  KIND=platform
elif grep -qx kruzer-service <<<"$topics"; then
  KIND=service
else
  die "$SLUG has neither the kruzer-platform-component nor the kruzer-service topic: set its kind first"
fi
log "$SLUG is a $KIND repo"

# Repos created from the template, platform components too (ADR 0018): their CI's single
# aggregate check, the only one the CI posts on its bump PRs.
FROM_TEMPLATE=false
if grep -qx kruzer-service <<<"$topics"; then FROM_TEMPLATE=true; fi
if [ "$FROM_TEMPLATE" = true ] && [ $# -eq 0 ]; then set -- ci; fi

if [ $# -eq 0 ]; then
  run="$(gh run list --repo "$SLUG" --workflow ci --event pull_request --status success --limit 1 --json databaseId --jq '.[0].databaseId // empty')"
  [ -n "$run" ] || die "no successful 'ci' run of a pull request on $SLUG: pass the check names explicitly"
  while IFS= read -r job; do set -- "$@" "$job"; done \
    < <(gh run view "$run" --repo "$SLUG" --json jobs --jq '.jobs[] | select(.conclusion == "success") | .name')
  [ $# -gt 0 ] || die "the latest 'ci' run on $SLUG has no jobs"
fi

# The risk-tier workflow (ADR 0017) is its own check, on platform repos: required as soon
# as the repo has it. Services are gated by the code owner's review instead.
# Fails closed: only a real 404 means "no workflow", and a repo from the template without
# it is refused, since its bump PRs (auto-merge, ci posted by the CI) would deploy with no
# human. To merge the PR that adds the workflow: turn off auto-merge on the open bump PR,
# pass "ci" explicitly, merge with [skip ci] in the squash message (main's CI would open a
# new bump PR, with auto-merge on), and run this again without check names at once.
if [ "$KIND" = platform ]; then
  if err="$(gh api "repos/$SLUG/contents/.github/workflows/risk-tier.yml" 2>&1 >/dev/null)"; then
    has=false
    for c in "$@"; do [ "$c" = risk-tier ] && has=true; done
    [ "$has" = true ] || set -- "$@" risk-tier
  elif [[ "$err" != *"HTTP 404"* ]]; then
    die "could not check whether $SLUG has the risk-tier workflow: $err"
  elif [ "$FROM_TEMPLATE" = true ] && [ "$EXPLICIT_CHECKS" -eq 0 ]; then
    die "$SLUG has no .github/workflows/risk-tier.yml on its default branch: its bump PRs would deploy without approval"
  fi
fi

[ "$(gh api "repos/$SLUG" --jq .visibility)" = public ] \
  || die "$SLUG is not public: rulesets need the Team plan on private repos (plan D1)"

# risk-tier, and the ci of a repo from the template, are commit statuses set by
# workflows: only the GitHub Actions app (integration 15368) may satisfy them, not a token
# posting a status by hand (ADR 0017, ADR 0018).
checks="$(printf '%s\n' "$@" | jq -R --argjson template "$FROM_TEMPLATE" 'if . == "risk-tier" or ($template and . == "ci") then {context: ., integration_id: 15368} else {context: .} end' | jq -s .)"
body="$(jq -n --arg name "$RULESET_NAME" --arg kind "$KIND" --argjson checks "$checks" '{
  name: $name,
  target: "branch",
  enforcement: "active",
  bypass_actors: [],
  conditions: { ref_name: { include: ["~DEFAULT_BRANCH"], exclude: [] } },
  rules: [
    { type: "deletion" },
    { type: "non_fast_forward" },
    { type: "pull_request", parameters: (if $kind == "service" then {
        required_approving_review_count: 1,
        dismiss_stale_reviews_on_push: true,
        require_code_owner_review: true,
        require_last_push_approval: true,
        required_review_thread_resolution: false,
        allowed_merge_methods: ["squash"] } else {
        required_approving_review_count: 0,
        dismiss_stale_reviews_on_push: false,
        require_code_owner_review: false,
        require_last_push_approval: false,
        required_review_thread_resolution: false,
        allowed_merge_methods: ["squash"] } end) },
    { type: "required_status_checks", parameters: {
        strict_required_status_checks_policy: false,
        required_status_checks: $checks } }
  ]
}')"

id="$(gh api "repos/$SLUG/rulesets" --jq ".[] | select(.name == \"$RULESET_NAME\") | .id")"
if [ -n "$id" ]; then
  log "Updating ruleset '$RULESET_NAME' on $SLUG"
  gh api -X PUT "repos/$SLUG/rulesets/$id" --input - <<<"$body" >/dev/null
else
  log "Creating ruleset '$RULESET_NAME' on $SLUG"
  gh api -X POST "repos/$SLUG/rulesets" --input - <<<"$body" >/dev/null
fi

log "Merge options on $SLUG: squash only, auto-merge allowed, delete branch on merge"
gh api -X PATCH "repos/$SLUG" \
  -F allow_squash_merge=true -F allow_merge_commit=false -F allow_rebase_merge=false \
  -F allow_auto_merge=true \
  -F delete_branch_on_merge=true \
  -f squash_merge_commit_title=PR_TITLE -f squash_merge_commit_message=COMMIT_MESSAGES >/dev/null

log "$SLUG: main protected as a $KIND repo (required checks: $*)"
