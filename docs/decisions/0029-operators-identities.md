# 0029. A service gets nothing from an operator's own identity

- **Status**: Accepted
- **Date**: 2026-12-27
- **Amends**: [0027](0027-shared-secrets-store.md) (`platform_*` also gets a dedicated reader) and [0028](0028-service-network-policy.md) (two more admission rules for service namespaces)
- **Current state**: [architecture](../architecture.md), "Three secret stores on the same backend" and "Network of the services"; [`docs/secrets.md`](../secrets.md)

## Context

An operator acts on objects from any namespace with its own identity, so what a service cannot do itself it can ask an operator to do. Both cases were seen on `staging` on 2026-12-27, from a planted service namespace, before any service was deployed from `main`:

- **External Secrets.** The conditions of the `ClusterSecretStore`s keep services away from `platform-secrets`, but a namespace may have its own `SecretStore`. Without credentials in it, ESO read as its own ServiceAccount, which was bound to every `platform_*` secret: the demo secret reached the service's namespace.
- **Prometheus.** A `ServiceMonitor` with `bearerTokenFile` made Prometheus send its own ServiceAccount token to the service's pod. That token lists every pod and Service and reads the nodes' metrics. A monitor can also point Prometheus, which the services' network policy does not cover, at another namespace or address.

The only thing in the way was the code owner's review of the service's PR.

## Options considered

- **Only refuse those objects.** Quick, but one missed kind, or one new field, opens it again.
- **Only take the rights from ESO's account.** It closes the worst case, and leaves Prometheus and the generators.
- **Both.**

## Decision

Both, approved by Juank on 2026-12-27.

- **ESO's own account reads nothing.** On `staging`, `platform-secrets` reads as `external-secrets/platform-secrets-reader`, like `shared-secrets-reader`: no pod runs as it, its token is not mounted, and each `platform_*` secret is bound to it alone.
- **A service brings only `ExternalSecret`s**, through `service-secrets` or `shared-secrets` in `spec.secretStoreRef`, with no `sourceRef`. No `SecretStore`, `PushSecret` or generator.
- **A service brings only `ServiceMonitor`s and `PrometheusRule`s**, and a `ServiceMonitor` only has the fields the template uses and a few harmless ones: an allowlist, so a new field is refused until it is added.
- The AppProjects refuse the kinds (and `Endpoints` and `EndpointSlice`, which would point a plain monitor or an Ingress at any address), and admission refuses External Secrets' and Prometheus' again and reads the content.
- **Prometheus refuses any monitor that names a file** (`arbitraryFSAccessThroughSMs.deny`), the platform's included: they take their token from a Secret.

Added after the reviews, approved by Juank's merge of the PR:

- **A service's `PrometheusRule` only has alerts**: a recorded series could pass for another namespace's.
- **Grafana loads dashboards only from `monitoring` and `litellm`**, not from every namespace: a service's could replace a platform one.

## Consequences

- **What stays open**: Prometheus follows redirects, so a service's `/metrics` can send it to another address, with a GET without credentials whose answer the service does not see. Since 2026-12-27 (Juank's decision, GKE plan T5j) Prometheus has an egress policy, `platform/monitoring/manifests/network-policy.yaml`: it only reaches what it scrapes. So what is left is a redirect to any other destination of that policy: another service's pod, or the ports it scrapes on LiteLLM, Grafana, Alertmanager, kube-state-metrics, the Prometheus operator, CoreDNS, node-exporter, the kubelets, the API server and Prometheus itself. Only the kubelets and the API server ask for credentials on all they serve there but health checks and the version; the others serve at least their metrics without any. What protects them is that it is only a GET, whose answer the service does not see. Closing that too needs `followRedirects: false` in the template and in every existing repo, and not only that (corrected on 2026-12-28): admission refuses the field today, and has to require it at the end, or a service could take it out. The order is in the GKE migration's tasks, "Technical debt". A service's alerts also query every namespace's metrics.
- `Endpoints`, `EndpointSlice`, `cert-manager.io` and `traefik.io` are refused to the services' repos, not by admission: only the platform writes in those namespaces by another way.
- `make verify` tries it: a `SecretStore` without credentials must get `PermissionDenied`, and each rule is tried on a dry run.
- Any operator added later that reads objects of service namespaces raises the same question: with whose identity does it act on them?
- ESO can still request a token for any ServiceAccount: whoever runs code in ESO's pod reads everything. Not changed here.
- A service's own dashboard is ignored, with no error. The template's "base dashboards" ([architecture](../architecture.md)) will come from the platform, or need a folder that cannot replace the platform's.
- CloudNativePG's `PodMonitor`s are refused in service namespaces: a database there (phase 2's `runtime-db`) needs a rule for them if it wants metrics.
- On `local` (frozen, [ADR 0026](0026-local-frozen-staging-first.md)), `platform-secrets` still logs in as ESO's account. The rules reach it through Git; the reader is on the "Local debt" list.
