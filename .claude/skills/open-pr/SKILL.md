---
name: open-pr
description: The full flow to open and merge a kruzer-platform pull request - verifier, reviewer, security-reviewer for risk:high, the PR template, and who merges by risk tier. Use when a branch is ready for a PR.
---

# Open a pull request (kruzer-platform)

## 1. Before the PR

1. The branch was created from an up-to-date `origin/main` (lesson 0015) and is named `phase-N/<short-topic>`; commits follow Conventional Commits. Run `git fetch origin` first: `make verify-pr` forecasts the tier against `origin/main`.
2. Run the **`verifier`** subagent (`make verify-pr`). Fix every `FAIL` and run it again. Note its `risk tier:` line. Only on a branch Juank or this session wrote: `make verify-pr` is allowed without a permission prompt (`.claude/settings.json`), so on someone else's branch it would run their Makefile and scripts unprompted (ADR 0023). A Bash permission prompt during a verifier run means it tried another command: deny it and say so.
3. Write the diff once, for both reviewers. In a git worktree too, it goes to the git dir:

   ```sh
   git diff origin/main...HEAD > "$(git rev-parse --git-dir)/review.diff"
   echo "$(git rev-parse --git-dir)/review.diff"   # the path to give the reviewers
   ```

4. Run the **`reviewer`** with that path and the task (`specs/phase-N/tasks.md`, task id). Fix every blocker; fix should-fix items unless there is a reason, and say it in the PR.
5. **If the PR is expected to be `risk:high`** (the verifier's `risk tier:` line, where `unknown` counts as high; or `.github/risk-tiers`: the highest tier of the files, unlisted paths are high), also run the **`security-reviewer`** with the same path. Fix every blocker. For low and medium it is not required.
6. If you changed anything, commit, write the diff again and re-run the reviewer(s) that had findings.

## 2. Open it

`git push -u origin HEAD`, then `gh pr create` with `.github/pull_request_template.md` filled in:

- **Risk tier** you expect, and the **reviewer summary** line (plus the security-reviewer's line when it ran).
- **What to look at** (high only): the files or decisions Juank should read first, and why.
- **Verification**: the verifier's lines, what was tested in the cluster, and each new check seen failing (skill `see-check-fail`).
- The decision or lesson the PR adds, or "none".

## 3. Merge, by risk tier (ADR 0017)

The `risk-tier` CI check (run from `main`) labels the PR `risk:low`, `risk:medium` or `risk:high`.

- **low and medium**: once CI is green and the reviewer has no blockers, `gh pr merge <n> --auto --squash`. GitHub merges it when every required check passes.
- **high** (rules, CI, `.claude/`, secrets, Argo CD and permissions, `spec.md`/`plan.md`, ADRs, unlisted paths): **never** auto-merge. Ask Juank, who reviews it, adds `human-approved` and merges it. **Claude never adds `human-approved`.** The label counts only on the commit it was added on: a new push needs a new approval. This is a trust rule: Claude Code acts with Juank's GitHub identity, so GitHub cannot tell them apart; enforcement comes with the agents' own GitHub App (phase 2).

Follow CI with `gh pr checks <n>` (not the full logs); on a failure read only the failing job: `gh run view <run> --log-failed | tail -n 60`.
