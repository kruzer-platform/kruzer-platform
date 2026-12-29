# Decisions (ADRs)

Architecture decision records: **why** the platform is the way it is. [`docs/architecture.md`](../architecture.md) describes the current state; the ADRs keep the history of each choice, including the options that were discarded.

## Rules

- **One file per decision**: `docs/decisions/NNNN-short-slug.md` ([MADR](https://adr.github.io/madr/) style), numbered in order, never renumbered.
- A decision is never edited to say something else: a new ADR **supersedes** it, and the old one's status becomes `Superseded by NNNN`.
- Adding or changing an architectural decision means adding or superseding an ADR **in the same PR**, and updating `docs/architecture.md` to the new current state (`CLAUDE.md`, Knowledge base). Decisions not in the spec are still raised before being made.
- Add the ADR to the index below. `make lint` checks that every file is indexed.

## Template

```markdown
# NNNN. Decision in a few words

- **Status**: Proposed | Accepted | Superseded by NNNN
- **Date**: YYYY-MM-DD
- **Current state**: link to the section of docs/architecture.md

## Context
The problem and the forces at play.

## Options considered
- Option A
- **Chosen option**
- Option C

## Decision
What we decided, concretely.

## Consequences
What becomes easier or harder; what it commits us to.
```

## Index

| # | Decision | Status | Date |
|---|---|---|---|
| [0001](0001-two-layers-with-a-contract.md) | Two layers with a contract: RKE2 locally, EKS later | Accepted (extended by 0031) | Phase 0 (accepted 2026-12-01) |
| [0002](0002-upstream-traefik.md) | Upstream Traefik as the ingress in every environment | Accepted | Phase 0 (accepted 2026-12-01) |
| [0003](0003-cilium-cni.md) | Cilium as the CNI | Accepted | Phase 0 (accepted 2026-12-01) |
| [0004](0004-argocd-app-of-apps.md) | Self-managed Argo CD, app of apps, layered values | Accepted | Phase 0 (accepted 2026-12-01) |
| [0005](0005-one-argocd-per-cluster.md) | One Argo CD per cluster (pull-based) | Accepted | 2026-12-01 |
| [0006](0006-secrets-eso-neutral-stores.md) | Secrets: External Secrets with neutral stores; platform and service stores split | Accepted (extended by 0024) | Phase 0; split on 2026-12-01 |
| [0007](0007-github-org-public-repos.md) | GitHub organization kruzer-platform, public platform repos, rulesets | Accepted | 2026-12-01 |
| [0008](0008-github-app.md) | The kruzer-platform-app GitHub App | Accepted | 2026-12-01 |
| [0009](0009-ghcr-pull-secret-everywhere.md) | GHCR with a pull secret in every namespace | Accepted | 2026-12-01 |
| [0010](0010-backstage-portal.md) | Backstage as the portal, with Postgres through CloudNativePG | Accepted | Architecture; implemented in phase 1 |
| [0011](0011-platform-mcp-in-backstage.md) | The platform MCP lives in Backstage; one action for UI and MCP | Accepted | 2026-12-01 |
| [0012](0012-service-deploy-applicationset.md) | Service deployment: an ApplicationSet by topic, manifests in the service repo | Accepted | 2026-12-01 |
| [0013](0013-environments-and-labels.md) | Environments local → prod, and env/cluster labels | Superseded by 0022 | 2026-12-01 |
| [0014](0014-observability-otel-central.md) | Observability: OpenTelemetry, a full stack locally, a central stack on AWS, Loki for logs | Accepted (location open since 0022) | Architecture; topology on 2026-12-01 |
| [0015](0015-litellm-gateway.md) | LiteLLM as the only gateway to models | Accepted | Architecture (phase 2) |
| [0016](0016-service-decommission.md) | Decommissioning services: archive first, an admin deletes | Proposed | 2026-12-09 |
| [0017](0017-risk-based-pr-approval.md) | Risk-based PR approval | Accepted | 2026-12-09 |
| [0018](0018-merge-rules-by-kind-of-repo.md) | Who merges, by kind of repo | Accepted | 2026-12-10 |
| [0019](0019-agents-github-app.md) | The agents' own GitHub App | Accepted | 2026-12-10 |
| [0020](0020-agent-runtime-design.md) | The agent runtime: our own service around Claude Code, with a versioned contract | Accepted | 2026-12-28 |
| [0021](0021-agents-webhooks-no-relay.md) | The agents' webhooks arrive through the public load balancer, with no relay | Accepted | 2026-12-28 |
| [0022](0022-environments-local-staging-prod.md) | Environments: local, staging on GKE, prod later | Accepted | 2026-12-15 |
| [0023](0023-development-subagents.md) | Development subagents: roster, models and the verifier's single command | Accepted | 2026-12-16 |
| [0024](0024-secrets-source-on-the-mac-backend-per-environment.md) | Secrets: the source of truth on the Mac, a backend per environment | Accepted | 2026-12-22 |
| [0025](0025-sandbox-service-account.md) | The agents' sandboxes run as their own ServiceAccount, with no access to secrets | Accepted | 2026-12-23 |
| [0026](0026-local-frozen-staging-first.md) | `local` frozen during the GKE migration: staging-first | Accepted | 2026-12-23 |
| [0027](0027-shared-secrets-store.md) | A separate store for shared secrets, read by a dedicated identity | Accepted | 2026-12-23 |
| [0028](0028-service-network-policy.md) | Service namespaces get their network policy from the platform | Accepted | 2026-12-24 |
| [0029](0029-operators-identities.md) | A service gets nothing from an operator's own identity | Accepted | 2026-12-27 |
| [0030](0030-postgres-backups.md) | Postgres backups: the Barman Cloud plugin, one path per cluster | Accepted | 2026-12-28 |
| [0031](0031-dev-environment-on-gke.md) | The dev environment runs on GKE, created with Terraform | Accepted | 2026-12-28 |
| [0032](0032-uis-on-the-tailnet.md) | Exposure: the UIs on the tailnet, only webhooks public | Accepted | 2026-12-28 |
| [0033](0033-tls-and-dns-with-cloudflare.md) | TLS and DNS: cert-manager and external-dns on Cloudflare | Accepted | 2026-12-28 |
| [0034](0034-closed-network-for-the-platforms-keys.md) | The platform components that hold keys run in a closed network | Accepted | 2026-12-28 |
