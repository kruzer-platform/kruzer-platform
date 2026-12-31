# Kruzer — AI Software Factory

**Kruzer** is an AI software factory: a platform where people and AI agents build, deploy and operate software through the same path. People hold the helm: they define the intent and keep control of the platform; agents execute.

The name comes from StarCraft's Battlecruiser, the capital ship and command center.

## Goal
Build our own AI software factory on top of an internal developer platform (IDP): agents create services from templates, open PRs, review them and maintain them, on the same platform people use. It builds on what already works at big tech companies (Stripe, Ramp, Spotify, Duolingo, Coinbase, Uber, OpenAI, Vercel), and only what is useful gets built.
- **First use case**: create and review PRs from Slack.
- **Evolution**: gain autonomy gradually, until a request ends in a working service with minimal human intervention.
- **What it produces**: software (frontends, backends, APIs, workers). Databases, queues and caches are resources the platform provides to that software.

## Industry consensus (what we are clear on)
1. **Slack is the main entry point.** There is also web, CLI, tickets and CI (for example, a flaky test opens a ticket that triggers the agent).
2. **Background, unattended agents.** They receive a task and return a PR. No human watching during the run.
3. **Isolated sandbox per run.** An ephemeral VM, pod or sandbox, with no access to production or real data, and controlled egress. Security comes from isolation, not from the prompt.
4. **Pre-warmed environments.** Repos cloned, dependencies installed and caches warm ahead of time (Stripe aims for under 10 s; Ramp regenerates snapshots every 30 min).
5. **Nobody writes the agent loop from scratch.** An existing harness is used (Claude Agent SDK, goose, OpenCode, Codex) and the investment goes into everything around it.
6. **Tools go through MCP, via a central gateway** (like Toolshed at Stripe) with per-agent subsets and blocking of destructive actions.
7. **Models go through an LLM gateway**: costs, budgets and provider abstraction.
8. **Context lives in each repo**: rules, AGENTS.md or skills, maintained by the team that owns the code.
9. **Deterministic verification**: lint, tests and CI, with an iteration cap (Stripe uses 2 CI rounds and then escalates to a human).
10. **Human review before merge** (usual today, for example at Stripe). Our platform aims for more autonomy: see "Autonomy policy".
11. **Separate the agent's definition from its execution**: a registry or spec (name, owner, prompt, model, MCPs, output) plus a durable orchestrator (Temporal at Duolingo).
12. **Success metric**: % of merged PRs made by agents, and evals on artifacts (diffs), not only on the text.

## Decisions made
- **Runtime: Kubernetes** (like Spotify), because it is the most agnostic. Each run is an ephemeral Job or pod.
- **Entry point: Slack.**
- **First case: PR from Slack, plus PR review on the same runtime.**
- **Observability: OpenTelemetry** (GenAI conventions) as the instrumentation standard. The backend stays swappable.
- **Platform (IDP): Backstage** ([ADR 0010](decisions/0010-backstage-portal.md)) as the portal, service catalog (`catalog-info.yaml`), templates (scaffolder) and TechDocs. Deployed on the K8s cluster with Helm through Argo CD, with Postgres and GitHub sign-in (GitHub App).
  - Existing base: a K8s cluster, Argo CD, Grafana and CI/CD. Backstage connects to them with plugins (Kubernetes, Argo CD, Grafana, GitHub Actions); it does not replace them.
  - What is our own (the differentiator) goes into the **platform MCP** (as a Backstage plugin or a separate service that reads the catalog) and the **agent runtime**.
  - Our own templates to write: for example, a Go service and a frontend.
- **Cluster: GKE on `staging`, the main dev environment** ([ADR 0031](decisions/0031-dev-environment-on-gke.md)), and **RKE2 on `local`**, in a VM on the Mac, frozen ([ADR 0001](decisions/0001-two-layers-with-a-contract.md)). Likely production target: EKS. Differences between environments (storage, load balancer, IAM) are kept in per-environment overlays.
- **Ingress: upstream Traefik (official chart, through Argo CD) in every environment** ([ADR 0002](decisions/0002-upstream-traefik.md)). On RKE2 the bundled ingress is disabled (`ingress-controller: none`), because it is configured with RKE2-specific resources that do not exist on EKS. Locally it uses hostPort; on `staging`, one Service on the tailnet and another behind the cloud's load balancer; on EKS, a LoadBalancer Service behind an NLB. Only the values change.
- **Exposure on `staging`** ([ADR 0032](decisions/0032-uis-on-the-tailnet.md)): every UI and the portal's MCP answer only on the tailnet (Tailscale). The only public host is `hooks.<domain>`, on 443 and from GitHub's webhook ranges.
- **TLS and DNS on `staging`** ([ADR 0033](decisions/0033-tls-and-dns-with-cloudflare.md)): the domain is on Cloudflare; external-dns writes its records from the cluster, and cert-manager gets one Let's Encrypt wildcard certificate over DNS-01. `local` uses nip.io over HTTP.
- **CNI: Cilium** ([ADR 0003](decisions/0003-cilium-cni.md)), locally (`rke2-cilium`), on `staging` (our own, not GKE's Dataplane V2) and on EKS. It supports per-domain (FQDN) network policies natively, which is what agent isolation needs, and ships Hubble.
- **Storage**: local-path-provisioner locally (per-environment toggle); GKE's default Persistent Disk class on `staging`; EBS CSI as an addon on EKS.
- **State** lives only in CloudNativePG Postgres or S3-compatible object storage, so a move carries little ([ADR 0031](decisions/0031-dev-environment-on-gke.md)). What there is: [data inventory](operations/data-inventory.md). How it moves: [cloud migration](operations/cloud-migration.md).
- **Kubernetes version aligned with EKS** (1.36) and **arm64 locally** (Apple Silicon), **amd64 on `staging`** (GKE E2 nodes, ADR 0022), Graviton planned on EKS. Our own images are built multi-arch.

- **Harness for the background agents: agnostic, with Claude Code by default.**
  - The harness runs inside the pod and the runtime is everything outside it. The runtime does not know which harness runs.
  - **Adapter contract**: the runtime hands the pod the task, the repo and the credentials, and expects back a patch with the changes (plus status and transcript). The runtime, not the pod, pushes the branch ([ADR 0020](decisions/0020-agent-runtime-design.md)). Each harness (Claude Code, OpenCode, goose, Codex) has a small adapter that fulfils that contract.
  - Each agent definition states `harness` (default: Claude Code in headless mode) and `model`. The model goes through the LLM gateway (LiteLLM).
  - Portability: tools through MCP and context in each repo's `AGENTS.md`, so changing harness does not force redoing the context.

- **Run orchestration: Temporal** (open source, installed with Helm through Argo CD).
  - Why: an agent run is long and has several steps (create the pod, the agent's work, PR, wait for CI, fix, notify). A queue retries the whole message from scratch, with the risk of repeated work or duplicated PRs. Temporal stores the state of each step and resumes from the last completed one.
  - Duolingo uses it. Other companies solve the same with their own orchestrators (blueprints at Stripe, Fleetshift at Spotify), Step Functions or Argo Workflows.
- **Queues as a platform service** (Fury style): **RabbitMQ**, with the official K8s operator, deployed through Argo CD. Any service requests its queue from a Backstage template. It is for general service messaging; it does not replace Temporal in agent flows (Temporal brings its own internal queues).
  - Guide for communication between services:
    1. **Immediate response**: direct HTTP or gRPC, no queue.
    2. **Background work** (send an email, process a file): RabbitMQ. Each message is processed by one consumer and disappears. It has retries and dead-letter queues.
    3. **Events several services care about** ("a new service was created"): Kafka. It is a persistent log each consumer reads at its own pace, with replay and high volume. **Not now**; it is added when there are events many services need to read.
    4. **Long multi-step flows** (agent runs): Temporal.
  - NATS JetStream was discarded: it is lighter, but it gives no clear advantage for this case.

- **AI proxy: LiteLLM, as one more platform service** ([ADR 0015](decisions/0015-litellm-gateway.md)).
  - It is the only door for every model call, from devs and agents. Nobody uses direct provider keys.
  - Deployed with Argo CD on the cluster, with its own Postgres for the keys and the spend log.
  - Each team and each agent has a virtual key with a monthly budget and rate limits; an agent's key calls only `/v1/messages`, and only messages and the harness's own tools go through (`platform/litellm/files/messages_only.py`).
  - It allows changing model or provider without touching the clients.
  - Tokens, costs and traces go through OpenTelemetry to Grafana, like everything else.

- **Secrets: External Secrets Operator (ESO) as the agnostic layer.**
  - Services only read normal K8s Secrets (env or file); they never call the backend. ESO reads from the backend and keeps the Secret up to date.
  - **The Mac is the source of truth** for every environment's secrets ([ADR 0024](decisions/0024-secrets-source-on-the-mac-backend-per-environment.md)): one file per value in `~/.kruzer/shared/secrets/` or `~/.kruzer/<env>/secrets/`, listed in `platform/secret-stores/catalog.yaml`. Generated values are generated on the Mac; clusters only hold copies, loaded by `make up` and `make secret-load`. `~/.kruzer/` has an encrypted `age` backup with a tested restore ([Secrets](secrets.md)).
  - Backend per environment: **OpenBao** on `local` (the open source fork of Vault, under the Linux Foundation); **GCP Secret Manager** on `staging`, read through Workload Identity; **AWS Secrets Manager** in production (with rotation). Migrating changes the stores and reloads the values from the Mac. The keys are the same on every backend (`platform_<namespace>_<name>`, `services_<namespace>_<name>`: `_` between parts, because Secret Manager allows no `/`), so an `ExternalSecret` is the same file everywhere.
  - **GitHub Secrets only for CI** (the cluster cannot read them).
  - **Self-service from Backstage**: a form where the dev picks the service, the name and the value. The platform writes it to the backend, in that service's path, and generates the `ExternalSecret` in the GitOps repo.
  - Rules: the value never goes through Git or a chat. Agents can ask for a secret to exist, but never see or load the value.

- **Identity of people: Keycloak** (open source, CNCF, from Red Hat; rewritten on Quarkus in 2022).
  - A single user and a single login (SSO) for everything. Keycloak delegates the login to GitHub.
  - Every service connects through OIDC: Backstage, Grafana, Argo CD, the Temporal UI, LiteLLM and RabbitMQ.
  - Roles defined once in Keycloak (**admin, developer, manager**). Each service translates them to its permissions (for example, a developer in Argo CD can view and sync, but not delete).
  - **Backstage is the entry portal**, with one-click access to each tool (Okta style).
  - Why Keycloak: it is the open source standard (used by CERN, Cisco, Bosch, Zalando and others). Alternatives evaluated: Zitadel (Go, modern, less adoption), Ory (Go, modular, more assembly work), Authentik (nice portal, mid-size companies) and Dex (only a bridge). Since everything goes through OIDC, changing provider (for example, to Okta) does not touch the services.

## Phase status
| Phase | Status | Notes |
|---|---|---|
| 0. Base | **Done (2026-12-01)** | 20 tasks, 12 criteria met. `make up` from scratch in ~9 min, no manual steps and idempotent; `make verify` with 55 checks; gitleaks clean across the whole history. Details in `kruzer-platform/specs/phase-0/plan.md` §14 |
| 1. Minimal platform | **Done (2026-12-09)** | Backstage with GitHub sign-in, agent-ready Go template, platform MCP v1, services deployed by an ApplicationSet. 18 criteria checked after a rebuild from scratch; `make verify` 92 checks; `make verify-e2e` creates a service through the MCP and follows it to production in ~8-12 min. Results in `kruzer-platform/specs/phase-1/tasks.md` (T24); decisions in "Architecture decisions taken in phase 1" and in `plan.md` §2 |
| GKE migration (out of phase) | **In progress** (cutover 2026-12-28) | `staging` on GKE is the environment in use. Left: acceptance and retro (T12). Results in `kruzer-platform/specs/gke-migration/plan.md` §17 |
| 2. First agents (MVP) | **In progress** (plan approved 2026-12-09) | create-service, create-pr and review-pr through LiteLLM, on `kruzer-agent-runtime`. **Next: T10c** (the launcher), on `staging`. Scope in `kruzer-platform/specs/phase-2/spec.md`, design in `plan.md` |

### Architecture decisions taken in phase 0
Details in `kruzer-platform/specs/phase-0/plan.md` and `kruzer-platform/docs/`.
- **Two layers with a contract** ([ADR 0001](decisions/0001-two-layers-with-a-contract.md)). The **infra** layer creates the cluster (`infra/rke2-local/` for `local`, `infra/gke/` with Terraform for `staging`; later `infra/eks/`) and leaves in `~/.kruzer/<env>/` a `kubeconfig` and a `cluster.yaml` (domain, ingress IP and, on `staging`, `tls: true`; `publicIP`, the webhooks' address; `gcp`: the project, zone and cluster the Secret Manager store authenticates against; and `backup`: the bucket and the cluster's ID). Each provider also owns its `sleep`, `wake`, `tools` and optional `verify.sh`. The **platform** layer (bootstrap + Argo CD) only reads that contract and does not know which provider created the cluster (RKE2, GKE or, later, EKS). Adding EKS means writing a new infra layer that fulfils the contract, plus `clusters/eks/`.
- **Per-environment configuration**: `clusters/<env>/infra.yaml` (VM, RKE2, CNI), `clusters/<env>/values.yaml` (repo, versions, enabled components) and `clusters/<env>/overrides/<component>.yaml`. Common values live in `platform/<component>/values.yaml`.
- **App of apps** (`apps/`, [ADR 0004](decisions/0004-argocd-app-of-apps.md)): one Argo CD Application per component, with an `enabled` toggle. Argo CD manages itself and waits for the health of the child apps (real sync waves).
- **Secrets** ([ADR 0006](decisions/0006-secrets-eso-neutral-stores.md)): a single neutral `ClusterSecretStore`, **`platform-secrets`**. No `ExternalSecret` names the backend. Keys: `platform_<namespace>_<name>` for the platform and `services_<service>_<name>` for the services, the same on every backend (`_` since GKE T5, [ADR 0024](decisions/0024-secrets-source-on-the-mac-backend-per-environment.md): Secret Manager allows no `/`).
- **OpenBao** (local only): standalone with **pebbledb**, 1 key share, init and unseal automated by a script. The keys and the root token stay in `~/.kruzer/local/`.
- **Portability lint**: `make lint` fails if anything RKE2- or Multipass-specific appears outside `infra/`, if anything GKE-specific appears outside `infra/gke/` and the overlays of the GKE environments, and if an image or chart has no pinned version.
- **Topic documentation in `docs/`** (getting-started, operations, configuration, secrets, troubleshooting), ready for TechDocs.

### Architecture decisions taken in phase 1
Approved with the phase 1 plan on 2026-12-01. Detail in `kruzer-platform/specs/phase-1/plan.md` §2.
- **GitHub organization `kruzer-platform` (Free plan), public platform repos** ([ADR 0007](decisions/0007-github-org-public-repos.md)). It replaces "personal account, private repos" (see "Name"). `kruzer-platform` was transferred to the org and made public; `kruzer-portal` is created public there. The history was already treated as public (gitleaks since the first commit).
- **`main` protected with rulesets** in both platform repos (free on public repos), applied by `scripts/protect-main.sh`. PR + CI green required, squash merge, Juank merges.
- **Who merges, by kind of repo** ([ADR 0018](decisions/0018-merge-rules-by-kind-of-repo.md), phase 2): **services** (topic `kruzer-service`) need a PR, green CI and Juank's review as code owner, with no bypass; their CI opens a bump PR instead of pushing the tag, so every deploy waits for his approval (until a `kruzer-deployments` config repo makes bumps automatic). **Platform components** (topic `kruzer-platform-component`) keep the platform rule: risk tiers and `human-approved` for high ([ADR 0017](decisions/0017-risk-based-pr-approval.md)); the bump PRs of one created from the template (`kruzer-agent-runtime`) deploy when Juank adds `human-approved`.
- **Service repos: public by default, private allowed** (a template parameter). On the Free plan, private repos cannot protect `main` and have a limited quota of Actions minutes. **Moving to the Team plan** is the path if private repos ever need `main` protection.
- **`kruzer` GitHub App** ([ADR 0008](decisions/0008-github-app.md)), owned by and installed on the org: Backstage (catalog, TechDocs, scaffolder, including **creating the service repos**) and Argo CD (credentials for the service repos). No personal tokens for repo creation. The private key's source is the Mac, with a copy in each environment's secrets backend.
- **Portal sign-in callback**: GitHub does not accept `<IP>.nip.io` hostnames as subdomains of a fixed callback, so locally the OAuth App's callback contains the VM IP. `make up` prints the URL to update when the IP changes (only when the VM is recreated). `staging` has a stable domain and its own OAuth App.
- **The deploy key stays** as Argo CD's credential for `kruzer-platform` (Argo CD has to read it before External Secrets and OpenBao exist).
- **GHCR** ([ADR 0009](decisions/0009-ghcr-pull-secret-everywhere.md)): GHCR creates every org package as private, and a GitHub App token cannot pull it (checked in phase 1, T1). Every namespace that runs our images (the portal and every service) gets a `ghcr-pull` secret, managed by External Secrets from a read-only `read:packages` token.
- **Three secret stores on the same backend** ([ADR 0006](decisions/0006-secrets-eso-neutral-stores.md), [ADR 0027](decisions/0027-shared-secrets-store.md)), with separate permissions in the backend: `platform-secrets` (`platform_*`, platform namespaces only), `service-secrets` (`services_<namespace>_*`, service namespaces only) and `shared-secrets` (`services_shared_*`, service namespaces only). A service can never read a platform secret. **Since phase 2, each service reads only its own secrets** (`services_<its namespace>_*`) and the shared ones: `service-secrets` authenticates with the requesting namespace's own ServiceAccount; OpenBao's policy is templated by that namespace, and on Secret Manager each secret has one IAM binding, for that namespace's ServiceAccount. On Secret Manager, `platform-secrets` and `shared-secrets` read as `external-secrets/platform-secrets-reader` and `external-secrets/shared-secrets-reader`, identities no pod runs as, so no pod, ESO's own included, reads those secrets as itself. A service cannot bring a store of its own ([ADR 0029](decisions/0029-operators-identities.md)). On `local` (frozen), `shared-secrets` logs in like `service-secrets`, and `platform-secrets` as ESO's own account. Platform components deployed like services (topic `kruzer-platform-component`, such as `kruzer-agent-runtime`) have their own AppProject, and their namespaces are reserved for services, so no service can deploy into them ([ADR 0006](decisions/0006-secrets-eso-neutral-stores.md), update of 2026-12-10).
- **Deploying services** ([ADR 0012](decisions/0012-service-deploy-applicationset.md)): an ApplicationSet per cluster (SCM Provider generator over the org, repos with the `kruzer-service` topic). **Each service has its own AppProject** (a second ApplicationSet, `service-projects`, renders it from `platform/service-project`): its only destination is the namespace with its name and its only source is its repo, so a sync that names another service's object is refused before it touches it. A repo named like a platform Application or a reserved namespace is never deployed. **A service's identity is its name**: renaming a repo archives one service and creates another, and the old namespace and `services_<repo>_*` secrets have to be removed by hand before the name is used again. Manifests live in each service repo (`deploy/base` + `deploy/overlays/<env>`); a cluster deploys a service only if its overlay exists. The service's CI builds `:<sha>` and opens a bump PR for the tag in the dev overlays (`local` and `staging`), which merges on Juank's approval ([ADR 0018](decisions/0018-merge-rules-by-kind-of-repo.md)): a service is deployed ~3 min after the approval.
- **Network of the services** ([ADR 0028](decisions/0028-service-network-policy.md), GKE plan T5e, in `platform/services`; applied on `staging`, where services run since T7): one cluster-wide Cilium policy, owned by the platform, for every service namespace. Ingress only from Traefik and Prometheus; egress only to DNS and public addresses on 443. Admission rules and each service's AppProject keep a repo from getting around it (no policy of its own, no `hostNetwork`, no namespace but its own, only `ClusterIP` Services and Traefik Ingresses). Nor can it make itself public or take a platform host (approved on 2026-12-25): its Ingresses only answer at `<name>.<domain>`, never on the public `webhooks` entrypoint and with no `tls` section, it has no external-dns or Tailscale annotations, and the names of the platform's hosts are reserved. Nor can it use an operator's identity ([ADR 0029](decisions/0029-operators-identities.md)): of External Secrets and Prometheus it only brings `ExternalSecret`s through the services' stores, plain `ServiceMonitor`s and `PrometheusRule`s. Prometheus itself only reaches what it scrapes, so a redirect from a service does not take it elsewhere. `agent-runs` keeps its own, stricter policy. Exceptions live in this repo.
- **Backups of the databases** ([ADR 0030](decisions/0030-postgres-backups.md), GKE plan T9; on `staging`, off on `local`, which has no object storage): CloudNativePG's Barman Cloud plugin (`platform/cnpg-barman-plugin`) sends a daily base backup and the WAL of `litellm-db` and `portal-db` to the bucket, kept 7 days. Each cluster archives under its own ID, from the infra contract, so a rebuilt one never meets an older one's backups. The plugin holds no right on Secrets, and only the databases' pods reach the bucket. Procedure: [`docs/operations/postgres-backups.md`](operations/postgres-backups.md).
- **Platform MCP authentication** ([ADR 0011](decisions/0011-platform-mcp-in-backstage.md), amended in phase 2): three static tokens generated by the platform (OpenBao), each revocable alone: `mcp-static` for Claude Code (read through a `headersHelper`, never stored on disk), `mcp-agents` for the agents' sandboxes (the token alone does not stop `create_service`: an MCP server with only the read-only tools, `/api/mcp-actions/v1/agents`, and a network rule that lets the sandboxes reach nothing else of the portal do, plan D18), and `mcp-runtime` for the agent runtime. **CIMD/OAuth (per-user identity) in phase 4**, with Keycloak.
- **Portal images** reach the cluster through a version bump PR in `kruzer-platform`, like any other pinned version.
- **`make verify`** stays fast; the create-a-service end-to-end test is `make verify-e2e`.

### Phase 0 learnings
Each learning that can bite again is a lesson in [`docs/lessons/`](lessons/README.md), with its prevention.
- **Habits that worked**: `make verify` from early on and growing per task; green CI as part of closing each task; strict idempotency.
- **Compatibility**: the scripts run on macOS (bash 3.2, no `mapfile`) and on Linux (CI).
- **Subtle bug**: `grep -q` after a pipe, with `pipefail`, can make a check fail at random.
- **ESO**: after OpenBao is sealed it retries with a backoff of up to ~16 min; after the unseal, the resync has to be forced.
- **Argo CD** polls Git every 2-3 min: checks have to wait for the root app to be on the latest commit.
- The VM IP changes when it is recreated; everything adjusts on its own with nip.io and the contract.
- **Capacity (phase 1, measured in T13)**: with the portal (Backstage, its Postgres and the CloudNativePG operator) the VM uses 4.9 GB of 10 GB; phase 1 adds ≈ 440 Mi so far. Docker Desktop, used for local image builds, has its own VM (up to 7.7 GB): keep it closed when not building. **CPU (2026-12-09)**: with 4 vCPUs the VM was CPU-starved (pressure 83-95%) and RKE2 restarted in a loop; with **6 vCPUs** pressure is 3-8% (lesson [0029](lessons/0029-vm-cpu-starved.md)). The capacity check before phase 2 measures CPU pressure too, not only memory. **At the end of phase 1** (rebuilt from scratch): 4.9 GB of 10 GB, CPU pressure 5-8% with 6 vCPUs. **Phase 2 (2026-12-11)**: with LiteLLM the restart loop came back (etcd at 230-280 ms, CPU pressure 15-20%); until the move to a cloud host (decided 2026-12-15, before T10), the local VM runs with longer leader-election leases, no snapshot-controller and 60 s scraping (lesson 0029, phase 2 plan §12).
- **Capacity (phase 0)**: the Mac has 16 GB, the VM 10 GB and phase 0 uses ~5.5 GB. Backstage + Postgres (phase 1) fit; LiteLLM and the agent pods (phase 2) barely fit; Temporal, Langfuse (with ClickHouse), Loki and Tempo (phase 3) **do not fit**. Pending decision **before phase 2**: a lightweight profile, or a development environment in the cloud. **Moved to phase 3** by the phase 2 re-plan: phase 2 measures CPU and memory with 2 concurrent runs, and may raise the VM to 12 GB.
- **OpenBao root token**: today it stays in `~/.kruzer/`. Good practice: revoke it after the bootstrap and regenerate it only when needed. Review in phase 4.
- Out of scope on `local`: TLS, metrics persistence and backups. `staging` has the three.

## Environments
Decided in phase 1 (spec "Environments"; [ADR 0013](decisions/0013-environments-and-labels.md)), changed on 2026-12-15 by [ADR 0022](decisions/0022-environments-local-staging-prod.md): `staging` on GKE, built in [`specs/gke-migration/`](../specs/gke-migration/plan.md). **`local` and `staging` exist**, and since the cutover (2026-12-28) `staging` is the one in use; `prod` is decided and recorded here so no phase closes the door to it.

### `staging` today

Dotted lines are not in use yet.

```mermaid
flowchart LR
  subgraph Mac["Juank's Mac (on the tailnet)"]
    CC["Claude Code + make"]
    KH[("~/.kruzer/: source of truth for every secret<br/>(shared/ and per environment), kubeconfig, deploy key")]
  end
  subgraph Ext["Outside any cloud"]
    GH["GitHub: repos, Apps, OAuth"]
    GHCR[("GHCR: every image")]
    CF["Cloudflare DNS: staging.&lt;domain&gt;"]
    TS["Tailscale control plane"]
    LLM["Anthropic API"]
    SL["Slack"]
  end
  subgraph GCP["GCP project (infra/gke)"]
    LB["Public LB, static IP:<br/>443, GitHub hook ranges only"]
    SM[("Secret Manager: copies of staging's secrets")]
    GCS[("GCS: CNPG backups")]
    TF[("GCS: Terraform state")]
    subgraph GKE["GKE zonal: kruzer-staging (2 Spot E2 nodes, our own Cilium)"]
      TR["Traefik: websecure (tailnet), webhooks (public)"]
      ARGO["Argo CD"]
      ESO["External Secrets"]
      PORTAL["Backstage + MCP"]
      LITE["LiteLLM"]
      RT["Agent runtime + sandboxes"]
      MON["Prometheus + Grafana"]
      CM["cert-manager + external-dns"]
      TSO["Tailscale operator"]
      PG[("Postgres (CNPG), on Persistent Disk")]
    end
  end
  CC -- "tailnet: UIs, MCP" --> TSO --> TR
  CC -- "kubectl (DNS endpoint, IAM)" --> GKE
  GH -. "webhooks, from phase 2 T14" .-> LB --> TR -.-> RT
  ARGO -- "pulls Git" --> GH
  GKE -- "pulls images" --> GHCR
  ESO -- "Workload Identity" --> SM
  CC -- "make up / secret-load" --> SM
  PG -- "Workload Identity" --> GCS
  CM -- "DNS-01, records" --> CF
  LITE --> LLM
  RT -. "phase 2" .-> SL
```

### Platform environments
Each environment is its own cluster with its own Argo CD.

| Environment | Where | What for | When |
|---|---|---|---|
| **`local`** | RKE2 in a VM with Multipass (on the Mac) | The development environment of the platform itself. The name stays `local`. **Frozen** ([ADR 0026](decisions/0026-local-frozen-staging-first.md)): new work goes to `staging` first. Its VM was deleted after the cutover (2026-12-28); `make up ENV=local` creates a new one | Phase 0 |
| **`prod`** | EKS | Real services | Next environment, when there is something productive to run |
| **`staging`** | GKE (`infra/gke/`, `cluster=kruzer-staging`), amd64 Spot nodes | Until `local` gets a lightweight profile, also the **main dev environment**: it may run unfinished work and is not a stable version. Later, the step before `prod`. **New work is designed and checked here first; `local` is frozen until it gets that profile** ([ADR 0026](decisions/0026-local-frozen-staging-first.md)) | The GKE migration (out of phase, before phase 2's T10) |

- **The repo is designed for several environments from phase 0**: a common base and per-environment overlays or values (`clusters/<env>/`). What changes between environments is isolated there and the base assumes nothing about RKE2.
- **Expected differences between `local`, `staging` (GKE) and EKS**, which every phase has to take into account:
  - **Secrets**: OpenBao locally; GCP Secret Manager on `staging` (ADR 0024); AWS Secrets Manager on EKS (the same External Secrets and the same keys).
  - **Cloud identity**: does not exist locally; Workload Identity on `staging`; EKS Pod Identity on EKS.
  - **Ingress and DNS**: upstream Traefik with hostPort and nip.io locally; on `staging`, Traefik with the UIs on the tailnet ([ADR 0032](decisions/0032-uis-on-the-tailnet.md)), only webhooks on a public load balancer, and a real domain on Cloudflare with cert-manager ([ADR 0033](decisions/0033-tls-and-dns-with-cloudflare.md)); Traefik behind an NLB, with a real domain and cert-manager (or ACM), on EKS.
  - **Storage**: local-path-provisioner locally; Persistent Disk (`standard-rwo`, zonal) on `staging`; EBS CSI on EKS.
  - **Databases** (from phase 1): Postgres with CloudNativePG everywhere, EKS included; no managed database ([ADR 0031](decisions/0031-dev-environment-on-gke.md)). Backups only where there is object storage (`staging` today).
  - **Object storage** (Loki, Langfuse, agent conversations): to be decided locally; GCS on `staging` (today only the Postgres backups); S3 on EKS.
  - **Agent isolation** (phases 2 and 4): gVisor needs node configuration (on EKS, with AMIs or dedicated node groups), and network policies are handled by Cilium, chosen as the CNI in both environments (it includes per-domain policies). Kata with Firecracker on AWS requires bare metal instances.
- **Risk**: local and EKS are never identical, and neither are GKE and EKS. `staging` lives on GKE (ADR 0022), so a green `staging` does not prove `prod`.
- **Cost**: EKS charges for the control plane per cluster plus the nodes; each extra environment adds that cost. Environments are created only when needed.

### One Argo CD per cluster (pull-based)
- Each cluster runs its own Argo CD and pulls its configuration from Git (`clusters/<env>/`). [ADR 0005](decisions/0005-one-argocd-per-cluster.md).
- Why: the local cluster is not reachable from the cloud, so a central Argo CD could not manage it.
- Hub-and-spoke (one Argo CD managing several clusters) is only worth considering once `staging` and `prod` both exist on EKS.
- The platform itself is promoted per cluster through the Git ref its root app tracks (`repo.revision`); the details belong to the EKS phase.

### Observability topology
- [ADR 0014](decisions/0014-observability-otel-central.md). **`local`** keeps its own full stack, as today (Prometheus, Grafana, Alertmanager; Loki and Tempo from phase 3).
- **Open since [ADR 0022](decisions/0022-environments-local-staging-prod.md)** (`staging` is on GKE): where the central stack lives is decided when `prod` exists; until then `staging` keeps its own full stack, like `local`. The plan was: **on AWS, one central stack shared by `staging` and `prod`**: each cluster runs a lightweight collector (Prometheus in agent mode or the OpenTelemetry Collector) that ships metrics, logs and traces to a central store (Grafana with Mimir, Loki and Tempo). At first the central stack can live in the `prod` cluster; if it grows, it moves to a dedicated operations cluster.
- **Benefits**: observability survives a cluster failure, there is one place to look and one place for alerts, and it is cheaper than a full stack per environment.
- **Access control**: who can see `staging` is not necessarily who can see `prod` (Grafana permissions with Keycloak, phase 4).

### Environment labels: `env` and `cluster` (implemented in phase 1)
- Every metric carries `env` and `cluster`, taken from `clusters/<env>/values.yaml` (`env`, `cluster.name`), never hardcoded. Locally: `env=local`, `cluster=kruzer-local`.
- Prometheus sets them twice from the same values: as **external labels** (for whatever leaves Prometheus: Alertmanager, the future central store) and through a **default scrape class** (so local queries and dashboards see them too). `make verify` checks both.
- **Logs and traces** get the same labels when Loki and Tempo arrive (phase 3). They are the common convention to filter and correlate any signal by environment and cluster.

### Services across environments
- Services are multi-environment from day one: the Go template generates `deploy/base` plus one overlay per environment under `deploy/overlays/<env>`: `local` and `staging` today.
- Each cluster's ApplicationSet deploys `deploy/overlays/<its env>`, and only for repos that have that overlay: adding `deploy/overlays/prod` is how a service opts into `prod`.
- **Promotion `local` → `prod`** (documented, not implemented yet; details in `kruzer-platform/specs/phase-1/plan.md` §6.1): a PR in the service repo sets the image tag in `deploy/overlays/prod` to a SHA already running in `local`. The same image is promoted, never rebuilt. Merging to `prod` needs a human, as the autonomy policy says. Rollback is a PR (or a revert) back to the previous SHA.

### Environments for the services built on Kruzer
The environments Kruzer **provides to services** (dev, staging and prod for the software built on Kruzer, for example as namespaces or clusters) are a separate topic from the platform's own environments. They will be designed in a later phase.

## Base plan (infra)
Principle: the Makefile only creates the cluster and does the bootstrap. Everything else is deployed by **Argo CD through GitOps** from a repo.
1. **RKE2 cluster + Cilium** (infra layer, Makefile). The ingress bundled with RKE2 is disabled.
2. **Argo CD** (bootstrap with `helm template`, then it manages itself), and upstream Traefik through Argo.
3. **External Secrets Operator + OpenBao** through Argo, for the token or the GitHub App and the credentials.
4. **Prometheus + Grafana** through Argo (kube-prometheus-stack). Tempo and the OTel Collector are added later.
5. **Keycloak** through Argo (with its Postgres), with GitHub as the login provider.
6. **Backstage + Postgres** through Argo, with login through Keycloak (OIDC) and a GitHub App.
- Image registry: GitHub Container Registry (GHCR).

- **Open source references to evaluate before building the runtime**: OpenHands (MIT, runs on Docker/K8s, triggers from Slack/GitHub/Jira, supports several harnesses), Open SWE (LangChain, patterns of big tech internal agents) and kagent (K8s-native agents, more ops-oriented).
- **Principle: open source and self-hosted first, whenever possible.** It is not a dogma: costs are accepted when they bring a lot of benefit (for example, AWS infra when moving to production, or a paid tool that saves a lot of work). SaaS options are documented as alternatives and evaluated case by case.

- **Autonomy policy: human according to risk, not always.** The goal of the software factory is for agents to solve end to end, and for a human to step in only when the PR can bring risk.
  - **Automatic merge** (no human) when: the change is low risk, all gates pass (CI, tests, preview, policies and scans) and the review agent approves it.
  - **Requires a human** when the PR touches risk zones (auth, permissions, secrets, infra, data migrations, payments), is very large, creates a new service or deploys to production, or when the review agent has doubts.
  - Risk is classified with explicit rules: a map of risk paths (`CODEOWNERS` style), diff size, change type and the review verdict.
  - **Start conservative and open up according to metrics**: % of merged PRs, revert rate and incidents caused by agents. If the numbers support it, what merges on its own is widened.
  - Requirements for this to be safe: a solid review agent, preview environments, enforced policies, easy rollback and good observability.
  - **Industry references**:
    - **OpenAI (harness engineering team, official post from Feb 2026)**: a product built with 0 lines written by hand; review is almost entirely between agents, humans can review but are not required to, and agents often merge their own PRs. They do not describe a risk classification: their protections are mechanical (custom linters, structural tests, CI). They warn that it does not generalize without a similar investment.
    - **OpenAI (security review)**: every PR goes through an automatic security review that blocks the merge without exception if it finds a vulnerability.
    - **OpenAI (unofficial, unconfirmed source)**: after CI, parallel review by specialist agents (data, infra, cloud, security) and risk classification; low-risk areas can be auto-approved.
    - **Vercel (the best documented case)**: an agent classifies risk; 58% of PRs merge without a human. HIGH risk (auth, payments, data integrity, security, infra) always with a human. 671 low-risk PRs without review and 0 reverts, the same rate as the reviewed group. Safety threshold: 1%.
    - **PagerDuty**: explicit policies; whatever a policy does not cover still requires a human.
  - **Proposed design**:
    1. **Risk classifier agent**: fixed rules (sensitive paths always HIGH) + the model's judgment for the rest.
    2. **Specialist reviewers in parallel** (security, infra, data). **The security one always blocks.**
    3. **Shadow mode before enabling**: the classifier only gives its opinion, it is compared with the human decision, and automatic merge is enabled when the revert rate equals that of reviewed PRs (Vercel-style threshold: 1%).
    4. **Strong mechanical gates** (architecture linters, structural tests, strict CI): they are what sustains autonomy.
  - **Feature flag "the agent can approve"**: a field in each agent's definition, **off by default**. It is worked on in the **last steps** of the roadmap. From the start, only the place is prepared: the field in the definition, branch protection and the review agent commenting.
  - **Planned order**: (1) finish the platform → (2) PR creation agent and review agent in "comment only" mode, to help create the first services → (3) risk classifier in shadow mode → (4) enable the approval flag in low-risk zones according to metrics.
- **Evals: Langfuse (self-hosted)** for datasets, experiments and results, since it receives OTel and joins traces with evals. On top of that go our own deterministic **graders** on the artifact (diff, files touched, tests and green CI), and an LLM as judge only when the exact diff is too brittle (Duolingo's approach).
  - Known alternatives: promptfoo, DeepEval and Inspect AI (open source); Braintrust and LangSmith (SaaS).

## Observability (3 levels)
1. **Traces per run**: each agent step, each model call and each tool, with tokens, cost and latency. Everything is correlated by `run_id` (from the Slack message to the PR).
2. **Platform metrics**: runs per day, duration, failure rate, sandbox start time, cost per team and per agent, pool usage. They go to Prometheus and Grafana.
3. **Quality**: % of merged PRs made by agents, CI rounds per PR, escalations to a human and evals on the diffs.

Stack: OTel instrumentation → Collector (one per node) → Tempo (traces) + Prometheus (metrics) + **Loki (logs)** + Grafana. Langfuse for the LLM view (see below). Claude Code and the Agent SDK already export OTel telemetry, so there is less instrumentation of our own.

### Logs: Loki (decided)
- **Central place for all logs**: services (apps, Backstage, LiteLLM, Temporal, MCP), agents (each run, step by step), infra (pods, nodes, Traefik, Argo CD) and audit (Keycloak logins, Argo changes, who launched which agent).
- **Why Loki**: it completes the Grafana stack (from a trace you jump to its logs), it is cheap (it only indexes labels and stores the rest compressed in object storage), it receives OTel directly, and it scales from a single process locally to distributed mode with S3 on AWS.
- **OpenSearch** only if heavy full-text search, SIEM or business analytics on logs is ever needed; it can be added alongside (Grafana reads it too).
- **Care points**:
  - Few labels (service, namespace, environment). `run_id` and the user go as metadata inside the log, not as a label.
  - Full agent conversations do not go into Loki: they are stored in object storage and the log keeps the reference.
- **Ingestion**: the same OTel Collector (DaemonSet) collects the logs of every pod and sends them to Loki.

### LLM and agent observability (equivalent to Datadog LLM Observability)
| Datadog LLM Observability | On our platform |
|---|---|
| LLM and agent traces | Langfuse (+ Tempo for the infra trace) |
| Tokens, cost, latency, errors | LiteLLM → Prometheus/Grafana and Langfuse |
| Quality evaluations | Langfuse (scores, LLM-as-judge, datasets) |
| Prompts and responses | Langfuse |
| Alerts | Grafana |
| Correlation with logs and infra | Grafana: Tempo + Loki + Prometheus |

- **LiteLLM**: records each call (tokens, cost, latency, errors, rate limits, model) per key, team and agent. It exports metrics to Prometheus (budget and error dashboards and alerts) and sends each call to Langfuse.
- **Langfuse (self-hosted)**: traces of each run (model calls, tools and MCPs, with prompts, responses, tokens and cost per step), sessions per user, costs, quality scores (evals, LLM-as-judge, 👍/👎 from Slack) and prompt versioning.
- **RAG metrics** (recall@k, context precision, faithfulness): measured with evals on a dataset and stored as scores in Langfuse. Detailed with the RAG.
- **Grafana**: operational dashboards and alerts (runs, duration, failures, cost per team) and quality ones (% of merged PRs, CI rounds).
- **Care points**:
  - Prompts contain code and sometimes sensitive data: define retention, mask secrets and limit access to Langfuse with Keycloak.
  - Self-hosted Langfuse needs Postgres, ClickHouse, Redis and object storage: it is another component to operate with Argo.

## Principle: two interfaces, one platform (UI and MCP)
- **People direct and agents execute.** Developers work a lot with prompts: locally with Claude Code and the harness, or from Slack, and there are agents doing the work on the same platform.
- **But a person must always be able to operate Kruzer from the UI (Backstage)**, without depending on an agent: create services, configure deployments, do deploys and releases, manage permissions, see and control everything.
- **Both interfaces matter, and both call the same action layer.** Each capability is implemented once as a backend action (Backstage's Actions Registry or the platform API). The UI uses it with forms and buttons, and the MCP exposes it as a tool. This way there are no two logics drifting apart.
- **Who can do what is decided by the permission model, not by the interface.** Each action declares whether it can be run by a person (according to their role in Keycloak), an agent (according to its definition), or both.
- **Human-only actions** (not exposed through MCP, or the gateway denies them to agents):
  - security and permissions: roles, access, policies, allowlists and agent flags (including "can approve");
  - secret values (agents can only ask for a secret to exist);
  - approving production deploys and releases, at least at first;
  - destructive actions: deleting services, databases or environments;
  - break-glass and emergency overrides.
- **Shared actions** (UI and MCP): create services from templates, request resources (DB, queue, cache), view catalog, docs and deploys, deploy to non-production environments.
- **The person's role**: define the intent (spec and acceptance criteria), approve what is risky, operate and control the platform, and improve the platform, the harness and the templates when agents fail.
- It does not change the architecture or the phases. The per-action permission model comes with Keycloak (phase 4); before that, everything sensitive stays out of the MCP.

## Principle: the same environment and context for devs and agents
- The agent works in the **same environment** as a developer (the same images and toolchain). Stripe runs its minions on the same devboxes its engineers use.
- There is **a single source of context and tools** for everyone: the same rules, skills, MCP gateway, LLM gateway and verification command. Stripe syncs its Cursor rules to a format Claude Code also reads.
- **A single harness is not needed.** Stripe uses minions for unattended work and Cursor or Claude Code for attended work. What is standardized is the context and the environment, not the program.
- **Proposal**: a recommended harness (golden path) for devs, a fixed one for the background agents, and all context in portable formats.

### Harness = engine + way-of-working layer
- **Engine**: the program that runs the loop (Claude Code, Agent SDK). It is swappable.
- **Way-of-working layer**: the workflow (ticket → spec/SDD → plan → code → tests → verify → PR), skills, commands, hooks, rules and MCPs. This is what is standardized.
- It is built **in layers that compose**, not with separate harnesses:
  1. **Organization base**: common workflow, PR template, conventions, security hooks and common MCPs.
  2. **Per domain**: frontend (components, visual checks with a browser, a11y), backend (API contracts, migrations, observability), infra (terraform plan, policies).
  3. **Per repo**: AGENTS.md and its own verification command.
- A dev or an agent loads the base plus the layers that apply. A full-stack task loads both.
- **What is mandatory is enforced with hooks or CI gates, not only with instructions.** A skill is a suggestion; a gate is a guarantee.
- The process scales with the size of the task: full SDD for features, a short path for bugfixes.
- Agents use the same layers. Where a dev would confirm by hand, the agent goes through a deterministic gate.

### Security rules of the harness base layer (for devs and agents, in every repo)
They go in the harness base layer (`CLAUDE.md`/`AGENTS.md`, hooks and CI), and apply the same in private and public repos.
1. **Never write secret values** in files, commits, PRs, issues, comments or chats. Configuration files only hold references (environment variables), and the values arrive through External Secrets.
2. **`.gitignore` from the first commit** for `.env*`, kubeconfigs, keys, state files (for example, `*.tfstate`) and local credentials.
3. **Automatic secret detection in two layers**: a pre-commit hook with gitleaks (free, local) and a CI job that runs gitleaks on every PR. In private repos, GitHub's push protection requires a paid plan; gitleaks covers that gap.
4. **Never print secrets in CI** (no `echo` of sensitive variables; GitHub masks known secrets, but not derived ones).
5. **Images without secrets inside**: they are injected at runtime, never at build time.
6. **CI on GitHub-hosted runners**, not self-hosted, as long as the repo may be public. PRs from forks receive no secrets, and `pull_request_target` is forbidden except with explicit review.
7. **No change to the cluster outside Git** (everything goes through Argo CD).
8. **If a secret leaks: rotate it immediately.** Removing it from the history is not enough.

## Principle: platform MCP (the IDP exposed as tools)
- **One MCP** for local devs and remote agents. It exposes the internal platform: service catalog, templates, resources, deploys and releases.
- **Read**: find a service and get its repo, owner, stack, dependencies, docs and runbooks; see environments, deploy status and releases.
- **Action**: create a service from a template, create a release, deploy to staging. Production stays behind a human approval.
- **Intent tools, not raw infrastructure**: `deploy_service(name, env)`, not K8s YAML.
- **The source of truth is the catalog** (Backstage-style `catalog-info.yaml`). If the catalog is wrong, the MCP answers wrong.
- **Identity**: a local dev acts as their own user (OAuth). A remote agent acts on behalf of whoever asked, with reduced scopes. Everything goes into an audit log.
- **Few tools by default**: subsets per agent type, and mutating actions with dry-run and idempotent.

### MCP tools — v1 (decided)
Almost all of them read-only. Risky actions wait until authentication is solved.
- **Read**
  - `find_service`: find a service in the Backstage catalog and get its repo, owner and stack.
  - `get_service_docs`: docs (TechDocs) and dependencies of a service.
  - `get_deploy_status`: deploy status of the service per environment (Argo CD).
- **Action**
  - `list_templates`: list the available templates.
  - `create_service`: create a new service from a template (scaffolder), with a dry run first.
- **v2 (after auth)**: deploys and releases (staging first; production with human approval).

### Hosting and per-service MCPs
- **The platform MCP is a Backstage backend plugin** (`@backstage/plugin-mcp-actions-backend`), so it runs inside Backstage, in the cluster, and is exposed through Traefik with the MCP HTTP transport. See "Where the MCPs live" in the conclusion.
- **Any service can have its own MCP**, and it is treated as a first-class service:
  1. **A Backstage template** to create an MCP server, with auth and telemetry (OTel) included.
  2. **Registration in the catalog** as an API of type MCP, with its owner.
  3. **An MCP gateway in front of all of them**: it discovers the MCPs from the catalog, authenticates the caller and decides which tools each agent sees (allowlists). It is Stripe's Toolshed pattern.
- Result: devs and agents have a single entry door (the gateway), even if there are many MCPs behind it.

### What the MCP gateway is for
It is to tools what LiteLLM is to models: a single controlled door.
- **A single URL** for devs and agents, even if there are many MCPs behind it (platform, GitHub, Argo CD, Grafana, each service's).
- **Authentication once** with Keycloak, instead of configuring it in each MCP.
- **Per-agent allowlists**: each agent only sees the tools its definition declares.
- **Credentials outside the agent**: the gateway keeps the tokens of the MCPs behind it, and the agent never sees them.
- **Audit log** of each tool call (who, which tool, with which parameters), plus rate limits and metrics.
- **Proposal**: with a single MCP it is not needed from day one. In the MVP, the agent connects directly to the platform MCP. The gateway comes in when there is more than one MCP or when per-agent allowlists are needed; before building it, evaluate existing options (including LiteLLM's MCP gateway feature, to avoid adding another component). **Per-agent allowlists are needed since phase 2** (plan D8, amended 2026-12-11): the platform MCP cannot tell its static tokens apart. For `create_service`, phase 2's T10a closed that without a gateway (plan D18): the sandboxes only reach an MCP server of read-only tools. Different tools per agent still need it.

## Agent runtime (what it is and how it flows)
The **sandbox** is the isolated pod where the agent works. The **runtime** is the service around it: it receives the request, decides when to bring up the sandbox, follows it and cleans it up. The harness defines *how* the agent works; the runtime defines *where and how* it runs.

Flow of a run:
1. **Receive the request**: a message in Slack (or from web, CI or a ticket) reaches the bot.
2. **Resolve**: the orchestrator queries the platform MCP to know which service and which repo they are, who asked and which permissions and scopes apply.
3. **Enqueue**: the run is recorded (id, requester, agent, repo) and enters the queue or workflow.
4. **Bring up the sandbox**: an ephemeral pod on K8s, ideally taken from a pre-warmed pool, with the environment image, the repo cloned, the harness installed and a short-lived token.
5. **Execute**: the agent works with the harness, uses the MCPs (platform, knowledge) through the gateway and verifies locally (lint and tests).
6. **Open the PR** and **follow the result**: it waits for CI; if it fails, it retries with a cap (for example, 2 rounds) and then escalates to a human.
7. **Notify** in Slack with the link to the PR and the status.
8. **Clean up**: destroy the pod and revoke the token. The run's logs, traces and cost stay recorded.

**In phase 2** ([ADR 0020](decisions/0020-agent-runtime-design.md), being built: the runtime queues runs and keeps their record, and starts no sandbox yet; the rest is the design): the sandbox returns a patch and holds no credential that can write; no agent works on a platform component; each execution's transcript is filtered for secrets and stored for 30 days; GitHub's webhooks arrive at `hooks.<domain>`, with a loop for the lost ones ([ADR 0021](decisions/0021-agents-webhooks-no-relay.md)).

## Identity and permissions of services (decided)
Underlying rule: zero static credentials, everything with short-lived credentials that rotate on their own, and least privilege. Details and sources in `identidad-servicios.md`.
- **Who am I?**: **one K8s service account per service**. Kubernetes gives the pod a signed short-lived token.
- **What can I access in the cloud?**
  - Local (RKE2): **OpenBao trusts the service account** (Kubernetes auth) and hands it only that service's secrets.
  - AWS (EKS): **EKS Pod Identity**, one IAM role per service with least privilege and automatic temporary credentials. IRSA is the previous alternative.
- **Whom can I call?**: **Keycloak tokens between services** (client credentials). Each service requests a token with its permissions and the receiver validates it.
- **Network**: **network policies that block everything by default**; only what is needed is opened. Applied to the sandboxes (their DNS answers only the names they may reach, and of the portal they reach one path, the agents' MCP server, and of LiteLLM only the call to the model; the runtime reaches only the portal's MCP server; `agent-runs` reaches the runtime only on its results' port), to every service namespace ([ADR 0028](decisions/0028-service-network-policy.md)), and to LiteLLM and the portal with their databases ([ADR 0034](decisions/0034-closed-network-for-the-platforms-keys.md)), which hold the platform's most valuable keys: LiteLLM reaches only its provider's API, the portal only GitHub. CloudNativePG's operator, which can read every Secret, reaches only the API server and the databases' status port.
- **Service mesh: planned, not now.** At first there will be about 3–5 productive services plus the platform ones. It is added (Linkerd, simpler, or Istio, more complete) when any of these signals shows up:
  - more than 15–20 services calling each other;
  - a requirement to encrypt all internal traffic (audit or compliance);
  - trouble understanding failures between services (timeouts, chained retries).
  - What it adds: automatic mTLS, verified identity per call, central policies, retries and timeouts, per-call metrics. It does not replace the tokens: the mesh gives the service's identity and the tokens, the application permissions.
- **SPIFFE/SPIRE** (what Uber uses): only if there is ever multi-cloud or workloads outside K8s. Today it would be over-engineering.

## Agent isolation (decided)
Agents run code they generate themselves and dependencies downloaded from the internet, which could be malicious or have serious bugs.
- **What the industry does**: fintechs go to VMs or microVMs. Stripe uses one EC2 VM per agent, in QA, without production and with restricted egress. Ramp uses Modal sandboxes (with gVisor). GitHub's coding agent runs on ephemeral Actions runners. E2B uses Firecracker microVMs. Spotify uses K8s pods (migrations, lower risk). In common: no access to production, controlled egress and disposable environments.
- **Hardened pod (always)**: no root or privileges, no privilege escalation, read-only filesystem except the work folder, and CPU and memory limits (security context).
- **Network closed by default (always)**: a common base for every agent pod: LiteLLM, the MCP gateway, GitHub and the package registries. Anything else is opened only if the agent declares it.
  - LiteLLM controls the model calls. The network policies are the walls that force going through that door (the agent cannot call a provider's API directly).
  - K8s network policies work with IPs, not domains. To allow "only github.com", **Cilium**'s FQDN policies are used, and Cilium is already the chosen CNI.
- **Short-lived GitHub token per run.**
- **Their own identity, with no access to secrets** ([ADR 0025](decisions/0025-sandbox-service-account.md)): the sandboxes run as `agent-runs/agent-sandbox`, a ServiceAccount whose token is not mounted and to which nothing is bound (no RBAC, no OpenBao role, no Secret Manager binding of its own). The runtime's Job spec sets it (pending: the runtime does not build Jobs yet). A run gets only what the runtime hands it: its own LiteLLM key, the agents' shared MCP token (`mcp-agents`, phase 2 plan D8), its per-run result token (D3) and, for a private repo, a short-lived read-only GitHub token (Q2). `make verify` checks that the account reads no Secret through Kubernetes RBAC, OpenBao or Secret Manager (no binding names it, nor any set of accounts: [ADR 0027](decisions/0027-shared-secrets-store.md)), and that every pod in `agent-runs` uses it with no token. Two admission policies (`platform/agents/templates/admission.yaml`) prevent it, not only detect it: Kubernetes refuses a pod in `agent-runs` that runs as another account or gets a token, and any ServiceAccount token Secret there. Volumes are an allowlist: `emptyDir`, `secret`, `configMap`, `downwardAPI` and `projected`, the last only with `secret`, `configMap` and `downwardAPI` sources. The policies do not limit which Secret of `agent-runs` a pod mounts: that depends on the runtime's Job spec. The metadata-server block (GKE T7) is defense in depth.
- **gVisor**: a user-space kernel between the container and the node, so malicious code cannot escape through a kernel bug. It is installed on the nodes and enabled with a RuntimeClass.
  - **It is a per-agent flag in its definition. It starts off by default, and later it becomes on by default.**
  - Cost: somewhat slower disk and network, and some tools are not compatible. If an agent fails with gVisor, it can go to a separate VM.
- **Future (EKS)**: Kata Containers with Firecracker if third-party code or sensitive data is run.
- **Permissions come from the agent's definition**: in the Backstage form you pick the MCPs, the services it can reach and the budget. The platform translates that into three things, which stay in Git and Argo CD applies:
  1. the pod's network policy;
  2. the MCP gateway's allowlist;
  3. the LiteLLM key with its budget.
  - If an MCP is removed from an agent, everything adjusts on its own, including the network.
  - **The security base is not configurable** (hardened pod and block by default): the platform always sets it.

## Agent definitions (decided)
- **Industry pattern**: the registry is central and ownership belongs to each team (like Backstage with services). Duolingo has a central registry where teams create agents in about 10 minutes, each with its owner. Stripe provides the engine and the base blueprints, and each team builds its own.
- **Decision**: a **central agents repo**, one folder per team, each agent with its owner in the definition. If there are ever several teams, it can move to definitions in each team's repo (registered in the catalog) without changing the format.
- **Creating an agent is one more platform service**: a Backstage template with a form (prompt, model, harness, MCPs, reachable services, budget, gVisor flag). The platform opens a PR in the central repo and, once merged, Argo CD applies everything. It is easy to create and stays versioned and reviewed in Git.

## Two ways of working with agents
1. **Local, attended agents**: the developer works with Claude Code on their machine and defines subagents in their configuration (a reviewer, a tester). They watch and guide. It is part of the harness.
   - **Personal subagents**: stay on each person's machine.
   - **Subagents that serve everyone** (for example, a reviewer with the company's standards): go in the harness repo and are distributed as a plugin.
2. **Platform agents, unattended**: they run on their own in the cluster, are triggered from Slack or CI, and live in the central agents repo with their owner.
- What joins both ways: the same MCPs, the same model gateway and the same context in each repo.
- A local subagent that works very well can **"graduate"** to a platform agent, because both are described almost the same way: prompt, model and tools.

## Warm pool (decided)
Goal: the agent starts in seconds instead of waiting to pull the image, clone the repo, install dependencies and warm caches.
- **v1: images with everything baked in.** The image (built in CI) brings the toolchain, dependencies and caches; the pod only does a `git pull`. It needs nothing extra in the cluster.
- **Later, if startup starts to hurt**:
  - **Volumes with the repo pre-cloned**: a periodic job (Ramp does it every 30 min) clones, installs and takes a disk snapshot, and the new pod mounts it. Useful for large repos.
  - **Pre-created pods waiting**: there are always some ready without a task; a controller replenishes them. It is the fastest (Stripe aims for under 10 s), but the most complex and expensive.

## Agent state and resumption (to be designed)
- **Temporal stores which step the run is in, not what the agent "has in its head".** If the pod dies, Temporal retries that step in a new pod; what is already done (pod created, PR opened) is not repeated, but the agent's work inside the step starts from scratch.
- **MVP**: start again from scratch, once, and only when the node was lost; an agent that fails is not retried ([ADR 0020](decisions/0020-agent-runtime-design.md), phase 2).
- **To think about**: store the agent's state outside the pod to resume where it left off. Options: partial commits to the branch, or store the harness session in object storage (Claude Code can resume a saved session).

## Context layer
Agents (and people) need shared context at four levels. Each level has one source; the portal UI and the MCP read the same one.

| Level | What | Source | How agents get it |
|---|---|---|---|
| 1. Kruzer itself | Platform docs, conventions, decisions, lessons | `docs/` in the platform repos: [`docs/decisions/`](decisions/README.md) (ADRs, the *why*), [`docs/lessons/`](lessons/README.md) (what went wrong and what prevents it), `docs/architecture.md` (the current state), `CLAUDE.md`/`AGENTS.md` | Loaded by every agent through the harness |
| 2. Each service | How to work on it | The service repo: `AGENTS.md`, `catalog-info.yaml`, TechDocs | The agent's checkout; `get_service_docs` |
| 3. Live state | Catalog, deploy status, metrics, logs, tickets | The platform's systems (Backstage, Argo CD, Prometheus, Loki, the issue tracker) | Platform MCP tools |
| 4. Search across all of the above | "Has this happened before?", "why is it like this?" | Levels 1 and 2 | A `search_knowledge` MCP tool: plain text search first, RAG behind the same interface later (see "Knowledge RAG") |

- **ADRs and lessons are published as TechDocs** (they live under `docs/`), so the portal UI and the MCP read the same files.
- **Small, self-contained and greppable**: one decision or one lesson per file, with the exact error message in the lesson's symptom.
- **An agent that fixes a problem ends its PR with a lesson**, and one that changes a decision adds or supersedes an ADR (closes gap 15, "Agent learning").
- The rules for writing them are in each `README.md` and in `CLAUDE.md`, "Knowledge base".

## Knowledge RAG (postponed, last in the plan)
- Today neither the platform nor the PR agent needs it: a code agent searches the repo (grep, files, `AGENTS.md`), and what is outside is covered by the platform MCP with Backstage's TechDocs.
- A support or on-call agent will need it, or devs for onboarding: knowledge scattered across runbooks, postmortems, Jira, Slack and ADRs.
- **Order**: first the agent that solves issues is built, and it generates documentation. When there is enough documentation, the RAG comes in as one more platform service, with its own MCP. Without documentation, a RAG has nothing to search.

## Approach and MVP
- **It is like a "software factory" with agents, but with a human in the loop.** What is built is the platform that factory would run on, following the big tech pattern: agents on top of the same platform developers use. Today a Backstage template creates a service from a form; tomorrow an agent triggers it from a prompt, and another agent reviews the PR. Chaining agents (spec → implementation → review) on this base does not force redoing anything.
- **Main care point**: do not build the whole platform before having the first agent working (risk of spending months assembling Keycloak, Temporal, Langfuse, etc. without seeing a PR made by an agent).
- **MVP = a short end-to-end path**: the cluster, Argo CD, Backstage with a template, and an agent that opens a PR from Slack. The rest is added when needed.

## Architecture of an agent (concepts)
| Concept | What it is | On our platform |
|---|---|---|
| Reasoning | The model decides the next step | The model, through LiteLLM |
| Action | Executes the step with a tool | Tools and MCPs (through the MCP gateway) |
| State | What the agent knows so far | Inside the run: the harness. Outside (which step the run is in): Temporal |
| Agent loop | Think → act → observe → update → repeat | The harness (Claude Code) |

## Conclusion: repos, MCPs and plan by phases (decided)

### Name
- Platform: **Kruzer**.
- **GitHub organization `kruzer-platform` (Free plan), public platform repos** (decided in phase 1; it replaces "private repos in the personal GitHub account"). **Service repos are public by default, private allowed.** Moving to the **Team plan** is the path if private repos ever need `main` protection. The repo owner and the image registry are defined in one place (`clusters/<env>/values.yaml`), never hardcoded, so another move stays cheap.
- Argo CD reads `kruzer-platform` with a read-only deploy key (kept although the repo is public), and the service repos with the `kruzer` GitHub App.
- **The security rules apply the same to public and private repos** (see "Security rules of the harness base layer"). In a public repo everything pushed is visible at once, including PR branches: gitleaks in the pre-commit hook and in CI is the gate, and a leaked secret is rotated immediately.
- **License: none for now (all rights reserved).** The code is public for reference only. The license will be decided if Kruzer becomes a product or opens to contributions. Options: Apache-2.0, or a source-available license such as FSL. An open source license cannot be revoked for what has already been published.
- **`kruzer-` prefix only for platform components** (`kruzer-platform`, `kruzer-portal`, `kruzer-agent-runtime`, etc.). Services built on Kruzer carry their own name.
- **Agent names in Slack: pending.** Probably each agent will have its own name (for example, a developer, a tester or a reviewer), instead of a single bot.

### Repo strategy
- **One repo per service** (not a monorepo): it fits Backstage's scaffolder (one repo per template, with its `catalog-info.yaml`, CI and Argo app), each agent run clones a small repo (fast startup, narrow permissions) and an agent's mistake breaks one service, not everything. Downside: changes that cross services require coordinated PRs; mitigated with versioned shared libraries and consistent templates.
- Criterion to split repos inside the platform: a different lifecycle, a different owner or a different deploy. Do not over-split at the start.

### Where the MCPs live
- **Our own services: embedded MCP** in the service (an `/mcp` endpoint next to its REST/gRPC API, same process, repo and deploy). The service template offers it as an option.
- **Third-party systems** (GitHub, Argo CD, Grafana): their official or community MCP server, deployed as a separate service. It is configuration in `kruzer-platform`, without its own repo.
- **Platform MCP = Backstage plugin**: Backstage ships `@backstage/plugin-mcp-actions-backend` (since v1.40), which exposes the Actions Registry's actions as MCP tools at `/api/mcp-actions/v1`. The v1 tools (`find_service`, `get_service_docs`, `get_deploy_status`, `list_templates`, `create_service`) are written as actions of our own plugin in `kruzer-portal`. No separate service or repo is needed.

### What each thing is in the agent layer
| What | Where it lives | Deployed |
|---|---|---|
| Engine + Slack door (routes each request to the right agent; agent names in Slack are pending), runner or orchestrator, harness adapters, API for CI/webhooks | `kruzer-agent-runtime` | Once, serves every agent |
| Task agents (create PR, review): definitions (prompt, model, harness, MCPs, permissions, triggers, flags) | `kruzer-agents` | No: the runtime runs them in ephemeral pods |
| Agents with their own logic and always running (for example, a conversational support bot) | Their own repo, from an "agent service" template | Yes, like any service, using LiteLLM, the MCP gateway, Langfuse and Keycloak |

### Components and repos
| Component | Repo | When it is created |
|---|---|---|
| Base infra and GitOps (cluster Makefile, Argo apps, config of every component and of third-party MCPs) | `kruzer-platform` | Phase 0 |
| Portal: Backstage, templates and the platform MCP plugin | `kruzer-portal` | Phase 1 |
| Agent runtime | `kruzer-agent-runtime` | Phase 2 |
| Agent definitions | `kruzer-agents` | Phase 3; in phase 2 they live in `kruzer-agent-runtime` |
| Harness (way of working: plugins, skills, hooks and rules) | `kruzer-harness` | When the way of working is standardized (phase 3 or 4) |
| Environment image (shared by devs and sandboxes) | Inside `kruzer-agent-runtime` at first | Phase 2 |
| Gateways (LiteLLM, MCP gateway) | Configuration in `kruzer-platform` (LiteLLM and the MCP gateway are existing products) | Phase 2 (LiteLLM); MCP gateway when there is more than one MCP |
| Knowledge (RAG) | `kruzer-knowledge` | At the end (phase 5) |

Dependencies: the runtime consumes the harness, the image, the gateways and the MCPs. Local devs consume the harness, the image and the same MCPs.

### Plan by phases
| Phase | What is built | Verifiable result |
|---|---|---|
| **0. Base** | RKE2 + Traefik, Argo CD with `kruzer-platform`, External Secrets + OpenBao, Prometheus + Grafana | `make up` brings up the cluster and Argo syncs everything from Git |
| **1. Minimal platform** | Backstage with GitHub sign-in; an agent-ready Go template (`AGENTS.md`, tests, verify, CI to GHCR and GitOps, optional `/mcp`); platform MCP plugin v1 | A service is created from Backstage and ends up deployed by Argo |
| **2. First agents (MVP)** | LiteLLM with a virtual key and a budget per agent; the agents' own GitHub App; `kruzer-agent-runtime` (Slack bot, one K8s Job per run with headless Claude Code: hardened pod, baked image, closed network); three agents: **create-service**, **create-pr** and **review-pr** (comments only); `search_knowledge` | A Slack message ends in an open PR with green CI, another agent reviews it automatically, and Grafana shows what each run cost |
| **3. Quality** | Langfuse (traces) and evals; Tempo and Loki; Temporal when agents are chained; the `kruzer-agents` repo (agent definitions); **the cloud environment is decided** (local capacity runs out here) | The trace of each run is visible and agent changes are gated by evals |
| **4. Hardening** | Keycloak SSO with roles; Kyverno; gVisor flag; per-agent network policies; RabbitMQ; preview environments; `kruzer-harness` | Enforced policies, previews per PR, single login |
| **5. Software factory** | Backlog and spec agent; agent chain with approvals; risk classifier in shadow mode; approval flag; RAG | An issue ends in a service with minimal intervention |

**Re-plan of phase 2 (2026-12-09, `specs/phase-2/spec.md`)**: phase 2 absorbs the review agent, because the MVP only needs the agents and basic observability (LiteLLM metrics in Grafana). The heavy infrastructure (Langfuse, Loki, Tempo, Temporal, evals) and the `kruzer-agents` repo (agent definitions) move to phase 3, where the local capacity runs out and the cloud environment is decided. Phases 4 and 5 stay as they are.

**Adjustments to the previous decisions, so the MVP is a short path:**
- **Keycloak moves to phase 4.** At first the only user is Juank, and Backstage uses GitHub sign-in directly. Since everything goes through OIDC, adding it later breaks nothing.
- **Temporal moves to phase 3.** For the first agent, a runner that creates a Job and waits is enough. Temporal comes in with the long flows (wait for CI, retry, chain agents).

### Execution methodology: lightweight SDD per phase
- This document is the **architecture and decision record**: it is copied to each repo as `docs/architecture.md` and referenced from `CLAUDE.md`/`AGENTS.md`. It is not given to Claude Code as an instruction.
- Each phase runs with three files in its repo:
  1. `spec.md` (what and why, out of scope and acceptance criteria): written in the planning chat.
  2. `plan.md` (how): generated by Claude Code from the spec, and approved by Juank.
  3. `tasks.md`: small, verifiable tasks that Claude Code executes one by one.
- Optional: GitHub Spec Kit formalizes this flow; to start, the three files and Claude Code's plan mode are enough.
- **Review by risk** ([ADR 0017](decisions/0017-risk-based-pr-approval.md)): PRs classified low / medium / high by path in CI; low and medium auto-merge, high needs Juank.
- **Development subagents** ([ADR 0023](decisions/0023-development-subagents.md)): `verifier` (Haiku, runs only `make verify-pr`) and `reviewer` before every PR, `security-reviewer` before every `risk:high` PR, `qa` before marking a task done and at phase close; all but the verifier use the session's larger model. The verifier's command limit and `qa`'s read-only limit are prompt-only, an accepted risk while the session is attended and their Bash calls ask for permission; to revisit (enforce, with read-only credentials) when such agents run unattended on the platform. `make verify-pr` itself runs without a prompt (`.claude/settings.json`), so it is never run on a branch someone else wrote, and the Makefile and the scripts it runs are `risk:high`.

### Gaps towards the software factory (to cover in phases 3 to 5)
**Critical**
1. **Work intake and specification**: backlog (GitHub Issues/Projects) and a spec agent that turns a request into a spec and tasks, with approval before building.
2. **Agent chaining**: a Temporal workflow that composes spec → implementation → review → fix → merge, with human approvals (button in Slack → signal to Temporal) and a cap on review rounds.
3. **Code review agent**: webhook trigger (GitHub App), inline comments with severity and no noise, a model or prompt different from the author's, and a "% of useful comments" metric.
4. **Agent-ready templates**: `AGENTS.md`, tests, lint, a single verification command, full CI, `catalog-info.yaml`, base dashboards and alerts.
5. **CI and environments**: a standard pipeline (GitHub Actions), dev → staging → prod promotion and **preview environments per PR**.
6. **Platform data services**: Postgres with an operator (CloudNativePG), cache (Redis/Valkey) and **object storage locally** (needed by Loki, Langfuse and agent conversations; not decided), requestable from templates.

**Important**
7. **Enforced policies** (Kyverno): reject non-hardened pods or unsigned images.
8. **Supply chain**: image and dependency scanning (Trivy), SBOM, signing (cosign) and secret scanning on every agent PR.
9. **Prompt injection**: define trusted sources and actions that read content can never trigger; branch protections and `CODEOWNERS`.
10. **Local environment capacity**: estimate resources (Keycloak, Backstage, Temporal, Langfuse with ClickHouse, Loki, Prometheus, RabbitMQ, OpenBao, Postgres and agent pods); define what runs locally, a lightweight profile for the MVP and when to move to the cloud.
11. **Evals as a gate of the agents repo**: a set of reference tasks in `kruzer-agents` CI.

**Minor**
12. ~~DNS and TLS~~: done on `staging` ([ADR 0033](decisions/0033-tls-and-dns-with-cloudflare.md)).
13. ~~Postgres backups~~: done on `staging` with the operator's plugin ([ADR 0030](decisions/0030-postgres-backups.md)).
14. Costs: a limit on concurrent runs and pods, in addition to LiteLLM's budgets.
15. Agent learning: agents update `AGENTS.md` or the docs with what they learn (it feeds the RAG). **Started**: lessons and ADRs in the repo, and an agent that fixes a problem ends its PR with a lesson (see "Context layer").

## Pending
The planning topics are closed and the conclusion is written. What remains:
1. **Agent state and resumption**: design how to resume the work if the pod dies (see the section; for the MVP the step is retried from scratch).
2. **Later, according to each section's signals**: service mesh, gVisor on by default, advanced warm pool and RAG.
3. **Reconsider whether the platform repos stay public** (raised by Juank on 2026-12-09, after allowing `pull_request_target` for the `risk-tier` gate; lesson [0034](lessons/0034-pull-request-target-gate.md)). What is known so far:
   - **Public today** ([ADR 0007](decisions/0007-github-org-public-repos.md)): rulesets (`main` protection) and Actions minutes are free; anyone can read the code and open PRs from forks; everything pushed, including PR branches, is visible at once (gitleaks is the gate).
   - **`pull_request_target`** is allowed only for `risk-tier.yml` by an org Actions policy. It runs with write permissions also for fork PRs, so it is safe only while that workflow never runs PR code (`CLAUDE.md`, security rule 6). On private repos only people with access can fork, and GitHub's default block targets public repos (lesson 0034).
   - **Private on the Free plan**: no rulesets or branch protection (so no `main` protection and no required `risk-tier` check), and a monthly quota of Actions minutes. **Private with `main` protection** needs the Team plan (paid, per user).
   - Service repos are public by default and private allowed (a template parameter). How the choice affects the phase 2 design (rulesets on service repos, D14; enforcement with the agents' App and CODEOWNERS, ADR 0017) is to be checked.
   - To be decided as an ADR that supersedes or confirms ADR 0007; deadline to be set by Juank.

## Sources
- Stripe Minions: https://stripe.dev/blog/minions-stripes-one-shot-end-to-end-coding-agents-part-2
- Spotify Honk: https://engineering.atspotify.com/2025/11/spotifys-background-coding-agent-part-1
- Ramp Inspect: https://modal.com/blog/how-ramp-built-a-full-context-background-coding-agent-on-modal
- Duolingo agent platform: https://blog.duolingo.com/production-ready-ai-agent-platform/
- Uber uReview: https://www.uber.com/blog/ureview/
- Coinbase / Shopify / Ramp: https://thenewstack.io/enterprise-ai-agent-harness/
- OpenAI, Harness engineering: https://openai.com/index/harness-engineering/
- Vercel, 58% of PRs without human review: https://vercel.com/blog/58-percent-of-prs-in-our-largest-monorepo-merge-without-human-review
- Backstage MCP Actions Backend: https://backstage.io/docs/ai/mcp-actions
