# 0015. LiteLLM as the only gateway to models

- **Status**: Accepted
- **Date**: Architecture (phase 2)
- **Current state**: [`docs/architecture.md`, "Decisions made"](../architecture.md#decisions-made)

## Context

Devs and agents call models; keys, budgets and providers must be controlled in one place.

## Options considered

- Direct provider keys
- **LiteLLM as a platform service**
- A cloud provider's gateway

## Decision

Every model call goes through LiteLLM, deployed by Argo CD with its own Postgres. Each team and agent has a virtual key with a budget and rate limits; tokens, costs and traces go to the observability stack.

## Consequences

Changing model or provider does not touch clients. Implemented in phase 2.
