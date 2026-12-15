# GKE migration — Plan

Status: **proposed** (waiting for Juank's approval). Scope: [`spec.md`](spec.md). Nothing is implemented, and no cloud resource is created, until this plan is approved.

**Motivation**: the decision doc [Kruzer local cluster capacity: decision](https://claude.ai/artifact/MeQr4yMYEksVXyev63G19g) (2026-12-11; private to Juank). Its numbers, for readers without access: the Mac VM (6 vCPUs, 9.7 GiB) uses 5.6–6.3 GiB at rest. The guest asks for ~1.1 cores, but qemu burns ~3 host cores and CPU pressure is still 15%. etcd's slow requests take 230–280 ms (100 ms expected). The control plane loses its leases and restarts in a loop: in 35 h there were 103 snapshot-controller, 78 CloudNativePG, 63 Cilium operator and 57 controller-manager restarts, with no OOM kills. The rest of phase 2 needs ~9.6 GiB of 9.7 GiB. Only a different host fixes both the CPU and the memory limit (option D: a cloud host).

Out-of-phase work, approved by Juank on 2026-12-15. Branches are `infra/gke-<topic>`.

Read before writing it: `docs/architecture.md`, ADRs 0001, 0003, 0005, 0006, 0012, 0013, 0015, 0016, 0018, and the lessons of every area it touches: infra 0012 and 0013; secrets 0005 and 0006; gitops 0007, 0008, 0011 and 0030; github 0019; portal 0021, 0023 and 0024; local-env 0029 and 0033; scripts 0001–0004. The phase 2 plan's D6 (webhook relay) and §12 (LiteLLM findings) were also read.

## 1. Shape of the change

```
 make infra-up ENV=gke          (OpenTofu, infra/gke/)          make up ENV=gke (unchanged path)
 ┌──────────────────────────────────────────────┐            ┌──────────────────────────────────┐
 │ foundation: state bucket, KMS key, backup    │            │ bootstrap.sh → Argo CD → apps/   │
 │   bucket, budget, Workload Identity grants   │  contract  │ with clusters/gke/values.yaml    │
 │ cluster: VPC, zonal GKE Standard (no DPv2),  │ ─────────▶ │ + clusters/gke/overrides/*       │
 │   Spot node pool, static IP, our own Cilium  │ ~/.kruzer/ │ + clusters/gke/manifests/*       │
 └──────────────────────────────────────────────┘  gke/      └──────────────────────────────────┘
```

The design of the platform does not change. Only four things are new, and they are generic: TLS (cert-manager), DNS records (external-dns), a private network for the UIs (Tailscale) and Postgres backups to object storage (CloudNativePG's Barman Cloud plugin, which needs cert-manager). Each is a component with an `enabled` toggle, off on `local`, where there is no object storage yet.

PRs (few and large; risk tier in brackets):

| # | Repo | Branch | Tasks | Tier |
|---|---|---|---|---|
| 1 | kruzer-platform | `infra/gke-migration` | spec, plan, tasks (this PR) | high (plan) |
| 2 | kruzer-platform | `infra/gke-cluster` | T1 spike, T2 OpenTofu, T3 Cilium + contract + make targets | high (`infra/`) |
| 3 | kruzer-platform | `infra/gke-platform` | T4 overlay, ingress, TLS, DNS, Tailscale; T5 OpenBao KMS + resync; T6 Prometheus + capacity dashboard; T7 `make up`/`verify` green on GKE | high (`clusters/`, `platform/openbao`) |
| 4 | kruzer-portal | `infra/gke-overlay` | T8 the Go template's `gke` overlay and bump | Juank merges (template) |
| 5 | kruzer-platform | `infra/gke-data` | T9 CNPG backups + restore; T10 data inventory, runbook, portability rules, ADRs | high (`CLAUDE.md`, ADRs) |
| 6 | kruzer-platform | `infra/gke-cutover` | T11 the cutover (first run of the runbook), resilience tests, architecture diagram; T12 acceptance + retro | high (the retro may add ADRs; `Makefile` tools) |

**When**: the spec says "after phase 2's T8 and T9, before T10". T8's code is merged (#43), but its box in `specs/phase-2/tasks.md` is not ticked yet; T9 has not started. PR 1 (docs) does not depend on them. PRs 2–6 start once T8 and T9 are closed, unless Juank says otherwise.

## 2. CNI on GKE (answered first: everything else depends on it)

**What phase 2 needs**: the sandboxes are already locked down by `CiliumNetworkPolicy` resources with `toFQDNs` and a DNS rule (`platform/agents/templates/network-policies.yaml`, checked in phase 2's T2 d and T7). Spec criterion 4 asks for the same behaviour on GKE.

| | GKE Dataplane V2 (managed, Cilium-based) | **Our own Cilium (upstream, on a cluster without Dataplane V2)** |
|---|---|---|
| `CiliumNetworkPolicy` (namespaced) | **Not supported.** GKE documents only `CiliumClusterwideNetworkPolicy`, which is L3/L4 only, with no L7 and no `toFQDNs` ([GKE docs](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/configure-cilium-network-policy)) | Supported, the same as `local` |
| FQDN egress | GKE's own `FQDNNetworkPolicy` (`networking.gke.io/v1alpha1`, `--enable-fqdn-network-policy`). Limits: an alpha API, wildcards match one level only, at most 50 IPs per policy, ClusterIP services cannot be egress targets, no transparent encryption ([GKE docs](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/fqdn-network-policies)). The docs read on 2026-12-15 list no edition or charge for it | `toFQDNs` with `matchName`/`matchPattern`, as today |
| Our policies | Rewritten as a GKE-only API, living next to the Cilium ones for `local`: two sets of rules to keep in sync, and the provider-specific one in the platform layer | **Unchanged**: the same chart and the same files in every environment (ADR 0003) |
| Cost | No licence; managed by Google | No licence. Cilium's agent and operator use ~0.2 vCPU and ~300 MiB per node, measured locally. The node-init DaemonSet runs on every node |
| Operations | Google upgrades it | We pin and upgrade it (as with `rke2-cilium` today). GKE node upgrades and recreations restore GKE's CNI config, and Cilium's node-init DaemonSet reapplies ours. Nodes are created with the taint `node.cilium.io/agent-not-ready=true:NoExecute` so no pod starts before Cilium ([Cilium docs](https://docs.cilium.io/en/stable/installation/k8s-install-helm/), GKE tab, chart 1.20.5) |

**Decision proposed (D1)**: create the cluster **without Dataplane V2** (`datapath_provider = LEGACY_DATAPATH`, no GKE network policy addon) and install **upstream Cilium** with the GKE values (`gke.enabled`, `ipam.mode=kubernetes`, native routing on the cluster CIDR, `nodeinit.enabled`, `cni.binPath=/home/kubernetes/bin`). It is installed by the **infra layer** (`infra/gke/`), as RKE2 installs it locally: the cluster is not usable before it exists, so it cannot be an Argo CD app. This keeps ADR 0003 and phase 2's policies as they are. ADR 0003 gets an update: "on GKE, our own Cilium, not Dataplane V2", with this table as the reason.

**Checked first, in T1 (a throwaway cluster)**: Cilium 1.20 on GKE 1.36 with **arm64 (C4A) nodes** and COS. The Cilium docs do not list arm64 GKE as a combination, so it is a real risk. Then the sandbox policy as it is: `go mod download` works, a host not on the list fails, and the Anthropic API is unreachable (criterion 4). **Fallback if T1 fails**: amd64 nodes (§3, option B) with our own Cilium. Dataplane V2 with `FQDNNetworkPolicy` only if both fail, and that would go back to Juank, because it changes phase 2's policies.

## 3. Machine type, architecture, region and cost

### Prices (Spot, USD per hour, Linux)

From [gcloud-compute.com](https://gcloud-compute.com/c4a-standard-8.html) (third party, updated 2026-12-13). Google's own price pages did not render. **Juank confirms them in the pricing calculator during S1**: Spot prices change up to once a day.

| Machine (vCPU / GiB) | us-east1 | southamerica-east1 (São Paulo) | southamerica-west1 (Santiago) |
|---|---|---|---|
| c4a-standard-4 (4 / 16, **arm64**, Axion, 1 vCPU = 1 physical core) | 0.1071 | 0.1083 | 0.1019 |
| c4a-standard-8 (8 / 32, arm64) | 0.2143 | 0.2165 | 0.2037 |
| e2-standard-4 (4 / 16, amd64; vCPUs are hyperthreads under E2's dynamic resource management) | 0.0804 | 0.0441 | 0.1112 |
| e2-standard-8 (8 / 32, amd64) | 0.1608 | 0.0881 | 0.2223 |
| t2a-standard-8 (8 / 32, arm64, Ampere) | not offered (only us-central1, europe-west4, asia-southeast1) | not offered | not offered |

On-demand, for comparison: `c4a-standard-4` costs $0.2852/h in São Paulo (same source).

Other costs: the GKE management fee is $0.10/h, and the free tier credit of **$74.40/month per billing account covers one zonal cluster**, so the control plane is free. Other prices, all from Google's pages:

- Regional forwarding rule (the public load balancer): $0.025/h, about $18/month, also while the nodes are at zero.
- External IP on a Spot VM: $0.0025/h.
- pd-balanced disk: $0.15 per GB-month in São Paulo. The Hyperdisk Balanced price for the region was not found, so the same is assumed.
- Cloud KMS: $0.06 per key version per month.
- GCS: cents for a few GB of backups.

### Decision proposed (D2)

**Option A, recommended: 2 × `c4a-standard-4` Spot in `southamerica-east1`, one zone, arm64.**

- **arm64** is the architecture every image already runs on today (the Mac). The platform images, the portal and the services are built multi-arch, but only arm64 has been run. ADR 0001 says "arm64 everywhere" (Graviton on EKS later). amd64 would make the migration also an architecture change.
- **One vCPU is one physical core** on C4A (no SMT), and there is no hypervisor contention like the qemu one that caused the decision doc's restart loop.
- **Two nodes of 4 vCPU instead of one of 8**: a Spot reclaim takes half the cluster, not all of it. Cilium's operator gets its two replicas (lesson 0013). Each node has 16 GiB, and the sandboxes (up to 1.5 GiB each) fit with margin. Allocatable is ~26 GiB in total, against ~10.5 GiB needed by the end of phase 2 (the decision doc's 9.6 GiB, plus cert-manager, external-dns, Tailscale and a larger Prometheus).
- **São Paulo**: about 30–40 ms from Buenos Aires, against ~140 ms for us-east1. C4A Spot costs the same as in the US. It is a large region, so its Spot capacity pool is deeper than Santiago's. Santiago is 6% cheaper on nodes but has a smaller pool.
- **C4A only takes Hyperdisk** (no pd-balanced). The node boot disks and every PVC use a `hyperdisk-balanced` StorageClass, set as the cluster default. GKE's default `standard-rwo` (pd-balanced) would not attach to these nodes. T1 checks this.

**Option B, cheaper: 2 × `e2-standard-4` Spot in São Paulo, amd64.** It costs 60% less in nodes, but it is the untested architecture, and E2's vCPUs are hyperthreads under dynamic resource management. It is the fallback if T1 fails on arm64, or if cost matters more than the above to Juank.

### How long the USD 300 credit lasts

The free trial credit expires **90 days after signup**, whatever is left. "Scheduled" means the nodes run ~260 h/month (12 h × 5 days) and sleep the rest (§9). Fixed costs are the forwarding rule ($18), ~86 GiB of disks ($13: 2 × 30 GiB boot, Prometheus 10 GiB, OpenBao 1 GiB, three Postgres of 5 GiB), and KMS, GCS and egress (~$3).

| | Nodes / month | Fixed / month | Total / month | USD 300 lasts |
|---|---|---|---|---|
| A, always on (730 h) | $158 | $37 | **~$195** | **~46 days** |
| **A, scheduled (260 h)** | $56 | $35 | **~$91** | **the whole 90 days** (~$275 used) |
| B, always on | $64 | $37 | ~$101 | ~89 days (just ends with the window) |
| B, scheduled | $23 | $35 | ~$58 | the whole 90 days (~$175 used) |

After the credit, it is Juank's money: **~$91/month for A scheduled**. The budget alert (§9) is the guard. The free trial caps running vCPUs at 8 and refuses quota increases (to confirm at S1). Upgrading the billing account to paid at once removes both, and **the remaining credit is kept** until it expires. A cluster with 8 vCPU of nodes also needs room for node upgrades (a surge node), so S1 upgrades it.

## 4. Infra layer: `infra/gke/` (OpenTofu)

Two OpenTofu root modules, with state in a GCS bucket:

- **`infra/gke/foundation/`**: things that outlive any cluster.
  - The KMS key ring and key (`openbao-unseal`).
  - The backup bucket (`<project>-kruzer-backups`: versioning, uniform access, public access prevention, a lifecycle rule deleting objects after 30 days).
  - The billing budget with alerts at 50%, 90% and 100%, and on the forecast.
  - The enabled APIs.
  - The key ring's name carries a generation (`kms.generation` in `clusters/gke/infra.yaml`, for example `kruzer-g1`). After `infra-destroy` the old ring cannot be reused (below), so the next `infra-up` needs the generation bumped; `up.sh` says so if it finds the old ring with no enabled key version.
- **`infra/gke/cluster/`**:
  - VPC and subnet.
  - The zonal GKE Standard cluster. Release channel `regular`, Kubernetes 1.36 pinned as the minimum. No Dataplane V2, Workload Identity on. Cloud Logging for system components only. Managed Prometheus off: ours runs in the cluster.
  - The Spot node pool: 2 × `c4a-standard-4`, `hyperdisk-balanced` boot disks, the Cilium taint, `max_surge=1`. `node_count` is in `ignore_changes`, so `make sleep` does not fight Tofu.
  - The reserved static IP for the public load balancer.
  - The **Workload Identity grants** (§7). They are created after the cluster: the project's pool (`<project>.svc.id.goog`) only exists once the first cluster with Workload Identity exists, so on a fresh project grants made before it can be refused. They are recreated with every cluster.
  - A **maintenance exclusion with scope "no minor upgrades"**, until the end of 1.36's support. The `regular` channel would otherwise move Kubernetes to 1.37 under a pinned Cilium. Patch versions still arrive on their own. A minor upgrade is a PR that changes `kubernetesVersion` in `clusters/gke/infra.yaml`, after checking Cilium's compatibility matrix.

**Why two modules (D3, a deviation from spec criterion 1)**: criterion 1 says `make infra-down ENV=gke` destroys the KMS key and the bucket too. But **GCP never deletes a KMS key or key ring**: it only destroys key versions, and a new `infra-up` with the same name fails. And destroying the backup bucket with the cluster would destroy the backups the migration runbook needs. So:

- `make infra-down ENV=gke` destroys the cluster module: cluster, nodes, disks, VPC, IP and Workload Identity grants.
- `make infra-destroy ENV=gke CONFIRM=gke` also destroys the foundation module: it empties and deletes the bucket, deletes the budget, and schedules the KMS key version for destruction (it disappears after 30 days). The empty key ring stays forever, at no cost, hence the generation in its name. T2 runs this whole cycle once, before any data exists, so criterion 1 is tested for real.

**The state bucket** (`<project>-kruzer-tfstate`, versioned, public access prevention) is created by `infra/gke/up.sh` with `gcloud storage buckets create` when it is missing: it must exist before `tofu init`. It is never destroyed by a make target, because it holds the state.

**Cluster API access (D4)**: the cluster's IP-based endpoint is disabled and its DNS-based endpoint is enabled (`control_plane_endpoints_config`: `ip_endpoints_config.enabled = false`, `dns_endpoint_config.allow_external_traffic = true`). `kubectl` uses GKE's **DNS-based endpoint**: access is decided by IAM (Juank's Google account), not by his home IP, which changes. The kubeconfig in the contract is written by `gcloud container clusters get-credentials --dns-endpoint`. It holds no static credential: an exec plugin, `gke-gcloud-auth-plugin`, asks gcloud for a short-lived token. 

**Nodes**: public nodes with an ephemeral external IP each (they pull from GHCR and call GitHub and Anthropic). No NAT is needed, and the IPs are in the cost table. Inbound, the VPC only has GKE's own firewall rules (control plane to nodes, and the load balancer's health checks and source ranges); there is no rule open to `0.0.0.0/0`. T1 (d) checks that disabling the IP endpoint does not require private nodes. If it does, the nodes become private behind Cloud NAT: about $2/month for two VMs, plus $0.045 per GiB processed, mostly image pulls.

**Provider-specific steps live in `infra/<provider>/`** (criterion 3), and the Makefile only dispatches:
- `make sleep` and `make wake` run `infra/<provider>/sleep.sh` and `wake.sh`. `rke2-local` maps them to `multipass stop` and `multipass start`.
- `infra/<provider>/tools` lists the provider's tools: `multipass` for `rke2-local`, and `gcloud`, `gke-gcloud-auth-plugin` and `tofu` for `gke`. `check-tools` reads it, so the common list loses `multipass`.
- `make verify` runs `infra/<provider>/verify.sh` at the end, if it exists. The checks that need `gcloud` live there: the load balancer's source ranges against `api.github.com/meta`, the backup bucket and the budget.

The platform checks that need no cloud API (HTTPS, redirects, 404 on the public IP, PVCs, dashboards) stay in `scripts/verify.sh`, keyed by the contract (`tls`) and by the components that are enabled.

**Configuration in one place**: `clusters/gke/infra.yaml` holds `provider: gke` and the project ID, region, zone, machine type, node count, Kubernetes minor version and Cilium chart version. A project ID is not a secret. The **billing account ID** is personal account data: it stays in `~/.kruzer/gke/billing-account`, written once at S1, and is never committed. Tofu reads it as a `sensitive` variable, so `plan` and `apply` do not print it, and no Verify line prints it either. The Google provider sets `user_project_override = true` and `billing_project = <project>`, because the Billing Budgets API refuses user credentials without a quota project (S1.5).

**The contract** (ADR 0001) stays the same, with one new key: `~/.kruzer/gke/kubeconfig`, plus `cluster.yaml` with `provider: gke`, `env: gke`, `domain: gke.<domain>`, `ingressIP: ""` and **`tls: true`**. Scripts read `tls` to choose `https://` (`local` has no key, which means false). ADR 0001 gets an update for the new key.

## 5. Platform overlay `clusters/gke/`

- **`values.yaml`**: `env: gke`, `cluster.name: kruzer-gke`, the same components and versions as `local`, with these changes:
  - `localPath` off.
  - `certManager`, `externalDns`, `tailscale` and `cnpgBarmanPlugin` on. The plugin's certificates come from cert-manager, as its docs require; on `local` both stay off.
  - Its own `oauthClientId`: a new OAuth App, "Kruzer Portal (gke)", with a stable callback.
- **`manifests/`** is new, for GKE-only resources that are not Helm values: the `hyperdisk-balanced` default StorageClass (`WaitForFirstConsumer`, expansion allowed). A new app, `cluster-extras`, wave −4, syncs `clusters/<env>/manifests/` when that folder exists. It is generic, and `local` has none.
- **`overrides/`**:
  - `traefik.yaml` (§6).
  - `openbao.yaml` (§7).
  - `monitoring.yaml` (§8).
  - `secret-stores.yaml`: the same as local.
  - `backstage.yaml`: none needed, because HTTPS keeps Backstage's default CSP (lesson 0021).
- **The portability lint** gains GKE patterns (`networking.gke.io`, `cloud.google.com`, `gke-`, `hyperdisk`). They fail if found in `apps/`, `bootstrap/`, `platform/` or another environment's overlay. Allowed in `infra/gke/` and `clusters/gke/` only (criterion 3). It is seen failing once (lesson 0017).

## 6. Domain, DNS, TLS and exposure

**Domain**: Juank buys one on Cloudflare (S2). The `gke` environment lives under `gke.<domain>`: `argocd.gke.<domain>`, `portal.gke.<domain>`, and so on. `local` keeps nip.io.

**Exposure (D5)**: what is public and what is not.

| Host | Reachable from | Why |
|---|---|---|
| `hooks.gke.<domain>` (only the GitHub webhook path of `kruzer-agent-runtime`) | The internet, port 443 only, with the load balancer's source ranges limited to GitHub's IPv4 `hooks` CIDRs (`api.github.com/meta`; the cluster is IPv4 only, so its IPv6 ranges are left out) | GitHub's servers must POST to it. The runtime also checks `X-Hub-Signature-256` |
| Every UI: portal, Argo CD, Grafana, Prometheus, Alertmanager, OpenBao | **Only the tailnet** (Juank's devices on Tailscale), and each keeps its own login | They are operator UIs. Prometheus and Alertmanager have no login at all |
| Platform MCP (`portal.gke.<domain>/api/mcp-actions/v1`) | The tailnet (Claude Code on Juank's Mac) and the cluster | Same as the portal |

- **The GitHub OAuth callback does not need to be public.** GitHub redirects Juank's **browser**, which is on the tailnet; GitHub's servers never call it.
- **How**: one Traefik (ADR 0002) with two entrypoints:
  - `websecure` (443) is the default one for every Ingress. It is published by the main Service, `type: LoadBalancer` with `loadBalancerClass: tailscale`: the **Tailscale Kubernetes operator** gives it a stable tailnet IP.
  - `web` (80) only redirects to HTTPS.
  - `webhooks` (8443 in the pod, 443 outside) is published by a second Service: the GCP load balancer on the reserved static IP, with the source ranges.
  - Only the runtime's webhook Ingress opts into `webhooks` (`traefik.ingress.kubernetes.io/router.entrypoints`). Nothing else is reachable from the internet, even with a forged `Host` header. `make verify` checks that `portal.` sent to the public IP gets 404.
- **Why Tailscale** (the spec allows a private network "if cheap enough"): the Personal plan is free (3 users, 100 devices). Nothing is exposed to log in to, and there is no IAP, which would need Google's L7 load balancer instead of Traefik.
  - Alternatives: login only, with the UIs public and oauth2-proxy in front of Prometheus and Alertmanager. It is cheaper to set up but exposes the Argo CD and OpenBao logins to the internet. Or WireGuard we run ourselves: a public UDP port and our own key handling.
  - Tailscale's control plane is SaaS, not self-hosted (Headscale would be). It is accepted case by case under "open source and self-hosted first", because the cost of the alternatives is in security.
  - The operator authenticates with a Tailscale OAuth client (S3), stored in OpenBao.
- **TLS**: **cert-manager** with a Let's Encrypt `ClusterIssuer` using DNS-01 through Cloudflare. DNS-01 works without public reachability, which the tailnet-only hosts need. It issues one wildcard certificate, `*.gke.<domain>`, as Traefik's default `TLSStore` certificate, so the Ingresses need no `tls:` section. HTTP only redirects. HSTS comes from a Traefik middleware.
- **DNS records**: managed from the repo by **external-dns** with the Cloudflare provider, scoped to `gke.<domain>` (`--domain-filter`, owner ID `kruzer-gke`, policy `sync`). It publishes `*.gke.<domain>` → the Traefik Service's tailnet IP, and `hooks.gke.<domain>` → the public static IP. The records follow the cluster, so a cloud move is a DNS change made by the new cluster. Records are DNS-only: Cloudflare's proxy cannot reach a tailnet IP.
  - T1 checks that external-dns reads the tailnet IP from the Tailscale Service's status. Fallback: two records in `infra/gke/cluster` with OpenTofu's Cloudflare provider.
  - One Cloudflare API token, limited to Zone:DNS:Edit on that one zone (S2), serves cert-manager and external-dns. It is in OpenBao (`platform/cert-manager/cloudflare`, `platform/external-dns/cloudflare`).
- **New provided secrets** (`PROVIDED_SECRETS`): `cloudflare-api-token`, `tailscale-oauth-client-id`, `tailscale-oauth-client-secret`, and the gke OAuth App's secret. `github-oauth-client-secret` is per environment, so it becomes `github-oauth-client-secret-<env>`.
  - The other provided values (Anthropic key, GitHub App keys, Slack, ghcr token) are re-seeded from `~/.kruzer/secrets/` as today.

**The review-pr webhook (answer to the spec's open question)**: phase 2's D6 (smee.io, plus a reconciliation loop) stays for `local`. On `gke`, the `kruzer-agents` App's webhook URL becomes `https://hooks.gke.<domain>/github/webhook`. The runtime then has no smee client, and the reconciliation loop stays because events can still be lost (lesson 0016).
- The runtime does not exist yet: T14 of phase 2 builds the relay and the ingress, chosen per environment by a value.
- This plan ships the `webhooks` entrypoint, the public IP and the DNS record ready. The App's webhook URL is switched when T14 lands. Until then the App keeps the smee URL.
- A GitHub App has one webhook URL. When `gke` is the dev environment, `local` relies on the reconciliation loop only.

## 7. Secrets, OpenBao and Workload Identity

- **OpenBao auto-unseal**: the `listener` and `storage` stanzas stay in `platform/openbao/values.yaml` only. `clusters/gke/overrides/openbao.yaml` adds just `seal "gcpckms" { project, region, key_ring, crypto_key }`. The chart (a fork of vault-helm) accepts `server.standalone.config` as a map, and Helm deep-merges maps across values files. The common config moves from a string to a map, which T1 (e) checks. If the chart only takes a string, the override repeats the config, and a `make lint` check renders both environments and fails unless gke's config equals local's plus the `seal` stanza.
- `scripts/openbao-init.sh` detects the seal type: with auto-unseal it initializes with `-recovery-shares=1 -recovery-threshold=1`. The recovery key and root token go to `~/.kruzer/gke/openbao-init.json`, and `unseal` does nothing.
- **ESO resync is forced, not waited for (lesson 0005)**: with auto-unseal no script runs after a pod or node restart, so the forced resync moves into the cluster.
  - A `secrets-resync` CronJob in `external-secrets`, every 2 min. If OpenBao is unsealed and any `ExternalSecret` is not `Ready`, it annotates them with `force-sync`, as `openbao-init.sh` does today.
  - Pinned `kubectl` image, with RBAC limited to get/list/patch on `externalsecrets` and the OpenBao health endpoint. It is generic, so it runs on `local` too and also covers a VM restart.
- **Workload Identity (no static cloud keys)**: GKE's Workload Identity Federation lets an IAM role be granted to a Kubernetes ServiceAccount directly (`principal://iam.googleapis.com/projects/<number>/locations/global/workloadIdentityPools/<project>.svc.id.goog/subject/ns/<ns>/sa/<sa>`), with no Google service account.
  - `openbao/openbao` gets `roles/cloudkms.cryptoKeyEncrypterDecrypter` and `roles/cloudkms.viewer` on the one key.
  - The ServiceAccount of each CloudNativePG cluster (`litellm/litellm-db`, `backstage/portal-db`, and the runtime's later) gets `roles/storage.objectUser` on the backup bucket only.
  - The grants are in `infra/gke/cluster`, created after the cluster, because the pool only exists once a cluster with Workload Identity exists (§4).
- Unchanged: OpenBao stays the secrets backend (no GCP Secret Manager), with the same stores, paths and isolation (ADR 0006).

## 8. Monitoring: persistence and the capacity dashboard

- **Prometheus on GKE** (`clusters/gke/overrides/monitoring.yaml`): a 10 Gi PVC (`hyperdisk-balanced`), `retention: 7d` and `retentionSize: 8GB`. The size cap stops it filling the volume: the oldest blocks go first. The memory limit is raised to 2 Gi, because 7 days of head and compaction need more than 1d. T6 measures it and lowers it if it can. `local` keeps 1d without a volume.
- **The "Kruzer capacity" dashboard**, provisioned as a ConfigMap with the `grafana_dashboard` label like LiteLLM's. It lives in `platform/monitoring/` and works on both environments. Panels:
  1. CPU per node: used, requested and allocatable.
  2. Memory per node: working set, requested and allocatable.
  3. CPU and memory per namespace (top 10).
  4. CPU pressure (PSI) per node, from node-exporter: the decision doc's key signal, with a threshold line at 10%.
  5. Pod restarts in the last 24 h (top 10).
  6. Nodes over time: a Spot reclaim shows as a dip.
  7. PVC usage per claim, against capacity.
  8. Prometheus TSDB size, against `retentionSize`.
  9. Pending pods.
  - A variable selects the cluster (`cluster` label, ADR 0013).
- `make verify` checks that the dashboard is listed by Grafana's API, and that Prometheus has a bound PVC and the 7d retention flag on `gke`.

## 9. Spot, sleep and cost guards

- **Spot reclaim**: GKE gives Spot nodes ~30 s of graceful shutdown, then the managed instance group recreates the node. The PVCs are zonal disks in the cluster's only zone, so they reattach to the new node.
  - Single-instance Postgres (CNPG) and OpenBao restart there with their data. OpenBao auto-unseals, and the resync CronJob catches ESO up.
  - An agent run on the lost node fails and is retried by the runtime, as phase 2 plans.
  - T11 simulates it with `gcloud compute instances delete` of one node, then `make verify`, and the Postgres data is checked (criterion 7).
- **Sleep (criterion 11)**:
  - `make sleep ENV=gke` resizes the node pool to 0. The control plane is free. The boot disks go with the nodes; the PVC disks (~26 GiB), the forwarding rule and the bucket keep costing ~$26/month. The table in §3 counts boot disks as fixed, so its scheduled rows are ~$9 high.
  - Draining must not hang: a single-instance CloudNativePG cluster creates a PodDisruptionBudget for its primary by default, which blocks the drain on `make sleep` and on surge upgrades (GKE waits up to an hour). On `gke`, the Postgres clusters set `enablePDB: false`: a short Postgres outage while the nodes go is expected in a dev environment.
  - `make wake ENV=gke` brings it back to `node_count` and waits for `make verify`'s first checks.
  - **No automatic schedule in this plan**: the budget alert is the guard. A nightly sleep with Cloud Scheduler is easy to add later if Juank forgets to sleep it.
- **Budget**: a monthly budget on the billing account, with emails at 50%, 90% and 100% of actual spend and 100% of forecast. **Juank sets the value**; proposed **USD 100/month**. A budget alerts; it does not stop anything.

## 10. Services on GKE (cross-repo: kruzer-portal)

The `services` ApplicationSet deploys `deploy/overlays/<env>`, and the Go template only generates `local`. Its CI bumps only `deploy/overlays/local`. So on `gke`, `make verify-e2e` would create a service that is never deployed. **PR 4 (kruzer-portal)**:

- The template generates `deploy/overlays/gke` too.
- The CI's bump PR sets the same tag in **every** overlay of a dev environment (`local`, `gke`), and `check-bump.sh` accepts exactly those files.

Service repos created before this get the overlay by hand, through a normal agent or Juank PR; today only test services exist, and they are archived. The runtime (T9) is created after PR 4, so it is born with both.

## 11. Data, backups and the runbook

- **CloudNativePG backups to GCS from day one** (spec §4), through the **Barman Cloud plugin** (`ObjectStore` CRD), a new component (`cnpgBarmanPlugin`, pinned, `gke` only, certificates from cert-manager). CloudNativePG deprecates its in-tree `barmanObjectStore`; T1 checks what operator 1.30.2 still supports.
  - GCS with Workload Identity (`googleCredentials.gkeEnvironment: true`): no HMAC keys, which would be static.
  - On DigitalOcean or AWS the same `ObjectStore` points at S3 with that provider's identity. Only the `ObjectStore` (in `clusters/<env>/`) changes.
  - Daily base backup plus WAL archiving, 7-day retention, for `litellm-db` and `portal-db`, and later the runtime's.
  - **Tested restore (criterion 8)**: a new `Cluster` bootstrapped from the backup into a scratch namespace, compared with the source (row counts of LiteLLM's spend table), then deleted.
- **`docs/operations/data-inventory.md`**: the spec's table, completed per component: what it holds, its importance, its backup, its restore and its RPO.
  - It also lists `~/.kruzer/`. Today it is a single point of failure (deploy key, OpenBao init files, provided secrets).
  - The runbook adds an **encrypted backup of `~/.kruzer/`**: `age` to a file Juank keeps outside the Mac; the key is his passphrase. It is documented, not automated.
- **`docs/operations/cloud-migration.md`**: the spec's sequence, step by step, with the exact commands, written from the Mac → GKE run (T11), so the second use is a recipe.
- **Portability rules in `CLAUDE.md`** (spec §4): state only in CNPG Postgres or S3-compatible object storage; a new stateful component adds its data-inventory row in the same PR; a provider is only an infra layer that fulfils the contract.
- **ADRs** (numbers taken at merge time; phase 2 reserved 0020 and 0021):
  - "Dev environment on GKE" (the decision doc's numbers; supersedes ADR 0001's "RKE2 locally" as the dev host; `local` stays optional).
  - "Exposure: UIs on the tailnet, only webhooks public".
  - "TLS and DNS: cert-manager and external-dns on Cloudflare".
  - Updates to ADR 0001 (the `tls` key, two providers) and ADR 0003 (our own Cilium on GKE).
  - An update to **ADR 0013**: a third environment, `gke`, the platform's dev environment, with `local` kept as an optional target. `docs/architecture.md`'s "Environments" table follows at T11.
  - The portability rule vs **ADR 0006** (D11): ADR 0006 and `docs/architecture.md` ("Expected differences") plan AWS Secrets Manager in production and "RDS or Postgres with an operator". The spec's rule says no cloud-managed databases, secret managers or caches. Proposed: the `CLAUDE.md` rule covers **state** (databases, object storage, caches: CNPG and S3-compatible only). The secrets backend stays behind ESO's neutral stores (ADR 0006), and which backend `prod` uses is decided when `prod` is planned. ADR 0006 gets an update saying so. The architecture's "RDS or Postgres with an operator" becomes "Postgres with CloudNativePG".

## 12. Architecture diagram (for `docs/architecture.md`)

`docs/architecture.md` describes the current state, so the diagram goes in at the cutover (T11), when it becomes true. Draft:

```mermaid
flowchart LR
  subgraph Mac["Juank's Mac (on the tailnet)"]
    CC["Claude Code + make"]
    KH[("~/.kruzer/: kubeconfig, deploy key,<br/>OpenBao init, provided secrets")]
  end
  subgraph Ext["Outside any cloud"]
    GH["GitHub: repos, Apps, OAuth"]
    GHCR[("GHCR: every image")]
    CF["Cloudflare DNS: gke.&lt;domain&gt;"]
    TS["Tailscale control plane"]
    LLM["Anthropic API"]
    SL["Slack"]
  end
  subgraph GCP["GCP project (infra/gke)"]
    LB["Public LB, static IP:<br/>443, GitHub hook ranges only"]
    KMS[("Cloud KMS: OpenBao unseal key")]
    GCS[("GCS: CNPG backups")]
    TF[("GCS: OpenTofu state")]
    subgraph GKE["GKE zonal: kruzer-gke (2 Spot c4a nodes, our own Cilium)"]
      TR["Traefik: websecure (tailnet), webhooks (public)"]
      ARGO["Argo CD"]
      BAO["OpenBao"]
      ESO["External Secrets"]
      PORTAL["Backstage + MCP"]
      LITE["LiteLLM"]
      RT["Agent runtime + sandboxes"]
      MON["Prometheus + Grafana"]
      CM["cert-manager + external-dns"]
      TSO["Tailscale operator"]
      PG[("Postgres (CNPG), on Hyperdisk")]
    end
  end
  CC -- "tailnet: UIs, MCP" --> TSO --> TR
  CC -- "kubectl (DNS endpoint, IAM)" --> GKE
  GH -- "webhooks" --> LB --> TR --> RT
  ARGO -- "pulls Git" --> GH
  GKE -- "pulls images" --> GHCR
  BAO -- "Workload Identity" --> KMS
  PG -- "Workload Identity" --> GCS
  CM -- "DNS-01, records" --> CF
  LITE --> LLM
  RT --> SL
  ESO --> BAO
```

T11 also updates the "Environments" table, the "Expected differences" list (identity, ingress, storage, object storage on GKE) and "Phase status" with this work.

## 13. Manual one-time setup (Juank)

Nothing here needs Claude; nothing here is committed. Values that are secret go through `make secret-load` once the cluster exists (T7), never through a chat.

**S1 — GCP account, billing and project** (~20 min)

1. Go to https://cloud.google.com/free and choose "Get started for free" with the Google account that will own the platform. Enter a card: it is verified, not charged.
2. In the console, Billing → Account management → **"Upgrade" to a paid account**. The remaining credit is kept until day 90, and the free trial's 8-vCPU cap and quota-increase block go away (§3).
3. Create a project: IAM & Admin → Create project, ID for example `kruzer-dev-<random>` (globally unique; write it down). Link it to the billing account.
4. Install the tools on the Mac: `brew install --cask google-cloud-sdk`, `gcloud components install gke-gcloud-auth-plugin`, `brew install opentofu`.
5. `gcloud auth login` and `gcloud auth application-default login` (OpenTofu uses the second). `gcloud config set project <project-id>` and `gcloud auth application-default set-quota-project <project-id>` (the Billing Budgets API needs it).
6. Write the billing account ID (Billing → Overview, format `XXXXXX-XXXXXX-XXXXXX`) to the file `~/.kruzer/gke/billing-account`, mode 600: `mkdir -p ~/.kruzer/gke && chmod 700 ~/.kruzer/gke`, then paste it with an editor.
7. Check the C4A quota in `southamerica-east1`: IAM & Admin → Quotas, filter "C4A CPUs". It needs at least 12: 8 plus 4 for an upgrade surge. If it is lower, request an increase there; it is usually approved in minutes.
8. Confirm the prices in https://cloud.google.com/products/calculator: Compute Engine, `c4a-standard-4`, Spot, São Paulo. Write the number in the PR if it differs from §3.
9. Choose the budget value (§9); T2 creates it.

**S2 — Domain and Cloudflare** (~20 min, plus DNS propagation)

1. Create a Cloudflare account (free plan) at https://dash.cloudflare.com/sign-up.
2. Domain Registration → Register Domains, and buy the domain (Cloudflare sells at cost, ~$10/year for a `.com`). It is added as a zone with Cloudflare DNS automatically.
3. Create the API token: My Profile → API Tokens → Create Token → "Edit zone DNS" template. Permissions: Zone · DNS · Edit. Zone resources: Include · Specific zone · `<domain>`. Optionally, client IP filtering: none, because the cluster's egress IP changes. Create it and **keep the page open**.
4. Once the cluster exists (T7), run `make secret-load ENV=gke NAME=cloudflare-api-token` and paste the token at the hidden prompt. Without `ENV=gke` the value goes to the local OpenBao (the Makefile's default). Close the page; the token is never shown again.
5. Write the domain in the PR (it is not a secret); T4 puts it in `clusters/gke/values.yaml`.

**S3 — Tailscale** (~10 min)

1. Sign up at https://login.tailscale.com/start (Personal plan, free) and install Tailscale on the Mac (`brew install --cask tailscale`) and the phone, if wanted.
2. Access controls: add the tags the operator needs. The operator's guide gives the exact policy snippet; T4 puts it in `docs/operations.md`: `tag:k8s-operator` owned by you, and `tag:k8s` owned by `tag:k8s-operator`.
3. Settings → OAuth clients → Generate: scopes `Devices Core` and `Auth Keys` (write), tag `tag:k8s-operator`. T1 (g) uses the client on the throwaway cluster. Keep the page open until T7, then run `make secret-load ENV=gke NAME=tailscale-oauth-client-id` and `make secret-load ENV=gke NAME=tailscale-oauth-client-secret`.

**S4 — GitHub OAuth App for the portal on GKE** (~5 min, after the domain exists)

1. github.com/organizations/kruzer-platform → Settings → Developer settings → OAuth Apps → New: name "Kruzer Portal (gke)", homepage `https://portal.gke.<domain>`, callback `https://portal.gke.<domain>/api/auth/github/handler/frame`.
2. The client ID goes in the PR (public). Generate a client secret, then `make secret-load ENV=gke NAME=github-oauth-client-secret-gke`.

## 14. Verification

Every task has a **Verify** line for `qa`, and each new check is seen failing once (lesson 0017). `make verify` on `gke` runs the same checks as `local`, plus:

- HTTPS with a valid Let's Encrypt certificate on every UI, and `http://` redirects.
- A UI host sent to the public IP gets 404.
- The public load balancer only accepts 443.
- Prometheus has its PVC and 7d.
- The capacity dashboard exists.
- The last CNPG backup is less than 26 h old.
- The `secrets-resync` CronJob's last run succeeded.

- The sandbox FQDN policy, at runtime: from a pod in `agent-runs`, an allowed host answers, and `example.com` and `api.anthropic.com` fail (criterion 4 on the real cluster, not only on T1's).

`make verify-e2e` must pass on `gke` once PR 4 is merged.

## 15. Risks

- **Cilium on arm64 GKE does not work** → option B (amd64), decided in T1 before anything else is built.
- **Spot capacity for C4A in São Paulo dries up** (nodes not recreated) → the node pool also allows `c4a-standard-4` on-demand as a fallback; Juank decides if it happens (+$0.18/h per node: $0.2852 on-demand vs $0.1083 Spot, §3).
- **The credit runs out early if the cluster is left on** → the budget alert, and `make sleep`.
- **Tailscale outage** → the UIs are unreachable, but the platform keeps running. Emergency access: `kubectl port-forward` through the DNS endpoint.
- **GitHub changes its hook IP ranges** → `make verify` compares the load balancer's source ranges with `api.github.com/meta` and fails if they differ.
- **Secrets in OpenBao on a provider's machine** (decision doc, option D) → the disks are encrypted by Google, the unseal key is in KMS with access only from the OpenBao ServiceAccount, and no UI is public.

## 16. Decisions Juank confirms before approving

| # | Decision | Proposed |
|---|---|---|
| D1 | CNI | Our own Cilium, no Dataplane V2 (§2) |
| D2 | Nodes, architecture, region | 2 × `c4a-standard-4` Spot, arm64, `southamerica-east1` (§3); option B (e2, amd64) as fallback |
| D3 | `infra-down` keeps the foundation (KMS, buckets) | Yes, and `infra-destroy CONFIRM=gke` removes it. A deviation from criterion 1 (§4) |
| D4 | Cluster API access | DNS-based endpoint with IAM, no public IP endpoint (§4) |
| D5 | Exposure | UIs on the tailnet only (Tailscale, free), only the webhook host public (§6) |
| D6 | DNS records | external-dns from the repo (§6) |
| D7 | Environment name | `gke`, as the spec says (`clusters/gke`, `env=gke`, `gke.<domain>`). A future move would bring a new name; `dev` would survive moves, but the spec chose `gke` |
| D8 | Services on GKE | The template gets a `gke` overlay and the bump sets every dev overlay (§10, kruzer-portal) |
| D9 | Budget | USD 100/month, alerts at 50/90/100% (§9) |
| D10 | Billing account | Upgrade to paid at S1 (keeps the credit) |
| D11 | Portability rule vs ADR 0006 | The `CLAUDE.md` rule covers state only; the `prod` secrets backend stays open behind ESO (§11) |
| D12 | ADR 0013 | Updated: `gke` is the third environment, the platform's dev environment (§11) |

## 17. Implementation results: deviations and findings

Empty until implementation starts.
