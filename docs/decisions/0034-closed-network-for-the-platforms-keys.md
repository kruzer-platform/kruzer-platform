# 0034. The platform components that hold keys run in a closed network

- **Status**: Accepted
- **Date**: 2026-12-28 (decided on 2026-12-26, GKE plan T5h; the backups' way out added in T9)
- **Extends**: [0028](0028-service-network-policy.md) (the services' policy) to the platform's own components
- **Current state**: [architecture](../architecture.md), "Network"; the policies are in each component's chart

## Context

ADR 0028 closed the services' namespaces, and the sandboxes had their own policy. The platform's namespaces had none: a pod in any of them reached LiteLLM (the Anthropic key), the portal (the GitHub App's key), their databases, and everything outside. CloudNativePG's operator reads the Secrets of every namespace and had an open way out. Found in the security review of T7's third PR.

## Options considered

- **Leave it**: services and sandboxes are already kept out, so only another platform component could get there. One compromised component would then reach every key.
- **One cluster-wide policy for all the platform**, like the services'. The components have little in common, so it would be a list of exceptions.
- **A closed policy per namespace, in the component's own chart.**

## Decision

The third, approved by Juank on 2026-12-26, for `litellm`, `backstage` (both with their databases) and `cnpg-system`.

- **Closed in both directions for every pod of the namespace**, then one rule per known caller and destination, with its port. The list comes from the traffic seen in Hubble, except the agents' callers, which come from the design: the sandboxes' was tried later (T7), the runtime's waits for phase 2's T10.
- **Outside hosts are named one by one**: Anthropic's API for LiteLLM, GitHub's for the portal, none for CloudNativePG's operator and its backup plugin.
- **DNS answers only the cluster's names and those hosts**, because a key can leave inside a query.
- **The databases reach only the API server**, and, where there are backups, the bucket's host and the metadata server ([0030](0030-postgres-backups.md)).
- **Opening it is high risk**: the policies' templates are high in `.github/risk-tiers`, so a new host or caller needs Juank. LiteLLM's host is in the template, not in its `values.yaml`.

## Consequences

- A new caller needs a rule on both sides: its own egress and the ingress here. The agents' runtime got its egress in phase 2's T10a (2026-12-29).
- A new model provider, or any outside host, is a change to a policy. A name that DNS refuses answers "temporary failure in name resolution".
- `make verify` tries the connections, allowed and refused.
- **Not covered**: GitHub's hosts are also the way to any repository the portal's App can write, and the bucket's host serves every bucket of the provider. The policy cannot tell them apart.
- The other platform namespaces have no such policy. Prometheus has one for its egress only (GKE plan T5j, [0029](0029-operators-identities.md)). A new component that holds a valuable key needs its own.
- On `local` (frozen, [0026](0026-local-frozen-staging-first.md)) the policies only render: never tried there.
