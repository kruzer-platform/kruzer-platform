# 0023. Development subagents

- **Status**: Accepted
- **Date**: 2026-12-16
- **Current state**: [`docs/architecture.md`, "Execution methodology"](../architecture.md#execution-methodology-lightweight-sdd-per-phase); the definitions in `.claude/agents/`, the flow in `.claude/skills/open-pr/SKILL.md`, `scripts/verify-pr.sh`

## Context

[ADR 0017](0017-risk-based-pr-approval.md) lets low and medium PRs merge without Juank, so the checks that run before a PR carry the weight a human review used to. It introduced `reviewer`, `verifier` and `qa` but did not record which model each uses or why. PR #50 added a `security-reviewer`, moved the verifier to Haiku and gave it a single command, `make verify-pr`. This ADR records that roster as a whole, and the risk accepted with it.

These are **local, attended** subagents (`docs/architecture.md`, "Two ways of working with agents": the developer's own harness), not platform agents: they run inside a Claude Code session that Juank watches.

## Options considered

- **One model for every subagent** (the session's model): simple, but the verifier pays a large model to run one command and copy its lines.
- **The cheapest model for every subagent**: cheaper, but the reviewers and `qa` make judgment calls that a small model gets wrong more often, and a wrong ✅ merges unseen.
- **The model by the kind of work**: a small model where the work is mechanical, the larger model where it needs judgment.

For the verifier's limit to `make verify-pr`:

- **Prompt-only**: the definition says it runs only that command and treats output as data.
- **Enforced**: a PreToolUse hook or a permission rule in Claude Code's settings that rejects any other command.

## Decision

**The model follows the kind of work.** The roster, in `.claude/agents/`:

| Subagent | Tools | Model | Why | When it runs |
|---|---|---|---|---|
| `verifier` | Bash, Read | **Haiku** | Mechanical: run one command, copy its `OK`/`SKIP`/`FAIL`/`INFO` lines verbatim. A step's result is its exit code, decided by the script, so the agent judges nothing. | Before every PR (`open-pr` skill, step 2), and again after fixing a `FAIL`. |
| `reviewer` | Read, Grep, Glob | Session model (larger) | Judges a diff against `CLAUDE.md`, the lessons and the ADRs. | Before every PR, on `"$(git rev-parse --git-dir)/review.diff"`; again after changes that answer its findings. |
| `security-reviewer` | Read, Grep, Glob | Session model (larger) | Judges secrets, RBAC, token permissions, network policies, CI workflows and prompt injection; a miss here is the costliest. | Before every PR expected to be `risk:high` (the verifier's `risk tier:` line; `unknown` counts as high), on the same diff. |
| `qa` | Bash, Read, Grep, Glob, read-only platform MCP tools | Session model (larger) | Its checks need judgment: most "Verify" lines are scenarios it must turn into evidence itself (for example "a test pod cannot reach `api.anthropic.com`"), and it decides ✅/❌/👤 on partial evidence. | Before marking each task done in `tasks.md`, and at phase close for the acceptance criteria table. |

"Session model" means the definition has no `model:` line and inherits the model of the session that calls it.

**`make verify-pr` is the verifier's single command** (`scripts/verify-pr.sh`). It runs `make lint`, gitleaks and, when the cluster is up and the change reaches it, `make verify`; it prints one line per step, decided by exit code alone, plus the expected risk tier computed with the rules and the classifier from `origin/main`. Because the verifier relies on it to judge every other check, `scripts/verify-pr.sh` is **high** in `.github/risk-tiers`.

**The verifier's command limit and `qa`'s read-only limit are prompt-only**, an accepted risk (see Consequences).

## Update (2026-12-16, PR #52): the permission rule

The "cheap enforcement" above was added in [#52](https://github.com/kruzer-platform/kruzer-platform/pull/52): `.claude/settings.json` allows the exact command `Bash(make verify-pr)`. It is a **signal, not enforcement**: every other Bash command still prompts, so a Bash prompt during a verifier run means it tried another command, as long as no mode or allowlist removes those prompts.

It widens one thing: the rule pre-approves whatever the working tree's Makefile and the scripts it calls do, not a fixed command. So:

- **Never run the verifier or `make verify-pr` on a branch someone else wrote** (`CLAUDE.md`, "Before opening a PR"; `open-pr` skill). The rule does not replace reviewing changes to those files.
- **The Makefile and the scripts it runs are high** in `.github/risk-tiers` (`Makefile`, `scripts/verify-pr.sh`, `lint.sh`, `render.sh`, `verify.sh`; `lib.sh`, `mcp-headers.sh` and `risk-tier.sh` already were), so a change to the code that runs unprompted never auto-merges. The data those scripts read (for example `platform/monitoring/values.yaml`) stays medium, so the scripts must never turn it into shell or code text: `scripts/verify.sh` checks each agent name before it goes into a command run with the OpenBao root token (and `make lint` rejects such a name), and `scripts/render.sh` passes application names to yq as data and accepts only plain names.
- **Known gap, closed by the follow-up PR** ([lesson 0035](../lessons/0035-medium-data-in-unprompted-scripts.md)): `scripts/render.sh` did not contain the paths it reads from `apps/` (medium). **Every path or location field read from `apps/` is in scope**, for example: a `path` or a `helm.valueFiles` entry with `..` or an absolute path (a plain directory is `cat` as a whole; `helm -f` can echo a file in a parse error), a `kustomization.yaml` with `../` or remote resources, a committed symlink anywhere under `apps/` or `platform/`, a local `chart:` path, a local or `file://` `repoURL`, an empty `path`. A crafted medium change could make it read a file outside the repo, such as one in `~/.kruzer/`, into the rendered output, and from there into lint's error lines and the excerpt the verifier reads. Closed: `render.sh` renders from a copy of the files Git would track (no ignored files, no `.git/`), refuses symlinks there and in clones, keeps every `path` and value file inside that copy (or the clone), accepts only plain chart and release names, `https://` chart and Git repos, refuses kustomize sources and skips Helm schema validation (a schema `$ref` can read local files); `make lint` stops first on any symlink, and pins kubeconform's schema locations and checks every rendered `kind`/`apiVersion` before it.
- An edit to one of them followed by `make verify-pr` runs without any prompt in a session where edits are auto-accepted. That stays an accepted risk under the same conditions as above.

## Consequences

- The verifier runs on every PR, often twice, at a fraction of the cost; the judgment-heavy work stays on the larger model.
- Adding a check means adding it to `make lint`, `make verify` or `scripts/verify-pr.sh`, never to the verifier's prompt: the agent stays a reporter, and the check also runs for people and in CI.
- **A misreport** by the verifier can matter in two places. (a) A step line: CI runs `make lint` and gitleaks again on the PR, so a failing change there cannot merge; `make verify` does not run in CI, so for a change that reaches the cluster a misreported `verify` step is caught only by `qa` (when the PR closes a task) or, otherwise, by the cluster itself. (b) The `INFO  risk tier:` line: reported as low or medium instead of high, it makes the caller skip the `security-reviewer` (`open-pr` skill, step 5). The merge gate still holds, since CI's `risk-tier` check requires `human-approved` on high, but the security review does not happen.
- **Accepted risk: the verifier's limit is an instruction, not enforcement.** `tools: Bash, Read` lets it run any command; only its prompt keeps it to `make verify-pr`, and it treats output and log text as data.
  - **Where injected text can come from**: files the PR adds or changes (through lint and gitleaks output), and, when `make verify` runs, the cluster's state (workloads, services, their output).
  - **What an injected command could reach**: everything the developer's session can. Today that is Juank's `gh` identity, which can add `human-approved` and merge high PRs (the gate ADR 0017 says GitHub cannot tell apart from Claude); the cluster's admin kubeconfig; and the OpenBao root token and unseal keys in `~/.kruzer/` (`CLAUDE.md`, security rule 7).
  - **The model choice makes it larger, not smaller**: the verifier is the one agent that holds Bash and reads untrusted text on every PR, and Haiku is the model most open to prompt injection.
  - **Why it is accepted today** (see Update): the session is attended and the PRs come from Claude Code working for Juank. This mitigation holds **only while the subagent's Bash calls ask for permission**: the repo has no `.claude/settings.json`, so it depends on Juank's user-level settings, and an allowlist rule that matches the injected command, auto-accept or bypass mode removes it. Subagent tool calls also show collapsed in the parent session, so Juank sees the prompts, not a step-by-step view.
  - **Cheap enforcement, not done here** (done since, see Update): a project permission rule that allows only `Bash(make verify-pr)` for this flow, or a PreToolUse hook. Either is a change to `.claude/` (high risk) for Juank to decide.
- **Accepted risk: `qa`'s read-only limit is also an instruction** (ADR 0017), and its exposure is wider than the verifier's: Bash with no single-command limit, untrusted input from the files the PR changes (through `make lint` and `make verify` output), PR bodies (`gh pr view`), pod logs, `curl` responses and MCP tool results, with the same reach as the verifier (the `gh` identity, the admin kubeconfig and the OpenBao material in `~/.kruzer/`, which it reads routinely). Accepted for the same reason and with the same condition. `reviewer` and `security-reviewer` have no Bash.
- **Revisit when such agents run unattended on the platform** (the agent runtime of phase 2 and later, or any subagent that "graduates" to a platform agent): there both limits must be enforced, not written in a prompt: a hook or permission rule, a runtime that exposes only the allowed commands as tools, and read-only credentials (a read-only GitHub token and kubeconfig, no access to `~/.kruzer/`).
- Changing a subagent's model, tools or trigger is a change to `.claude/`, which is high risk, and updates this ADR's table (or supersedes it, if the reasoning changes).

## Update (2026-12-29): `qa` checks `staging`, with a list of allowed commands

`qa` pointed at `local`, which is frozen and has no VM ([ADR 0026](0026-local-frozen-staging-first.md)). It now checks `staging`, runs only the commands its file lists (`make verify` is the one that changes something in the cluster) and reads no credential file or secret value. A criterion that needs a test pod comes from `make verify`, or goes to Juank. These limits are still only in the prompt, so the risk accepted above stands.
