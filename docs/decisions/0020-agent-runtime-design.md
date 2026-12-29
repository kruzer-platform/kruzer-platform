# 0020. The agent runtime: our own service around Claude Code, with a versioned contract

- **Status**: Accepted
- **Date**: 2026-12-28 (the base was approved with phase 2's plan on 2026-12-09)
- **Current state**: [architecture](../architecture.md), "Agent runtime"; details in the [phase 2 plan](../../specs/phase-2/plan.md), Q1–Q7, D3, D9 and D16–D22. Being built: the contract, the queue and the run record are done (T10b); no sandbox starts until T10c

## Context

An agent needs two things: a loop that thinks, edits and tests, and something around it that takes the request, isolates it, publishes the result and follows it. The model runs code it wrote, on input it does not control. Since the plan was approved, the platform moved to `staging`, on Spot nodes that can disappear in the middle of a run.

## Options considered

- **The loop**: our own with a framework such as LangGraph; or **an existing harness, Claude Code in headless mode**. The first means building the editing tools, the context handling and the permissions that a harness already has.
- **Orchestration**: Temporal from the start; or **a queue and a table in Postgres**, with Temporal when agents are chained (phase 3).
- **A lost run**: never retry; let the Job retry (`podFailurePolicy` can tell a lost node from a failed agent, but not stop at one relaunch, nor give it new tokens); or **the runtime launches it again once, only if the node was lost**.
- **What an agent did**: keep only the result; wait for Langfuse (phase 3); or **store the transcript now**.

## Decision

- **`kruzer-agent-runtime` is one Go service, always on.** Each run is a Job in `agent-runs` with Claude Code inside. The service is not an agent, and an agent is a definition in YAML. create-service needs no sandbox.
- **The sandbox proposes and the runtime publishes.** The sandbox returns a patch or a review; the runtime validates it and holds every credential that can write.
- **A versioned contract between both** (plan D22): task in, transcript and result out, with the status `completed`, `question`, `incomplete` or `failed`. Only `completed` publishes something. Another harness only has to fulfil it.
- **The state of a run is in Postgres.** On start, the runtime compares it with the Jobs that exist.
- **One relaunch, from scratch, if there is evidence that the node was lost.** Never after a failure, a limit, or an eviction that the agent can cause.
- **Each execution's transcript goes to its own private bucket**, filtered for secrets, for 30 days (initial value). The runtime can only create objects there, and stores nothing if the filter fails. **The same filter covers everything it publishes**, because the repos are public.
- **The sandboxes' DNS only answers the names they may reach.**

## Consequences

- Changing the harness, or the runtime's internals, does not touch the other side.
- A run cut in the middle leaves no half PR; it costs its time and tokens, at most twice.
- One more store with sensitive content (code, prompts). The filter is not a guarantee, which is why access and time are limited. The transcript is written by the sandbox: it is untrusted text, and not an audit record.
- The runtime's pod reaches the metadata server and its database: two more exceptions to the services' network policy ([0028](0028-service-network-policy.md)).
- The runtime's database has no backup in phase 2 ([0030](0030-postgres-backups.md) gives none to services). Losing it loses the queue and the history.
- **What stays open**: a sandbox can send what it holds to GitHub or to any bucket of Google, which it must reach to work, and the code it wrote runs in the service's CI before Juank reviews it. It holds a key with a daily budget and tokens that only read or only work inside the cluster.
