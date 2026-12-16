## Summary

<!-- What changes and why. Link the phase task (specs/phase-N/tasks.md) if there is one. -->

## Risk tier

<!-- low | medium | high: the highest tier of the files it touches (.github/risk-tiers, ADR 0017).
     The risk-tier check sets the label; say here what you expect. -->

**Reviewer summary**: <!-- paste the reviewer subagent's first line, e.g. "0 blockers, 1 should-fix, 2 nits — …" -->

**Security reviewer summary** (high only): <!-- the security-reviewer subagent's first line -->

**What to look at** (high only): <!-- the files or decisions Juank should read first, and why -->

## Verification

<!-- verifier (make verify-pr): its lines.  What was tested in the cluster. -->

## Checklist

- [ ] Branched from an up-to-date `origin/main`
- [ ] `verifier` passed; `reviewer` (and `security-reviewer` for high) has no blockers
- [ ] CI green
- [ ] Decision or lesson? → link to the ADR (`docs/decisions/`) or lesson (`docs/lessons/`), or "none":
