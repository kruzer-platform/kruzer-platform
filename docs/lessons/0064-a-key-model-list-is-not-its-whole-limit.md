---
title: "A LiteLLM key limited to one model could still reach the provider's own API"
date: 2026-12-29
area: secrets
tags: [litellm, agents, budgets, virtual-keys]
---

# 0064. A LiteLLM key limited to one model could still reach the provider's own API

## Symptom

None in use: no agent had run yet. The security review of the `noop` agent's key found it, and a throwaway LiteLLM v1.112.3 with a fake provider confirmed it. A key with `models: [kruzer-fast]` got answers from routes that LiteLLM forwards to the provider as they are, with the platform's credential.

## Root cause

A virtual key's `models` is compared with the model LiteLLM finds in the request. A forwarded route can carry it elsewhere, or have none. And a key with no `allowed_routes` may call every model route of the proxy, the forwarded ones included. The budget and the model list were taken for the whole limit of a key.

## Fix

`platform/litellm/files/key_sync.py` gives every agent's key `allowed_routes: ["/v1/messages"]`, the only API Claude Code needs. `count_tokens` is under it, and the sandboxes' network does not let it through (phase 2 plan §12, T10c). It is the same for all and not in `values.yaml`, so a new agent cannot be added without it. LiteLLM still lets a key read its own rows of `/spend/logs`, which the cost of a run needs.

## Prevention

- `make verify` calls other routes with each agent's real key and expects the refusal of the route. It was seen failing for a key without the limit and for a wrong key.
- For any gateway credential: limit what it may call, not only which model and how much, and test it with a request that must be refused.

## References

- [Phase 2 plan](../../specs/phase-2/plan.md) D1, D2, [ADR 0015](../decisions/0015-litellm-gateway.md)
