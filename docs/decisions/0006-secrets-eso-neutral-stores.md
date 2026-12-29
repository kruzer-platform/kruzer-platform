# 0006. Secrets: External Secrets with neutral stores; platform and service stores split

- **Status**: Accepted (extended by [0024](0024-secrets-source-on-the-mac-backend-per-environment.md): a backend per environment)
- **Date**: Phase 0; split on 2026-12-01
- **Current state** (amended 2026-12-10, see the update below): [`docs/architecture.md`, "Architecture decisions taken in phase 1"](../architecture.md#architecture-decisions-taken-in-phase-1)

## Context

Services must read secrets the same way locally (OpenBao) and on AWS (Secrets Manager), values must never pass through Git, and a service must never read a platform secret.

## Options considered

- Sealed Secrets in Git
- Services calling the backend directly
- **External Secrets Operator with neutral `ClusterSecretStore`s**

## Decision

ESO reads the backend and keeps normal Kubernetes Secrets up to date. Backend: OpenBao locally, AWS Secrets Manager in production, same paths in both. Two stores on the same backend with separate roles and policies: `platform-secrets` (`platform/*`, platform namespaces) and `service-secrets` (`services/*`, namespaces labelled `kruzer.io/service`). No `ExternalSecret` names the backend.

## Update (2026-12-10, phase 2): each service reads only its own secrets

Until phase 2, `service-secrets` let any service namespace read all of `services/*`, so a service could read another's secrets, including the agent runtime's (the agents' GitHub App key, the Slack tokens). Now (phase 2 plan D13, T6):

- `service-secrets` authenticates with the **requesting namespace's own `default` ServiceAccount**, and OpenBao's policy is **templated by that namespace**: `services/<namespace>/*` plus `services/shared/*` (values every service may read, such as `ghcr-pull`). Checked in T6: a namespace reads its own path and `shared/`, and gets 403 on another's.
- This OpenBao has no namespace selector for Kubernetes auth roles, so any namespace may authenticate with that role; the templated policy is what limits each one to its own path, and the store only serves namespaces labelled `kruzer.io/service`.
- A service could still deploy a resource into **another** namespace (the `services` AppProject allows any namespace that is not reserved) and read that namespace's secrets there. So **platform components** deployed by the `services` ApplicationSet (topic `kruzer-platform-component`, such as `kruzer-agent-runtime`) get their own AppProject, and their namespaces are reserved for services. Between ordinary services the path remains until phase 4 (Kyverno: resources must stay in their app's namespace); today no service holds a secret of its own.

## Update (2026-12-22): a backend per environment, the source of truth on the Mac

[ADR 0024](0024-secrets-source-on-the-mac-backend-per-environment.md): `staging` uses GCP Secret Manager behind the same two stores, `local` keeps OpenBao, and `prod` AWS Secrets Manager. Keys use `_` between their parts on every backend (`platform_litellm_postgres`), so "same paths in both" becomes "same keys everywhere". Every value's source of truth is the Mac (`~/.kruzer/`). The isolation above holds on Secret Manager through one binding per secret.

## Update (2026-12-24): a third store for shared secrets

[ADR 0027](0027-shared-secrets-store.md): `services_shared_*` is read only through a third store, `shared-secrets`. On `staging` it reads as a dedicated identity that no pod runs as, so `service-secrets` covers only `services_<namespace>_*` there.

## Update (2026-12-24): the path between services is closed

The update of 2026-12-10 left it open until phase 4 (Kyverno). [ADR 0028](0028-service-network-policy.md) closed it earlier: each service has its own AppProject, limited to its own namespace (GKE plan T5f), so Argo CD refuses a sync that names another's.

## Update (2026-12-28, GKE migration D11): the portability rule covers state, not secrets

`CLAUDE.md` now says that state lives only in CloudNativePG Postgres or S3-compatible object storage, never in a cloud's managed database. **The secrets backend is not under that rule**: a cloud's secret manager is allowed behind the neutral stores, chosen per environment. It holds copies, and the source of truth is the Mac ([ADR 0024](0024-secrets-source-on-the-mac-backend-per-environment.md)), so a move to another cloud loads them again and carries nothing.

## Consequences


Migrating to AWS changes the stores, not the services. ESO's backoff after a seal needs a forced resync (lesson 0005). `make verify` tests the isolation for real (lesson 0006).
