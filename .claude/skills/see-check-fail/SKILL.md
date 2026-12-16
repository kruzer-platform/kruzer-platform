---
name: see-check-fail
description: How to see a new check (lint rule, make verify check, CI job, test, script guard) fail once for the right reason before trusting it, without committing the planted problem. Use whenever you add or change a check.
---

# See the check fail first (lesson 0017)

A check that was only ever seen passing may pass for the wrong reason, or never be able to fail. Before trusting a new or changed check:

1. **Plant a known-bad input** that this check, and only this one, must catch:
   - Repo checks (`make lint`, `make verify-pr`, a script guard): an untracked file or a local edit in the working tree (for example a script with a shellcheck error, a manifest with `image: x:latest`, an invalid YAML file). `make lint` also checks untracked files.
   - Cluster checks (`make verify`): a reversible change, such as scaling a deployment to 0 or pointing a check at a wrong name. Argo CD self-heal may undo a scale-down: say which you used and make sure it is back.
   - CI jobs: a throwaway branch and draft PR, closed and deleted afterwards.
2. **Run the check and read its output**, not only the exit code: it must fail, and say why in words that match the planted problem. Failing for another reason (a missing tool, a typo) does not count.
3. **Remove the plant** and confirm it is gone: `git status --short` shows nothing of it, the cluster is back (`kubectl get`), the throwaway PR is closed.
4. **Run the check again**: it passes.
5. In the PR's **Verification**, say how it was seen failing: the plant, and the failing line it printed.

Never commit the planted problem, not even in a commit that a later one reverts: the history is public and every commit runs CI.
