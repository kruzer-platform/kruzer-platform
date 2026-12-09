#!/usr/bin/env bash
# Risk tier of a change (ADR 0017): reads changed paths on stdin, prints
# "<tier> <path> <matching pattern|(unlisted)>" for each and a last line
# "tier: <low|medium|high>", the highest of them.
# Rules: one per line, "<tier> <pattern>", first match wins; a path no rule matches is
# high. Patterns are bash patterns where * also matches "/" (docs/* = all of docs/).
# Self-contained (no lib.sh): CI runs the copy from the base branch, so a pull request
# cannot change how it is classified.
# Usage: git diff --name-only A B | risk-tier.sh <rules-file>
set -euo pipefail
rules=${1:?usage: risk-tier.sh <rules-file>}
[ -r "$rules" ] || { echo "risk-tier: cannot read $rules" >&2; exit 2; }

rank() { case $1 in low) echo 1 ;; medium) echo 2 ;; *) echo 3 ;; esac; }
tiers=() patterns=()
while read -r tier pattern _; do
  case "$tier" in ''|'#'*) continue ;; low|medium|high) ;; *) echo "risk-tier: bad tier '$tier' in $rules" >&2; exit 2 ;; esac
  tiers+=("$tier"); patterns+=("$pattern")
done < "$rules"
[ ${#tiers[@]} -gt 0 ] || { echo "risk-tier: no rules in $rules" >&2; exit 2; }

overall=low
while IFS= read -r path; do
  [ -n "$path" ] || continue
  tier=high rule="(unlisted)"
  for i in "${!patterns[@]}"; do
    # shellcheck disable=SC2053  # the right side is a pattern on purpose
    if [[ "$path" == ${patterns[$i]} ]]; then tier=${tiers[$i]} rule=${patterns[$i]}; break; fi
  done
  echo "$tier $path $rule"
  if [ "$(rank "$tier")" -gt "$(rank "$overall")" ]; then overall=$tier; fi
done
echo "tier: $overall"
