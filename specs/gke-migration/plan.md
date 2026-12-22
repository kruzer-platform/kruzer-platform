# GKE migration — Plan

Status: **approved** (PR #46), **amended** on 2026-12-15 by Juank before any implementation PR: the environment is `staging` (D7, ADR 0022), the nodes are amd64 and sized from measured numbers (§3, D2), and staging inherits none of the Mac's workarounds (§5). **Amended again** on 2026-12-21 by Juank: the infra layer uses Terraform, not OpenTofu (D13, §4); and on 2026-12-22 the region is `us-west4`, the cheapest for E2 Spot in Google's own catalog (D2, §3). Scope: [`spec.md`](spec.md). Nothing is implemented, and no cloud resource is created, until the amendment is approved.

**Motivation**: the decision doc [Kruzer local cluster capacity: decision](https://claude.ai/artifact/MeQr4yMYEksVXyev63G19g) (2026-12-11; private to Juank). Its numbers, for readers without access: the Mac VM (6 vCPUs, 9.7 GiB) uses 5.6–6.3 GiB at rest. The guest asks for ~1.1 cores, but qemu burns ~3 host cores and CPU pressure is still 15%. etcd's slow requests take 230–280 ms (100 ms expected). The control plane loses its leases and restarts in a loop: in 35 h there were 103 snapshot-controller, 78 CloudNativePG, 63 Cilium operator and 57 controller-manager restarts, with no OOM kills. The rest of phase 2 needs ~9.6 GiB of 9.7 GiB. Only a different host fixes both the CPU and the memory limit (option D: a cloud host).

Out-of-phase work, approved by Juank on 2026-12-15. Branches are `infra/gke-<topic>`.

Read before writing it: `docs/architecture.md`, ADRs 0001, 0003, 0005, 0006, 0012, 0013, 0015, 0016, 0018, and the lessons of every area it touches: infra 0012 and 0013; secrets 0005 and 0006; gitops 0007, 0008, 0011 and 0030; github 0019; portal 0021, 0023 and 0024; local-env 0029 and 0033; scripts 0001–0004. The phase 2 plan's D6 (webhook relay) and §12 (LiteLLM findings) were also read.

## 1. Shape of the change

```
 make infra-up ENV=staging      (Terraform, infra/gke/)          make up ENV=staging (unchanged path)
 ┌──────────────────────────────────────────────┐            ┌──────────────────────────────────┐
 │ foundation: state bucket, KMS key, backup    │            │ bootstrap.sh → Argo CD → apps/   │
 │   bucket, budget, Workload Identity grants   │  contract  │ with clusters/staging/values.yaml│
 │ cluster: VPC, zonal GKE Standard (no DPv2),  │ ─────────▶ │ + clusters/staging/overrides/*   │
 │   Spot node pools, static IP, our own Cilium │ ~/.kruzer/ │                                  │
 └──────────────────────────────────────────────┘  staging/  └──────────────────────────────────┘
```

The design of the platform does not change. Only four things are new, and they are generic: TLS (cert-manager), DNS records (external-dns), a private network for the UIs (Tailscale) and Postgres backups to object storage (CloudNativePG's Barman Cloud plugin, which needs cert-manager). Each is a component with an `enabled` toggle, off on `local`, where there is no object storage yet.

PRs (few and large; risk tier in brackets):

| # | Repo | Branch | Tasks | Tier |
|---|---|---|---|---|
| 1 | kruzer-platform | `infra/gke-migration` | spec, plan, tasks (this PR) | high (plan) |
| 2 | kruzer-platform | `infra/gke-cluster` | T1 spike, T2 Terraform, T3 Cilium + contract + make targets | high (`infra/`) |
| 3 | kruzer-platform | `infra/gke-platform` | T4 overlay, ingress, TLS, DNS, Tailscale; T5 OpenBao KMS + resync; T6 Prometheus + capacity dashboard; T7 `make up`/`verify` green on GKE | high (`clusters/`, `platform/openbao`) |
| 4 | kruzer-portal | `infra/gke-overlay` | T8 the Go template's `staging` overlay and bump | Juank merges (template) |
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

**Checked first, in T1 (a throwaway cluster)**: Cilium 1.20 on GKE 1.36 with amd64 (E2) nodes and COS, the combination the Cilium docs describe. Then the sandbox policy as it is: `go mod download` works, a host not on the list fails, and the Anthropic API is unreachable (criterion 4). **If T1 fails**: Dataplane V2 with `FQDNNetworkPolicy` goes back to Juank, because it changes phase 2's policies.

## 3. Machine type, architecture, region and cost

Amended on 2026-12-15 (Juank): **amd64, and the cheapest Spot combination that fits the measured load**, not the spec's 32 GiB guess. The first version of this section proposed arm64 `c4a-standard-4` nodes. It is replaced by what follows.

### What has to fit

**Memory** (GiB of use, the numbers Juank gave, from the decision doc and phase 2's plan §12):

| Item | GiB | Source |
|---|---|---|
| At rest on the Mac | 6.3 | Measured (decision doc). It includes RKE2's control plane and etcd, which GKE runs off the nodes: kept as margin |
| The rest of phase 2 | 3.3 | Phase 2 plan §12. That estimate already holds two sandboxes (runtime ~0.25 + 2 × 1.5), so the next row double-counts them on purpose |
| Headroom for 2 sandboxes | 3.0 | 2 × 1.5 GiB, the sandbox limit (phase 2 D9) |
| Staging-only components | 1.4 | cert-manager, external-dns, the Tailscale operator and proxy, the Barman plugin (~0.4, estimate); Prometheus with 7 days instead of 1 (+~1.0, §8) |
| GKE system pods and our Cilium agent | ~0.5 per node | Estimate (kube-proxy, kube-dns, konnectivity, metrics-server, the PD CSI driver, system logging). T1 measures it |
| **Total, 2 nodes** | **~15.0** | Fits when it is at most ~80% of the allocatable memory: **≥ ~19 GiB** |

**CPU** is scheduled by requests, and the sandboxes request a whole CPU each, so it binds before memory. Requests measured on the local cluster on 2026-12-15 (read only, `kubectl get pods -A`): **0.90 CPU and 3.45 GiB** in the platform namespaces, without kube-system. Add ~0.1 for the rest of phase 2 (runtime, its Postgres), ~0.2 for the staging-only components, **2.0 for two sandboxes** and ~0.5 per node for GKE's system pods and Cilium (estimate). **Total: ~4.2 CPU** on 2 nodes. A sandbox also needs one node with a whole CPU free.

**Per-node overhead** (GKE's reservation for node pools created on 1.36, from [About GKE node sizing](https://docs.cloud.google.com/kubernetes-engine/docs/concepts/plan-node-sizes); on 1.37+ it can only be lower): memory 25% of the first 4 GiB, 20% of the next 4, 10% of the next 8, 6% of the next 112, plus 100 MiB for eviction. CPU 6% of the first core, 1% of the next, 0.5% of the next 2, 0.25% above 4. So a 16 GiB node has 13.3 GiB allocatable, an 8 GiB one 6.1, a 32 GiB one 28.3; a 2-vCPU node 1.93 vCPU, a 4-vCPU one 3.92. T1 reads the real values from `kubectl describe node`.

### Spot combinations (us-west4, USD per hour)

Amended on 2026-12-22 (Juank: the cheapest region, since `staging` is not production). Prices are **Google's own**, read from the Cloud Billing Catalog API on 2026-12-22 (Compute Engine SKUs, USD): in `us-west4` (Las Vegas) E2 Spot is $0.00337 per vCPU-hour and $0.000454 per GiB-hour, ~14% of on-demand. The first version used São Paulo with third-party prices; the catalog's São Paulo price is $0.00753 and $0.001009, 2.2× more. E2 prices are linear in vCPU and GiB, so the ranking of the rows holds in any region; Spot prices change over time, so §17 records the price at T2.

Cheapest regions for the pick below (1 × `e2-standard-4` + 1 × `e2-standard-2`, Spot, $/h): `us-west4` 0.0311, `europe-west10` 0.0492, `northamerica-northeast2` 0.0504, `southamerica-east1` 0.0694; `us-central1` and `us-east1` 0.1206. 43 regions offer E2 Spot.

| Nodes (all Spot) | USD/h | Allocatable vCPU | Allocatable GiB | CPU (~4.2 requested) | Memory (~15 GiB) | Verdict |
|---|---|---|---|---|---|---|
| 2 × e2-highmem-2 (2 / 16) | 0.0280 | 3.86 | 26.6 | ✘ over 100% | 56% | Does not fit: CPU |
| 1 × e2-highmem-4 (4 / 32) | 0.0280 | 3.92 | 28.3 | 94% (one node's system pods) | 51% | Does not fit: no CPU headroom, and one node, so a Spot reclaim takes everything |
| 3 × e2-standard-2 (2 / 8) | 0.0311 | 5.79 | 18.3 | 81% (with a third node's system pods) | 85% | Does not fit: memory, and a sandbox's whole CPU barely fits on a 1.93-vCPU node |
| **1 × e2-standard-4 + 1 × e2-standard-2** | **0.0311** | **5.85** | **19.4** | **72%** | **77%** | **Cheapest that fits** (memory under the 80% line) |
| 2 × e2-standard-2 + 1 × e2-highmem-2 | 0.0347 | 5.79 | 25.5 | 81% | 61% | Fits tightly; three nodes, dearer than the pick |
| 1 × e2-standard-4 + 1 × e2-highmem-2 | 0.0347 | 5.85 | 26.6 | 72% | 56% | Fits with more memory headroom: the first fallback (+$2.7/month always on) |
| 1 × e2-standard-8 (8 / 32) | 0.0415 | 7.91 | 28.3 | 47% | 51% | Fits; one node, so a Spot reclaim takes everything |
| 2 × e2-standard-4 (4 / 16) | 0.0415 | 7.84 | 26.6 | 54% | 56% | Fits with the most CPU; +$7.6/month always on |

AMD machines (N2D, T2D) were 1.8–2.2× the price of the same E2 shapes in the first version's table, and are not repriced.

### Decision proposed (D2)

**1 × `e2-standard-4` + 1 × `e2-standard-2`, Spot, amd64, in one zone of `us-west4`**: two node pools (one machine type per pool), both with the Cilium taint. Memory at ~77% of the allocatable is close to the 80% line, but the estimate is conservative: the control plane's share of the Mac's 6.3 GiB and the double-counted sandboxes (3 GiB) are inside it.

- **amd64**: the platform's and the portal's images are built for amd64 and arm64 already; the upstream charts' images are multi-arch. T1 checks that every image running on `local` has an amd64 manifest. ADR 0022 records that "arm64 everywhere" no longer holds.
- **Two nodes, not one**: a Spot reclaim takes part of the cluster, not all of it, and Cilium's operator gets its two replicas (lesson 0013). If the `e2-standard-4` node is reclaimed, the cluster runs degraded (1.93 vCPU and 6.1 GiB, sandboxes Pending) until GKE recreates it, usually in minutes.
- **The measured fallbacks** (one line in `clusters/staging/infra.yaml` each): if T7 measures memory requests or use above 80% of the allocatable, the `small` pool becomes an `e2-highmem-2` (+$0.0036/h, ~$2.7/month always on). If CPU requests go above ~85%, or a sandbox stays Pending for CPU, it becomes an `e2-standard-4` (+$0.0104/h).
- **Not chosen, cheaper**: 2 × `e2-highmem-2` ($0.0280/h, −10%) would fit if a sandbox requested 0.5 CPU instead of 1. That changes phase 2's D9, so it is left to phase 2 to decide.
- **E2's vCPUs are hyperthreads** under dynamic resource management, but there is no nested hypervisor like the qemu one that caused the decision doc's restart loop.
- **`us-west4` (Las Vegas)**, amended on 2026-12-22: the cheapest E2 Spot region, at less than half São Paulo's price. The cost is latency from Buenos Aires: ~180 ms (an estimate, not measured), against ~35 ms for São Paulo. It is felt only in the UIs and `kubectl`; the agents call GitHub and Anthropic, both in the US. It is a smaller region than us-central1, so its Spot pool may be shallower and reclaims more frequent: T1 records what it sees, and the risks (§15) say what then. São Paulo (`southamerica-east1`) is the fallback, one line in `clusters/staging/infra.yaml`.
- **Disks**: E2 takes Persistent Disk, so GKE's default `standard-rwo` StorageClass (pd-balanced, `WaitForFirstConsumer`, expansion allowed) is used as it is. pd-balanced's minimum size is 10 GiB, so a smaller PVC is billed as 10 GiB (T1 confirms).

Other costs: the GKE management fee is $0.10/h, and the free tier credit of **$74.40/month per billing account covers one zonal cluster**, so the control plane is free. Other prices, all from Google's pages:

- Regional forwarding rule (the public load balancer): $0.025/h, about $18/month, also while the nodes are at zero.
- External IP on a Spot VM: $0.0025/h.
- pd-balanced disk: $0.11 per GB-month in `us-west4` (catalog).
- Cloud KMS: $0.06 per key version per month.
- GCS: cents for a few GB of backups.

### How long the USD 300 credit lasts

The free trial credit expires **90 days after signup**, whatever is left. "Scheduled" means the nodes run ~260 h/month (12 h × 5 days) and sleep the rest (§9). Fixed costs are the forwarding rule ($18), ~110 GiB of disks ($12: 2 × 30 GiB boot, plus Prometheus, OpenBao and three Postgres volumes at pd-balanced's 10 GiB minimum), the nodes' external IPs ($3.7 always on, $1.3 scheduled), and KMS, GCS and egress (~$3).

| | Nodes / month | Fixed / month | Total / month | USD 300 lasts |
|---|---|---|---|---|
| **e2-standard-4 + e2-standard-2, always on (730 h)** | $23 | $37 | **~$60** | **the whole 90 days** (~$180 used) |
| **e2-standard-4 + e2-standard-2, scheduled (260 h)** | $8 | $35 | **~$43** | the whole 90 days (~$129 used) |
| e2-standard-4 + e2-highmem-2 (first fallback), always on / scheduled | $25 / $9 | $37 / $35 | ~$62 / ~$44 | the whole 90 days |
| 2 × e2-standard-4, always on / scheduled | $30 / $11 | $37 / $35 | ~$67 / ~$45 | the whole 90 days |

After the credit, it is Juank's money: **~$43/month scheduled, ~$60 always on**. The fixed part (mostly the forwarding rule and the disks) is now most of the bill. The budget alert (§9) is the guard. The free trial caps running vCPUs at 8 and refuses quota increases (to confirm at S1). The nodes have 6 vCPUs, but a surge upgrade adds up to 4 more, so S1 upgrades the billing account to paid at once: that removes both limits, and **the remaining credit is kept** until it expires.

## 4. Infra layer: `infra/gke/` (Terraform)

Two Terraform root modules, with state in a GCS bucket:

**Why Terraform (D13, amended on 2026-12-21)**: it is the industry standard, with the most documentation, examples and modules, and it is free to use for our own infrastructure. Since 1.6 its licence is the BSL 1.1, which is not open source: an accepted exception to "open source and self-hosted first", because it only restricts offering a product that competes with HashiCorp and Kruzer is not a commercial product. The state stays in our own GCS bucket; HCP Terraform (HashiCorp's paid service) is not used. Leaving is cheap while we use no Terraform-only feature: OpenTofu, its MPL 2.0 fork, reads the same HCL and providers. The binary comes from HashiCorp's Homebrew tap (`hashicorp/tap/terraform`) and, in CI, `hashicorp/setup-terraform` pinned by full commit SHA (like every action in the repo), installing the Terraform version in `required_version`. `required_version` is an exact version (`= x.y.z`), so a Mac whose Homebrew installed a newer one fails `terraform init` instead of drifting; upgrading Terraform is a PR that changes it.

- **`infra/gke/foundation/`**: things that outlive any cluster.
  - The KMS key ring and key (`openbao-unseal`).
  - The backup bucket (`<project>-kruzer-backups`: versioning, uniform access, public access prevention, a lifecycle rule deleting objects after 30 days).
  - The billing budget with alerts at 50%, 90% and 100%, and on the forecast.
  - The enabled APIs.
  - The key ring's name carries a generation (`kms.generation` in `clusters/staging/infra.yaml`, for example `kruzer-g1`). After `infra-destroy` the old ring cannot be reused (below), so the next `infra-up` needs the generation bumped; `up.sh` says so if it finds the old ring with no enabled key version.
- **`infra/gke/cluster/`**:
  - VPC and subnet.
  - The zonal GKE Standard cluster. Release channel `regular`, Kubernetes 1.36 pinned as the minimum. No Dataplane V2, Workload Identity on. Cloud Logging for system components only. Managed Prometheus off: ours runs in the cluster.
  - Two Spot node pools, `general` (1 × `e2-standard-4`) and `small` (1 × `e2-standard-2`), from a list in `clusters/staging/infra.yaml` (§3): pd-balanced 30 GiB boot disks, the Cilium taint, `max_surge=1`. `node_count` is in `ignore_changes`, so `make sleep` does not fight Terraform.
  - The reserved static IP for the public load balancer.
  - The **Workload Identity grants** (§7). They are created after the cluster: the project's pool (`<project>.svc.id.goog`) only exists once the first cluster with Workload Identity exists, so on a fresh project grants made before it can be refused. They are recreated with every cluster.
  - A **maintenance exclusion with scope "no minor upgrades"**, until the end of 1.36's support. The `regular` channel would otherwise move Kubernetes to 1.37 under a pinned Cilium. Patch versions still arrive on their own. A minor upgrade is a PR that changes `kubernetesVersion` in `clusters/staging/infra.yaml`, after checking Cilium's compatibility matrix.

**Why two modules (D3, a deviation from spec criterion 1)**: criterion 1 says `make infra-down ENV=staging` destroys the KMS key and the bucket too. But **GCP never deletes a KMS key or key ring**: it only destroys key versions, and a new `infra-up` with the same name fails. And destroying the backup bucket with the cluster would destroy the backups the migration runbook needs. So:

- `make infra-down ENV=staging` destroys the cluster module: cluster, nodes, disks, VPC, IP and Workload Identity grants.
- `make infra-destroy ENV=staging CONFIRM=staging` also destroys the foundation module: it empties and deletes the bucket, deletes the budget, and schedules the KMS key version for destruction (it disappears after 30 days). The empty key ring stays forever, at no cost, hence the generation in its name. T2 runs this whole cycle once, before any data exists, so criterion 1 is tested for real.

**The state bucket** (`<project>-kruzer-tfstate`, versioned, public access prevention) is created by `infra/gke/up.sh` with `gcloud storage buckets create` when it is missing: it must exist before `terraform init`. It is never destroyed by a make target, because it holds the state.

**Cluster API access (D4)**: the cluster's IP-based endpoint is disabled and its DNS-based endpoint is enabled (`control_plane_endpoints_config`: `ip_endpoints_config.enabled = false`, `dns_endpoint_config.allow_external_traffic = true`). `kubectl` uses GKE's **DNS-based endpoint**: access is decided by IAM (Juank's Google account), not by his home IP, which changes. The kubeconfig in the contract is written by `gcloud container clusters get-credentials --dns-endpoint`. It holds no static credential: an exec plugin, `gke-gcloud-auth-plugin`, asks gcloud for a short-lived token. 

**Nodes**: public nodes with an ephemeral external IP each (they pull from GHCR and call GitHub and Anthropic). No NAT is needed, and the IPs are in the cost table. Inbound, the VPC only has GKE's own firewall rules (control plane to nodes, and the load balancer's health checks and source ranges); there is no rule open to `0.0.0.0/0`. T1 (d) checks that disabling the IP endpoint does not require private nodes. If it does, the nodes become private behind Cloud NAT: about $2/month for two VMs, plus $0.045 per GiB processed, mostly image pulls.

**Provider-specific steps live in `infra/<provider>/`** (criterion 3), and the Makefile only dispatches:
- `make sleep` and `make wake` run `infra/<provider>/sleep.sh` and `wake.sh`. `rke2-local` maps them to `multipass stop` and `multipass start`.
- `infra/<provider>/tools` lists the provider's tools: `multipass` for `rke2-local`, and `gcloud`, `gke-gcloud-auth-plugin` and `terraform` for `gke`. `check-tools` reads it, so the common list loses `multipass`.
- `make verify` runs `infra/<provider>/verify.sh` at the end, if it exists. The checks that need `gcloud` live there: the load balancer's source ranges against `api.github.com/meta`, the backup bucket and the budget.

The platform checks that need no cloud API (HTTPS, redirects, 404 on the public IP, PVCs, dashboards) stay in `scripts/verify.sh`, keyed by the contract (`tls`) and by the components that are enabled.

**Configuration in one place**: `clusters/staging/infra.yaml` holds `provider: gke` and the project ID, region, zone, the node pools (name, machine type, node count), Kubernetes minor version and Cilium chart version. A project ID is not a secret. The **billing account ID** is personal account data: it stays in `~/.kruzer/staging/billing-account`, written once at S1, and is never committed. Terraform reads it as a `sensitive` variable, so `plan` and `apply` do not print it, and no Verify line prints it either. The Google provider sets `user_project_override = true` and `billing_project = <project>`, because the Billing Budgets API refuses user credentials without a quota project (S1.5).

**The contract** (ADR 0001) stays the same, with one new key: `~/.kruzer/staging/kubeconfig`, plus `cluster.yaml` with `provider: gke`, `env: staging`, `domain: staging.<domain>`, `ingressIP: ""` and **`tls: true`**. Scripts read `tls` to choose `https://` (`local` has no key, which means false). ADR 0001 gets an update for the new key.

## 5. Platform overlay `clusters/staging/`

- **`values.yaml`**: `env: staging`, `cluster.name: kruzer-gke`, the same components and versions as `local`, with these changes:
  - `localPath` off.
  - `certManager`, `externalDns`, `tailscale` and `cnpgBarmanPlugin` on. The plugin's certificates come from cert-manager, as its docs require; on `local` both stay off.
  - Its own `oauthClientId`: a new OAuth App, "Kruzer Portal (staging)", with a stable callback.
- **No `manifests/` folder and no `cluster-extras` app** (amended): their only content was a Hyperdisk StorageClass for C4A nodes. On E2 nodes GKE's default `standard-rwo` works as it is.
- **`overrides/`**:
  - `traefik.yaml` (§6).
  - `openbao.yaml` (§7).
  - `monitoring.yaml` (§8).
  - `secret-stores.yaml`: the same as local.
  - `backstage.yaml`: none needed, because HTTPS keeps Backstage's default CSP (lesson 0021).
- **The portability lint** gains GKE patterns (`networking.gke.io`, `cloud.google.com`, `gke-`, `standard-rwo`). They fail if found in `apps/`, `bootstrap/`, `platform/` or another environment's overlay. Allowed in `infra/gke/` and `clusters/staging/` only (criterion 3). It is seen failing once (lesson 0017).
- **No Mac workarounds** (amended): `clusters/staging/` starts from the shared base, never from `clusters/local/`. Phase 2's capacity option A (PR #45: longer leader-election leases, no snapshot-controller, 60 s scraping) lives only in `infra/rke2-local/` and `clusters/local/overrides/` (checked on 2026-12-15). Its one change in the base, LiteLLM's ServiceMonitor, drops a hardcoded `interval: 30s` to follow Prometheus's global interval, which is 30 s in the base. So staging scrapes LiteLLM every 30 s, as before. T4 checks that no staging file carries those settings.

## 6. Domain, DNS, TLS and exposure

**Domain**: Juank buys one on Cloudflare (S2). The `staging` environment lives under `staging.<domain>`: `argocd.staging.<domain>`, `portal.staging.<domain>`, and so on. `local` keeps nip.io.

**Exposure (D5)**: what is public and what is not.

| Host | Reachable from | Why |
|---|---|---|
| `hooks.staging.<domain>` (only the GitHub webhook path of `kruzer-agent-runtime`) | The internet, port 443 only, with the load balancer's source ranges limited to GitHub's IPv4 `hooks` CIDRs (`api.github.com/meta`; the cluster is IPv4 only, so its IPv6 ranges are left out) | GitHub's servers must POST to it. The runtime also checks `X-Hub-Signature-256` |
| Every UI: portal, Argo CD, Grafana, Prometheus, Alertmanager, OpenBao | **Only the tailnet** (Juank's devices on Tailscale), and each keeps its own login | They are operator UIs. Prometheus and Alertmanager have no login at all |
| Platform MCP (`portal.staging.<domain>/api/mcp-actions/v1`) | The tailnet (Claude Code on Juank's Mac) and the cluster | Same as the portal |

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
- **TLS**: **cert-manager** with a Let's Encrypt `ClusterIssuer` using DNS-01 through Cloudflare. DNS-01 works without public reachability, which the tailnet-only hosts need. It issues one wildcard certificate, `*.staging.<domain>`, as Traefik's default `TLSStore` certificate, so the Ingresses need no `tls:` section. HTTP only redirects. HSTS comes from a Traefik middleware.
- **DNS records**: managed from the repo by **external-dns** with the Cloudflare provider, scoped to `staging.<domain>` (`--domain-filter`, owner ID `kruzer-gke`, policy `sync`). It publishes `*.staging.<domain>` → the Traefik Service's tailnet IP, and `hooks.staging.<domain>` → the public static IP. The records follow the cluster, so a cloud move is a DNS change made by the new cluster. Records are DNS-only: Cloudflare's proxy cannot reach a tailnet IP.
  - T1 checks that external-dns reads the tailnet IP from the Tailscale Service's status. Fallback: two records in `infra/gke/cluster` with Terraform's Cloudflare provider.
  - One Cloudflare API token, limited to Zone:DNS:Edit on that one zone (S2), serves cert-manager and external-dns. It is in OpenBao (`platform/cert-manager/cloudflare`, `platform/external-dns/cloudflare`).
- **New provided secrets** (`PROVIDED_SECRETS`): `cloudflare-api-token`, `tailscale-oauth-client-id`, `tailscale-oauth-client-secret`, and the staging OAuth App's secret. `github-oauth-client-secret` is per environment, so it becomes `github-oauth-client-secret-<env>`.
  - The other provided values (Anthropic key, GitHub App keys, Slack, ghcr token) are re-seeded from `~/.kruzer/secrets/` as today.

**The review-pr webhook (answer to the spec's open question)**: phase 2's D6 (smee.io, plus a reconciliation loop) stays for `local`. On `staging`, the `kruzer-agents` App's webhook URL becomes `https://hooks.staging.<domain>/github/webhook`. The runtime then has no smee client, and the reconciliation loop stays because events can still be lost (lesson 0016).
- The runtime does not exist yet: T14 of phase 2 builds the relay and the ingress, chosen per environment by a value.
- This plan ships the `webhooks` entrypoint, the public IP and the DNS record ready. The App's webhook URL is switched when T14 lands. Until then the App keeps the smee URL.
- A GitHub App has one webhook URL. When `staging` is the dev environment, `local` relies on the reconciliation loop only.

## 7. Secrets, OpenBao and Workload Identity

- **OpenBao auto-unseal**: the `listener` and `storage` stanzas stay in `platform/openbao/values.yaml` only. `clusters/staging/overrides/openbao.yaml` adds just `seal "gcpckms" { project, region, key_ring, crypto_key }`. The chart (a fork of vault-helm) accepts `server.standalone.config` as a map, and Helm deep-merges maps across values files. The common config moves from a string to a map, which T1 (e) checks. If the chart only takes a string, the override repeats the config, and a `make lint` check renders both environments and fails unless staging's config equals local's plus the `seal` stanza.
- `scripts/openbao-init.sh` detects the seal type: with auto-unseal it initializes with `-recovery-shares=1 -recovery-threshold=1`. The recovery key and root token go to `~/.kruzer/staging/openbao-init.json`, and `unseal` does nothing.
- **ESO resync is forced, not waited for (lesson 0005)**: with auto-unseal no script runs after a pod or node restart, so the forced resync moves into the cluster.
  - A `secrets-resync` CronJob in `external-secrets`, every 2 min. If OpenBao is unsealed and any `ExternalSecret` is not `Ready`, it annotates them with `force-sync`, as `openbao-init.sh` does today.
  - Pinned `kubectl` image, with RBAC limited to get/list/patch on `externalsecrets` and the OpenBao health endpoint. It is generic, so it runs on `local` too and also covers a VM restart.
- **Workload Identity (no static cloud keys)**: GKE's Workload Identity Federation lets an IAM role be granted to a Kubernetes ServiceAccount directly (`principal://iam.googleapis.com/projects/<number>/locations/global/workloadIdentityPools/<project>.svc.id.goog/subject/ns/<ns>/sa/<sa>`), with no Google service account.
  - `openbao/openbao` gets `roles/cloudkms.cryptoKeyEncrypterDecrypter` and `roles/cloudkms.viewer` on the one key.
  - The ServiceAccount of each CloudNativePG cluster (`litellm/litellm-db`, `backstage/portal-db`, and the runtime's later) gets `roles/storage.objectUser` on the backup bucket only.
  - The grants are in `infra/gke/cluster`, created after the cluster, because the pool only exists once a cluster with Workload Identity exists (§4).
- Unchanged: OpenBao stays the secrets backend (no GCP Secret Manager), with the same stores, paths and isolation (ADR 0006).

## 8. Monitoring: persistence and the capacity dashboard

- **Prometheus on GKE** (`clusters/staging/overrides/monitoring.yaml`): a 10 Gi PVC (the default `standard-rwo`), `retention: 7d` and `retentionSize: 8GB`. The size cap stops it filling the volume: the oldest blocks go first. The memory limit is raised to 2 Gi, because 7 days of head and compaction need more than 1d. T6 measures it and lowers it if it can. `local` keeps 1d without a volume.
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
- `make verify` checks that the dashboard is listed by Grafana's API, and that Prometheus has a bound PVC and the 7d retention flag on `staging`.

## 9. Spot, sleep and cost guards

- **Spot reclaim**: GKE gives Spot nodes ~30 s of graceful shutdown, then the managed instance group recreates the node. The PVCs are zonal disks in the cluster's only zone, so they reattach to the new node.
  - Single-instance Postgres (CNPG) and OpenBao restart there with their data. OpenBao auto-unseals, and the resync CronJob catches ESO up.
  - An agent run on the lost node fails and is retried by the runtime, as phase 2 plans.
  - T11 simulates it with `gcloud compute instances delete` of one node, then `make verify`, and the Postgres data is checked (criterion 7).
- **Sleep (criterion 11)**:
  - `make sleep ENV=staging` resizes both node pools to 0. The control plane is free. The boot disks go with the nodes; the PVC disks (~50 GiB billed), the forwarding rule and the bucket keep costing ~$25/month. The table in §3 counts boot disks as fixed, so its scheduled rows are ~$4 high.
  - Draining must not hang: a single-instance CloudNativePG cluster creates a PodDisruptionBudget for its primary by default, which blocks the drain on `make sleep` and on surge upgrades (GKE waits up to an hour). On `staging`, the Postgres clusters set `enablePDB: false`: a short Postgres outage while the nodes go is expected in a dev environment.
  - `make wake ENV=staging` brings each pool back to its `node_count` and waits for `make verify`'s first checks.
  - **No automatic schedule in this plan**: the budget alert is the guard. A nightly sleep with Cloud Scheduler is easy to add later if Juank forgets to sleep it.
- **Budget**: a monthly budget on the billing account, with emails at 50%, 90% and 100% of actual spend and 100% of forecast. **USD 70/month**, set by Juank on 2026-12-22 (was a proposed USD 100). By §3's numbers (~$43 scheduled, ~$60 always on), the 50% alert ($35) fires every month; the 90% ($63), 100% and forecast alerts fire only when the cost goes past the always-on estimate (a Spot price rise, a bigger fallback node, egress). The budget **excludes only the promotional credit** (the USD 300): by default it counts cost after every credit, which is ~$0 while the USD 300 last, so no alert would fire in the first 90 days. `EXCLUDE_ALL_CREDITS` is not the setting: it would also drop GKE's free tier credit, count the ~$73/month management fee and fire the 100% alert every month. So `credit_types_treatment = "INCLUDE_SPECIFIED_CREDITS"` with `credit_types` = every type but `PROMOTION` (`FREE_TIER` at least). T2 checks in the billing report which types the GKE credit and the trial credit show up as. A budget alerts; it does not stop anything.

## 10. Services on GKE (cross-repo: kruzer-portal)

The `services` ApplicationSet deploys `deploy/overlays/<env>`, and the Go template only generates `local`. Its CI bumps only `deploy/overlays/local`. So on `staging`, `make verify-e2e` would create a service that is never deployed. **PR 4 (kruzer-portal)**:

- The template generates `deploy/overlays/staging` too.
- The CI's bump PR sets the same tag in the `local` and `staging` overlays (both run work in progress; `prod` will get its own promotion), and `check-bump.sh` accepts exactly those files.

Service repos created before this get the overlay by hand, through a normal agent or Juank PR; today only test services exist, and they are archived. **`kruzer-agent-runtime` is the exception** (amended on 2026-12-22): phase 2's T9 created it from the template before PR 4, so it has only `deploy/overlays/local`, and its CI (`.github/workflows/ci.yml`), `scripts/check-bump.sh` and `scripts/risk-check.sh` name that one overlay. T8 gives it the `staging` overlay and the same two-overlay bump, through its own PR (Juank merges, phase 2 D12); without it, Argo CD has nothing to deploy for the runtime on `staging`.

## 11. Data, backups and the runbook

- **CloudNativePG backups to GCS from day one** (spec §4), through the **Barman Cloud plugin** (`ObjectStore` CRD), a new component (`cnpgBarmanPlugin`, pinned, `staging` only, certificates from cert-manager). CloudNativePG deprecates its in-tree `barmanObjectStore`; T1 checks what operator 1.30.2 still supports.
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
  - "Dev environment on GKE" (the decision doc's numbers; supersedes ADR 0001's "RKE2 locally" as the only host). The environment itself is already recorded by ADR 0022 (this amendment).
  - "Exposure: UIs on the tailnet, only webhooks public".
  - "TLS and DNS: cert-manager and external-dns on Cloudflare".
  - Updates to ADR 0001 (the `tls` key, two providers; its "arm64 everywhere" already has an update pointing to ADR 0022) and ADR 0003 (our own Cilium on GKE).
  - **ADR 0013 is superseded by ADR 0022**, written in the amendment PR (D12): `local`, `staging` on GKE (also the main dev environment until `local` gets a lightweight profile), `prod` later. ADR 0014's "central stack on AWS" is marked open until `prod` exists.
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
    CF["Cloudflare DNS: staging.&lt;domain&gt;"]
    TS["Tailscale control plane"]
    LLM["Anthropic API"]
    SL["Slack"]
  end
  subgraph GCP["GCP project (infra/gke)"]
    LB["Public LB, static IP:<br/>443, GitHub hook ranges only"]
    KMS[("Cloud KMS: OpenBao unseal key")]
    GCS[("GCS: CNPG backups")]
    TF[("GCS: Terraform state")]
    subgraph GKE["GKE zonal: kruzer-gke, env=staging (2 Spot E2 nodes, our own Cilium)"]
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
      PG[("Postgres (CNPG), on Persistent Disk")]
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
4. Install the tools on the Mac: `brew install --cask gcloud-cli`, `gcloud components install gke-gcloud-auth-plugin`, `brew install hashicorp/tap/terraform`.
5. `gcloud auth login` and `gcloud auth application-default login` (Terraform uses the second). `gcloud config set project <project-id>` and `gcloud auth application-default set-quota-project <project-id>` (the Billing Budgets API needs it).
6. Write the billing account ID (Billing → Overview, format `XXXXXX-XXXXXX-XXXXXX`) to the file `~/.kruzer/staging/billing-account`, mode 600: `mkdir -p ~/.kruzer/staging && chmod 700 ~/.kruzer/staging`, then paste it with an editor.
7. Check the CPU quota in `us-west4`: IAM & Admin → Quotas, filter "CPUs" (E2 counts against it; also "Preemptible CPUs" if the project shows one). It needs at least 10: 6 plus 4 for an upgrade surge. If it is lower, request an increase there; it is usually approved in minutes.
8. Confirm the prices in https://cloud.google.com/products/calculator: Compute Engine, `e2-standard-4` and `e2-standard-2` (and `e2-highmem-2`, the fallback), Spot, `us-west4`. Write the numbers in the PR if they differ from §3 (read from Google's catalog on 2026-12-22).
9. Budget: USD 70/month (D9), excluding only the promotional credit (§9); T2 creates it.

**S2 — Domain and Cloudflare** (~20 min, plus DNS propagation)

1. Create a Cloudflare account (free plan) at https://dash.cloudflare.com/sign-up.
2. Domain Registration → Register Domains, and buy the domain (Cloudflare sells at cost, ~$10/year for a `.com`). It is added as a zone with Cloudflare DNS automatically.
3. Create the API token: My Profile → API Tokens → Create Token → "Edit zone DNS" template. Permissions: Zone · DNS · Edit. Zone resources: Include · Specific zone · `<domain>`. Optionally, client IP filtering: none, because the cluster's egress IP changes. Create it and **keep the page open**.
4. Once the cluster exists (T7), run `make secret-load ENV=staging NAME=cloudflare-api-token` and paste the token at the hidden prompt. Without `ENV=staging` the value goes to the local OpenBao (the Makefile's default). Close the page; the token is never shown again.
5. Write the domain in the PR (it is not a secret); T4 puts it in `clusters/staging/values.yaml`.

**S3 — Tailscale** (~10 min)

1. Sign up at https://login.tailscale.com/start (Personal plan, free) and install Tailscale on the Mac (`brew install --cask tailscale`) and the phone, if wanted.
2. Access controls: add the tags the operator needs. The operator's guide gives the exact policy snippet; T4 puts it in `docs/operations.md`: `tag:k8s-operator` owned by you, and `tag:k8s` owned by `tag:k8s-operator`.
3. Settings → OAuth clients → Generate: scopes `Devices Core` and `Auth Keys` (write), tag `tag:k8s-operator`. T1 (g) uses the client on the throwaway cluster. Keep the page open until T7, then run `make secret-load ENV=staging NAME=tailscale-oauth-client-id` and `make secret-load ENV=staging NAME=tailscale-oauth-client-secret`.

**S4 — GitHub OAuth App for the portal on GKE** (~5 min, after the domain exists)

1. github.com/organizations/kruzer-platform → Settings → Developer settings → OAuth Apps → New: name "Kruzer Portal (staging)", homepage `https://portal.staging.<domain>`, callback `https://portal.staging.<domain>/api/auth/github/handler/frame`.
2. The client ID goes in the PR (public). Generate a client secret, then `make secret-load ENV=staging NAME=github-oauth-client-secret-staging`.

## 14. Verification

Every task has a **Verify** line for `qa`, and each new check is seen failing once (lesson 0017). `make verify` on `staging` runs the same checks as `local`, plus:

- HTTPS with a valid Let's Encrypt certificate on every UI, and `http://` redirects.
- A UI host sent to the public IP gets 404.
- The public load balancer only accepts 443.
- Prometheus has its PVC and 7d.
- The capacity dashboard exists.
- The last CNPG backup is less than 26 h old.
- The `secrets-resync` CronJob's last run succeeded.

- The sandbox FQDN policy, at runtime: from a pod in `agent-runs`, an allowed host answers, and `example.com` and `api.anthropic.com` fail (criterion 4 on the real cluster, not only on T1's).

`make verify-e2e` must pass on `staging` once PR 4 is merged.

## 15. Risks

- **An image has no amd64 build** → T1 lists every image running on `local` and checks its manifest; a missing one is built multi-arch before PR 3.
- **The estimates in §3 are low** (GKE's system pods, the staging-only components) → T1 measures allocatable and system requests, T7 the whole cluster; the fallbacks are an `e2-highmem-2` for memory (+$2.7/month always on) or a second `e2-standard-4` for CPU (+$7.6/month) (§3).
- **E2 Spot capacity in `us-west4` dries up, or its price rises** (nodes not recreated, or the bill off §3) → move to São Paulo (`southamerica-east1`, the fallback region of §3: closer to Buenos Aires, one line in `clusters/staging/infra.yaml`), or allow on-demand; Juank decides if it happens (`e2-standard-4` on-demand is $0.1509/h against $0.0207 Spot in `us-west4`). The budget alert catches a price rise.
- **The credit runs out early if the cluster is left on** → the budget alert, and `make sleep`.
- **Tailscale outage** → the UIs are unreachable, but the platform keeps running. Emergency access: `kubectl port-forward` through the DNS endpoint.
- **GitHub changes its hook IP ranges** → `make verify` compares the load balancer's source ranges with `api.github.com/meta` and fails if they differ.
- **Secrets in OpenBao on a provider's machine** (decision doc, option D) → the disks are encrypted by Google, the unseal key is in KMS with access only from the OpenBao ServiceAccount, and no UI is public.

## 16. Decisions Juank confirms before approving

| # | Decision | Proposed |
|---|---|---|
| D1 | CNI | Our own Cilium, no Dataplane V2 (§2) |
| D2 | Nodes, architecture, region | Amended: 1 × `e2-standard-4` + 1 × `e2-standard-2` Spot, amd64, `us-west4` (amended on 2026-12-22, was `southamerica-east1`: the cheapest E2 Spot region in Google's catalog), the cheapest combination that fits (§3); the second node becomes an `e2-highmem-2` or an `e2-standard-4` if T7's measurements say so |
| D3 | `infra-down` keeps the foundation (KMS, buckets) | Yes, and `infra-destroy CONFIRM=staging` removes it. A deviation from criterion 1 (§4) |
| D4 | Cluster API access | DNS-based endpoint with IAM, no public IP endpoint (§4) |
| D5 | Exposure | UIs on the tailnet only (Tailscale, free), only the webhook host public (§6) |
| D6 | DNS records | external-dns from the repo (§6) |
| D7 | Environment name | Amended (replaces `gke`): **`staging`**: `clusters/staging/`, `env=staging`, `staging.<domain>`, `ENV=staging`, `~/.kruzer/staging/`. The cluster label stays `kruzer-gke` and the infra layer `infra/gke/` (`provider: gke`). `local` stays the Mac's dev environment. Until `local` gets a lightweight profile, staging is also the main dev environment, so it may run unfinished work and is not a stable version (ADR 0022). A deviation from the spec, which says `gke` |
| D8 | Services on GKE | The template gets a `staging` overlay and the bump sets the `local` and `staging` overlays (§10, kruzer-portal) |
| D9 | Budget | Amended on 2026-12-22: **USD 70/month** (was 100), alerts at 50/90/100% and on the forecast (§9) |
| D10 | Billing account | Upgrade to paid at S1 (keeps the credit) |
| D11 | Portability rule vs ADR 0006 | The `CLAUDE.md` rule covers state only; the `prod` secrets backend stays open behind ESO (§11) |
| D12 | ADR 0013 | Amended: superseded by **ADR 0022** (written in the amendment PR): `local`, `staging` on GKE (also the main dev environment for now), `prod` later. ADR 0014's "on AWS" central stack is open, decided when `prod` exists (§11) |
| D13 | Infra-as-code tool | Amended on 2026-12-21: **Terraform**, not OpenTofu, for every infra layer (`infra/gke/` now, the future `infra/eks/`) (§4). Its BSL licence is an accepted exception to "open source first" while Kruzer is not commercial; OpenTofu is the way back. Recorded in the "Dev environment on GKE" ADR (T10) |

## 17. Implementation results: deviations and findings

Empty until implementation starts.
