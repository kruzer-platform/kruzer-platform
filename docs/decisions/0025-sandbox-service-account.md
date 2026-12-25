# 0025. The agents' sandboxes run as their own ServiceAccount, with no access to secrets

- **Status**: Accepted
- **Date**: 2026-12-23
- **Amends**: phase 2 plan D9 (the hardened Job), which set no `serviceAccountName`.
- **Current state**: [`docs/architecture.md`, "Agent isolation"](../architecture.md#agent-isolation-decided); `platform/agents/templates/service-account.yaml`

## Context

The sandbox Job spec planned in phase 2 (D9) sets no `serviceAccountName`, so sandboxes would run as `agent-runs/default`. That is also the identity ESO's `service-secrets` store uses to read `services_agent-runs_*`: every agent's LiteLLM key and the sandboxes' MCP token.

- On `local`, OpenBao's `external-secrets-services` role accepts the `default` account of any namespace.
- On `staging` (ADR 0024, D17), each `services_agent-runs_*` secret is bound to `ns/agent-runs/sa/default` through Workload Identity.

Code in a sandbox is untrusted: the model writes it, from input it does not control. A sandbox that reached OpenBao or the GKE metadata server could read every agent's key, not only its own. Only the egress policy stopped it. T5's security review found this on 2026-12-23.

## Options considered

- **(a) The sandboxes get their own ServiceAccount, with nothing bound to it.** `default` stays for ESO.
- **(b) `service-secrets` reads through a dedicated reader ServiceAccount in each service namespace**, instead of `default`. Every service namespace changes, and the sandboxes still share an identity with the namespace.
- **Keep `default`, and rely on the egress policy and the metadata-server block.**

## Decision

Option (a), Juank's decision of 2026-12-23: the smallest change, and it takes the identity away from the untrusted code. Option (b) still leaves the sandboxes sharing an identity with their namespace, and keeping `default` leaves only network controls in the way.

- The sandboxes run as **`agent-runs/agent-sandbox`**, with `automountServiceAccountToken: false`. Nothing is bound to it: no RBAC, no OpenBao role, no Secret Manager binding.
- A run gets only what the runtime hands it: its own LiteLLM key, the agents' shared MCP token (`mcp-agents`, phase 2 plan D8), its per-run result token (D3) and, for a private repo, a short-lived read-only GitHub token (Q2).
- `make verify` checks that this account reads no Secret:
  - in every namespace, its RBAC rules are only the self-review rules every account gets;
  - no OpenBao role names it, and every role refuses its token;
  - a positive control logs in as `agent-runs/default` before and after, which proves that a refusal comes from the role and not from a broken login;
  - every pod in `agent-runs` runs as this account, with no token.
- The runtime's Job spec sets `serviceAccountName: agent-sandbox` when it is built (pending in `kruzer-agent-runtime`).

## Consequences

- On `local`, taking over a sandbox no longer gives an identity that reads secrets. The egress policy and the metadata-server block (GKE T7) remain as defense in depth.
- **On `staging`, closed on 2026-12-24** by [ADR 0027](0027-shared-secrets-store.md) (task T5d): `services_shared_*` was bound to the whole cluster's `principalSet` (D17), which includes `agent-sandbox`. It is now bound to a dedicated reader, so no Secret Manager binding covers the sandboxes' account.
- **Prevented, not only detected, since 2026-12-24** (task T5c): two admission policies in `platform/agents` refuse, in `agent-runs`, any pod that does not run as `agent-sandbox` or that gets a token, and any Secret of type `kubernetes.io/service-account-token` (the runtime may create Secrets there, and a pod could mount one made for `default`). A Job that forgets the account creates no pod and shows `FailedCreate`. Ephemeral containers are not covered: they cannot change the account or add volumes, and `make verify` checks who may add them.
- **Only listed volumes, since 2026-12-25** (task T5g): the policy accepts `emptyDir`, `secret`, `configMap`, `downwardAPI` and `projected` volumes, and `secret`, `configMap` and `downwardAPI` as projected sources. Everything else is refused, also what a later Kubernetes adds: a `podCertificate` source, or a CSI driver that asks for the pod's token (inline, or through a `persistentVolumeClaim` or `ephemeral` volume), could carry a credential of `agent-sandbox`. `make verify` applies the same lists to the pods that already run.
- **Not covered: which Secret a pod mounts.** The policy accepts any Secret of `agent-runs`, every agent's LiteLLM key included. That a run gets only its own depends on the runtime's Job spec.
