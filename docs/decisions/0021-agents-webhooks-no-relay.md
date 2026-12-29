# 0021. The agents' webhooks arrive through the public load balancer, with no relay

- **Status**: Accepted
- **Date**: 2026-12-28
- **Applies**: [0032](0032-uis-on-the-tailnet.md) (only webhooks are public)
- **Current state**: [architecture](../architecture.md), "Exposure on `staging`"; [phase 2 plan](../../specs/phase-2/plan.md), D21. Not built yet (T14): until then the App's webhook URL is still smee's, and nothing reads it

## Context

review-pr starts when GitHub says that a PR was opened or updated. Phase 2 was planned for `local`, which GitHub cannot reach, so its plan (D6) had the runtime read the events from smee.io. Now `staging` is the environment in use and has a public entrypoint for this, open only to GitHub's webhook ranges. A GitHub App has one webhook URL.

## Options considered

- smee.io in every environment: a third party sees every event, and one more client to build.
- Both, chosen by environment: the relay would only serve `local`, which is frozen and has no VM ([0026](0026-local-frozen-staging-first.md)).
- **The public entrypoint on `staging`, and no relay.**

## Decision

Approved by Juank on 2026-12-28.

- The App posts to `https://hooks.<domain>/github/webhook`. The runtime verifies `X-Hub-Signature-256` before it reads anything else.
- Only that path is public, through an exact exception in the services' admission rules for the runtime.
- A **reconciliation loop**, every 5 minutes, reviews the open PRs whose last commit has no run yet. A run that failed counts, so a review is never repeated on its own. Webhooks can be lost (lesson [0016](../lessons/0016-github-actions-lost-events.md)), and none arrives while `staging` sleeps.
- **Only PRs from a branch of the same repo start a review** (proposed with this ADR): the repos are public, and a stranger's fork would get a sandbox and spend the budget. The others get no agent review in phase 2.
- The smee client is not built, and T14 removes `smee-url`.

## Consequences

- No third party sees the events, and there is one path to test.
- The runtime is the first service with a public endpoint: its signature check is the barrier, behind GitHub's ranges.
- On `local`, review-pr would work only through the loop, up to 5 minutes late.
- `prod` uses the same design with its own host, but one App has one URL: it will need its own App.
