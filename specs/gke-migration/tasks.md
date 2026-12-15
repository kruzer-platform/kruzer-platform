# GKE migration — Tasks

Plan: [`plan.md`](plan.md). One task at a time. Before a task is marked `[x]`, the `qa` subagent checks its **Verify** line against the real system: no ❌ allowed, and 👤 items go to Juank. Every new check is seen failing once before it is trusted (lesson 0017). PR numbers refer to `plan.md` §1. **No cloud resource exists before this plan is approved**, and PRs 2–6 start after phase 2's T8 and T9 are closed.

**Before PR 2** — 👤 Juank completes S1 (GCP, billing, project, tools, quota, prices) and S2 (domain, Cloudflare token) from `plan.md` §13; S3 (Tailscale) and S4 (OAuth App) before T7. Verify: `gcloud config get project` prints the project; `gcloud billing projects describe <project>` shows `billingEnabled: true`; `~/.kruzer/gke/billing-account` exists with mode 600 (checked by mode, never printed); the C4A CPU quota in `southamerica-east1` is ≥ 12; `dig NS <domain>` answers Cloudflare's name servers.

## PR 2 — `kruzer-platform` · `infra/gke-cluster`

- [ ] **T1 — Assumption spike on a throwaway cluster** (plan §2, §3, §6, §11; created with `gcloud` by hand, deleted at the end, results in `plan.md` §17)
  - On a zonal cluster without Dataplane V2, with 2 × `c4a-standard-4` Spot nodes:
    - (a) Cilium 1.20 with the GKE values and the node taint: nodes `Ready`, `cilium status` OK, and pods get IPs.
    - (b) Phase 2's `agent-run-base` policy, rendered from `platform/agents`: from a pod in `agent-runs`, `go mod download` of the template works, `curl https://example.com` fails, and `curl https://api.anthropic.com` fails.
    - (c) A `hyperdisk-balanced` default StorageClass: a PVC binds and its pod starts. A PVC on `standard-rwo` does not attach, which confirms why the default is changed.
    - (d) `kubectl` works through the DNS endpoint, and nothing answers on a public IP endpoint.
    - (e) OpenBao 2.7.3 with a `gcpckms` seal through Workload Identity: init with recovery keys, then delete the pod, and it comes back unsealed.
    - (f) What CloudNativePG 1.30.2 supports for backups (Barman Cloud plugin vs in-tree), and one backup to a GCS bucket through Workload Identity.
    - (g) The Tailscale operator gives a Service a tailnet IP, and external-dns reads it.
  - If (a) or (b) fails on arm64, repeat both on `e2-standard-4` (option B) and stop for Juank's decision.
  - Verify: `plan.md` §17 has one row per check (a)–(g) with the command and its result. Every ✘ has a decision (fallback taken, or the plan changed with Juank's OK). `gcloud container clusters list` and `gcloud compute disks list` show nothing left from the spike.

- [ ] **T2 — `infra/gke/` in OpenTofu: foundation and cluster** (plan §4, §7, §9)
  - **`foundation/`**: APIs, the KMS key ring and key, the backup bucket (versioning, lifecycle, public access prevention), the budget (value from D9; billing account from `~/.kruzer/gke/billing-account`), and the Workload Identity grants.
  - **`cluster/`**: VPC, the zonal cluster (no Dataplane V2, DNS endpoint, Workload Identity, system-only logging, no managed Prometheus), the Spot node pool with the Cilium taint and `hyperdisk-balanced` boot disks, and the static IP.
  - The state bucket is created by `up.sh` if missing. `clusters/gke/infra.yaml` holds every non-secret parameter. Versions are pinned (providers, `required_version`), and `.terraform.lock.hcl` is committed.
  - `.gitignore` already covers `*.tfstate*`; `.terraform/` is added.
  - `make lint` gains `tofu fmt -check` and `tofu validate` for `infra/gke/*`.
  - Verify:
    - `make infra-up ENV=gke` creates everything. A second run reports "No changes" for both modules (idempotent).
    - `gcloud billing budgets list` shows the budget.
    - The KMS key exists, and only the OpenBao principal has `cryptoKeyEncrypterDecrypter` (`gcloud kms keys get-iam-policy`).
    - The bucket has public access prevention `enforced`.
    - `tofu validate` fails on a deliberately broken file (seen once).
    - `make infra-down ENV=gke` destroys the cluster, and the foundation stays.
    - `make infra-up` recreates the cluster with the same state.
    - gitleaks is clean, and `git ls-files | grep -c tfstate` = 0.

- [ ] **T3 — Cilium, the contract and the make targets** (plan §2, §4, §9)
  - `infra/gke/up.sh` installs Cilium (pinned chart, GKE values) with `helm upgrade --install`, waits for the nodes and system pods like `rke2-local/up.sh`, then writes the contract: the kubeconfig via `get-credentials --dns-endpoint`, and `cluster.yaml` with `tls: true` and `domain: gke.<domain>`.
  - `infra/gke/down.sh` runs the cluster module's destroy.
  - New targets: `make infra-destroy ENV=gke CONFIRM=gke`, `make sleep` and `make wake`. Tools are checked per provider.
  - Update to ADR 0001 (the `tls` key, a second provider).
  - Verify:
    - `make infra-up ENV=gke` from nothing ends with every node `Ready` and `cilium status` OK. `~/.kruzer/gke/kubeconfig` has mode 600 and holds no `token:` or `client-key-data` (exec plugin only). `cluster.yaml` has `tls: true`.
    - `make sleep ENV=gke` leaves 0 nodes, and `make wake ENV=gke` brings 2 back `Ready` (criterion 11).
    - `make infra-destroy` refuses to run without `CONFIRM=gke` (seen once).
    - `make up ENV=local` and `make lint` still pass unchanged.

## PR 3 — `kruzer-platform` · `infra/gke-platform`

- [ ] **T4 — The `gke` overlay: storage, ingress, TLS, DNS and Tailscale** (plan §5, §6)
  - `clusters/gke/` (values, overrides, `manifests/` with the StorageClass), and the `cluster-extras` app.
  - New generic components, each with an `enabled` toggle and off on `local`:
    - `cert-manager`, with the `ClusterIssuer`, the wildcard `Certificate` and the Cloudflare token via ExternalSecret.
    - `external-dns` (Cloudflare, domain filter, owner ID).
    - `tailscale` (the operator, with its OAuth client via ExternalSecret).
  - Traefik on `gke`: the `websecure` default entrypoint on the Tailscale Service, `web` redirects, the `webhooks` entrypoint on the public Service (static IP, GitHub hook ranges), the default `TLSStore`, and HSTS.
  - The portability lint gains the GKE patterns.
  - New `PROVIDED_SECRETS`: `cloudflare-api-token`, `tailscale-oauth-client-id`, `tailscale-oauth-client-secret`, and `github-oauth-client-secret-<env>` (`local` keeps working with its value).
  - `docs/operations.md` gets the Tailscale ACL snippet for S3.
  - Verify:
    - `make lint` passes. A `networking.gke.io` line planted in `platform/` fails the lint (seen once).
    - On `local`: `make up` and `make verify` still pass, and the new apps are absent.
    - On `gke`, Argo CD shows `cert-manager`, `external-dns`, `tailscale` and `cluster-extras` `Synced`/`Healthy`.
    - The certificate is `Ready` and issued by Let's Encrypt (`openssl s_client` on `argocd.gke.<domain>` from the Mac on the tailnet).
    - `dig +short argocd.gke.<domain>` returns a `100.x` address, and `dig hooks.gke.<domain>` returns the static IP.
    - From outside the tailnet (a phone off Tailscale, or a cloud shell), every UI host times out. A request to the public IP with `Host: portal.gke.<domain>` gets 404, and port 80 on the public IP is closed.
    - 👤 Juank opens the portal from the Mac and signs in with GitHub over HTTPS (criterion 5).

- [ ] **T5 — OpenBao auto-unseal and the forced ESO resync** (plan §7)
  - `clusters/gke/overrides/openbao.yaml` with the `gcpckms` seal; the PR shows that only the seal stanza differs from the chart's default config.
  - `openbao-init.sh` handles recovery keys (auto-unseal) and still handles Shamir (`local`).
  - The `secrets-resync` CronJob (generic, pinned image, minimal RBAC), on both environments.
  - Verify:
    - `bao status` on `gke` shows `Seal Type gcpckms` and `Sealed false`.
    - `kubectl delete pod openbao-0` → it is unsealed again with no command run, and within 5 min every `ExternalSecret` is `Ready` (timestamps recorded) (criterion 6).
    - On `local`: `make up` and `make unseal` still work.
    - With the CronJob suspended, the same deletion leaves some `ExternalSecret` not `Ready` for over 5 min (seen once). Unsuspended, it recovers.

- [ ] **T6 — Prometheus persistence and the "Kruzer capacity" dashboard** (plan §8)
  - The `gke` monitoring override (10 Gi PVC, 7d, 8GB cap, 2 Gi limit) and the dashboard ConfigMap in `platform/monitoring/`, with the nine panels of §8.
  - Verify:
    - On `gke`, the Prometheus PVC is `Bound`. `/api/v1/status/flags` shows `storage.tsdb.retention.time=7d` and `storage.tsdb.retention.size=8GB`.
    - After `kubectl delete pod` of Prometheus, a series older than the restart is still returned.
    - Grafana's API lists "Kruzer capacity" on both environments, and every panel's query returns data on `gke` (checked through the API, one query per panel).
    - The new `make verify` check fails with the dashboard ConfigMap removed (seen once).
    - Prometheus' memory after 24 h is recorded in §17, and the limit is adjusted if it is far off.
    - 👤 Juank looks at the dashboard.

- [ ] **T7 — `make up` and `make verify` green on GKE** (spec criteria 2, 3)
  - `verify.sh` and `verify-e2e.sh` read `tls` and the domain from the contract (no hardcoded `http://`). `make urls` prints `https://` on `gke`. The GKE-only checks of plan §14 are added. `make up ENV=gke` re-seeds OpenBao from `~/.kruzer/secrets/`.
  - 👤 Juank runs the `make secret-load` commands of S2–S4 once the cluster exists.
  - Verify:
    - `make up ENV=gke` from an empty cluster finishes with no manual step other than the secret loads, and a second run changes nothing.
    - `make verify ENV=gke` passes, with every Argo CD app `Synced` and `Healthy`.
    - `make verify ENV=local` still passes, if the VM is up.
    - The GKE-only checks each fail once on a planted fault: a UI routed on `webhooks`, the PVC deleted, or the CronJob suspended.

## PR 4 — `kruzer-portal` · `infra/gke-overlay`

- [ ] **T8 — The Go template deploys to `gke`** (plan §10)
  - `deploy/overlays/gke` in the skeleton. The CI's bump PR sets the tag in every dev overlay (`local`, `gke`). `check-bump.sh` accepts exactly those files. The template's `AGENTS.md` says so.
  - Verify:
    - The template's own tests pass.
    - A bump that also touches another file is refused by `check-bump.sh` (seen once).
    - `make verify-e2e ENV=gke` creates a service, waits at its bump PR (👤 Juank approves), sees it `Healthy` on `gke`, and archives it.

## PR 5 — `kruzer-platform` · `infra/gke-data`

- [ ] **T9 — CloudNativePG backups to GCS, and a tested restore** (plan §11, criterion 8)
  - The backup mechanism chosen in T1 (f), with the `ObjectStore` in `clusters/gke/` (generic CRD, provider-specific destination), daily scheduled backups and WAL archiving for `litellm-db` and `portal-db`, 7-day retention.
  - A documented restore procedure.
  - A `make verify` check: the last backup of each cluster is less than 26 h old.
  - Verify:
    - `gcloud storage ls gs://<bucket>/` shows base backups and WAL for both clusters.
    - A restore into a scratch namespace reaches `Ready`, and the row count of LiteLLM's spend table matches the source at the backup's time; the scratch namespace is deleted afterwards.
    - The verify check fails with backups paused for longer than the threshold, simulated by pointing the check at a missing cluster (seen once).

- [ ] **T10 — Data inventory, the runbook, the portability rules and the ADRs** (plan §11, criterion 10)
  - `docs/operations/data-inventory.md` (every stateful component, and `~/.kruzer/` with its encrypted backup procedure).
  - `docs/operations/cloud-migration.md` (the full sequence; the commands are filled in from T11's run).
  - The portability rules in `CLAUDE.md`.
  - ADRs: "Dev environment on GKE", "Exposure: UIs on the tailnet, only webhooks public", and "TLS and DNS: cert-manager and external-dns on Cloudflare". Updates to 0001 and 0003. The ADR index, `mkdocs.yml` nav and `docs/lessons/` for anything non-obvious found so far.
  - Verify:
    - `make lint` passes (every ADR and lesson indexed, nav pages exist).
    - The inventory has a row for every PVC on `gke`: `kubectl get pvc -A` names compared to the table.
    - `CLAUDE.md` has the three rules.
    - `grep -l 'Superseded\|Update' docs/decisions/0001* docs/decisions/0003*` finds both.

## PR 6 — `kruzer-platform` · `infra/gke-cutover`

- [ ] **T11 — The cutover: the first run of the runbook** (spec §5, §6; criteria 7, 9, 11)
  - Follow `cloud-migration.md`:
    - Freeze LiteLLM on the Mac (scale it to 0), then `pg_dump` of `litellm-db` → restore on `gke`.
    - Switch the portal (the gke OAuth App is already in use) and run `make mcp-setup ENV=gke`.
    - The `kruzer-agents` App's webhook URL stays on smee until phase 2's T14 (plan §6).
    - Stop the Multipass VM: `multipass stop kruzer`, kept for one week, deleted by 👤 Juank afterwards.
  - Resilience:
    - Delete one node by hand (simulated Spot reclaim).
    - `make sleep` and `make wake`.
  - Docs:
    - Fill the runbook's commands from what was run.
    - Add the Mermaid diagram (plan §12) to `docs/architecture.md`, and update its "Environments", "Expected differences" and "Phase status" sections.
    - Update `docs/getting-started.md` (which environment to use, `ENV=gke`).
  - Verify:
    - LiteLLM's total spend per key on `gke` equals the Mac's, from `/key/info` or a SQL sum before and after (criterion 9).
    - After the node deletion, `make verify ENV=gke` passes with no manual step, within 15 min, and a row written to Postgres before the deletion is still there (criterion 7).
    - After `make sleep` + `make wake`, `make verify` passes (criterion 11).
    - `multipass list` shows `kruzer` `Stopped`.
    - The Mermaid block renders: `mkdocs build --strict` passes, or GitHub's preview if mkdocs has no Mermaid plugin.
    - `make mcp-setup` points Claude Code at `https://portal.gke.<domain>`, and `find_service` answers.

- [ ] **T12 — Acceptance by `qa`, and the retro** (spec criterion 12)
  - `qa` produces the acceptance table for criteria 1–12 with evidence. Retro: review PRs 2–6 and §17, add the missing lessons and ADRs, and turn each cheap prevention into a check.
  - Verify: the acceptance table has no ❌, and 👤 items are listed for Juank. Every lesson in §17 has a file or a reason. 👤 Juank checks the bill matches §3's estimate within 20% after the first full week.
