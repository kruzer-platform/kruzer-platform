# GKE migration — Plan

Status: **approved** (PR #46), **amended** on 2026-12-15 by Juank before any implementation PR: the environment is `staging` (D7, ADR 0022), the nodes are amd64 and sized from measured numbers (§3, D2), and staging inherits none of the Mac's workarounds (§5). **Amended again** on 2026-12-21 by Juank: the infra layer uses Terraform, not OpenTofu (D13, §4); and on 2026-12-22 the region is `us-west4`, the cheapest for E2 Spot in Google's own catalog (D2, §3). **Amended on 2026-12-22 after T1** by Juank: secrets (§7, D14–D17, ADR 0024). The Mac is the source of truth for every secret, and `staging` uses GCP Secret Manager instead of OpenBao, so there is no KMS key, no auto-unseal and no seal plugin. Scope: [`spec.md`](spec.md). Nothing is implemented, and no cloud resource is created, until the amendment is approved. **Amended on 2026-12-23** by Juank: `local` is frozen, staging-first (D19, ADR 0026); and Claude proposes a separate store for `services_shared_*` (D18, §7), approved with this amendment's merge.

**Motivation**: the decision doc [Kruzer local cluster capacity: decision](https://claude.ai/artifact/MeQr4yMYEksVXyev63G19g) (2026-12-11; private to Juank). Its numbers, for readers without access: the Mac VM (6 vCPUs, 9.7 GiB) uses 5.6–6.3 GiB at rest. The guest asks for ~1.1 cores, but qemu burns ~3 host cores and CPU pressure is still 15%. etcd's slow requests take 230–280 ms (100 ms expected). The control plane loses its leases and restarts in a loop: in 35 h there were 103 snapshot-controller, 78 CloudNativePG, 63 Cilium operator and 57 controller-manager restarts, with no OOM kills. The rest of phase 2 needs ~9.6 GiB of 9.7 GiB. Only a different host fixes both the CPU and the memory limit (option D: a cloud host).

Out-of-phase work, approved by Juank on 2026-12-15. Branches are `infra/gke-<topic>`.

Read before writing it: `docs/architecture.md`, ADRs 0001, 0003, 0005, 0006, 0012, 0013, 0015, 0016, 0018, and the lessons of every area it touches: infra 0012 and 0013; secrets 0005 and 0006; gitops 0007, 0008, 0011 and 0030; github 0019; portal 0021, 0023 and 0024; local-env 0029 and 0033; scripts 0001–0004. The phase 2 plan's D6 (webhook relay) and §12 (LiteLLM findings) were also read.

## 1. Shape of the change

```
 make infra-up ENV=staging      (Terraform, infra/gke/)          make up ENV=staging (unchanged path)
 ┌──────────────────────────────────────────────┐            ┌──────────────────────────────────┐
 │ foundation: state bucket, secrets, backup    │            │ bootstrap.sh → Argo CD → apps/   │
 │   bucket, budget                             │  contract  │ with clusters/staging/values.yaml│
 │ cluster: VPC, zonal GKE Standard (no DPv2),  │ ─────────▶ │ + clusters/staging/overrides/*   │
 │   Spot node pools, static IP, our own Cilium │ ~/.kruzer/ │                                  │
 └──────────────────────────────────────────────┘  staging/  └──────────────────────────────────┘
```

The design of the platform does not change. Only four things are new, and they are generic: TLS (cert-manager), DNS records (external-dns), a private network for the UIs (Tailscale) and Postgres backups to object storage (CloudNativePG's Barman Cloud plugin, which needs cert-manager). Each is a component with an `enabled` toggle, off on `local`, where there is no object storage yet.

PRs (few and large; risk tier in brackets):

| # | Repo | Branch | Tasks | Tier |
|---|---|---|---|---|
| 1 | kruzer-platform | `infra/gke-migration` | spec, plan, tasks (this PR) | high (plan) |
| 1b | kruzer-platform | `infra/gke-secrets-plan` | T1 results and the secrets amendment (§7, ADR 0024) | high (plan, ADR) |
| 2 | kruzer-platform | `infra/gke-cluster` | ~~T1 spike~~ (in 1b), T2 Terraform, T3 Cilium + contract + make targets | high (`infra/`) |
| 3a | kruzer-platform | `infra/gke-secrets` | T5 secrets: the Mac as source of truth, Secret Manager on `staging` (§7). First, because T4's `ExternalSecret`s need its store (amended 2026-12-23) | high (`platform/secret-stores`, `scripts/lib.sh`, `infra/`) |
| 3c | kruzer-platform | `infra/sandbox-identity` | T5b the sandboxes' own ServiceAccount (ADR 0025; added 2026-12-23, merged as #63) | high (`scripts/verify.sh`) |
| 3b | kruzer-platform | `infra/gke-platform` | T4 overlay, ingress, TLS, DNS, Tailscale; T6 Prometheus + capacity dashboard (T7 moved to 3f on 2026-12-23) | high (`clusters/`) |
| 3e | kruzer-platform | `infra/shared-secrets` | T5d the `shared-secrets` store (D18, ADR 0027; added 2026-12-23), after T4 | high (`infra/`, `platform/secret-stores/`) |
| 3d | kruzer-platform | `infra/sandbox-admission` | T5c the admission policy for `agent-runs` (added 2026-12-23; after 3e, checked on `staging` in T7) | high (`scripts/verify.sh`) |
| 3g | kruzer-platform | `infra/services-network` | T5e the network policy of the service namespaces (D20, ADR 0028; added 2026-12-24), before 3f; checked on `staging` in T7 | high (`platform/services/`, `scripts/verify.sh`) |
| 3h | kruzer-platform | `infra/service-projects` | T5f one AppProject per service (added 2026-12-24), after 3g and before 3f; checked on `staging` in T7 | high (`platform/services/`, `scripts/verify.sh`) |
| 3i | kruzer-platform | `infra/sandbox-volumes` | T5g the volumes a pod in `agent-runs` may use (added 2026-12-25), after 3h and before 3f; checked on `staging` in T7 | high (`scripts/verify.sh`) |
| 3j | kruzer-platform | `infra/platform-network` | T5h the network policy of LiteLLM and the portal (added 2026-12-26), between 3f's third and fourth PRs | high (`platform/`, `scripts/verify.sh`) |
| 3k | kruzer-platform | `infra/services-own-stores` | T5i a service gets nothing from an operator's own identity (added 2026-12-27), between 3f's fourth and fifth PRs | high (`infra/`, `platform/`, `scripts/verify.sh`) |
| 3l | kruzer-platform | `infra/prometheus-egress` | T5j where Prometheus may connect (added 2026-12-27), before 3f's fifth PR | high (`platform/*network-polic*`, `scripts/verify.sh`) |
| 3f | kruzer-platform | `infra/gke-verify-*` | T7 `make up`/`verify` green on GKE, after 3e, 3g, 3h and 3i; six PRs (2026-12-25, tasks.md) | high |
| 4 | kruzer-portal | `infra/gke-overlay` | T8 the Go template's `staging` overlay and bump | Juank merges (template) |
| 5a | kruzer-platform | `infra/gke-backups` | T9 CNPG backups + restore (split from T10 on 2026-12-28, Juank) | high (`infra/`, `clusters/`, `scripts/verify.sh`, ADR) |
| 5b | kruzer-platform | `infra/gke-data-docs` | T10 data inventory, runbook, portability rules, ADRs | high (`CLAUDE.md`, ADRs) |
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

**CPU** is scheduled by requests, and the sandboxes request a whole CPU each, so it binds before memory. Requests measured on the local cluster on 2026-12-15 (read only, `kubectl get pods -A`): **0.90 CPU and 3.45 GiB** in the platform namespaces, without kube-system. Add ~0.1 for the rest of phase 2 (runtime, its Postgres), ~0.2 for the staging-only components, **2.0 for two sandboxes** and ~0.5 per node for GKE's system pods and Cilium (estimate). **Total: ~4.2 CPU** on 2 nodes (*superseded by the 2026-12-22 recheck below: ~4.70*). A sandbox also needs one node with a whole CPU free.

**Rechecked on 2026-12-22** (T1 measured the system pods; OpenBao leaves `staging`): **~4.70 CPU requested of 5.85 allocatable (80%)** and **~15.0 GiB used of 19.3 (78%)**. The system pods and Cilium request 1.55 CPU, not the ~1.0 estimated (§17, T1 h). Without OpenBao, the 0.05 CPU it requests and up to the 0.25 GiB its limit allows go away. ESO stays, and Secret Manager runs outside the cluster. The pick still fits under the 85% CPU and 80% memory lines, with little margin; T7 measures it.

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
- Secret Manager: $0.06 per active secret version per month (6 free), $0.03 per 10,000 access operations (10,000 free). About $1.7/month for the catalog's ~30 `staging` secrets (§7). *(Was Cloud KMS, $0.06 per key version; amended 2026-12-22.)*
- GCS: cents for a few GB of backups.

### How long the USD 300 credit lasts

The free trial credit expires **90 days after signup**, whatever is left. "Scheduled" means the nodes run ~260 h/month (12 h × 5 days) and sleep the rest (§9). Fixed costs are the forwarding rule ($18), ~110 GiB of disks ($12: 2 × 30 GiB boot, plus Prometheus, OpenBao and three Postgres volumes at pd-balanced's 10 GiB minimum; *superseded*: T1 (c) found no 10 GiB minimum, and OpenBao leaves `staging`, so the disks cost less), the nodes' external IPs ($3.7 always on, $1.3 scheduled), and KMS, GCS and egress (~$3; *amended 2026-12-22*: Secret Manager's ~$1.7 replaces KMS).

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
  - *(Amended 2026-12-22: no KMS key ring or key.)* The **Secret Manager secrets** of `staging`, empty: one per backend key in the catalog (§7). Their values never pass through Terraform.
  - The backup bucket (`<project>-kruzer-backups`: versioning, uniform access, public access prevention, a lifecycle rule deleting objects after 30 days).
  - The billing budget with alerts at 50%, 90% and 100%, and on the forecast.
  - The enabled APIs.
- **`infra/gke/cluster/`**:
  - VPC and subnet.
  - The zonal GKE Standard cluster. Release channel `regular`, Kubernetes 1.36 pinned as the minimum. No Dataplane V2, Workload Identity on. Cloud Logging for system components only. Managed Prometheus off: ours runs in the cluster.
  - Two Spot node pools, `general` (1 × `e2-standard-4`) and `small` (1 × `e2-standard-2`), from a list in `clusters/staging/infra.yaml` (§3): pd-balanced 30 GiB boot disks, the Cilium taint, `max_surge=1`. `node_count` is in `ignore_changes`, so `make sleep` does not fight Terraform.
  - The reserved static IP for the public load balancer.
  - The **Workload Identity grants** (§7). They are created after the cluster: the project's pool (`<project>.svc.id.goog`) only exists once the first cluster with Workload Identity exists, so on a fresh project grants made before it can be refused. They are recreated with every cluster.
  - A **maintenance exclusion with scope "no minor upgrades"**, until the end of 1.36's support. The `regular` channel would otherwise move Kubernetes to 1.37 under a pinned Cilium. Patch versions still arrive on their own. A minor upgrade is a PR that changes `kubernetesVersion` in `clusters/staging/infra.yaml`, after checking Cilium's compatibility matrix.

**Why two modules (D3, a deviation from spec criterion 1)**: criterion 1 says `make infra-down ENV=staging` destroys the bucket too (and, before the 2026-12-22 amendment, a KMS key, which GCP never deletes). Destroying the backup bucket with the cluster would destroy the backups the migration runbook needs. So:

- `make infra-down ENV=staging` destroys the cluster module: cluster, nodes, disks, VPC, IP and Workload Identity grants.
- `make infra-destroy ENV=staging CONFIRM=staging` also destroys the foundation module: it empties and deletes the bucket, deletes the budget, and deletes the Secret Manager secrets (the Mac keeps their values, §7). T2 runs this whole cycle once, before any data exists, so criterion 1 is tested for real.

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
  - ~~`openbao.yaml`~~ (amended 2026-12-22: OpenBao is off on `staging`, §7).
  - `monitoring.yaml` (§8).
  - `secret-stores.yaml`: `backend: gcpsm`, with the project and the cluster's location and name for Workload Identity (§7).
  - `backstage.yaml`: none needed, because HTTPS keeps Backstage's default CSP (lesson 0021).
- **The portability lint** gains GKE patterns (`networking.gke.io`, `cloud.google.com`, `gke-`, `standard-rwo`). They fail if found in `apps/`, `bootstrap/`, `platform/` or another environment's overlay. Allowed in `infra/gke/` and `clusters/staging/` only (criterion 3). It is seen failing once (lesson 0017).
- **No Mac workarounds** (amended): `clusters/staging/` starts from the shared base, never from `clusters/local/`. Phase 2's capacity option A (PR #45: longer leader-election leases, no snapshot-controller, 60 s scraping) lives only in `infra/rke2-local/` and `clusters/local/overrides/` (checked on 2026-12-15). Its one change in the base, LiteLLM's ServiceMonitor, drops a hardcoded `interval: 30s` to follow Prometheus's global interval, which is 30 s in the base. So staging scrapes LiteLLM every 30 s, as before. T4 checks that no staging file carries those settings.

## 6. Domain, DNS, TLS and exposure

**Domain**: Juank buys one on Cloudflare (S2). The `staging` environment lives under `staging.<domain>`: `argocd.staging.<domain>`, `portal.staging.<domain>`, and so on. `local` keeps nip.io.

**Exposure (D5)**: what is public and what is not.

| Host | Reachable from | Why |
|---|---|---|
| `hooks.staging.<domain>` (only the GitHub webhook path of `kruzer-agent-runtime`) | The internet, port 443 only, with the load balancer's source ranges limited to GitHub's IPv4 `hooks` CIDRs (`api.github.com/meta`; the cluster is IPv4 only, so its IPv6 ranges are left out) | GitHub's servers must POST to it. The runtime also checks `X-Hub-Signature-256` |
| Every UI: portal, Argo CD, Grafana, Prometheus, Alertmanager (OpenBao's only on `local`, amended 2026-12-22) | **Only the tailnet** (Juank's devices on Tailscale), and each keeps its own login | They are operator UIs. Prometheus and Alertmanager have no login at all |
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
  - The operator authenticates with a Tailscale OAuth client (S3), kept on the Mac and copied to Secret Manager (§7).
- **TLS**: **cert-manager** with a Let's Encrypt `ClusterIssuer` using DNS-01 through Cloudflare. DNS-01 works without public reachability, which the tailnet-only hosts need. It issues one wildcard certificate, `*.staging.<domain>`, as Traefik's default `TLSStore` certificate, so the Ingresses need no `tls:` section. HTTP only redirects. HSTS comes from a Traefik middleware.
- **DNS records**: managed from the repo by **external-dns** with the Cloudflare provider, scoped to `staging.<domain>` (`--domain-filter`, owner ID `kruzer-gke`, policy `sync`). It publishes `*.staging.<domain>` → the Traefik Service's tailnet IP, and `hooks.staging.<domain>` → the public static IP. The records follow the cluster, so a cloud move is a DNS change made by the new cluster. Records are DNS-only: Cloudflare's proxy cannot reach a tailnet IP.
  - T1 checks that external-dns reads the tailnet IP from the Tailscale Service's status. Fallback: two records in `infra/gke/cluster` with Terraform's Cloudflare provider.
  - One Cloudflare API token, limited to Zone:DNS:Edit on that one zone (S2), serves cert-manager and external-dns. It is kept on the Mac and copied to `platform_cert-manager_cloudflare` and `platform_external-dns_cloudflare` (§7).
- **New provided secrets** (catalog entries, §7; amended 2026-12-22): `cloudflare-api-token`, `tailscale-oauth-client-id` and `tailscale-oauth-client-secret` in `~/.kruzer/staging/secrets/`. `github-oauth-client-secret` is per environment: one file in each `~/.kruzer/<env>/secrets/`, same name.
  - The other provided values (Anthropic key, GitHub App keys, Slack, ghcr token) are shared: `~/.kruzer/shared/secrets/`.

**The review-pr webhook (answer to the spec's open question)**: phase 2's D6 (smee.io, plus a reconciliation loop) stays for `local`. On `staging`, the `kruzer-agents` App's webhook URL becomes `https://hooks.staging.<domain>/github/webhook`. The runtime then has no smee client, and the reconciliation loop stays because events can still be lost (lesson 0016).
- The runtime does not exist yet: T14 of phase 2 builds the relay and the ingress, chosen per environment by a value.
- This plan ships the `webhooks` entrypoint, the public IP and the DNS record ready. The App's webhook URL is switched when T14 lands. Until then the App keeps the smee URL.
- A GitHub App has one webhook URL. When `staging` is the dev environment, `local` relies on the reconciliation loop only.

## 7. Secrets: the Mac as source of truth, Secret Manager on `staging`

*Amended on 2026-12-22 by Juank, after T1* (ADR 0024). The first version of this section kept OpenBao on `staging`, with a Cloud KMS key for auto-unseal. T1 (e) found that OpenBao 2.7 ships the GCP KMS seal only as a plugin, and Juank chose to drop OpenBao from `staging` instead (§17 keeps the spike's result).

### The model (D14)

- **The Mac is the source of truth for every secret of every environment.** Clusters only hold copies, loaded from the Mac. Losing a cluster loses nothing, and a move to another backend or cloud is a reload.
- **Layout** (files mode 600, folders 700, one value per file, no trailing newline):
  - `~/.kruzer/shared/secrets/<name>`: the same value in every environment. Today: `anthropic-api-key`, `github-app-key`, `ghcr-pull-token`, `agents-app-key`, `agents-webhook-secret` (one `kruzer-agents` App, one webhook secret), `slack-bot-token` and `slack-app-token`. A Slack app in Socket Mode spreads its events across every connection, so when two environments run the runtime at once each gets its own Slack app, and those tokens move to the per-environment folders.
  - `~/.kruzer/<env>/secrets/<name>`: one environment's values. That means every generated value (database passwords, the MCP tokens, LiteLLM's master key and the agents' keys, Grafana's admin password, the demo message), the OAuth App's secret (`github-oauth-client-secret`: one OAuth App per environment), and values only one environment uses (`smee-url` on `local`; `cloudflare-api-token`, `tailscale-oauth-client-id` and `tailscale-oauth-client-secret` on `staging`).
  - `make up` and `make secret-load` refuse a secrets file or folder that is readable by others.
- **One catalog**, `platform/secret-stores/catalog.yaml` (high tier). It replaces `PROVIDED_SECRETS` in `scripts/lib.sh` and the seeds in `openbao-init.sh`. One entry per value:
  - `name` and `scope` (`shared` or `env`), and `environments`: the environments that use it (`smee-url` only `local`; the Cloudflare and Tailscale values only `staging`). Loaders, Terraform and every check filter on it;
  - `source`: `provided` (Juank loads it), `generated` with a `generator` (`password`, `token`, `litellm-key`, `demo`), or `issued` (a component in the cluster issues it: today only Argo CD's API token for Backstage);
  - `targets`: the backend keys and the field it is written to. One value can go to several keys: an agent's LiteLLM key goes to three, as `seed_shared` does today. Fields that are not secret (a database `username`) are listed next to it.
  - Scripts read the catalog as data. A generator is chosen by name from a fixed set of functions, and an unknown name fails (lesson 0035). `make lint` checks that every `remoteRef.key` of every `ExternalSecret` is a catalog target, and that no catalog name or key part contains `_`.
- **Generated on the Mac, never only in a cluster.** `scripts/secrets-generate.sh ENV=<env>` (run by `make up` before the platform) creates each missing generated value in `~/.kruzer/<env>/secrets/` with `openssl`. It never replaces an existing value. An *issued* value cannot be made in advance. The script that obtains it (`argocd-backstage-token.sh`) saves it on the Mac first and then loads it; a new cluster issues a new one.
- **Loading.** `make up` and `make secret-load ENV=<env> NAME=<name>` copy the values from the Mac into the environment's backend. The Makefile dispatches on `components.secretStores.backend` in `clusters/<env>/values.yaml`:
  - `openbao`: `scripts/openbao-init.sh`, which stops generating and only writes from the files;
  - `gcpsm`: `infra/gke/secrets-load.sh`, because `gcloud` lives only in `infra/gke/` (criterion 3).
  - A loader compares the backend's value with the file's by hash and writes only when they differ, so a second `make up` adds no Secret Manager versions.
- **Inventory, 2026-12-22** (names only): the local OpenBao holds 31 paths. They are 9 provided values in 11 paths (two values go to two paths each), all already in `~/.kruzer/secrets/`; 11 generated values in 19 paths (4 of them written to 2 or 3 paths: 8 copies, all equal to their source by hash); and Argo CD's issued token in 1. The 11 generated values and the token were exported to `~/.kruzer/local/secrets/` (12 files, mode 600) without printing them. T5 moves `~/.kruzer/secrets/` to the new layout.

### Backends (D15)

| Environment | Backend | Read by ESO through |
|---|---|---|
| `local` | OpenBao, as today | Kubernetes auth (ADR 0006) |
| `staging` | **GCP Secret Manager** | Workload Identity, no static key |
| `prod` | AWS Secrets Manager (ADR 0006), planned with `prod` | IRSA or Pod Identity |

- The two neutral stores stay (ADR 0006): `platform-secrets` and `service-secrets`, the same names, with the same namespace conditions. No `ExternalSecret` names the backend.
- On Secret Manager, each backend key is one secret with automatic replication (billed as one location). Its payload is a JSON object of its fields, so `remoteRef.property` picks a field exactly as on OpenBao. The 64 KiB payload limit is far above any of our values.
- **Naming (D16).** Secret Manager IDs allow letters, digits, `-` and `_` only (no `/`), up to 255 characters. So every key is written with `_` between its parts, on every backend: `platform/litellm/postgres` becomes `platform_litellm_postgres`, and `services/agent-runs/mcp-token` becomes `services_agent-runs_mcp-token`. It is unambiguous because Kubernetes names never contain `_`. The same key works on both backends, so the `ExternalSecret`s are the same files in every environment.
  - The local OpenBao uses the same flat keys under `secret/`. Its policies become prefix globs: `secret/data/platform_*` for `platform-secrets`; `secret/data/services_{{namespace}}_*` and `secret/data/services_shared_*` for `service-secrets`.
  - `make up` reloads the local OpenBao from the Mac, and T5 deletes the old paths.
  - Not chosen: keeping `/` on OpenBao and translating in a per-backend Helm helper. Every `ExternalSecret`, including the plain manifests that cannot call a helper, would need it, and the keys would differ between environments.
- **IAM per store (D17).** One `roles/secretmanager.secretAccessor` binding per secret, never project-wide:
  - `platform-secrets` authenticates as ESO's own ServiceAccount (`external-secrets/external-secrets`), which is bound on each `platform_*` secret. *Amended by T5i (ADR 0029): on `staging` it reads as `external-secrets/platform-secrets-reader`, and ESO's own account is bound to nothing.*
  - `service-secrets` keeps using the **requesting namespace's own `default` ServiceAccount**, as on OpenBao (ADR 0006's update). Its `serviceAccountRef` names no namespace: for a `ClusterSecretStore`, ESO v2.15.0 then uses the `ExternalSecret`'s namespace (checked in ESO's source, `providers/v1/gcp/secretmanager/workload_identity.go`).
  - Each `services_<ns>_*` secret is bound only to `ns/<ns>/sa/default`.
  - Each `services_shared_*` secret is bound to every ServiceAccount of **this cluster**: `principalSet://iam.googleapis.com/projects/<number>/locations/global/workloadIdentityPools/<project>.svc.id.goog/kubernetes.cluster/https://container.googleapis.com/v1/projects/<project>/locations/<zone>/clusters/<cluster>`, never the pool-wide set. Any pod of any namespace can read those values, so only catalog entries marked `clusterWide: true` may target `services_shared_*`, and `make lint` enforces it. Today that is only the GHCR pull token, which the platform holds too. Not chosen: one binding per service namespace, which would leave a new service without the pull token until the next `make up`.
  - **The IAM bindings are the real boundary, not the stores.** A binding names a Kubernetes ServiceAccount, and any pod running as it can get a token from GKE's metadata server and call Secret Manager directly, without ESO. The stores' namespace conditions do not stop that. With one binding per secret, a service still never reads a platform secret or another service's secret, as on OpenBao. Untrusted workloads (the agents' sandboxes) must keep egress to the metadata server and to `secretmanager.googleapis.com` blocked, as `agent-run-base` does today.
  - **The `staging` project hosts exactly one GKE cluster.** `principal://…/subject/ns/<ns>/sa/<sa>` names a ServiceAccount in every cluster of the project, so a second cluster would inherit every binding. Spikes like T1's go to a separate project from now on. A service's bindings are removed when its catalog entries are (ADR 0016), so a namespace recreated with the same name inherits nothing.
  - **Reserved namespaces.** `platform-secrets` serves every namespace without the `kruzer.io/service` label, and ESO's ServiceAccount is the principal of every `platform_*` secret. So every platform namespace must stay out of the `services` AppProject's reach (`reservedNamespaces`), or a service repo could deploy an `ExternalSecret` there and read a platform secret through a workload in it. `external-secrets` is reserved today. On `staging` the new platform namespaces (`cert-manager`, `external-dns`, `tailscale`) and GKE's system namespaces (`kube-*`, `gke-*`, `gmp-*`) join the list. `shared` is reserved too, so no service's keys mix with `services_shared_*`. A `make lint` check fails if a namespace of a platform app is not reserved, and `make verify` fails if an unlabelled namespace on the cluster is not reserved (T4).
  - **A new service's own secret** is a catalog entry added by PR, as today (`make secret-load` only accepts catalog names). Terraform creates its secret and binding at the next `make infra-up`, before the value is loaded. If an `ExternalSecret` was created before its binding, it may sit in ESO's backoff, so `infra/gke/secrets-load.sh` forces a resync of the `ExternalSecret`s it loads (lesson 0005). ADR 0006's self-service form in Backstage is not built yet; when it is, it writes the value on the Mac's side of this flow.
  - The ClusterSecretStore's `gcpsm` provider takes `projectID` and `auth.workloadIdentity` (`clusterLocation`, `clusterName`, `clusterProjectID`) from `clusters/staging/values.yaml` (T5: from the infra contract instead, §17).
- **Who creates what.** The secrets themselves (no versions) are in Terraform's `foundation/` module, from the catalog's targets. The bindings are in `cluster/`, after the cluster, because the Workload Identity pool only exists once a cluster exists (§4). Values never pass through Terraform, so its state holds none. `infra-destroy` deletes the secrets, and the Mac keeps the values.
- **How the scripts handle values** (for T5's review):
  - `secrets-generate.sh`, the loaders and the move of `~/.kruzer/secrets/` run under `umask 077`, so no file exists with wider modes, even briefly.
  - A value typed at `make secret-load`'s hidden prompt is saved to `~/.kruzer/<env>/secrets/<name>` (or `shared/`, by the catalog's scope) before it is loaded, because the Mac is the source of truth.
  - A value reaches `gcloud secrets versions add` through `--data-file=-` on stdin, never as an argument (arguments show in `ps` and in shell history).
  - The JSON payload is built from the files (`jq -n -cS --rawfile`), never with a value as an argument (`jq --arg` would show it in `ps`). Its keys are sorted, so the same values always give the same bytes.
  - The loader compares the hash of that payload with the hash of `gcloud secrets versions access` piped straight into `shasum`. Whenever the hashes match (after adding a version, or on a later run), it destroys every enabled version but the latest, so each secret keeps one active (billed) version even if a destroy failed before or a version was written by hand. No script uses `set -x`, and no `gcloud` output with a value is printed.
  - Catalog names and key parts are plain names (each part only lowercase letters, digits and inner `-`: no `/`, no `..`, no leading `-`), checked by `make lint` and again by the scripts before a name becomes a file path or an argument (lesson 0035).
  - `home-restore-test` decrypts into `mktemp -d` under `umask 077`, with a `trap` that deletes the folder on exit or interrupt. `home-restore` keeps file modes (`tar -p`) and then checks 600/700 again.
- **Checked in T5 on the real cluster** (no throwaway cluster needed: there is no data yet):
  - ESO reads a secret through each store.
  - An `ExternalSecret` in a service namespace that names a `platform_*` key, or another service's key, is not `Ready` with a permission error (the generic status message, lesson 0006, is read from ESO's logs).
  - A pod in a service namespace that calls Secret Manager directly (`curl` with a token from the metadata server) is refused for a `platform_*` secret and for another service's secret. A sandbox pod in `agent-runs` cannot reach the metadata server at all.
  - The cluster's `principalSet` works for `services_shared_*`. If it does not, the fallback is one binding per service namespace, which `infra/gke/secrets-load.sh` adds when a service's namespace appears. Juank decides if that happens.
- **Workload Identity, all grants** (in `infra/gke/cluster`): the Secret Manager bindings above. The CloudNativePG clusters' ServiceAccounts (`litellm/litellm-db`, `backstage/portal-db`, later the runtime's) get `roles/storage.objectUser` and `roles/storage.legacyBucketReader` on the backup bucket only. T1 (f) found that Barman also reads the bucket's metadata.
- **Gone from `staging`**:
  - OpenBao, its UI and its PVC;
  - the KMS key ring and key, and `kms.generation`;
  - the seal plugin;
  - `openbao-init.sh`'s recovery-key path;
  - the `secrets-resync` CronJob. It existed because nothing runs a script after an auto-unseal. Secret Manager has no seal, and ESO's backoff only follows an outage of the backend.
  - `local` keeps `make unseal` and its forced resync (lesson 0005).
- **Cost**:
  - Secrets: about 30 active versions (`staging`'s targets) at $0.06 per version-month, 6 free: ~$1.5/month.
  - Reads: ESO reads every hour, plus the demo `ExternalSecret` every minute, so ~70,000 accesses a month. 10,000 are free and the rest cost $0.03 per 10,000: ~$0.2/month.
  - The KMS key's $0.06 goes away.

### A separate store for shared secrets (D18, proposed 2026-12-23; ADR 0027)

*Why*: on `staging`, `services_shared_*` (today only the GHCR pull token) is bound to the cluster's `principalSet` (D17), so **every** ServiceAccount of the cluster can read it through the metadata server, the sandboxes' `agent-sandbox` included (ADR 0025's open point). Only the egress policy and T7's metadata-server block stand in the way.

*Design*:

- **A third `ClusterSecretStore`, `shared-secrets`**, used for `services_shared_*` and nothing else.
  - On `staging` (`gcpsm`) it authenticates as a dedicated ServiceAccount, **`external-secrets/shared-secrets-reader`**. The `secret-stores` chart creates it, with its token not mounted. ESO requests its tokens through the store's `serviceAccountRef` (with `namespace`). `make verify` fails if any pod runs as it, or if RBAC beyond an explicit allowlist (ESO, the control plane, the platform's operators; amended 2026-12-24, §17) allows creating pods or tokens for it in `external-secrets`.
  - Its `conditions` allow the namespaces labelled `kruzer.io/service`, like `service-secrets`.
- **IAM (amends D17)**: each `services_shared_*` secret is bound to `principal://…/ns/external-secrets/sa/shared-secrets-reader` instead of the cluster `principalSet`. Nothing is bound to the `principalSet` anymore.
  - No pod identity in a service namespace, or in `agent-runs`, reads a shared secret.
  - The reader has no other binding, so a namespace that names `shared-secrets` with a `platform_*` key gets PermissionDenied.
- **Consumers**: the `ghcr-pull` `ClusterExternalSecret` (`platform/registry-pull`) moves to `shared-secrets`.
- **Lint**: a reference to `services_shared_*` must use `shared-secrets`, and `shared-secrets` may only read `services_shared_*`.
- **`local` (frozen, D19)**: `shared-secrets` is rendered with `service-secrets`' OpenBao settings (the namespace's `default` account and the `external-secrets-services` role, whose policy already covers `services_shared_*`). What `local` can read does not change. A dedicated OpenBao role for the reader goes on the "Local debt" list.
- **`make verify` on `staging`**:
  - each `services_shared_*` secret has exactly one member, the reader;
  - no Secret Manager binding names a `principalSet` or `agent-sandbox`, on the secrets or in the project IAM policy, and the reader holds only `secretAccessor` on the shared secrets;
  - `ExternalSecret`s planted in a service namespace on `shared-secrets`, one with a real `platform_*` key and one with another namespace's existing `services_<ns>_*` key (a missing secret also gives PermissionDenied), are not Ready, with PermissionDenied in ESO's logs (the status does not say why, lesson 0006); each seen failing once with a binding added;
  - the namespace name `shared` is reserved (by T4; a service namespace called `shared` would read `services_shared_*` as its own keys);
  - each IAM check is seen failing once on a planted extra member, project-level role or token-creating RoleBinding.
  - The KNOWN GAP warning goes away. T7's metadata-server block stays as defense in depth.
- **Cost**: none. One ServiceAccount, the same number of bindings.

### Backup of `~/.kruzer/` (D14)

The Mac now holds every secret of every environment, so losing it loses all of them.

- `make home-backup FILE=<path>`: a `tar` of `~/.kruzer/` streamed straight into `age` (no plaintext archive touches the disk), encrypted with a passphrase (`age -p`). It is written where Juank says, outside the Mac (an external disk, or a cloud drive, because the file is encrypted). The passphrase is long and random (the one `age -p` offers to generate), typed by Juank (👤), and kept in a password manager, never on the Mac. `age` joins `check-tools`.
- `make home-restore-test FILE=<path>` decrypts into a temporary folder. It compares every file's path, mode and SHA-256 with `~/.kruzer/`, prints only the names that differ (never contents), and deletes the folder.
- `make home-restore FILE=<path>` restores into a `~/.kruzer/` that does not exist yet, and refuses otherwise.
- `make home-backup` writes `~/.kruzer/.last-backup`. `make up`, `make secret-load` and `secrets-generate.sh` warn when a secrets file is newer than it.
- Documented in `docs/operations.md`, and in the data inventory's row for secrets (T10).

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
  - Single-instance Postgres (CNPG) restarts there with its data. ESO reads Secret Manager again on its own (amended 2026-12-22: no OpenBao on `staging`).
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

### Network policy of the service namespaces (D20, added 2026-12-24; ADR 0028)

Found in T8's security review: neither the generated services nor `kruzer-agent-runtime` have a network policy. It must exist before the first of them runs on `staging`, so T7 enables `services` only with T5e merged. It also waits for T5f (one AppProject per service, Juank's decision of 2026-12-24), which closes the open point about deletes in §17; its mechanism is below.

- **One `CiliumClusterwideNetworkPolicy`** in `platform/services`, for every pod whose namespace has the label `kruzer.io/service` (`k8s:io.cilium.k8s.namespace.labels.kruzer.io/service`, `Exists`) and is not `agent-runs` (`k8s:io.kubernetes.pod.namespace`, `NotIn`). `agent-runs` has the label too, and policies add up: selecting it would open the sandboxes to every public host on 443 (criterion 4). Default deny in both directions.

| Direction | Allowed |
|---|---|
| Ingress | Traefik's pods and Prometheus' pods, by namespace and pod labels, on TCP. The kubelet's probes come from the node, which Cilium always allows |
| Egress | `kube-dns` on 53; `0.0.0.0/0` on TCP 443 except `10.0.0.0/8`, `172.16.0.0/12`, `192.168.0.0/16`, `100.64.0.0/10` and `169.254.0.0/16` |

- **The AppProjects** `services` and `platform-components` add `NetworkPolicy` (`networking.k8s.io`), `cilium.io/*` and `gateway.networking.k8s.io/*` to `namespaceResourceBlacklist`. Policies only add permissions, so one from a service's repo would widen this one.
- **Admission**, in `platform/services`, because an AppProject filters by kind, not by content (`failurePolicy: Fail`, `Deny`):
  - Namespaces (CREATE and UPDATE) outside `reservedNamespaces` and `systemNamespaces` must have `kruzer.io/service` equal to their name and `pod-security.kubernetes.io/enforce: restricted`. The ApplicationSet's `managedNamespaceMetadata` sets both. `platformComponents` follow the same rule. Without it, a repo could ship an unlabelled Namespace and deploy there.
  - Pod Security `restricted` refuses `hostNetwork` (the node's identity, which no pod policy covers), `hostPath` and privileged pods. The template's pod is written to meet it.
  - In service namespaces: Services only `ClusterIP` with no `externalIPs`; Ingresses only `ingressClassName: traefik`, without the older `kubernetes.io/ingress.class` annotation, which GKE's controller also reads (on CREATE and UPDATE). This takes the two Service cases of T7's gate; the entrypoint, host and annotation cases were added in T7 (§17).
- **The runtime's exception**, in `platform/agents`: a second `CiliumClusterwideNetworkPolicy` that selects the runtime's namespace and pod labels (a namespaced one would fail to sync until the ApplicationSet creates the namespace). Ingress on its port from `agent-runs`, and egress to the Kubernetes API. What else phase 2 gives it (LiteLLM, the platform MCP) is added by the task that needs it.
- **Checked on `staging`** (§17: neither is a way in): whether the public CIDR rule reaches GKE's API server at its IP address. If it does, that address goes in `except`, not in a deny rule, which would also cancel the runtime's exception. The DNS-based endpoint stays reachable (a public Google address, protected by IAM): check that it does not accept a Kubernetes ServiceAccount token. Results in §17.
- **A service's repo only creates or changes objects in its own namespace** (deletes: §17, open). Before T5e, the `services` project let it put resources in another service's namespace (its destinations are every namespace that is not reserved) and ship a `Namespace` object with any name (destinations do not limit cluster-scoped objects). A pod or an `ExternalSecret` placed in another service's namespace could read that service's secrets; a `Namespace: agent-runs` could change its labels. Only Juank's review as code owner stops it.
  - Proposed: an admission rule on Argo CD's `argocd.argoproj.io/tracking-id` annotation, which Argo CD sets and the repo cannot choose (annotation tracking is on; `make verify` reads it). In a service namespace, the application it names must be the namespace. A reserved namespace may not be tracked by an application of the `services` ApplicationSet.
  - Built more simply (§17): no `Namespace` may carry the annotation at all, since Argo CD's own `CreateNamespace` does not set it.

### One AppProject per service (D21, 2026-12-24; built in T5f, results in §17)

A second ApplicationSet, `service-projects`, in `platform/services`, creates the projects. Tried on a throwaway kind cluster with the real Argo CD (3.6.3) and list generators in place of the GitHub one.

- **Generator**: the same as `services` (organization, topic, overlay), so a repo enters and leaves both sets together.
- **Application `project.<repo>`**, in the project `platform`. It renders a small chart of this repo, `platform/service-project`, and takes one thing from the service's repo: its name. Its only object is the AppProject. It does not carry the label `kruzer.io/service` (which marks the services' own), and its Helm release name is fixed: by default it is the Application's name, and Helm's limit is 53 characters.
- **The chart is high risk**, like `platform/services`: `high platform/service-project/*` in `.github/risk-tiers`, with its `make risk-check` case. Without it, it would be medium, and a PR that widens every service's project could merge by itself.
- **AppProject `service-<repo>`**: one destination (the namespace `<repo>`), one source (that repo), and the lists of refused and allowed kinds `services` has today, defined once for all the projects.
- **`services`** puts each Application in `service-<repo>`, or in `platform-components` by topic, as today. The shared project `services` is removed: an Application that names it is invalid.

| Question | Answer | Seen on kind |
|---|---|---|
| Does it stop the deletes? | Yes: Argo CD checks every object of a sync, hooks included, before touching any | With a shared project, a `PreSync` hook and `Force=true,Replace=true` replaced another service's ConfigMap. With this one: `namespace svc-b is not permitted in project`, same UID |
| The Application comes before its project | The ApplicationSet does not create it until the project exists, and tries again on its next pass (`requeueAfterSeconds`, 300 s). A repo without a project does not hold back the others | Yes |
| Archive: both leave at once | The project has the finalizer `resources-finalizer.argocd.argoproj.io`: Argo CD keeps it while an Application uses it | Nothing left after 19 s. With the project gone first, the Application stayed stuck and its resources stayed |
| Reserved namespaces | The chart compares the name with `reservedNamespaces`, `systemNamespaces` and `platformComponents`, and renders a project **with no destinations** | `backstage`, `kube-x` and `kruzer-agent-runtime` without its topic deployed nothing |
| Names that clash | Both sets only take repos whose name is a valid namespace name (`repositoryMatch`: up to 63 lowercase letters, digits and inner hyphens, starting with a letter as `create_service` asks), in the same filter entry as the topic and the overlay (Argo CD reads separate entries as "or"): no dots, so no repo can be called `project.<other>`. The prefix `service-` keeps projects apart from `platform` and `default` | A filter like it (shorter, and a digit could come first) on the real organization; the prefixes by construction |

- **The name stays a string**: passed with `valuesObject` and quoted in every template. As a number, a repo called `1e3` could get the namespace `1000`, and `true` is not a string either.
- **The chart does not render without its lists**, which `service-projects` passes from the values `platform/services` already has (no second copy): `reservedNamespaces` and `platformComponents` missing or empty, or `systemNamespaces` not passed (it is empty on `local`), is an error. Otherwise a list lost on the way would give `backstage` a normal project.
- **The `!<namespace>` entries must not be copied into these projects.** In Argo CD, `!x` alone allows every namespace except `x`. The first version had them next to its one destination, and both attacks worked.
- **Found on the way, and true today: a repo can take over a platform Application.** An ApplicationSet adopts an Application that already has the name it generates. With a repo called `traefik`, `services` rewrote the platform's `traefik` Application; when the repo left the set, Argo CD deleted the Application, whose resources go with it (the finalizer came from the ApplicationSet). `create_service`'s name pattern allows such a name. Closed by `platformApplications`: neither set takes a repo with a platform Application's name, and `make lint` compares the list with the Applications.
  - Fix, in the same PR: a list `platformApplications` in `platform/services/values.yaml`, excluded in both sets with the generator's `selector` (`repository`, `NotIn`). `make lint` checks that every Application this repo renders, and `root`, is in it, with every component enabled in every environment: a service must not take the name of a component that is off today. Before a new platform Application is added, no service may have its name. On kind, the excluded repo left the Application untouched.
  - An excluded repo is simply never deployed, with no message. Making `create_service` refuse these names is a change in `kruzer-portal`, proposed for after T7.
- **A service's identity is its name.** Renaming a repo is archiving one service and creating another: Argo CD deletes the old Application's resources, and leaves its namespace and its `services_<repo>_*` secrets, which a new repo with that name would inherit. So the namespace and those secrets are removed before a name is used again. T5f writes this in `docs/architecture.md`; `verify-e2e` already deletes the namespace.
- **Cost in GitHub API calls**: it doubles, since each set lists the organization and checks each service's overlay. Measured on `staging` on 2026-12-27 (§17, T7's fifth PR) with a pass every 120 s: 540 an hour with one service, 60 × (1 + repos + services), archived repos included; the App's limit is at least 5,000. A pass is every 300 s since then (Juank), measured as 24 × the same sum (216). The price: a new service can wait up to 10 min, two passes, before its first deploy, and a repo that loses its topic or overlay stays deployed for up to one. `docs/operations.md` has the command that forces a pass. `requeueAfterSeconds` is the knob; both sets share it.

Alternatives considered:

- **One ApplicationSet that makes both Applications** (a `matrix` generator with `templatePatch`): half the calls, but the two templates become one with conditions, in the place where a mistake crosses services. Worth another look if the calls get close to the limit.
- **Sync impersonation** (Argo CD acts with an account per namespace): Kubernetes itself would refuse, but every new namespace needs its account and RoleBinding first, which is the same creation problem with more parts.
- **The projects listed in this repo**: a PR here for each service, against ADR 0012.

## 11. Data, backups and the runbook

- **CloudNativePG backups to GCS from day one** (spec §4), through the **Barman Cloud plugin** (`ObjectStore` CRD), a new component (`cnpgBarmanPlugin`, pinned, `staging` only, certificates from cert-manager). CloudNativePG deprecates its in-tree `barmanObjectStore`; T1 checks what operator 1.30.2 still supports.
  - *(Amended 2026-12-28, T9, ADR 0030)* Each cluster archives under its own ID (`backup.clusterId` in the contract), because the bucket outlives the cluster. The `ObjectStore`s are in the databases' charts; only what depends on the provider (credentials and hosts) is in `clusters/<env>/values.yaml`.
  - GCS with Workload Identity (`googleCredentials.gkeEnvironment: true`): no HMAC keys, which would be static.
  - On DigitalOcean or AWS the same `ObjectStore` points at S3 with that provider's identity. Only the `ObjectStore` (in `clusters/<env>/`) changes.
  - Daily base backup plus WAL archiving, 7-day retention, for `litellm-db` and `portal-db`, and later the runtime's.
  - **Tested restore (criterion 8)**: a new `Cluster` bootstrapped from the backup into a scratch namespace, compared with the source (row counts of LiteLLM's spend table), then deleted.
- **`docs/operations/data-inventory.md`**: the spec's table, completed per component: what it holds, its importance, its backup, its restore and its RPO.
  - It also lists `~/.kruzer/`, the source of truth for every secret (§7): deploy key, OpenBao's init file (`local`), and every provided and generated secret of every environment.
  - *(Amended 2026-12-22)* The **encrypted backup of `~/.kruzer/`** is a make target with a **tested restore** (§7, T5), not only documented.
- **`docs/operations/cloud-migration.md`**: the spec's sequence, step by step, with the exact commands, written from the Mac → GKE run (T11), so the second use is a recipe. *(Amended 2026-12-28: T11 moves no data, so the freeze and copy steps stay drafts.)*
- **Portability rules in `CLAUDE.md`** (spec §4): state only in CNPG Postgres or S3-compatible object storage; a new stateful component adds its data-inventory row in the same PR; a provider is only an infra layer that fulfils the contract.
- **ADRs** (numbers taken at merge time; phase 2 reserved 0020 and 0021):
  - "Dev environment on GKE" (the decision doc's numbers; supersedes ADR 0001's "RKE2 locally" as the only host). The environment itself is already recorded by ADR 0022 (this amendment).
  - "Exposure: UIs on the tailnet, only webhooks public".
  - "TLS and DNS: cert-manager and external-dns on Cloudflare".
  - Updates to ADR 0001 (the `tls` key, two providers; its "arm64 everywhere" already has an update pointing to ADR 0022) and ADR 0003 (our own Cilium on GKE).
  - **ADR 0013 is superseded by ADR 0022**, written in the amendment PR (D12): `local`, `staging` on GKE (also the main dev environment until `local` gets a lightweight profile), `prod` later. ADR 0014's "central stack on AWS" is marked open until `prod` exists.
  - The portability rule vs **ADR 0006** (D11): ADR 0006 and `docs/architecture.md` ("Expected differences") plan AWS Secrets Manager in production and "RDS or Postgres with an operator". The spec's rule says no cloud-managed databases, secret managers or caches. Proposed: the `CLAUDE.md` rule covers **state** (databases, object storage, caches: CNPG and S3-compatible only). The secrets backend stays behind ESO's neutral stores (ADR 0006) and is chosen per environment. *(Amended 2026-12-22: `staging` uses GCP Secret Manager and `prod` AWS Secrets Manager, ADR 0024. A cloud secret manager does not hold state that a move must carry, because the source of truth is the Mac.)* The architecture's "RDS or Postgres with an operator" becomes "Postgres with CloudNativePG".

## 12. Architecture diagram (for `docs/architecture.md`)

`docs/architecture.md` describes the current state, so the diagram goes in at the cutover (T11), when it becomes true. Draft:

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
    subgraph GKE["GKE zonal: kruzer-gke, env=staging (2 Spot E2 nodes, our own Cilium)"]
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
  GH -- "webhooks" --> LB --> TR --> RT
  ARGO -- "pulls Git" --> GH
  GKE -- "pulls images" --> GHCR
  ESO -- "Workload Identity" --> SM
  CC -- "make up / secret-load" --> SM
  PG -- "Workload Identity" --> GCS
  CM -- "DNS-01, records" --> CF
  LITE --> LLM
  RT --> SL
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
4. Once the cluster exists (T7), run `make secret-load ENV=staging NAME=cloudflare-api-token` and paste the token at the hidden prompt. *(Amended 2026-12-22)* The value is read from `~/.kruzer/staging/secrets/cloudflare-api-token` if it is there, and written to Secret Manager. Without `ENV=staging` it goes to the local OpenBao (the Makefile's default). Close the page; the token is never shown again.
5. Write the domain in the PR (it is not a secret); T4 puts it in `clusters/staging/values.yaml`.

**S3 — Tailscale** (~10 min)

1. Sign up at https://login.tailscale.com/start (Personal plan, free) and install Tailscale on the Mac (`brew install --cask tailscale`) and the phone, if wanted.
2. Access controls: add the tags the operator needs. The operator's guide gives the exact policy snippet; T4 puts it in `docs/operations.md`: `tag:k8s-operator` owned by you, and `tag:k8s` owned by `tag:k8s-operator`.
3. Settings → OAuth clients → Generate: scopes `Devices Core` and `Auth Keys` (write), tag `tag:k8s-operator`. T1 (g) uses the client on the throwaway cluster. Keep the page open until T7, then run `make secret-load ENV=staging NAME=tailscale-oauth-client-id` and `make secret-load ENV=staging NAME=tailscale-oauth-client-secret`.

**S4 — GitHub OAuth App for the portal on GKE** (~5 min, after the domain exists)

1. github.com/organizations/kruzer-platform → Settings → Developer settings → OAuth Apps → New: name "Kruzer Portal (staging)", homepage `https://portal.staging.<domain>`, callback `https://portal.staging.<domain>/api/auth/github/handler/frame`.
2. The client ID goes in the PR (public). Generate a client secret, then `make secret-load ENV=staging NAME=github-oauth-client-secret` (per environment: it is saved in `~/.kruzer/staging/secrets/`; amended 2026-12-22).

## 14. Verification

Every task has a **Verify** line for `qa`, and each new check is seen failing once (lesson 0017). `make verify` on `staging` runs the same checks as `local`, plus:

- HTTPS with a valid Let's Encrypt certificate on every UI, and `http://` redirects.
- A UI host sent to the public IP gets 404.
- The public load balancer only accepts 443.
- Prometheus has its PVC and 7d.
- The capacity dashboard exists.
- The last CNPG backup is less than 26 h old, read from the bucket; both databases archive; who may use the bucket; what the plugin and the databases may read (T9).
- *(Amended 2026-12-22: no `secrets-resync` CronJob.)* Every `ExternalSecret` is `Ready`, and a service namespace gets a permission error for a `platform_*` key and for another service's key (criterion 6).

- The sandbox FQDN policy, at runtime: from a pod in `agent-runs`, an allowed host answers, and `example.com` and `api.anthropic.com` fail (criterion 4 on the real cluster, not only on T1's). *(Amended 2026-12-27: by hand, since `make verify` starts no pod in `agent-runs`; it compares the whole policy instead.)*

`make verify-e2e` must pass on `staging` once PR 4 is merged.

## 15. Risks

- **An image has no amd64 build** → T1 lists every image running on `local` and checks its manifest; a missing one is built multi-arch before PR 3.
- **The estimates in §3 are low** (GKE's system pods, the staging-only components) → T1 measures allocatable and system requests, T7 the whole cluster; the fallbacks are an `e2-highmem-2` for memory (+$2.7/month always on) or a second `e2-standard-4` for CPU (+$7.6/month) (§3).
- **E2 Spot capacity in `us-west4` dries up, or its price rises** (nodes not recreated, or the bill off §3) → move to São Paulo (`southamerica-east1`, the fallback region of §3: closer to Buenos Aires, one line in `clusters/staging/infra.yaml`), or allow on-demand; Juank decides if it happens (`e2-standard-4` on-demand is $0.1509/h against $0.0207 Spot in `us-west4`). The budget alert catches a price rise.
- **The credit runs out early if the cluster is left on** → the budget alert, and `make sleep`.
- **Tailscale outage** → the UIs are unreachable, but the platform keeps running. Emergency access: `kubectl port-forward` through the DNS endpoint.
- **GitHub changes its hook IP ranges** → `make verify` compares the load balancer's source ranges with `api.github.com/meta` and fails if they differ.
- **Secrets in a cloud's secret manager** (decision doc, option D; amended 2026-12-22) → each secret is bound only to the ServiceAccount of its store or its service, never project-wide. Values never pass through Terraform's state. The source of truth stays on the Mac, so leaving Google is a reload.
- **The Mac is a single point of failure for every secret** → the encrypted `~/.kruzer/` backup with a tested restore (§7, T5). Values that can be issued again (GitHub App keys, OAuth secrets, tokens) can also be rotated from their providers.

## 16. Decisions Juank confirms before approving

| # | Decision | Proposed |
|---|---|---|
| D1 | CNI | Our own Cilium, no Dataplane V2 (§2) |
| D2 | Nodes, architecture, region | Amended: 1 × `e2-standard-4` + 1 × `e2-standard-2` Spot, amd64, `us-west4` (amended on 2026-12-22, was `southamerica-east1`: the cheapest E2 Spot region in Google's catalog), the cheapest combination that fits (§3); the second node becomes an `e2-highmem-2` or an `e2-standard-4` if T7's measurements say so |
| D3 | `infra-down` keeps the foundation (buckets, budget, Secret Manager secrets; no KMS since the 2026-12-22 amendment) | Yes, and `infra-destroy CONFIRM=staging` removes it. A deviation from criterion 1 (§4) |
| D4 | Cluster API access | DNS-based endpoint with IAM, no public IP endpoint (§4) |
| D5 | Exposure | UIs on the tailnet only (Tailscale, free), only the webhook host public (§6) |
| D6 | DNS records | external-dns from the repo (§6) |
| D7 | Environment name | Amended (replaces `gke`): **`staging`**: `clusters/staging/`, `env=staging`, `staging.<domain>`, `ENV=staging`, `~/.kruzer/staging/`. The cluster label stays `kruzer-gke` and the infra layer `infra/gke/` (`provider: gke`). `local` stays the Mac's dev environment. Until `local` gets a lightweight profile, staging is also the main dev environment, so it may run unfinished work and is not a stable version (ADR 0022). A deviation from the spec, which says `gke` |
| D8 | Services on GKE | The template gets a `staging` overlay and the bump sets the `local` and `staging` overlays (§10, kruzer-portal) |
| D9 | Budget | Amended on 2026-12-22: **USD 70/month** (was 100), alerts at 50/90/100% and on the forecast (§9) |
| D10 | Billing account | Upgrade to paid at S1 (keeps the credit) |
| D11 | Portability rule vs ADR 0006 | The `CLAUDE.md` rule covers state only. Amended on 2026-12-22: the secrets backend is chosen per environment behind ESO (D15) |
| D12 | ADR 0013 | Amended: superseded by **ADR 0022** (written in the amendment PR): `local`, `staging` on GKE (also the main dev environment for now), `prod` later. ADR 0014's "on AWS" central stack is open, decided when `prod` exists (§11) |
| D14 | Secrets: source of truth | Amended on 2026-12-22 (Juank): **the Mac** (`~/.kruzer/shared/secrets/`, `~/.kruzer/<env>/secrets/`) for every secret of every environment, generated ones included; one catalog (`platform/secret-stores/catalog.yaml`); an `age` backup of `~/.kruzer/` with a tested restore (§7) |
| D15 | Secrets backend per environment | Amended on 2026-12-22 (Juank): `local` OpenBao, **`staging` GCP Secret Manager** through Workload Identity (no OpenBao, KMS or seal plugin on `staging`), `prod` AWS Secrets Manager later. ADR 0024 extends ADR 0006 with a backend per environment (§7) |
| D16 | Secret key naming | Proposed by Claude, approved by Juank's merge of the amendment PR (ADR 0024): `_` between a key's parts on every backend (`platform_litellm_postgres`), the local OpenBao included, so `ExternalSecret`s are identical in every environment (§7) |
| D17 | IAM per store on Secret Manager | Proposed by Claude, approved by Juank's merge of the amendment PR (ADR 0024): one `secretAccessor` binding per secret; `platform_*` to ESO's ServiceAccount; `services_<ns>_*` to that namespace's `default` ServiceAccount; `services_shared_*` to the cluster's ServiceAccounts. Secrets in Terraform `foundation/`, bindings in `cluster/`, values only from the Mac (§7) |
| D18 | Store for `services_shared_*` | Proposed by Claude on 2026-12-23, approved by Juank's merge of this amendment: a third store, `shared-secrets`, reading as `external-secrets/shared-secrets-reader`; each `services_shared_*` secret bound to that reader instead of the cluster `principalSet` (amends D17); on `local`, rendered with `service-secrets`' OpenBao settings (§7) |
| D19 | `local` during the migration | Juank's decision of 2026-12-23 (ADR 0026): **frozen, staging-first**, and **stopped** from 2026-12-24. What works at `main` 9c8afe4 stays working; new work is designed and checked on `staging`; what `local` misses goes on the "Local debt" list in `tasks.md` |
| D20 | Network of the service namespaces | Juank's decision of 2026-12-24: the platform owns the policy (not the template), with DNS and the internet as egress. Proposed by Claude, approved by Juank's merge of this amendment: one `CiliumClusterwideNetworkPolicy` by namespace label, and AppProjects and admission rules that keep service repos from getting around it (§10, ADR 0028) |
| D21 | One AppProject per service | Juank's decision of 2026-12-24 to have one per service. Proposed by Claude, approved by Juank's merge of this amendment: a second ApplicationSet creates them from a chart of this repo, and neither set touches a repo named like a platform Application (§10) |
| D13 | Infra-as-code tool | Amended on 2026-12-21: **Terraform**, not OpenTofu, for every infra layer (`infra/gke/` now, the future `infra/eks/`) (§4). Its BSL licence is an accepted exception to "open source first" while Kruzer is not commercial; OpenTofu is the way back. Recorded in the "Dev environment on GKE" ADR (T10) |

## 17. Implementation results: deviations and findings

**T1 — assumption spike** (2026-12-22, a throwaway cluster `kruzer-spike` in `us-west4-a`, created with `gcloud` and deleted the same day). The cluster: GKE 1.36.6-gke.1146000 on `regular`, legacy datapath (no Dataplane V2, network policy addon off), Workload Identity, DNS endpoint on and IP endpoint off, public nodes, `--logging SYSTEM`, no managed Prometheus. Two Spot pools with the Cilium taint and 30 GiB pd-balanced boot disks: `default-pool` in the role of `general` (1 × `e2-standard-4`; `gcloud container clusters create` has no flag to name the first pool, which Terraform does not need) and `small` (1 × `e2-standard-2`). Neither node was reclaimed during the ~50 min the spike ran.

| # | Check | Command (on the spike, `KUBECONFIG` from `get-credentials --dns-endpoint`) | Result |
|---|---|---|---|
| a | Cilium 1.20 with the GKE values and the node taint | `helm upgrade --install cilium cilium --repo https://helm.cilium.io/ --version 1.20.5 -n kube-system` with `nodeinit.enabled`, `nodeinit.reconfigureKubelet`, `nodeinit.removeCbrBridge`, `cni.binPath=/home/kubernetes/bin`, `gke.enabled`, `ipam.mode=kubernetes`, `ipv4NativeRoutingCIDR=<cluster CIDR>`; then `cilium-dbg status --brief`, `kubectl get nodes`, `kubectl get pods -A -o wide`, `kubectl get ciliumendpoints -A` | ✔ Both nodes `Ready`, the taint removed by Cilium, `cilium status` OK, 2 operator replicas (one per node), every pod `Running` with an IP from the cluster CIDR (`10.48.0.0/14`) and a Cilium endpoint |
| b | Phase 2's `agent-run-base` policy | `helm template agents platform/agents --show-only templates/network-policies.yaml`, applied in `agent-runs`; a `golang:1.27.4-bookworm` pod with the agent label and the Go template's `go.mod`/`go.sum`: `go mod download`, `go mod verify`, `curl` | ✔ `go mod download` works ("all modules verified"); `https://proxy.golang.org` 200; `https://example.com` and `https://api.anthropic.com` time out. Without the policy, both answer (200 and 404), so the policy is what blocks them |
| c | `standard-rwo` with a 1 Gi PVC | A 1 Gi PVC and a pod that mounts it; `gcloud compute disks list` | ✔ `standard-rwo` is the default (pd-balanced, `WaitForFirstConsumer`, expansion allowed). The PVC binds and the pod starts. **The disk is 1 GB, not 10**: pd-balanced has no 10 GiB minimum, so §3's fixed costs are high by a few dollars |
| d | `kubectl` through the DNS endpoint, nothing on a public IP | `get-credentials --dns-endpoint`; `grep -cE 'token:\|client-key-data'` on the kubeconfig; `curl` and `nc` to the IP GKE reports | ✔ `kubectl` works through `gke-<id>.us-west4-a.gke.goog`; the kubeconfig has no static credential (0 matches). `--no-enable-ip-access` is accepted with public nodes, so no private nodes or Cloud NAT (§4). GKE still reports `privateClusterConfig.publicEndpoint` (an IP), but nothing answers on 443 or 6443 |
| e | OpenBao 2.7.3, `gcpckms` seal through Workload Identity | Chart 0.30.8 with the config as a map (common file) plus an override; `bao operator init -recovery-shares=1 -recovery-threshold=1`; delete `openbao-0`; `bao status` | ✔ **with a deviation**: the first try failed with `Error configuring seal "gcpckms": unknown wrapper: gcpckms`. Since OpenBao 2.7 the GCP KMS seal is an external KMS plugin (`openbao-plugins`, `kms-gcp-v0.1.1`). Working override: `plugin_directory`, `plugin_auto_download: true`, `plugin.kms.gcpckms.image: ghcr.io/openbao/openbao-plugin-kms-gcp:v0.1.1@sha256:8cdd065e…3790` and `seal.gcpckms`. The map is deep-merged (rendered as JSON, which OpenBao reads). Init gave `type: gcpckms`, `recovery_seal: true`; after deleting the pod, it came back unsealed ("unsealed with stored key"), with no credentials file |
| f | CloudNativePG 1.30.2 backups | Chart 0.29.2; the CRD's schema; cert-manager v1.22.0; Barman Cloud plugin v0.16.0 (`manifest.yaml` of the release); an `ObjectStore` (`barmancloud.cnpg.io/v1`, `googleCredentials.gkeEnvironment: true`) and a `Cluster` with the plugin as WAL archiver; a `Backup` with `method: plugin` | ✔ **with a finding**: 1.30.2 still has the in-tree `backup.barmanObjectStore` and `plugins`; the plugin is used (§11). With only `roles/storage.objectUser` the backup hung and archiving failed: `403` on `GET .../b/<bucket>?fields=name` (Barman checks the bucket exists: `storage.buckets.get`). With `roles/storage.legacyBucketReader` added on the bucket, the backup `completed`, `ContinuousArchiving` is `True`, and the base backup and WAL files are in the bucket |
| g | Tailscale operator, external-dns reads the tailnet IP | Operator chart 1.106.6 with the OAuth client of S3 (Secret `operator-oauth`); a `LoadBalancer` Service with `loadBalancerClass: tailscale`; `curl` from the Mac; external-dns chart 1.24.0 (app 0.24.0), Cloudflare provider, `--dry-run` | ✔ The Service gets a tailnet (`100.x`) IP and a `ts.net` name, and answers from the Mac over the tailnet. external-dns (dry run) logs `CREATE spike-web.staging.kruzer.app A` in the `kruzer.app` zone; it drops the CNAME to the `ts.net` name, as it should. Two findings for T4: the annotation prefix is `external-dns.kubernetes.io/` since 0.22 (the `alpha` one is ignored), and `--domain-filter=staging.kruzer.app` also filters **zones**, so the zone `kruzer.app` is skipped unless `--zone-id-filter=<zone id>` is set too (the domain filter still scopes the records) |
| h | Sizing inputs | `kubectl get nodes` (allocatable), `kubectl describe nodes` (allocated), `kubectl top` | ✔ Allocatable as §3 computed: `e2-standard-4` 3.92 vCPU / 13.4 GiB, `e2-standard-2` 1.93 vCPU / 5.9 GiB (19.3 GiB in total). **CPU requests are worse than estimated**: GKE's system pods and Cilium request **1.55 CPU** (0.95 + 0.60; §3 assumed ~1.0), and 2.35 GiB of memory. Their use is 0.15 CPU and 1.24 GiB (Cilium: 0.07 CPU, 0.4 GiB). §3 recomputed below |
| i | Every image has an amd64 manifest | **Deviation**: the `local` VM was stopped, so the list comes from `scripts/render.sh` (every image Argo CD deploys, plus the CNPG Postgres image) instead of `kubectl get pods -A` on `local`; `docker manifest inspect` for each | ✔ All 21 images have an `amd64` manifest. Three Docker Hub reads timed out once and passed on retry. RKE2's own images are left out: GKE does not run them |

**§3 recomputed** (h; rechecked without OpenBao in §3, 80% CPU and 78% memory): CPU requests 0.90 (platform) + 0.1 (rest of phase 2) + 0.2 (staging-only) + 2.0 (two sandboxes) + **1.55** (system, measured) = **~4.75 of 5.85 (81%)**, against 72% estimated: still under the 85% line of the CPU fallback. Memory use ~15.2 GiB of 19.3 (79%), under the 80% line. A sandbox's whole CPU fits on each node (1.33 free on `small`, 2.97 on `general` before the platform). **The pick holds with little margin**; T7 measures the whole cluster, and the fallbacks of §3 stay as they are.

**What changes in later tasks**:
- **T2**: the CloudNativePG principals get `roles/storage.objectUser` **and** `roles/storage.legacyBucketReader` on the backup bucket (§7 says only the first). ~~The OpenBao principal's KMS grants are confirmed as written.~~ No OpenBao or KMS on `staging` since the 2026-12-22 amendment (§7).
- ~~**T5**: the staging override for OpenBao holds the `plugin` stanza and the seal.~~ **Not approved** (Juank, 2026-12-22): `staging` drops OpenBao and uses GCP Secret Manager (§7, ADR 0024). The (e) row stays as the record of what was found.
- **T4**: external-dns uses the `external-dns.kubernetes.io/` annotations and `--zone-id-filter` (the Cloudflare zone ID is not a secret); the operator's chart is 1.106.6, external-dns' 1.24.0.
- **T9**: the `ObjectStore` API group is `barmancloud.cnpg.io`; plugin v0.16.0 with cert-manager v1.22.0.
- **Cleanup**: deleting the Tailscale operator leaves its own device on the tailnet. The spike removed it through the API, with the same OAuth client.

**Spike cleanup**: the cluster, the VPC and its firewall rules, the PVC disks (namespaces deleted before the cluster), the bucket (with its IAM bindings), the KMS key's IAM bindings, the key version (`DESTROY_SCHEDULED`; the empty key ring `kruzer-spike` stays, at no cost), the tailnet devices, and the `kruzer-spike` entry `gcloud` wrote to `~/.kube/config`.

**T2 — `infra/gke/` in Terraform** (2026-12-22, Terraform 1.17.3, google provider 8.12.0). The cluster came up as 1.36.6-gke.1403000 on `regular`. Spot prices in the catalog on the day: $0.00337 per vCPU-hour and $0.000454 per GiB-hour in `us-west4`, as §3 says. Deviations and findings:

- **The parameters live only in `clusters/staging/infra.yaml`**: both modules read it with `yamldecode(file(var.infra_config))`. No tfvars file, and nothing repeated. It also holds the VPC's CIDRs (pods `10.48.0.0/14`, T3's `ipv4NativeRoutingCIDR`) and the CNPG ServiceAccounts that write backups (`backupWriters`). The cluster module reads the foundation's outputs (bucket, project number, nodes' identity) through `terraform_remote_state`.
- **The nodes have their own service account** (`kruzer-nodes`, `roles/container.defaultNodeServiceAccount` only, in the foundation), not the Compute Engine default one, which can hold Editor on the project. Not in §4: a hardening default, for Juank to confirm in the PR.
- **A maintenance window**: a maintenance exclusion is refused without one. The window is daily, 4 h from 08:00 UTC (05:00 in Buenos Aires). The "no minor upgrades" exclusion ends at 1.36's end of support, 2027-08-09 (`UNTIL_END_OF_SUPPORT`).
- **No default node pool**: on 1.36.4+ `remove_default_node_pool` is deprecated; leaving out `initial_node_count` and `node_config` creates none.
- **`up.sh` enables the Cloud Resource Manager API with `gcloud`** before Terraform, next to the state bucket: the provider reads the project through it before it can enable anything.
- **Budget credit types**: the API refuses `FEE_UTILIZATION_OFFSET`, and silently drops `RESELLER_MARGIN` (a reseller-only type), so a second run re-added it every time. The list is the six that hold: committed-use (both), `DISCOUNT`, `FREE_TIER`, `SUBSCRIPTION_BENEFIT` and sustained-use. `PROMOTION` stays out. Which type the GKE free tier credit shows up as is read in the billing report once a month has cost (T7).
- **The billing account ID leaked through the budget's resource ID** (`billingAccounts/<ID>/budgets/<uuid>`), which `sensitive` does not cover: lesson 0038. The foundation's Terraform output goes through a filter.
- **`make lint` steps 6 and 7 skip an environment with only `infra.yaml`**: `staging` has no `values.yaml` until T4.
- **Criterion 1's cycle, run once before any data**:
  - `make infra-down` destroyed the cluster module's 10 resources, and the foundation and its budget stayed.
  - `make infra-up` recreated the cluster, with "No changes" for the foundation.
  - `make infra-destroy ENV=staging CONFIRM=staging` destroyed both modules (10 + 12); only the state bucket stayed.
  - `make infra-up` recreated everything, and a second run reported "No changes" for both modules.

**T3 — Cilium, the contract and the make targets** (2026-12-22):

- **Cilium 1.20.5** is installed by `infra/gke/up.sh` with `helm upgrade --install --wait`, from `infra/gke/cilium-values.yaml` (T1's GKE values, two operator replicas) plus `ipv4NativeRoutingCIDR` from `infra.yaml`'s `podsCidr`. It is upgraded only when the chart version or the values differ from the release's, so a re-run adds no Helm revision (1 revision after two runs). Its version is `cilium.chartVersion` in `infra.yaml`, checked as exact by `make lint`.
- **The contract**: `get-credentials --dns-endpoint` writes to a temporary file through `KUBECONFIG`, so `~/.kube/config` is never touched (T1 found `gcloud` writes there by default). Its names become `kruzer-<env>`, as on `local`. The domain is `domain` in `infra.yaml` (`staging.kruzer.app`).
- **Shared code**: `infra/gke/gke.sh` reads and checks the config (plain names before any `gcloud`, `kubectl` or `helm` argument, lesson 0035) and holds the kubeconfig and the waits; `terraform.sh` sources it.
- **`make sleep` / `make wake`** resize every pool with `gcloud container clusters resize` (`sleep.sh` and `wake.sh`). Wake took 2 min 43 s to 2 `Ready` nodes with Cilium OK. `rke2-local` maps them to `multipass stop` and `start`.
- **`make check-tools`** adds `infra/<provider>/tools` to the common list, which lost `multipass`.
- **`make verify`** runs `infra/<provider>/verify.sh` last when it exists (`gke`'s comes with T7).
- **From nothing in one run**: after `make infra-down ENV=staging`, one `make infra-up` created the cluster (10 resources), installed Cilium and wrote the contract: 2 nodes `Ready`, `cilium status` OK, kubeconfig mode 600 with no static credential.
- **`gcloud get-credentials` backs up an existing kubeconfig**: given an empty `mktemp` file, it left an empty `kubeconfig.*.backup` in `~/.kruzer/staging/` on every run. `write_kubeconfig` now points `KUBECONFIG` at a file that does not exist yet, in a private temporary folder; a re-run leaves no backup and the kubeconfig unchanged.
- **`make up ENV=local` still passes**: its first run after starting the stopped VM failed at the ExternalSecrets resync after the unseal (the External Secrets webhook timed out while the VM warmed up). That is the known flake from phase 2, seen the same morning before any T3 change. The infra layer had completed, and a second run passed. `make sleep` and `make wake ENV=local` stop and start the VM, and the node comes back `Ready`.

**Review of PR 2** (reviewer and security reviewer, 0 blockers; every should-fix and nit applied, each new check seen failing once):

- **Each database writes only under its own prefix of the backup bucket.** `roles/storage.objectUser` carries an IAM condition, `resource.name.startsWith("projects/_/buckets/<bucket>/objects/<namespace>/")`. `legacyBucketReader` is a legacy role and takes no condition: it lets Barman read the bucket's metadata and list names, not other prefixes' content. Tested from a pod as `litellm/litellm-db`: writing `litellm/probe` 200, writing `backstage/probe` 403, list and bucket get 200, deleting its own object 204.
- **Backups that are deleted or overwritten are recoverable for a while, then gone**: noncurrent versions are deleted after 7 days (before, versioning kept them forever), and soft delete keeps a deleted object 7 more days.
- **Nodes**: Shielded VM secure boot and integrity monitoring (the pools were recreated; Cilium came back OK).
- **The billing ID stays in the foundation run**: it runs in a subshell with `TF_LOG`/`TF_LOG_PATH` unset (a debug log would hold the API requests unfiltered); `perl` is a required tool.
- **`make infra-destroy` takes `CONFIRM` only from the command line** (`$(origin CONFIRM)`): one left in the shell's environment does not pass. Seen refusing.
- **`node_pools` errors stop the script**: they were inside `< <(...)`, where `die` only ends the subshell. Seen: a bad pool name stops `make sleep` before any resize.
- **`make infra-up` on a sleeping cluster** stops after Terraform with "asleep: run make wake" (33 s), instead of waiting 10 min for nodes.
- **Cilium is skipped only when its release is `deployed`** with the same chart and values (Helm 4 has no `-a`: `--deployed --failed --pending`).
- **The kubeconfig** is set to 600 on every run, and a `trap` removes the temporary folder on any failure.
- **`make lint` without Terraform** (someone working only on `local`) skips the Terraform checks with a warning; CI always runs them. Lint also checks that every module asks for the same `required_version`, which CI reads from `foundation/`. Seen failing: a module on `= 1.17.2`, a Cilium version `1.x.2.3`; and the CI step's `sed` on `>= 1.17` gives no version, so the step exits 1. `verify.sh`'s plain-name check on `provider` was seen failing on `../x` with the same code run on its own (no cluster on `staging` for `make verify` yet).
- `docs/architecture.md` now names both providers and the `tls` key.
- **Second round**: `node_pools` reads `yq` before looping and refuses an empty pool list (`up.sh` checks it before Terraform, and Terraform has the same precondition on the cluster resource, not on the `for_each` node pools, where an empty map means it never runs); lint fails a module with no `required_version` and a non-exact version inside a one-line provider map; `perl` is in `infra/gke/tools`. Seen failing: an empty `nodePools` stops `make sleep` before any resize; both lint cases. Lesson 0039 records why `< <(...)` hid the failures.

**What changes in later tasks** (from this review):
- **T9**: each CloudNativePG `ObjectStore` uses `gs://<bucket>/<namespace>/` as its destination: the IAM condition refuses anything else.
- **T4**: `down.sh` deletes the LoadBalancer Services and the PVCs before destroying the cluster module. GKE creates forwarding rules, firewall rules and disks for them, which would outlive the cluster and block the VPC's destroy (the T1 spike's cleanup found the same).

**T5 — Secrets: the Mac as source of truth, Secret Manager on `staging`** (2026-12-23, PR 3a `infra/gke-secrets`, done before T4 by Juank's decision of the same day). Deviations and findings:

- **A minimal `staging` overlay comes with T5**: T5's in-cluster checks need Argo CD, ESO and the stores running, and the overlay was T4's. `clusters/staging/values.yaml` enables only Argo CD, ESO, the two stores (`gcpsm`) and the demo; `overrides/argocd.yaml` turns Argo CD's Ingress off until T4 brings an ingress controller (without one, Argo CD stays `Progressing`). T4 builds on it.
- **The catalog** (`platform/secret-stores/catalog.yaml`, 24 values, 31 keys on `local`, 33 on `staging`) replaces `PROVIDED_SECRETS` and `openbao-init.sh`'s seeds. Several values may share a key, one field each (the Tailscale client ID and secret), so the old "one path, one value" rule is gone: a key's JSON payload is built from every value that targets it, plus its fixed fields. The field names reach `jq` as `--arg`, never as program text (lesson 0035).
- **The GCP facts reach the stores through the contract**: `infra/gke/up.sh` writes `gcp.project`, `gcp.location` and `gcp.cluster` into `cluster.yaml` from `infra.yaml`, and bootstrap injects them into the root app like the domain. Nothing is repeated in `clusters/staging/`.
- **The layout move ran early, on the real `~/.kruzer/`**: a test meant for a scratch folder ran with an empty `KRUZER_HOME` after a `&&` chain stopped, and the script fell back to the default. It did exactly the planned move (12 values: 7 to `shared/`, 2 to `local/`, 3 to `staging/`; nothing overwritten, deleted or printed). The leftover `github-app.pem`, byte-identical to `github-app-key`, was deleted with Juank's OK. Tests on scratch folders now set the path in its own command and use `${T:?}`.
- **Switching `local` to the flat keys**: `make up` loaded all 31 flat keys next to the 31 old paths; once Argo CD (pointed at the branch) had moved every `ExternalSecret` to the flat keys and all were `Ready`, the next `openbao-init.sh` deleted the old paths (it only deletes when no `ExternalSecret` names a key with `/`). The values were the same, so no Secret changed.
- **The cluster's `principalSet` works for `services_shared_*`**: a service namespace's `ExternalSecret` and a direct call both read `services_shared_ghcr-pull`. The fallback of one binding per namespace is not needed.
- **ESO refetches on restart**: with ESO scaled to 0 (Argo CD's reconcile of the `external-secrets` app paused with `argocd.argoproj.io/skip-reconcile`), a version written straight to Secret Manager was not in the demo Secret after 90 s; seconds after ESO came back, it was. §7's note that a restart does not refetch is wrong for ESO 2.15.0.
- **kubeconform reads the rendered file by path, named `.yaml`**: rendering `staging` too made a stdin flake in kubeconform 0.8.0 nearly certain. The first fix passed an extensionless temp file, which kubeconform skips: lint checked 0 resources and passed, until `qa` caught it. The file is now `rendered.yaml`, and lint fails when kubeconform counts 0 resources (lesson 0040; both seen failing).
- **Checked on the real systems**:
  - `local`: `make verify` 116 ✔, 1 ✘ (CI status of the branch commit Argo CD follows: no PR yet). New checks: every catalog key equals the Mac's values by hash; only flat keys under `secret/`; own key read, another service's key 403; the demo value round trip, then the Mac's value back.
  - `staging`: `terraform apply` 33 secrets and 33 bindings, then "No changes"; 31 values written, 2 not on the Mac yet (`github-oauth-client-secret`, S4; `argocd-backstage-token`, issued once the portal runs); a second load writes 0 and the version count stays 31; no project-wide Secret Manager role; one cluster in the project; the 11 generated values differ from `local`'s by hash.
  - Terraform's state holds no value: `grep -cFf` of 4 generated values on both states gives 0 (1 on a scratch state with a planted value).
  - Isolation, each seen failing once with a binding added and then removed: a service namespace's `ExternalSecret` on a `platform_*` key or another service's key is not `Ready` (`PermissionDenied`), and `platform-secrets` refuses the namespace; a pod there calling Secret Manager with its metadata token gets 403 for both, 200 with the binding.
  - Lint, each seen failing once on a planted fault (then reverted): an `ExternalSecret` key outside the catalog, and a field outside its key; a catalog name with `_`, `../x` and `-x`; `services_shared_ghcr-pull` without `clusterWide`; an unknown generator (`secrets-generate.sh` stops before writing anything).
  - On a scratch home: a second `secrets-generate.sh` run keeps every SHA-256; a `644` file and a `755` folder are refused (the check `make up` runs first, in `bootstrap.sh`); a value given to `make secret-load` is in `<home>/shared/secrets/<name>`, mode 600, before the backend is reached (seen with the backend step failing).
  - `make unseal ENV=local` unsealed OpenBao after the VM started.
  - A change loaded with `make secret-load` reached an `ExternalSecret` with `refreshInterval: 1h` in 1 s; with the resync step removed, it had not arrived after 150 s. One enabled version per secret.
- **Moved to T7, as a hard gate**: "a sandbox pod in `agent-runs` cannot reach the metadata server" needs `agent-runs` on `staging`, which T5's minimal overlay does not deploy.
- **Security review: the sandboxes share the identity that reads `agent-runs`' secrets.** The sandbox Jobs set no `serviceAccountName`, so they run as `agent-runs/default`, which `service-secrets` (and so its bindings) uses: on `staging` a sandbox that reached the metadata server could read every agent's LiteLLM key, the MCP token and the GHCR token; on `local` the same holds for OpenBao's Kubernetes auth. Today only the egress policy (`platform/agents/templates/network-policies.yaml`) stops it. **For Juank to decide before T7**: (a) the sandbox Jobs run as a dedicated ServiceAccount with no bindings or OpenBao role (a change in `kruzer-agent-runtime`'s Job spec and `platform/agents`), keeping `default` for ESO; or (b) `service-secrets` uses a dedicated reader ServiceAccount per service namespace instead of `default`. Claude recommends (a): smaller, and it removes the identity from untrusted code. **Decided 2026-12-23: (a)** ([ADR 0025](../../docs/decisions/0025-sandbox-service-account.md)). The sandboxes run as `agent-runs/agent-sandbox` (no RBAC, no OpenBao role, no binding; token not mounted), and a run gets only what the runtime hands it: its own LiteLLM key, the agents' shared MCP token (`mcp-agents`, phase 2 plan D8), its per-run result token (D3) and, for a private repo, a short-lived read-only GitHub token (Q2). `make verify` checks the account reads no Secret. Done in PR 3c, before T7: its first version asked `kubectl auth can-i … --all-namespaces`, which only sees cluster-wide grants, and passed with a planted RoleBinding in `agent-runs`; it now reads each namespace's rules. Seen failing on that RoleBinding and on OpenBao's role widened to `agent-sandbox`. Review of PR 3c: the check is now an allowlist (only the self-review rules every account gets; a planted `create pods/exec` RoleBinding fails it), lists every OpenBao role (a new role naming `agent-sandbox` fails it), repeats the positive control after the loop, and a second check fails on any pod in `agent-runs` not running as `agent-sandbox` without a token (seen with a pod as `default`). On `gcpsm`, `make verify` shows the `principalSet` gap as a KNOWN GAP. Second security pass: only a refused login (exit 10 in the pod) counts as a refusal, and an accepted one is revoked as root, so a token that cannot revoke itself no longer passes; any `kubernetes`, `jwt` or `oidc` auth mount besides `kubernetes/` fails the check. Seen failing on a role bound to the glob `agent-s*`, which OpenBao accepts and the name check does not see, and on a second `jwt` mount. Second code-review pass: the account name (`platform/agents` values, medium tier) reached kubectl as an argument unchecked, so `--server=…` would have sent the kubeconfig's credentials elsewhere (lesson 0035). Lint and both verify functions now require a plain name; both refused a planted `--server=https://example.invalid`. Third pass: `bao token revoke -` exits 0 and revokes nothing (a token created, "revoked" that way, still resolved), so earlier runs left their test logins live until the TTL (15 min or less, the service role's policy or `default`). The snippet now uses `bao write auth/token/revoke token=-` and fails if the token still resolves. With `agent-sandbox` deployed: the check passes clean; it fails on a role bound to `agent-s*` (login accepted, then revoked); OpenBao's token accessors stay at 11 before and after a run. **Raised for Juank (decided 2026-12-23: both, as T5c and T5d / ADR 0027)**: an admission policy that rejects `agent-runs` pods not running as `agent-sandbox` (today it is detected by `make verify`, not prevented), and a separate store reading `services_shared_*` with ESO's own identity, which would close the staging gap. **Still open on `staging`**: `services_shared_*` is bound to the cluster's `principalSet` (D17), which includes `agent-sandbox`. Until that changes, only the metadata-server block (T7) keeps a sandbox from the GHCR token there.
- **Review, applied**: `openbao_load_key` logs and fails on its own (it ran inside `$(...)`, where `set -e` is off, so a failed write logged "written"); `secrets_load_keys` and bootstrap capture the backend before `case` (lesson 0039); `catalog_has` and the lint key match no longer `grep -q` after a pipe (lesson 0003); `home-backup.sh` reads modes with the BSD/GNU fallback and checks `~/.kruzer`'s own mode (700); `secret-load` names the keys left waiting for another value; the Secret Manager version list is captured before the loop; old OpenBao entries are checked before reaching the root shell; docs and comments use flat keys. Each guard was seen failing once on a scratch home or a stubbed OpenBao. Second pass (both reviewers: 0 blockers): one `file_mode` helper in `lib.sh` tries GNU `stat -c` first (BSD `stat -f` first printed filesystem text on Linux and broke the check, in `verify.sh` too); symlinks at the top of `~/.kruzer` and a linked `~/.kruzer` are refused; `tls` must read `true` or `false` before the token script sends a credential; old OpenBao entries are read line by line (no globbing). Not changed: lint matches `ExternalSecret` keys against every environment's keys (commented), and `catalog_rows` runs `yq` per call (slow but correct; caching later if it matters).
- **T5b closed (2026-12-23)**: after PR 63's merge and `make up ENV=local`, `make verify ENV=local` gave 119 ✔ and 0 ✘. Both sandbox checks pass.
- **Security review, applied**: the three new secrets scripts are high tier in `.github/risk-tiers` (from the next PR on, since the file is read from the base branch); `verify.sh` and `openbao_load` validate the catalog before keys reach OpenBao's root shell; `argocd-backstage-token.sh` uses `https://` when the contract says `tls: true`; secrets folders refuse symlinks; key parts are split without globbing; `home-backup` refuses an existing `.partial` file.

**T4 — The `staging` overlay: ingress, TLS, DNS and Tailscale** (2026-12-24, PR 3b `infra/gke-platform`). Deviations and findings:
- **The tailnet Service moved to the `tailscale` app** (lesson 0041). §6 had it as Traefik's main Service; its address needs the operator, which needs ESO and the stores (waves -1, 0), while Traefik and Argo CD are in wave -3: the waves would never advance. Traefik's main Service is now the public one (the `webhooks` entrypoint on the reserved IP, 443 only, GitHub's ranges), which GCP serves alone. `traefik/traefik-tailnet` (web 80, websecure 443) is created by the `tailscale` app and selects the same pods. Ingress status therefore shows the public IP; DNS does not use it. The traffic split of §6 is unchanged.
- **New contract key `publicIP`** (ADR 0001 update): `infra/gke/up.sh` writes Terraform's `ingress_ip`; bootstrap injects it with `tls` as `cluster.publicIP` and `cluster.tls`. `render.sh` uses fake values for `gke` environments only.
- **`webhooks` listens on 9443 in the pod**, not 8443 as §6 says: the chart's `websecure` already uses 8443. Outside it is 443.
- **external-dns**: `sources: [service]`, so only the two Traefik Services with an `external-dns.kubernetes.io/hostname` annotation make records. The owner ID is `cluster.name` (`kruzer-staging`), not `kruzer-gke`, which §5 named before the cluster was called `kruzer-staging`. `--txt-wildcard-replacement=wildcard`, because Cloudflare refuses a TXT owner record carrying `*`. The zone ID is in `clusters/staging/values.yaml` (`components.externalDns.cloudflareZoneId`, checked as 32 hex characters).
- **GKE's system namespaces** (`gke-*`, `gmp-*`) are reserved from `clusters/staging/values.yaml` (`systemNamespaces`, passed to the services app), so `gke-` stays out of `platform/`. The base list uses `kube-*` instead of the three `kube-` names, and gains `cert-manager`, `external-dns`, `tailscale` and `shared`.
- **Let's Encrypt answered 404 "Certificate not found" to the first finalize**, after the DNS-01 challenge was valid: a known transient problem of its replicas (community.letsencrypt.org, "Getting intermittent 404 from let's encrypt, when finalizing an order"). cert-manager would have retried in 1 h; a retry forced through the Certificate's `Issuing` condition (what `cmctl renew` does) issued it at once. No configuration change.
- **Results on `staging`** (Argo CD following this branch, `repo.revision` reverted before merge):
  - Every app `Synced`/`Healthy`: `argocd`, `traefik`, `cert-manager`, `external-dns`, `tailscale`, `external-secrets`, `secret-stores`, `secrets-demo`, `root`.
  - `dig +short argocd.staging.kruzer.app` → `<tailnet IP>` (tailnet); `hooks.staging.kruzer.app` → `8.228.14.205` (the reserved IP).
  - From the Mac on the tailnet: the certificate is `CN=*.staging.kruzer.app` from Let's Encrypt (`YE2`); `https://argocd…` → 200 with HSTS; `http://argocd…` → 308 to `https://`.
  - The public IP: 443 and 80 time out from the Mac (outside GitHub's ranges), and from a pod too (Cilium applies the source ranges in the cluster). Through the public Service's cluster IP (the `webhooks` entrypoint) `portal`, `argocd` and `hooks` all get 404: no UI is routed there, whatever the `Host`.
  - The portal's links rendered with `tls: true` and OpenBao off: `https://` for the portal, Argo CD and Grafana, no `OPENBAO_URL`; `local` renders them as before. Elsewhere `local`'s render changes in backend-neutral ways (ADR 0026): the services AppProject's reserved list (`kube-*`, `kruzer-verify-*`, the new platform namespaces and `shared`; `cert-manager.io` and `traefik.io` objects refused) and, with T6, the capacity dashboard. None of it was checked on `local` (Local debt).
  - Checks seen failing once (lesson 0017), each then restored: lint's reserved-namespace check on `tailscale` removed from the list; the GKE portability rule on a `networking.gke.io` line in `platform/traefik/values.yaml`; the namespace check of `make verify` on a planted `planted-ns-test` namespace on `staging` (then deleted); the no-Mac-workaround grep on a planted `--leader-election-lease-duration` line.
- **Waiting on later steps**: the portal sign-in over HTTPS (criterion 5) needs Backstage on `staging` and the OAuth App of S4; the Prometheus `scrapeInterval: 30s` line needs monitoring on `staging` (T6). `make up` still prints `http://` URLs: T7 (`make urls` from `tls`).
- **T4's Prometheus line, closed with T6**: the rendered and the running Prometheus on `staging` have `scrapeInterval: 30s`.

**T6 — Prometheus persistence and the capacity dashboard** (2026-12-24, PR 3b). Deviations and findings:
- **Monitoring is on on `staging`** (same chart and version as `local`), with `clusters/staging/overrides/monitoring.yaml`: a 10 Gi claim on the default StorageClass (no class named, so nothing GKE-specific), `retention: 7d`, `retentionSize: 8GB`, a 2 Gi memory limit.
- **The dashboard has ten panels, not nine**: §8's item 3 (CPU and memory per namespace) is two panels. It is a plain ConfigMap in `platform/monitoring/manifests/` (that source is not a chart), JSON inline, `uid: kruzer-capacity`, with a `cluster` variable. Restarts and pending pods filter on `> 0`, so they are empty while nothing restarts or waits.
- **Prometheus shows its flags normalized**: `7d` as `1w`, `8GB` as `8GiB` (its size units are binary). The retention check compares seconds and bytes; the first version compared strings and failed against a correct Prometheus.
- **`verify.sh`'s UI helpers follow the contract's `tls`** (`http_code`, `grafana_api`, `prom_api`): brought forward from T7 so the T6 checks run on `staging`. The rest of T7's `tls` work stays there.
- **Results on `staging`**: the claim is `Bound`; the flags are `1w` and `8GiB`; after `kubectl delete pod` of Prometheus, `count(up)` at a time an hour before the restart returned 18. Every panel query returns data through Prometheus' API (one query per target, `$cluster` as `.*`); the restarts and pending queries without their `> 0` filter return 0. `make verify ENV=staging`: the namespace, ingress and observability sections pass (the other failures are T7's: service isolation on Secret Manager, CI for a branch commit).
- **Seen failing once** (lesson 0017): the dashboard check with the ConfigMap's removal committed on this branch (pruned by Argo CD, then restored by a revert commit); the retention check against `1d` in place of the Git value.
- **Prometheus memory**: 554 Mi just after a restart, against the 2 Gi limit. **After 19 h up** (2026-12-28, no restarts): 694 Mi, a peak of 742 Mi (36% of the limit), and about 630 to 730 Mi from the fourth hour on. The limit stays at 2 Gi (§8 would lower it if it could): the 7 days of retention that ask for the headroom are not full yet. Juank accepted the 19 h reading in place of the 24 h one, which was not taken.
- **Juank looked at the dashboard** (2026-12-28): OK. T6 is closed; its checks on `local` are on the "Local debt" list.
- **Review (PR 3b), applied**:
  - The services and platform-components AppProjects refuse `cert-manager.io`, `acme.cert-manager.io`, `traefik.io` and `traefik.containo.us` objects. This stops a service repo from getting a valid certificate for a platform host from the cluster's issuer, or attaching an `IngressRoute` to an entrypoint.
  - external-dns reads only Services in `traefik` (`--namespace`).
  - `docs/operations.md` has the tailnet grant that limits `tag:k8s` to the admins.
  - `kruzer-verify-*` is reserved: make verify's own test namespaces, one without the service label, could otherwise fail the namespace check while Terminating.
  - The retention check requires both values: a guard on the configuration (it reports the override as incomplete), not a cluster check, so it was not planted.
  - external-dns with `--namespace traefik`, synced on `staging`: the pod's args hold `--namespace=traefik` and `--zone-id-filter`, its log shows no deletion, and `dig` still gives `argocd.staging…` → `<tailnet IP>` and `hooks.staging…` → `8.228.14.205`.
- **Raised for Juank, not done here (security review)**: a service namespace could still name the `webhooks` entrypoint on a plain Ingress (making it public), create its own `LoadBalancer` Service (public, no source ranges, or `loadBalancerClass: tailscale`), or carry `external-dns`/`tailscale.com` annotations. It is not exploitable today, because `services` and the agents are off on `staging`. Proposed: a ValidatingAdmissionPolicy for namespaces labelled `kruzer.io/service`, like T5c's, with a `make verify` check, as a gate in T7 before services run on `staging`.

**T5d — The `shared-secrets` store** (2026-12-24, PR 3e `infra/shared-secrets`, D18, ADR 0027). Deviations and findings:
- **The IAM checks are in a new `infra/gke/verify.sh`**, which `make verify` already runs when it exists (§4). It reads every secret's policy from Google, not from Terraform's state, and compares each with its store's account: stricter than D18, which only asked about `services_shared_*`. The project-level check refuses any role, not only Secret Manager's, for any ServiceAccount of the cluster, alone or as a set, in the project's policy and its ancestors', and any role that opens the secrets (`owner`, Secret Manager's, custom roles) for a Google service account or a group. T7 extends the script.
- **"No RBAC beyond ESO's own grants" cannot hold as written.** Other accounts can already create pods, tokens or Secrets in every namespace: Kubernetes' and GKE's control plane, Argo CD, cert-manager and the Prometheus operator. The check is an explicit allowlist of those (`reader_extra_grants` in `scripts/verify.sh`), and names anyone else. It also covers workload templates, exec, impersonation, token Secrets and acting as ESO (its token, `patch pods`, `nodes/proxy`). Juank approved the list by merging #68. It sees RBAC only, not GKE's IAM roles. A new operator with such a grant (CloudNativePG in T7) fails it until it is added on purpose.
- **The reader's name is written twice**, in `platform/secret-stores/values.yaml` and in Terraform, like ESO's own account. `infra/gke/verify.sh` takes it from the values file, so a mismatch fails.
- **Lint** also reads an entry's own `sourceRef.storeRef`, refuses a search (`find`) through `shared-secrets`, and requires `shared` in `reservedNamespaces`.
- **Results on `staging`** (Argo CD following this branch, reverted before merge): Terraform replaced one binding and nothing else. `shared-secrets` is `Ready`; `ghcr-pull` reaches a service namespace through it, and GHCR accepts the credential. `shared-secrets` refuses `platform_demo_example` and `services_agent-runs_litellm-create-pr` with `PermissionDenied`. An `ExternalSecret` on `services_shared_ghcr-pull` through `service-secrets` is refused too.
- **`make verify ENV=staging`** still fails on two checks of T7: a service's own key (the throwaway value is only written to OpenBao) and `service-secrets`' scope (it reads OpenBao's role).
- **`local` was not checked** (stopped, ADR 0026): the render stands in. There the store has `service-secrets`' role and account.
- **Seen failing once** (lesson 0017), each then removed:
  - IAM: the `principalSet` binding itself, before Terraform ran; `agent-sandbox` as an extra member of `services_shared_ghcr-pull`; the reader bound to the two refused keys, which also made both `ExternalSecret`s `Ready`; a project-level `secretAccessor` for the `principalSet` (planted with an expired condition, so it never granted anything); on a dump of the project's policy, a service account with `secretAccessor`, a group with `owner` and a custom role are named, and a person with `owner` is not; a catalog key with no secret; another reader name in the values file.
  - Kubernetes: a RoleBinding to `create serviceaccounts/token` on the reader; a pod running as it; a service namespace whose `ghcr-pull` reads through `service-secrets`. The allowlist was also run against a dump of the cluster's RBAC with planted grants: `edit`, `cluster-admin` for a ServiceAccount written as a User, the group of every ServiceAccount, `patch deployments`, `patch pods`, `get pods/exec`, `get nodes/proxy` and a token for ESO are named; a token for another account, a Role in another namespace and `view` are not.
  - Lint: `services_shared_ghcr-pull` through `service-secrets`; a `platform_*` key through `shared-secrets`; `shared` removed from `reservedNamespaces`.

**T5e — The network policy of the service namespaces** (2026-12-24). Built in `platform/services` and `platform/agents`. Tested first on a throwaway kind cluster (Kubernetes 1.37, Cilium 1.20.5, Argo CD's chart 10.20.2), then on `staging` with planted namespaces and the rendered resources applied by hand, all removed. Each refusal was seen answering without the policy.

| On `staging` | Without | With |
|---|---|---|
| From a service: `https://api.github.com` | 200 | 200 |
| From a service: another service, Prometheus (pod and Service), the metadata server, the Kubernetes API (Service and `10.0.0.2`), a node's kubelet, a public host on port 80 | all answer | none answers |
| Into it: a pod with Traefik's labels outside its namespace | 200 | no answer |
| Into it: the real Traefik through an Ingress; Prometheus' target; the pod's probes | work | work |
| From a planted `agent-runs`: `github.com` / `www.google.com`, `api.anthropic.com` | 200 / no answer | 200 / no answer |

- **With `agent-runs` no longer excluded** (kind), a sandbox reached `api.anthropic.com` and `www.google.com`: the exclusion is what keeps criterion 4. `www.google.com` stands in for `example.com`, which did not answer from the test machine even without a policy.
- **The API server's IP** on GKE is `10.0.0.2`, inside the excluded ranges: no extra exclusion. **The DNS-based endpoint** answers 401 to a valid ServiceAccount token (`TokenReview` accepts the same token).
- **A service's repo only creates or changes objects in its own namespace: it works**, and more simply than planned. No platform app renders a `Namespace`, and the ones Argo CD creates (`CreateNamespace`) carry no tracking annotation, so any tracked `Namespace` is refused: no need to tell the applications apart. Seen with the real Argo CD (kind): refused, a `Namespace` with another name, `agent-runs` with Pod Security `privileged`, a service's own namespace with looser labels, and a ConfigMap in another service's namespace that forged the annotation (Argo CD overwrites it), also as a hook. The runtime's own `deploy/overlays/staging` is admitted.
- **Found in review, before the merge**: the tracking rule had no `scope`. A binding's `namespaceSelector` does not skip cluster-scoped objects, so it refused every one Argo CD applies (ClusterRoles, CRDs, `service-default` itself). Applying by hand had hidden it: no tracking annotation. Now `scope: Namespaced`; the real Argo CD synced `platform/services` and `platform/agents` from scratch on kind and created and updated a ClusterRole, and synced `external-dns` and `secret-stores` on `staging`, with the rules on.
- **Found in review: deletes.** With a `PreSync` hook named after an existing namespace, a service's repo made Argo CD **delete that namespace** (kind). A fifth policy, `service-namespace-deletes`, refuses any namespace delete by Argo CD's controller; seen working. The same trick on an object of **another service's namespace** (a hook, or `Force=true,Replace=true`) still deletes it before the new one is refused: admission cannot tell which application asks. **Open, for Juank**: it only destroys, and his review as code owner stands in front of it. One AppProject per service, or Argo CD with an account per namespace, would close it.
- **A repo whose `Namespace` is the destination's** does not sync at all if it holds nothing else: Argo CD reports `Synced` and creates nothing. Harmless.
- **An Ingress without a class** is admitted on `staging`: Traefik is the default class, and Kubernetes fills it in before the policy runs.
- **Added to the design**: `gateway.networking.k8s.io/*` is refused by both AppProjects (another way in), and so are `ExternalName` Services, by the `ClusterIP` rule.
- **`make verify`**: seven checks under "services". The two policies are compared whole with a literal in the script, and each rule is seen refusing on a dry run. Seen failing on kind: the metadata range removed; `agent-runs` not excluded; the DNS rule opened to everything; the runtime's exception on every pod; an extra cluster-wide policy; a `NetworkPolicy` in a service namespace; `cilium.io` allowed in one project; a binding at `[Warn]`; four rules turned into `true`; the scope back to `*`; a rule without `UPDATE`; the Pod Security half of the namespace rule dropped (these two on `staging`); a namespace without Pod Security. They run on `staging` once T7 enables `services`; the two about the policy and the two about admission were run there by hand.
- **GKE refuses `externalIPs` by itself**, before the policy runs, so `make verify` probes `NodePort` instead.
- **Left for T7**: the lines that need `services` and the agents on `staging`, and `ghcr-pull` in a service namespace with the admission rules on.

**T5c — The admission policies of `agent-runs`** (2026-12-24, PR 3d `infra/sandbox-admission`, ADR 0025). Built in `platform/agents/templates/admission.yaml`: `agent-runs-pods` and `agent-runs-token-secrets`. Tested on a throwaway kind cluster (Kubernetes 1.36.4, Argo CD's chart 10.20.2), with Argo CD applying `platform/agents` from a local git repository, so no planted fault reached the public history. Only the CRDs of ESO and Cilium were there, not the operators. Nothing was changed on `staging`.
- **Seen on kind**, with the Jobs and the token Secret created as the runtime's ServiceAccount:
  - A Job as `default` creates no pod and shows `FailedCreate`, naming the policy. A Job as `agent-sandbox` runs to completion with no token in its container.
  - The token Secret is refused. The same Secret, and a pod as `default`, are admitted in another namespace.
  - With the ServiceAccount's `automountServiceAccountToken: true`, a pod that leaves the field unset is refused by the volume rule: the policy sees the volume Kubernetes injects.
- **Ephemeral containers: the task named the wrong verb.** They are added with `PUT` or `PATCH` on `pods/ephemeralcontainers`, so RBAC asks for `update` or `patch`; a check on `create` alone would miss the real grant. The check reads the three verbs.
- **"No account besides cluster admins" cannot hold as written.** On `staging`, Argo CD's controller and server and Kubernetes' garbage collector have the grant too. The check is an explicit allowlist of those and `system:masters`, and names anyone else (Juank's decision of 2026-12-24). It passes with `staging`'s RBAC (read-only run). It sees RBAC only, not GKE's IAM roles.
- **Added to the task**: `make verify` also tries each rule with a server-side dry run, as T5e does (Juank's decision of 2026-12-24). T5e's helpers (`adm_bound`, `adm_probe`) moved out of the `services` block; T5e's two admission checks still pass on kind with its policies, and fail without them.
- **Seen failing on kind**, each planted through Git and then removed: each of the four rules turned into `true`; a rule without `UPDATE`; `failurePolicy: Ignore`; the bindings on another namespace; the bindings at `[Warn]`, and a token Secret made meanwhile; a RoleBinding in `agent-runs` granting `update`, `patch` or `create` on `pods/ephemeralcontainers` (planted by hand).
- **Raised for Juank (security review; approved by Juank on 2026-12-25, as T5g)**: the volume rule names only `serviceAccountToken`. A projected `podCertificate` source, or an inline `csi` volume whose driver asks for the pod's token, could also carry a credential. It would be `agent-sandbox`'s, which has nothing bound to it, so it gives no access today. Proposed: accept only `secret`, `configMap` and `downwardAPI` as projected sources, and refuse `csi` volumes. T5g's review widened the second part to an allowlist of volume types: a `persistentVolumeClaim` or `ephemeral` volume can use the same kind of driver.
- **Left for T7**: the same refusals on `staging`, one fault planted there (the bindings at `[Warn]`), `make verify ENV=staging`, and the runtime's own pods admitted (a Job like the runtime's since 2026-12-25, tasks.md T7).

**T5g — The volumes a pod in `agent-runs` may use** (2026-12-25, PR 3i `infra/sandbox-volumes`, ADR 0025). T5c's volume rule in `agent-runs-pods` is now two allowlists, one for volume types and one for projected sources; the other rules did not change. Tested on a throwaway kind cluster (Kubernetes 1.36.4, Argo CD's chart 10.20.2, the CRDs of ESO and Cilium), with Argo CD applying `platform/agents` from a local git repository. Nothing was changed on `staging`.

| `--dry-run=server` | T5c's rules | T5g's rules |
|---|---|---|
| Projected `serviceAccountToken` | refused | refused, sources rule |
| Projected `podCertificate`, `clusterTrustBundle` (gates on) | admitted, field kept | refused, sources rule |
| `csi`, `persistentVolumeClaim`, `ephemeral` | admitted, field kept | refused, types rule |
| `emptyDir`, `secret`, `configMap`, `downwardAPI`, `projected` with the three sources | admitted | admitted |

- **`podCertificate` and `clusterTrustBundle` need feature gates that are off by default** in 1.36 (`PodCertificateRequest`, `ClusterTrustBundle`, `ClusterTrustBundleProjection`). With them off, the API server drops the field without a warning and the policy sees an empty source (lesson 0045). They were turned on in kind's API server for the test. **On `staging` they are off too** (read on 2026-12-25, `v1.36.6-gke.1403000`), so those two probes of `make verify` only show there that an empty source is refused; the expressions are compared in any case.
- **An empty projected source** (`sources: [{}]`) is refused as well.
- **A Job like the runtime's** (an `emptyDir` and a Secret), created as the runtime's ServiceAccount, completes with no token in its container. **With the ServiceAccount's `automountServiceAccountToken: true`**, a pod that leaves the field unset is refused by the sources rule.
- **Seen failing on kind**, planted through Git, one at a time: `ag_admission_bound` and `ag_admission_works` with each of the five rules (four for pods, one for Secrets) turned into `true`, with `configMap` missing from the types, and with the bindings at `[Warn]`. `ag_sandbox_pods`, with pods planted meanwhile: one with an `ephemeral` volume, one with a `serviceAccountToken` source, and one with an empty source, which T5c's version of the check let pass. With the bindings back at `[Deny]` that last pod kept running and the check kept failing until it was deleted.
- **Not covered**: which Secret of `agent-runs` a pod mounts (ADR 0025).
- **Left for T7**: `make verify ENV=staging` with these rules, and the runtime's own pods admitted (a Job like the runtime's since 2026-12-25, tasks.md T7).

**T5f — One AppProject per service** (2026-12-24). Built as §10 describes it: the chart `platform/service-project`, the ApplicationSet `service-projects`, and one generator and one list of refused kinds shared by everything in `platform/services`. Tested on a throwaway kind cluster with Argo CD's chart 10.20.2, the rendered charts and T5e's admission rules on; a list replaced the GitHub generator, and local Git repos the services'.

- **The deletes are closed.** With a shared project, a `PreSync` hook and a `Force=true,Replace=true` resource deleted another service's ConfigMaps, and admission refused only what came after. With one project each, Argo CD refuses the whole sync (`namespace svc-b is not permitted in project`) and both objects keep their UID.
- **Names**: `cnpg-system`, `kube-x`, `gke-x`, `default` and `kruzer-agent-runtime` without its topic got a project with no destinations, and deployed nothing. `platform` and `platform-components` deployed in their own namespaces and changed no existing project. `traefik` was skipped, and the platform's Application kept its UID and source. `1e3`, `true` and a name of 63 characters each got their own namespace, with the list generator, which skips the name filter.
- **From the design's trial (§10), not repeated with the final charts**: `traefik` taken over when it is not excluded. An Application did wait for its project here too: `services` created none until the projects existed.
- **The real generators** (the organization's public repos, without credentials) take only `kruzer-agent-runtime`, in `platform-components`. `make verify`'s checks of the generators and the projects passed on it. It did not sync on that cluster, which had no `ServiceMonitor` kind, so its namespace's labels were checked on a planted service instead; T7 sees the runtime sync.
- **Archiving** removes the Application, its resources, its project and `project.<repo>`. **An Application whose sync keeps failing takes longer**: Argo CD waits for the operation in course, retries included, before it deletes (over 5 minutes, until the operation was ended by hand). It was already so before this change. `argocd app terminate-op <repo>` ends it.
- **The ApplicationSet's `refresh` annotation can be left behind**, and then setting it again does nothing. `verify-e2e` removes it first.
- **`make verify`**: five checks. Seen failing on kind: a second destination; a `!` destination; a refused kind removed from a service's project and from `platform-components`; no finalizer; any repo as source; a project that allows a reserved namespace; a service in the shared project; the old project `services` still there; a namespace without its label; the two generators with different exclusions; both without a name; `service-projects` with an error. After the reviews, also: any topic, every branch, a service's Application without its label, and a project with no Application. **`make lint`**: two checks, seen failing with a platform Application missing from the list, a `!` destination, a list that may be empty, and the name without quotes.
- **`apps/templates/services.yaml` and `_helpers.tpl` are now `high`** in `.github/risk-tiers`: they say which repo and branch the projects come from.
- **Left for T7**: the lines that need `services` on `staging`: the hook case between two real services, `make verify-e2e` with its new steps (not run yet), and the GitHub API calls.

**T7, first PR — A service cannot make itself public or take a platform host** (2026-12-25, `infra/gke-verify-exposure`, ADR 0028). Juank approved the gate proposed in PR 3b's review, the host rule and having no exceptions on 2026-12-25.

- **The gate's text named "a platform host" but no case looked at it.** What already covered it, and what did not:

| Way to a platform host | Before | Now |
|---|---|---|
| The first rule of an Ingress | the ApplicationSet writes `<repo>.<domain>` over it | the same, and admission |
| A second rule (`portal.<domain>`) | open | refused: every rule has the host `<namespace>.<domain>` |
| A rule without a host | open: with a long path it wins over the portal's rule (Traefik orders by the rule's length) | refused |
| A repo called `portal`, `grafana`, `prometheus`, `alertmanager`, `bao` or `hooks` | open: the ApplicationSet itself gives it the host | reserved names; `make lint` compares them with the rendered hosts |
| An Ingress with `spec.tls` | open: Traefik served a service's own certificate for `portal.<domain>` (found in review, seen on kind) | refused |

- **Both reviewers feared a rule injected through the path or `router.pathmatcher`; it does not work** on Traefik 3.7.20: it quotes hosts and paths, and only takes `Path`, `PathPrefix` and `PathRegexp` as matchers (`pkg/provider/kubernetes/ingress/kubernetes.go`). On kind, routers with backticks and double quotes in the path, at priority 99999, were loaded with the text inside the path, and the portal kept answering at its host; the annotation was logged as invalid. It depends on this version of Traefik: recheck it when it is upgraded.
- **Traefik reads annotation names in any case** (lesson 0046): `router.entryPoints` works too, so the rule ignores case.
- **`loadBalancerClass` is covered by T5e**: Kubernetes only takes it with `type: LoadBalancer`, which is refused. **`tailscale.com/expose` on a `ClusterIP` Service was not**: the annotation rule covers it.
- **The rules without the services**: they live in the `services` app, so they could not reach `staging` before it. `components.services.applicationSets: false` leaves both ApplicationSets out; `make verify` then checks that no ApplicationSet exists.
- **Seen working without the rules** (kind, Kubernetes 1.37, Traefik 3.7.20): a service answered on the `webhooks` entrypoint, on `portal.<domain>/stolen` through a second rule, and on a long path of the portal through a rule without a host. With the rules, each is refused with its own message.
- **Seen failing**: on kind, `svc_admission_bound` and `svc_admission_works` with each of the four new rules turned into `true`, and with an entrypoint rule that does not ignore case; `make lint` with `hooks` and `portal` not reserved.
- **On `staging`** (following a test branch, deleted afterwards): the app `services` synced with no ApplicationSet. By hand, `LoadBalancer`, two `loadBalancerClass` values, the `webhooks` entrypoint, a `tailscale.com` annotation and the host `portal.staging.kruzer.app` were refused, and a compliant Ingress admitted. `make verify ENV=staging`: 71 ✔ and 3 ✘, all expected: the two OpenBao-only checks (T7's second PR) and CI, which does not run on a test branch. With the entrypoint rule planted as `true` through Git, `svc_admission_bound` and `svc_admission_works` failed (run on their own, not the whole `make verify`).
- **Not checked on `staging` before the merge**: the `spec.tls` rule, added from the review after that run (seen on kind only). `make verify ENV=staging` from `main` checks it before the next PR.
- **Taking an app out of Git leaves its resources**: the platform's Applications have no finalizer, so going back to `main` removed `services` and orphaned its policies, the planted one included. They were deleted by hand, by their tracking annotation. The agents' test (T7's fourth PR) has to do the same.
- **The runtime's webhook** (phase 2, T14) needs an exact exception to the entrypoint and host rules; it is in that task.

**T7, second PR — The checks and scripts on GKE** (2026-12-26, `infra/gke-verify-checks`). It turns nothing on.

- **First, `make verify ENV=staging` from `main`** with the first PR merged: 72 ✔ and the two OpenBao-only ✘. The `spec.tls` rule was seen refusing on `staging`, by hand.
- **The scheme comes from the contract's `tls`** (`platform_scheme` in `scripts/lib.sh`) in `verify.sh`, `verify-e2e.sh`, `make urls`, `make mcp-setup` and the sign-in callback `make up` prints.
- **A service's own key on Secret Manager**: `make verify` writes a throwaway value on OpenBao. On Secret Manager a new secret's IAM binding can take minutes to work, so the key is in the catalog (`verify-isolation`, not sensitive, `staging` only) and Terraform binds it to `kruzer-verify-isolation/default` like any service's.
- **`service-secrets is scoped`** on Secret Manager checks that the store authenticates as the requesting namespace's own account; `infra/gke/verify.sh` checks the bindings, the real boundary. The copies of the agents' keys are compared by hash there too (seen running only when LiteLLM is on, third PR).
- **New checks** (§14): valid certificate, redirect to HTTPS and 404 on the public entrypoint for every UI host; one public load balancer; its source ranges against GitHub's API; the project's only cluster; the budget with its alerts (the billing ID goes through stdin and is never printed).
- **From the reviews**: the 404 probe asks one path per host, so the routes' configuration is checked too, and the public load balancers are read from Google's forwarding rules, which also show what a GKE-class Ingress or a Gateway would create. `make down` refuses a sleeping cluster, because Tailscale's operator must run to release its Service, and waits for Argo CD's controller to be gone.
- **The public entrypoint is asked through a tunnel to Traefik**, because the load balancer drops everyone but GitHub. The control is the same host answering on `websecure`.
- **`make down`** deletes the LoadBalancer Services and the volumes first (T4's pending line, lesson 0047).
- **Seen failing**: each new check with one planted fault, on copies of the scripts and without touching `staging`; the release on kind without its cordon.
- **`make verify ENV=staging`** from the branch, before the review fixes: 80 ✔; the only failures are `verify-isolation`'s, whose secret `make up ENV=staging` creates (Juank's permission pending). The checks the reviews changed were run again on their own.
- **`make up ENV=staging`** (Juank's permission) then created only that secret and its binding, and `make verify ENV=staging` passed whole for the first time: 83 ✔.
- **Not tried**: `make down` itself against `staging` (the rebuild of T7's sixth PR), and `verify-e2e.sh` (fifth PR).

**T7, third PR — CloudNativePG, Argo CD's GitHub credentials, LiteLLM and the portal** (2026-12-26, `infra/gke-verify-base`).

- **`components.cloudnativePg.enablePDB`** (`false` on `staging`, unset on `local`) reaches both databases. Seen on kind with the pinned operator: by default a single-instance cluster gets a PodDisruptionBudget, and turning `enablePDB` off removes it. The new check of `make verify` failed with the budget and passed without it.
- **CloudNativePG's operator joins the list of who may act as `shared-secrets-reader`** (T5d): it creates pods and Secrets in every namespace.
- **The check of the sandboxes' `mcp-agents` copy** needs `agent-runs`, so it only runs where the agents are on.
- **Before the merge**, the portal's Argo CD token must be in Secret Manager (`ENV=staging scripts/argocd-backstage-token.sh`, the step `make up` runs): done on 2026-12-26, it lists applications and a sync answers 403. Without it `backstage-secrets` is `Degraded` and the sync fails; Argo CD stops retrying after about 20 min and `make up` does not sync the app again (found in review, from Argo CD's documented behaviour, not seen). If it happens: load the token, then sync `backstage` by hand. T7's sixth PR rebuilds from an empty cluster, where `make up` issues the token right after the root app: it shows whether that is soon enough.
- **Raised for Juank (security review)**: `litellm`, `backstage` and `cnpg-system` have no network policy, so any platform pod reaches LiteLLM, the databases and the portal, all but `/metrics` behind a credential. Services are kept out by `service-default`, and the agents are off. **Approved by Juank on 2026-12-26 as T5h**, its own PR before the agents'.
- **CPU requests before this PR**: 2.15 of 5.85; it adds about 0.31 (portal 0.1, LiteLLM 0.1, two databases 0.1, operator 0.01).
- **After the merge** (2026-12-26): every app healthy in about 4 min, `make verify ENV=staging` 120 ✔, and Juank signed in to the portal. CPU requests: 2.46 of 5.85 (42%).

**T5h — The network policy of LiteLLM and the portal** (2026-12-27, PR 3j `infra/platform-network`).

- **Before the policy** (seen on `staging`): a pod of any other namespace connected to LiteLLM, the portal and both databases.
- **The callers come from Hubble**, but for the agents' (`agent-runs` and the runtime, to LiteLLM and to the portal's MCP): they do not run on `staging` yet, so those rules come from the design. T7's fourth PR checks them. The portal's agent callers are an addition to T5h's text, which only named Traefik.
- One caller was not expected: on GKE the API server reaches a pod (a webhook, or `services/proxy`) through `kube-system`'s `konnectivity-agent` pods, so they are allowed to LiteLLM (`make verify` asks it that way) and to the operator's webhook. Whoever may use `services/proxy` passes too; LiteLLM still asks for a key.
- **The runtime cannot reach LiteLLM or the portal yet**: its own egress rule (`platform/agents`) only opens the API server, and `service-default` leaves the private ranges out. Phase 2's T10 opens it, with `make verify`'s copy of that policy.
- **DNS is limited to the cluster's names and each app's hosts** (security review): with every name allowed, a key could leave inside a query. The sandboxes' policy still allows every name; proposed for phase 2, not changed here.
- **LiteLLM's prices come from its image** (`LITELLM_LOCAL_MODEL_COST_MAP`): by default it can read them from GitHub on start. For the two models in use both lists had the same prices. A new model, or a price change, needs an image that knows it.
- **The portal reaches four hosts of GitHub**, which are also the way to any repository its App can write: the policy does not limit that.
- **LiteLLM's allowed host is in the policy's template**, not in `values.yaml` (both reviews): that file is medium, and a host added there could merge without Juank. The policies' templates are high now, with fixed cases in `make lint`.
- **`cnpg-system` has one too** (security review): its operator reads the Secrets of every namespace and had an open way out. It keeps the API server and the databases' status port.
- **On `staging`**, following a test branch: LiteLLM, the portal and the operator were started again under the policies, the key sync ran, and the operator's webhook refused a bad `Cluster`. Hubble showed no drop but the checks' own probes.
- **The checks of `make verify`** try the connections. Before the policies the ones on callers and on outside hosts failed; with them all pass, and each was seen failing with a planted target (an open port, an allowed host, a namespace without a policy).
- **Two mistakes in the checks, found by running them**: Python also tried IPv6, which the cluster does not have, and that error hid the timeout; and `getent hosts` looks an address up in DNS, which the DNS rule now refuses.
- A name the DNS rule refuses answers "temporary failure in name resolution", not "no such host": read it as the policy when a new host fails.
- **Not seen**: a first install under the policies (the initdb Jobs, LiteLLM's first migrations), which T7's sixth PR does; more than one Postgres instance; and `local` (stopped, ADR 0026), where they only render: check there that names resolve, since the DNS rule knows GKE's search domains (`**.internal`) and not the VM's.

**T7, fourth PR — The agents' namespace** (2026-12-27, `infra/gke-verify-agents`). `components.agents` is on in `staging`. Everything below was seen while `staging` followed a test branch, before the merge; every pod ran as `agent-sandbox` with no token.

- **The gate passed: a sandbox does not reach the metadata server.** A Job with phase 2 D9's spec got no answer from `169.254.169.254` (80 and 988), `169.254.169.252` (988) or `metadata.google.internal`, nor from the token endpoint. The same pod reached the hosts it may, so the probe works.
- **Network** (criterion 4 on the real cluster): the five hosts of `baseEgressFQDNs` answer (443), and so do LiteLLM (4000) and the portal's MCP (7007), which T5h's rules had only by design. `example.com`, `api.anthropic.com`, `1.1.1.1`, the API server, Argo CD and LiteLLM's database do not.
- **T5c and T5g**: each refusal of their Verify lines names its policy and its rule; a Job as `default` creates no pod (`FailedCreate`); a Job like the runtime's, created as the runtime's ServiceAccount, completes. The real runtime is phase 2's T10.
- **Seen failing**, one at a time through Git: the bindings at `[Warn]`; a token Secret made meanwhile; a RoleBinding that patches `pods/ephemeralcontainers`; `automountServiceAccountToken: true` on the account (the injected volume is refused by the sources rule); `example.com` on the allowed list (it answers from a sandbox).
- **`make verify` now compares the sandboxes' whole policy** with a literal, and refuses a second one (found in review: it only refused `api.anthropic.com`, so `example.com`, or a rule with only ports, would have passed). Written after the test on `staging`: seen passing and failing on copies of the policy that ran there. A new host, or a policy for one agent, fails until the script knows it.
- **Argo CD does not remove a token Secret that leaves Git** (lesson 0048): the planted one was deleted by hand.
- **Afterwards** `staging` went back to `main`, and what the test left (`agent-runs` and the cluster-wide objects of the `agents` app) was deleted by hand, so the merge installs it from nothing.
- **Raised for phase 2's T10** (security review), before the first real sandbox: the sandboxes' DNS rule allows every name, and their MCP token can call `create_service`.
- `make verify ENV=staging`: 138 ✔ and 1 ✘, "CI green", which never passes on a test branch.
- **Not tested**: `podCertificate` and `clusterTrustBundle` (gates off on GKE, lesson 0045); the path between a sandbox and the runtime, and the runtime's to the API server (T5e's lines, with the services, fifth PR); two sandboxes at once (sizing, sixth PR).

**T5i — A service gets nothing from an operator's own identity** (2026-12-27, `infra/services-own-stores`, ADR 0029). Found in the security review of T7's fifth PR, which waits for it.

- **Both holes were real on `staging`**, from a planted namespace with the service label: a `SecretStore` with no credentials read `platform_demo_example` as ESO's own account, and a `ServiceMonitor` with `bearerTokenFile` got Prometheus' token (only lengths were printed). No service had been deployed from `main`.
- **Terraform** replaced the 20 bindings of `platform_*` and nothing else; a second plan had no changes. ESO's own account has no binding left.
- **After it**, the same store gets `PermissionDenied` where admission does not apply (a namespace without the label), and the monitor that asks for the token is never scraped, while a plain one next to it is. In a service namespace both are refused, each with its rule's message.
- **Nothing of the platform broke**: every `ExternalSecret` was read again with the new account, and no Prometheus target was down. The `ghcr-pull` ones ignore a forced refresh (their `ClusterExternalSecret` removes the annotation): `backstage`'s was seen at its hourly one.
- **Wider than the finding**: PushSecrets, generators and the other kinds of the Prometheus operator are refused too, and a service's `ServiceMonitor` has an allowlist of fields, because a relabeling can point Prometheus at any address. From the reviews: recorded series, `Endpoints` and `EndpointSlice` are refused, and Grafana only loads dashboards from `monitoring` and `litellm`.
- **Still open** (ADR 0029): Prometheus follows a redirect from a service's `/metrics`, with no credentials and without the service seeing the answer.
- **Seen failing**: the IAM check, the account check and the check that ESO reads nothing, before Terraform ran; the bindings at `[Warn]`; Prometheus allowed to read files; the refused kinds, on a copy of the live `platform-components` with one removed. After the reviews: the rule for recorded series removed; a `SecretStore` made before its namespace had the label; a scrape pool left out of Prometheus' answer; the lint rules on a copy; Grafana's namespaces and the condition of `platform-secrets`, on copies of the live objects. The check of every service's project only runs with services on: T7's fifth PR.
- **The order matters**: Terraform and Git change apart, so `main`'s stores cannot refresh between one and the other. The Secrets already in the cluster stay.
- `make verify ENV=staging`: on the test branch, 142 ✔ and 1 ✘ before the reviews, 144 ✔ and 1 ✘ after most of their fixes. The ✘ is "CI green", which never passes on a test branch. The check of Grafana's namespaces came later and was run alone, with its section. `render.sh` now refuses the fields of an Application it does not render: `helm.parameters` would have undone a setting that lint saw as right.

**T5i, after the merge** (2026-12-27, #82): Terraform ran from `main` (20 bindings, for the third time: after the test on the branch, `main`'s had been put back until the merge). In between, `secrets-demo` was `Degraded` for a few minutes, as expected, and recovered with a refresh. `make verify ENV=staging` from `main`: 146 ✔, 0 ✘. `qa`: 11 ✅, 0 ❌; what was seen before the change, and most of the checks seen failing, rest on this record.

**T5j — Where Prometheus may connect** (2026-12-27, `infra/prometheus-egress`, ADR 0029). Juank's decision on what T5i left open, before any service is deployed.

- Before it, Prometheus' pod reached Argo CD, the metadata server and the internet.
- The list comes from its live targets and from Hubble. It has no DNS: targets and Alertmanager are found by address.
- **The redirect was real**: a planted service's `/metrics` answered 302 to a pod of another namespace, and Prometheus called it on every scrape. With the policy it gets nothing, while the same service's plain endpoint stays up.
- **Nothing else changed**: the 19 targets of the platform stayed up, also after Prometheus started again under the policy, and it still sends to Alertmanager. Hubble's only drops were the probes' and the redirect's.
- **Seen failing**: the check of where it connects, without the policy; the check of the targets, with LiteLLM's rule removed.
- **Found in review**: the first version of that check failed for the wrong reason (its control did not know Alertmanager's answer), so its first ✘ proved nothing. It was run again, printing what each address answers.
- **Not closed**: a redirect to another destination Prometheus scrapes (ADR 0029). `followRedirects: false` in the template and in the existing repos would close it.
- `make verify ENV=staging`, on the test branch: 147 ✔ and 1 ✘, "CI green", which never passes there.

**T5j, after the merge** (2026-12-27, #83): `make verify ENV=staging` from `main`: 148 ✔, 0 ✘. `qa`: 7 ✅, 0 ❌ and 2 for Juank, who accepted this record for them: the redirect before and after the policy, and the checks seen failing, which cannot be repeated without planting the fault again.

**T5c, T5g and T5h, `qa` on `staging`** (2026-12-27): 12 ✅, 8 ✅ and 7 ✅, 0 ❌. About half were seen live; the planted faults and the sandbox pods rest on the records above, some of them on kind (T5g). T5h's sign-in to the portal, with its policies on, was done by Juank on 2026-12-27, before the merge of #80.

**T7, fifth PR — The services** (2026-12-27, `infra/gke-verify-services`). `applicationSets: false` is gone: `staging` deploys every repo with the topic and the overlay, today only `kruzer-agent-runtime`. Everything below was seen while `staging` followed a test branch, before the merge.

- **The runtime** got its project (`platform-components`), its namespace's labels and `ghcr-pull`, and was `Synced`/`Healthy` in under a minute.
- **Its network** (T5e's lines): a sandbox gets 200 from its port. A pod with the runtime's labels gets 401 from the Kubernetes API; one without them, in the same namespace, gets no answer from the API. Neither reaches the metadata server, LiteLLM, or another pod of the namespace.
- **From another service's namespace** (T5e), also with the runtime's pod label: a public address answers on 443; the runtime's pod, its Service, the API server and the metadata server do not.
- **`make verify-e2e ENV=staging`** ran three times, all OK: 37, 32 and 32 ✔ (the first also archives), with nothing left in Argo CD, the cluster or the catalog. The deploy took 97 to 141 s from the merge of the bump.
- **Between two real services** (T5e, T5f), planted one at a time on `main` of a disposable service, each PR opened by the agents' App and approved by Juank:

| Planted in service A | Refused by | Message |
|---|---|---|
| A `PreSync` hook named like B's Service | A's project | `namespace <B> is not permitted in project 'service-<A>'`; B's Service kept its UID |
| A `NetworkPolicy` | A's project | `resource networking.k8s.io:NetworkPolicy is not permitted in project service-<A>` |
| An `ExternalSecret` in B's namespace | A's project | `namespace <B> is not permitted …` |
| Its own `Namespace`, without the label | Admission, `service-namespaces` | `a namespace is never managed from a repo` |
| The `Namespace` `agent-runs` | Admission, `service-namespaces` | The same; `agent-runs` kept its UID and labels |

- **The two `Namespace` cases met the tracking rule, not the label rule**: Argo CD's annotation is refused first. The label rule is seen on the dry runs of `make verify` and on kind.
- **A hook alone does not start a sync** (lesson 0049): the first check looked too early and saw `Synced`. The next bump ran it.
- **A failed sync holds back the next commit**: each fault's retries were ended by hand (`argocd app terminate-op`) to see the next one.
- **GitHub API calls, measured** (T5f): 22 every 2 min with three services, 18 with one, and about 25 an hour with the generators off. With seven repos in the organization both times, that fits one call to list, one per repo, **archived ones included**, and one per service, for each of the two sets: 60 × (1 + repos + services) an hour. So 540 an hour with a pass every 120 s, of 5,000, and the limit near 40 services, sooner if archived repos are not deleted. The formula fits these readings; it was not checked in Argo CD's code. Juank then raised `requeueAfterSeconds` to 300, which by the same formula moves the limit to about 100 services: three passes in a row, about 5 min apart, used 18 calls each with one service, so 216 an hour.
- **Checks seen failing on `staging`**, through Git: a private range no longer excluded; the bindings at `[Warn]`; one more cluster-wide policy; a kind no longer refused. A `NetworkPolicy` in a service's namespace could not be planted that way: `service-own-namespace` refuses the platform's own app too. That fault was only seen on kind.
- **"Traefik running" failed once** from `main` with Traefik healthy (the same pod for two days, no restart). The check had one attempt of 5 s; it has three now, and was seen failing with the name of a deployment that does not exist. The cause was not found.
- `make verify ENV=staging`: on the test branch, with the services on: 151 ✔ and 1 ✘, "CI green", which never passes there. It is the first run of the check of every service's project with the kinds T5i refuses.
- **`make verify-e2e` again**, with T5i's and T5j's rules and the 300 s pass: 37 ✔, 0 ✘, archived with nothing left. Deployed 179 s after the bump's merge.
- **`qa`**: T5e 11 ✅ and 2 for Juank; T5f 4 ✅ and 3 for Juank; 0 ❌. This second `verify-e2e` and the measured API calls close three of the five. For the other two Juank accepted this record: the traffic with and without the policy (T5e), and the attacks on a project done on kind before the merge (T5f; `Force=true,Replace=true` was never tried on `staging`).
- **Not tested**: the runtime launching its own Jobs (phase 2's T10); more than three services at once.
- **After the test** `staging` went back to `main`, with the services off until the merge. The namespace `kruzer-agent-runtime` stays, and is used again when they are back.

**T7, fifth PR, after the merge** (2026-12-27, #84): `make verify ENV=staging` from `main`, with the services on: 152 ✔, 0 ✘.

**T7, sixth PR — Sizing, sleep and wake, the rebuild** (2026-12-27, `infra/gke-verify-close`).

- **Sizing** (§3), with the whole platform and two sandboxes with phase 2 D9's spec, one on each node, nothing `Pending`:

| Requests | Without sandboxes | With two | Limit |
|---|---|---|---|
| CPU, of 5.85 | 2.47 (42%) | 4.47 (76%) | 85% |
| Memory, of 19.3 GiB | 5.9 GiB (31%) | 8.9 GiB (46%) | 80% |

- **The pools stay as they are** (D2). A third sandbox would only fit on `general` (`small` is at 92% of its CPU), and would take the CPU requests to about 93%, over the line. The two sandboxes only slept, so memory under real load was not measured: with them idle, `kubectl top` gave 8.9 GiB in use, by chance the same as the requests.
- **`make sleep`**: 0 nodes in 6 min 50 s, with the platform running. **`make wake`**: 2 nodes ready in 3 min 44 s, and every app healthy 5 min 43 s after it started, on the same volumes. `make verify` afterwards: 152 ✔, 0 ✘.
- **`make down`**, its first run against `staging`: 16 min 40 s, 44 resources destroyed. Nothing of the cluster was left in the project: no node, disk, address, load balancer, firewall rule or network. The operator's device stays in the tailnet, and Juank removed it by hand before the next step.
- **`make up` from an empty cluster**: 14 min 22 s, with no secret to load by hand (34 keys already in Secret Manager), and then it **failed** at the portal's Argo CD token: the script used Argo CD's public address once, a minute before the first certificate existed (lesson 0051). A second run finished it in 4 min 37 s, with no Terraform change and every app healthy.
  - Fix: `scripts/argocd-backstage-token.sh` waits up to 10 min for that address to answer. Tried on its own: it gives up on an address that never answers and on a bad certificate, waits for a server that starts late, and does not wait for one already up.
- **T5h's policies on a first install**: both databases and LiteLLM's first migrations came up under them, and its three keys were created again. Juank signed in to the portal on the rebuilt cluster.
- `make verify` on the rebuilt cluster: 152 ✔, 0 ✘.
- **A third `make up`**, with the fix: 0 Terraform changes, 0 secrets written, the token kept. The Deployments, StatefulSets, DaemonSets, Services, Secrets and ConfigMaps kept their UID and generation, except `konnectivity-agent`, which GKE scales.
- **A real Spot preemption, during that run**: Google took the `general` node (`compute.instances.preempted`) with Argo CD, Traefik and Tailscale's operator on it. GKE created it again and every app was healthy about 4 min later, with nobody doing anything. The new wait in the token script covered the gap; without it that `make up` would have failed as the first one did, or issued a token it did not need.
- **The second rebuild** (Juank's decision, to see the fix on an empty cluster). `make down`: 16 min 51 s, nothing left. `make up` then stopped after 6 min, once Terraform had made the cluster: GKE still gave no node count, and the script read that as a sleeping cluster (lesson 0052).
  - Fix: `nodes_wanted` reads the size asked of each pool's instance group. Tried on `staging`, and with a stubbed `gcloud` for a sleeping cluster, a pool with two groups, no pools, a failed read and the empty answer.
  - `make up` again, on a cluster with nothing but its nodes: 11 min 40 s to every app healthy. The token script waited for the first certificate, the case that had failed.
  - `make verify` afterwards: 152 ✔, 0 ✘. One more `make up`, with every fix of this PR: 4 min 18 s, nothing changed.
- **Not seen: one single `make up` from nothing to the end.** The first rebuild needed a second run, and the second stopped after Terraform and was finished by another one. Each cause is fixed. The token script's wait was seen working on a cluster with no certificate yet; `nodes_wanted` on `staging`, but not in the first minute of a new cluster, where the old read failed. Juank accepted it so on 2026-12-28; T11 has the line that checks it, while no data matters.
- **From the reviews**: two other waits of `make up` took a failed read for "nothing pending" (`bootstrap.sh`, `wait-apps.sh`); fixed, and tried with stubs. Left as it is: `secrets-load.sh` writes a new version when it cannot read the last one, which is only one version too many. The "asleep" message was only seen with a stub: try `make infra-up` at the next `make sleep`.
- **The planted faults, as the task lists them** (`qa` found that several had only been tried on copies of the scripts, and that the redirect's had failed for another reason: its test host did not resolve). Planted on `staging` through a test branch, one at a time; each made only its own checks fail:

| Fault | Check that failed |
|---|---|
| `TLSStore` on a self-signed certificate | valid HTTPS certificate |
| The redirect removed (`http://` answers 404) | `http://` redirects |
| The portal also on `webhooks` | 404 on the public entrypoint; no route names it |
| A second port on the public Service | the only public Service; the project's forwarding rule |
| One of GitHub's ranges removed | the load balancer's source ranges, naming it |
| The retention override removed | **none, at first**: see below |

- Every fault was reverted: `staging` is back on `main`, the test branch is deleted, and the checks above pass.
- **The retention check was blind** (lesson 0053): Prometheus already kept 10 days, and the check read the 7 it had started with. It reads the limits Prometheus applies now, and was seen failing on the same fault.
- With stubs: Prometheus' volume `Pending` or missing, and a second cluster in the project. The capacity dashboard, the isolation on Secret Manager and the sandbox FQDN policy were seen failing on `staging` before (T5, T6 and the fourth PR).
- `make verify` with the checks of this PR: 152 ✔, 0 ✘. A run before it had 1 ✘, in Prometheus' connections: the Mac went to sleep during that check (its power log shows it), and nine tries by hand answered as expected.

**T8 — The Go template deploys to `staging`** (2026-12-28, `infra/gke-t8-close`). The code was merged on 2026-12-24 (kruzer-portal #19, kruzer-agent-runtime #6); this closes what waited for T7. `staging` followed `main`, with the portal image built from #19 (`ba7fb77`).

- **The template's tests**: CI green on `main` of the portal at `ba7fb77`, with the template test in both variants (with and without MCP).
- **`check-bump.sh`**, the same file in the template and in the runtime. Seen refusing in both, on throwaway repos with each one's overlays: another file, only `local`, only `staging`, two different tags. A good bump passes.
- **`make verify-e2e ENV=staging`**: 37 ✔, 0 ✘. The bump set `f047d23` in both overlays, Juank approved it, and the service was deployed 154 s after the merge was seen, then archived.
- **The runtime's bump** (kruzer-agent-runtime #7) set `7378046` in both overlays. The Application is `Synced`/`Healthy` on `staging`, on that image.
- **No merged bump opened another one**, in the service (checked by hand: `verify-e2e.sh` does not look) or in the runtime. In both, the merge was made with `GITHUB_TOKEN`, which starts no CI on `main`, so the step "is this push only a merged bump?" did not run. What shows that step working is the test of #19 on a rendered repo, #6's run of the runtime's CI steps on a clone, and `qa`, which ran its condition by hand with both repos' overlays.
- **A red `ci` run on every bump PR is expected**: GitHub holds the workflow of a PR opened with `GITHUB_TOKEN` for an approval, and it ends as `failure` without running any job. The status that counts is the `ci` the bump job posts.
- **`qa`**: 15 ✅, 0 ❌ and 2 for Juank, that both bumps were approved by him: the service's he confirmed on 2026-12-28; the runtime's (`human-approved` on #7, 2026-12-24) is confirmed by his merge of this PR.
- **`followRedirects: false` is not in the template** (Juank, 2026-12-28): admission refuses the field today, seen on a dry run on `staging`. It is on the "Technical debt" list of `tasks.md`.

**T9 — Postgres backups to GCS, and a tested restore** (2026-12-28, `infra/gke-backups`, ADR 0030). The design was approved by Juank before it was built; T9 and T10 go in separate PRs. Everything below was seen on `staging` while it followed a test branch.

- **The plugin's Role would have opened every Secret** (lesson 0054), found by reading its code before installing it: with Workload Identity its list of Secret names is empty, which in RBAC means all. The plugin now has no right on Secrets, and an admission policy takes the rule out. With the policy removed (planted), Kubernetes refused the plugin's Role: "attempting to grant RBAC permissions not currently held".
- **The network**: the bucket's host, the metadata server and that host's DNS name, only for the databases' pods, were enough: the first WAL arrived seconds after the restart. Nothing else had to be opened.
- **The bucket outlives the cluster**: each cluster archives under its own ID, from the contract. `make up` wrote it with 0 Terraform changes. Seen on this cluster only: T11 starts by recreating it, which is the real test.
- **Turning it on restarts both databases once.** The first scheduled backup of `litellm-db` ran before its pod had the plugin and failed (`requested plugin is not available`), and a failed one is not repeated until the next day: a backup by hand fixed it. On a new cluster the pod has the plugin from its start, so it should not happen; T11 shows it.
- **Data without spending**: LiteLLM answers `mock_response` for a key with `allow_client_mock_response`. Ten calls with temporary keys (1 h, deleted) left ten rows with their cost, and no call to Anthropic. The rows stay until T11 recreates the cluster.
- **The restores**, with the commands of `docs/operations/postgres-backups.md`, in `kruzer-verify-restore`. The four spend rows written after the base backup came back through the WAL:

| | Source | Restored |
|---|---|---|
| LiteLLM: spend rows, their sum, hash of the rows | 10, 0.000111, equal | 10, 0.000111, equal |
| LiteLLM: keys, migrations | 3, 265 | 3, 265 |
| Portal: catalog entities, hash of their IDs, databases | 12, equal, 18 | 12, equal, 18 |

- Ready in 83 s (LiteLLM). The grants (read-only, 2 h) and the namespace were removed after each one.
- **The planted faults**, one at a time through the test branch:

| Fault | Check that failed |
|---|---|
| A Role lets `litellm-db` read Secrets | neither the plugin nor a database reads other Secrets |
| A Role lets the plugin's account read `backstage`'s Secrets | the same |
| A third database archives, unknown to `make verify` | the databases with a backup are the ones checked here |
| `litellm-db` cannot reach the bucket | its WAL; its network |
| It archives to a path whose only backup is two days old | the last backup in the bucket |
| `service-backups` removed | the admission rules, and what they refuse |
| The restore's grant, while it existed | only the databases may use the bucket |

- **The first WAL check was blind** to `litellm-db` cut off from the bucket: it read Postgres' counters, and with no way out Barman hangs without counting a failure. It now closes a segment and waits for it to be archived.
- **Two runs of the faults did not count and were repeated**: one ran a section of `make verify` without a helper from another section, and one read the bucket before Argo CD had changed the path. During the second, the 06:00 backup of `litellm-db` was split between two paths and cannot be restored; a new one was taken after it.
- **A database that never gets ready holds its app's sync**: the third database above kept Argo CD retrying that commit, and the revert waited until the sync was terminated by hand.
- **From the reviews**: `platform/litellm` and the `apps/` templates that set the backups are high risk now, because a change of `destinationPath` there could send the data to another bucket; and the procedure to replace a database in place stops the old one before its path changes, or the new one would find its path in use.
- **`qa`**: 9 ✅, 0 ❌ and 1 for Juank: that the restored database was `Ready` with the same spend rows rests on this record, since the restored copy is gone (the cluster's logs still show both recoveries finishing).
- **The old backup of the fault was made up**: a `backup.info` with its dates moved back, without data. Enough for a check that reads the age. It is under `litellm/litellm-db-40a446819374-g99/`, never a path to restore from; if nobody deletes it, the bucket does at 30 days.
- `make verify ENV=staging` on the test branch: 159 ✔ and 1 ✘, "CI green for the commit Argo CD runs": that branch has no CI.
- **What `make verify` does not see**: that a backup can be restored. It reads its age and that it finished. Only a restore proves it.
- **Not seen**: replacing a database in place with its backup, a second cluster, the 7-day retention deleting anything, and the operator catching up after `make sleep` (read in its code).

**T10 — Data inventory, the runbook, the portability rules and the ADRs** (2026-12-28, `infra/gke-data-docs`). Documentation only: nothing was changed on `staging`.

- **ADRs 0031 (GKE and Terraform), 0032 (exposure) and 0033 (TLS and DNS)**, and the updates of 0001, 0003 and 0006. They record what §2–§4, §6 and §16 had decided and T2–T7 built.
- **The runbook brings the new platform up before the freeze**, as T11 does, not after the final backup as spec §4 lists it: writes stop only during the copy. Each step says whether it was run.
- **For T11, a full `pg_dump` does not give "the same totals per key"** (found reading the code, not tried): each environment has its own key values, LiteLLM identifies a key by its hash, and the key sync deletes a key with a known alias and another value. T11 decides which tables move, and compares by alias.
- **For T11, waking `local`** to take the dump brings what its freeze left unchecked: the "Local debt" list, `make up ENV=local` and `make verify ENV=local` come first (ADR 0026).
- **LiteLLM starts empty on `staging`** (Juank, 2026-12-28, after T10): the Mac's spend history is not migrated and spec criterion 9 is withdrawn. This closes the two points for T11 above: no tables to choose, and `local` is not woken. The history stays in the stopped VM until Juank deletes it, and is lost then. The runbook's freeze and copy steps stay untested.
- **Not solved, for a later move**: two clusters under the same environment name collide in the contract's folder, in `clusters/<env>/`, in the DNS records and in the backup bucket's access. T11 does not meet it: it moves between two environments. It needs a decision before `staging` changes provider.
- **`qa`**: 16 ✅, 0 ❌.
- **`docs/operations.md` next to `docs/operations/`** works: mkdocs builds both, and the links between them resolve.

**T11 — The cutover** (2026-12-28, `infra/gke-cutover`). `staging` is the environment in use. No data moved and `local` was not woken: `multipass list` shows `kruzer` `Stopped`.

- **The rebuild was withdrawn** (Juank, 2026-12-28). `staging` had been rebuilt from nothing twice in T7, and a third time was not worth destroying a healthy cluster. **Still not seen**: one single `make up` from nothing to the end, and the backups of T9 starting on a new cluster (the lines of T7 and T9 above that point to T11). They will be seen when the cluster has to be recreated.
  - Before the next rebuild: every new cluster asks Let's Encrypt for the same wildcard certificate, and it issues at most 5 identical ones in 7 days. Two were issued by the rebuilds of T7.
- **Claude Code points at `staging`**: `claude mcp get kruzer` shows `https://portal.staging.kruzer.app/api/mcp-actions/v1`, `✔ Connected`, and `find_service` answered in a new session.
  - `make mcp-setup ENV=staging` had a bug that its own check hid (lesson 0055): the saved helper would have asked `local` for the token. The old command was seen failing without `ENV`; the check now runs the command as Claude Code does. From the reviews: `KRUZER_HOME` had the same problem, and Claude Code now runs a copy of the helper in `~/.kruzer/bin/`, not the file of whatever branch is checked out. `✔ Connected` and `find_service` were seen again with this final command.
- **A node deleted by hand** (criterion 7): the `small` node, which was running `litellm-db-1`. A row written 5 s before was still there, with LiteLLM's 10 spend rows. Every app and pod was healthy **4 min 30 s** after the deletion, with no manual step. `make verify` then took 13 min 36 s: 160 ✔, 0 ✘. So it ended about 18 min after the deletion, over the 15 min of T11's Verify line, which spec criterion 7 does not ask for. **Juank confirmed** (2026-12-28) that the 15 min are the recovery's, without the time `make verify` itself takes; the line is amended.
- **A real preemption 5 min before it** (`compute.instances.preempted`, 22:00:37 UTC): Google took the `general` node, and `litellm-db` had moved to `small`. Both nodes were replaced within 6 min of each other.
- **`make sleep` and `make wake`** (criterion 11): 0 nodes in **18 min**, then every app healthy in 5 min 31 s. The row was still there, and `make verify` gave 160 ✔, 0 ✘.
- **Why the sleep took 18 min**, against 6 min 50 s in T7 (whose line asked for under 10): draining `small` took 14 min 50 s.
  - Seen: no eviction was refused. Postgres closed cleanly within 2 s of its eviction in both databases (evicted at 22:27:03 and 22:27:09 UTC; at the next start their logs said `database system was shut down at` 22:27:05 and 22:27:10), but their pods were still there 10 min later. They are the only pods with 30 min to stop (`stopDelay`, CloudNativePG's default).
  - Likely, not proven: the backup plugin's sidecar, new since T7, stops at the same moment as Postgres, and the last WAL waits for it.
  - Nothing was lost, and a lost node does not go through this. **Open, for Juank**: a lower `stopDelay` on `staging` would cap the wait. It is not changed here, because it also cuts the time the last WAL has to reach the bucket.
- **The diagram** (§12) is in `docs/architecture.md`, with the cluster's real name and dotted lines for what phase 2 has not turned on. It renders with Mermaid's CLI, and `mkdocs build --strict` passes; mkdocs has no Mermaid plugin, so the portal shows its source and GitHub draws it.
- **Not tried**: the "asleep" message of `make infra-up` on a sleeping cluster (T7's list), because it applies Terraform.
- **`qa`**: 10 ✅, 1 ❌ (the 15 min, as first written; settled by the amendment above) and 1 for Juank (the diagram on GitHub: he looked at it on 2026-12-28 and it renders well). T11 is closed.

**T12 — Acceptance and retro** (2026-12-28, `infra/gke-retro`). Checked by `qa` on `staging`, the spec's `ENV=gke` (ADR 0022). "Seen" is from this day's runs; "recorded" points to the entries above.

| # | Criterion | Result | Evidence |
|---|---|---|---|
| 1 | The infra layer creates and destroys everything from code | ✅ | Seen: the cluster, its 34 secrets, the buckets, and the budget with its alerts. Recorded, not repeated, because it destroys the cluster: `infra-down` and `infra-destroy` (T2), `make down` twice (T7). `infra-down` alone keeps the bucket, the budget and the secrets (D3) |
| 2 | Every app syncs from Git; `make verify` and `make verify-e2e` pass | ✅ | Seen: 20 of 20 apps `Synced` and `Healthy`; `verify-e2e` 37 ✔, 0 ✘; `make verify` 160 ✔, 0 ✘ on its second run (the first: see below). `make up`: recorded (T7) |
| 3 | The portability lint passes | ✅ | Seen: `make lint`. Outside its scope, `scripts/verify.sh` names GKE's system accounts, and `platform/secret-stores` has the `gcpsm` backend (ADR 0024) |
| 4 | A pod with an FQDN policy reaches only the allowed hosts | ✅ | Seen: the sandboxes' whole policy, compared by `make verify`. The connections: recorded (T7, fourth PR) |
| 5 | The UIs only as decided, with TLS; the GitHub sign-in works | ✅ | Seen: `http` redirects, valid certificates, no UI on the public entrypoint, which only GitHub's ranges reach. Juank's sign-in: recorded (2026-12-27), before the second rebuild |
| 6 | Secrets through Workload Identity, isolated, recovering alone; `local` not broken | ✅ `staging`; 👤 `local`, accepted | Seen: 16 of 16 `ExternalSecret`s Ready, and the refusals between services. The value written while ESO was stopped: recorded (T5). `local` cannot be checked, its VM no longer exists: its last `make verify` gave 119 ✔, 0 ✘ (2026-12-23), and it still renders. Juank accepted it so |
| 7 | A deleted node recovers alone; Postgres' data survives | ✅ | Recorded (T11): 4 min 30 s. Seen: the deletion and the new node in Google's operations log |
| 8 | Backups in the bucket; a tested restore | ✅ | Seen: base backups of both databases, and a WAL segment archived during the run. The restores: recorded (T9) |
| 9 | LiteLLM's spend history | withdrawn | Juank, 2026-12-28 |
| 10 | Inventory, runbook, portability rules, ADR | ✅ | Seen: the files, `CLAUDE.md`, ADR 0031 |
| 11 | To zero nodes and back with one command | ✅ | Recorded (T11): 18 min down, 5 min 31 s up. Seen: the resizes in the operations log |
| 12 | `qa` makes the table; Juank checks only the 👤 | ✅ | This table |

- **`qa`**: 10 ✅, 0 ❌, 1 👤 (`local`, in criterion 6, accepted by Juank the same day) and 1 withdrawn. T12 is closed.
- **The first `make verify` had 1 ✘ (159 ✔), and it was right**: CI was red on `main` since T11's merge. The runner could not download kubeconform's schemas from GitHub (`failed downloading schema`), while the same lint had passed on the PR, so it went unnoticed until this run. The failed job was run again and passed, and then `make verify` was run again from the start.
- **Not seen**: one single `make up` from nothing to the end, and backups starting on a new cluster (T11).
- **For Juank**: the bill against §3's estimate, after the first full week.
- **`local` has no VM since this day**: Juank deleted it after T11 (`make down ENV=local`), without waiting the week.
- **The retro**, each point chosen by Juank:
  - Lessons 0056 (an app out of Git leaves its resources), 0057 (an empty `KRUZER_HOME` is the real one), 0058 (Barman hangs without failing) and 0059 (`can-i --all-namespaces`).
  - ADR 0034 (the closed network of the components that hold keys, T5h), and notes in 0006, 0014, 0022, 0024, 0026 and 0029, which no longer said what runs. `local` stays frozen.
  - Checks, each seen failing. `make lint` refuses `grep -q` after a pipe, `mapfile` and associative arrays, `yq -i`, a lesson area outside the list and a tailnet address. The scripts stop on an empty `KRUZER_HOME`. Three of them failed at once on what was already here: three `grep -q` (one in a negated check of `make verify`, which could have passed by mistake), one area, and the tailnet address in this section, now removed. It stays in the Git history: the public DNS shows it anyway (ADR 0033).
  - Findings without a lesson: Let's Encrypt's 404 is in `docs/troubleshooting.md`; `bao token revoke -` only matters on `local`, and is explained in `scripts/verify.sh`; the app that holds back its own revert is in lesson 0049. The rest already had one, or is explained in the code.
  - Left for later: `followRedirects`, `stopDelay` and the schemas CI downloads (tasks.md, "Technical debt"), and PR #57, the resync's retry on OpenBao, to be rescued after this one.
