# 0018. Who merges, by kind of repo

- **Status**: Accepted
- **Date**: 2026-12-10
- **Current state**: `scripts/protect-main.sh` (the rule per kind), the topics `kruzer-platform-component` and `kruzer-service`, `make verify` ("every repo of the org has a kind and the ruleset of its kind"); supersedes part of [ADR 0012](0012-service-deploy-applicationset.md) (the CI pushing the tag to `main`)

## Context

Phase 2 adds agents that open PRs in service repos. Until then, a service's CI pushed the image tag straight to `main` (ADR 0012) and `main` had no protection. Protecting it with "no direct push" while letting the CI through was the plan, but GitHub does not accept GitHub Actions as a bypass actor in a repo ruleset on the Free plan (phase 2 plan §12, T2 f). Juank is the only admin, and Claude Code acts with his identity. Platform components such as `kruzer-agent-runtime` are created from the same Go template as services, but Claude builds them with Juank's identity.

## Options considered

- Agents cannot merge by design only (no write credential in the sandbox), with a light ruleset and a detector
- The CI merges its own bump PR (0 approvals): almost no protection, since the agents' App could merge its own PRs too
- A gate check that only the CI can post
- **A strict rule for services and the platform rule for platform components, with Juank approving every service change**

## Decision

Every repo of the org has an explicit **kind**, set by topic (only an org admin or the portal's App, which creates the repos, can set topics; the agents' App has no `administration`), and `make protect-main` applies the rule of its kind:

- **Services** (topic `kruzer-service`, without `kruzer-platform-component`): `main` requires a PR, green CI and **1 approving review from a code owner** (`CODEOWNERS`: `* @devjuank`, with "require review from code owners"), the latest push approved by someone else, **no bypass for anyone**. Only Juank approves: not the CI, not the agents' App (without `CODEOWNERS`, an App's approval would count), not Claude Code. The CI no longer pushes to `main`: it opens a **bump PR** (`deploy-bump`), checks that only `newTag` changed, posts the required statuses itself (GitHub does not run workflows for PRs opened with `GITHUB_TOKEN`) and enables auto-merge, so Juank's approval merges and deploys it. Agents' PRs follow the same rule. A PR opened by Juank, or by Claude Code acting as Juank, on a service can never be approved: services change through the agents or the CI bump.
- **Platform components** (topic `kruzer-platform-component`: `kruzer-platform`, `kruzer-portal`, `kruzer-agent-runtime`): the platform rule (PR, green CI, `risk-tier`, `human-approved` for high; [ADR 0017](0017-risk-based-pr-approval.md)), also when created from a template and deployed by the `services` ApplicationSet. Juank's workflow on them does not change.
  - **Bump PRs of a component created from the template** (`kruzer-agent-runtime`; Juank's decision, 2026-12-16): `risk-tier` does not run on its own for a PR opened with `GITHUB_TOKEN`, and the platform rule asks for no review. So its ruleset requires only `ci` and `risk-tier`, its `.github/risk-tiers` makes `deploy/` high, and Juank deploys by adding `human-approved` to the bump PR: his label event runs `risk-tier`, which passes, and the auto-merge enabled by the CI merges it.
- `make verify` fails if a repo has no kind, or a ruleset that is not its kind's.

## Consequences

- **Every service deploy waits for Juank's approval** of its bump PR: "commit → deployed in ~3 min" (phase 1) becomes "deployed ~3 min after approval". `make verify-e2e` and `make verify-agents` wait at the bump PR and print its link.
- The agents cannot merge or push to a service's `main`, even with a stolen key: there is no bypass, and only Juank's review counts.
- **Long-term fix**, when approving bumps becomes a bottleneck or with staging/prod on EKS: a separate config repo (for example `kruzer-deployments`) written only by a deploy identity, with Argo CD multi-source apps, so bumps are automatic again; Kargo for promotion between environments. It supersedes the rest of ADR 0012's "CI bumps the tag" when it comes.
