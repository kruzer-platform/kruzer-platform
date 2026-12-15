# GKE migration — Tasks

Plan: [`plan.md`](plan.md). One task at a time. Before a task is marked `[x]`, the `qa` subagent checks its **Verify** line against the real system: no ❌ allowed, and 👤 items go to Juank. Every new check is seen failing once before it is trusted (lesson 0017). PR numbers refer to `plan.md` §1. **No cloud resource exists before this plan is approved**, and PRs 2–6 start after phase 2's T8 and T9 are closed.

**Before PR 2** — 👤 Juank completes S1 (GCP, billing, project, tools, quota, prices), S2 (domain, Cloudflare token) and S3 (Tailscale, which T1 g needs) from `plan.md` §13; S4 (OAuth App) before T7. Verify: `gcloud config get project` prints the project; `gcloud billing projects describe <project> --format='value(billingEnabled)'` prints `True` (this format never shows the billing account ID); `~/.kruzer/gke/billing-account` exists with mode 600 (checked by mode, never printed); the C4A CPU quota in `southamerica-east1` is ≥ 12; `dig NS <domain>` answers Cloudflare's name servers.

## PR 2 — `kruzer-platform` · `infra/gke-cluster`

- [ ] **T1 — Assumption spike on a throwaway cluster** (plan §2, §3, §6, §11; created with `gcloud` by hand, deleted at the end, results in `plan.md` §17)
  - On a zonal cluster without Dataplane V2, with 2 × `c4a-standard-4` Spot nodes:
    - (a) Cilium 1.20 with the GKE values and the node taint: nodes `Ready`, `cilium status` OK, and pods get IPs.
    - (b) Phase 2's `agent-run-base` policy, rendered from `platform/agents`: from a pod in `agent-runs`, `go mod download` of the template works, `curl https://example.com` fails, and `curl https://api.anthropic.com` fails.
    - (c) A `hyperdisk-balanced` default StorageClass: a PVC binds and its pod starts, including a 1 Gi one like OpenBao's (Hyperdisk may have a larger minimum size; if so, record it and size the PVCs up). A PVC on `standard-rwo` does not attach, which confirms why the default is changed.
    - (d) `kubectl` works through the DNS endpoint, and nothing answers on a public IP endpoint. The IP endpoint can be disabled with public nodes; if it cannot, record it, and the plan switches to private nodes with Cloud NAT (plan §4).
    - (e) OpenBao 2.7.3 with a `gcpckms` seal through Workload Identity: init with recovery keys, then delete the pod, and it comes back unsealed. The chart accepts `server.standalone.config` as a map, deep-merged with the override's `seal` (plan §7).
    - (f) What CloudNativePG 1.30.2 supports for backups (Barman Cloud plugin vs in-tree), and one backup to a GCS bucket through Workload Identity.
    - (g) The Tailscale operator gives a Service a tailnet IP, and external-dns reads it.
  - If (a) or (b) fails on arm64, repeat both on `e2-standard-4` (option B) and stop for Juank's decision.
  - Verify: `plan.md` §17 has one row per check (a)–(g) with the command and its result. Every ✘ has a decision (fallback taken, or the plan changed with Juank's OK). Nothing is left from the spike:
    - `gcloud container clusters list`, `compute disks list`, `compute forwarding-rules list`, `compute addresses list` and `compute firewall-rules list --filter='name~spike'` are empty.
    - `gcloud storage ls` shows no spike bucket.
    - The spike's IAM bindings are removed.
    - Every spike KMS key version is `DESTROY_SCHEDULED`.

- [ ] **T2 — `infra/gke/` in OpenTofu: foundation and cluster** (plan §4, §7, §9)
  - **`foundation/`**: APIs, the KMS key ring (with its generation) and key, the backup bucket (versioning, lifecycle, public access prevention), and the budget (value from D9; billing account from `~/.kruzer/gke/billing-account` as a `sensitive` variable; `user_project_override`).
  - **`cluster/`**: VPC, the zonal cluster (no Dataplane V2, IP endpoint off and DNS endpoint on, Workload Identity, system-only logging, no managed Prometheus, a "no minor upgrades" maintenance exclusion), the Spot node pool with the Cilium taint and `hyperdisk-balanced` boot disks, the static IP, and the Workload Identity grants (after the cluster).
  - The state bucket is created by `up.sh` if missing. `clusters/gke/infra.yaml` holds every non-secret parameter. Versions are pinned (providers, `required_version`), and `.terraform.lock.hcl` is committed.
  - `.gitignore` already covers `*.tfstate*`; `.terraform/` is added.
  - `make lint` gains `tofu fmt -check` and `tofu validate` (after `tofu init -backend=false`) for `infra/gke/*`. CI installs a pinned OpenTofu. `.terraform.lock.hcl` holds hashes for `darwin_arm64` and `linux_amd64` (`tofu providers lock -platform=…`), so CI and the Mac agree.
  - Verify:
    - `make infra-up ENV=gke` creates everything. A second run reports "No changes" for both modules (idempotent).
    - The budget exists: `gcloud billing budgets list --billing-account="$(cat ~/.kruzer/gke/billing-account)" --format='value(displayName,amount.specifiedAmount.units)'` prints its name and amount, and never the account ID. `tofu plan` output does not contain the billing account ID (`grep -c` = 0).
    - The KMS key exists, and only the OpenBao principal has `cryptoKeyEncrypterDecrypter` (`gcloud kms keys get-iam-policy`).
    - The bucket has public access prevention `enforced`.
    - `tofu validate` fails on a deliberately broken file (seen once).
    - `make infra-down ENV=gke` destroys the cluster, and the foundation stays.
    - `make infra-up` recreates the cluster with the same state.
    - Criterion 1, the whole cycle, run once now while there is no data: `make infra-destroy ENV=gke CONFIRM=gke` removes the cluster, bucket and budget, and schedules the key version for destruction. `make infra-up` without bumping `kms.generation` stops with the message telling to bump it (seen once). With the generation bumped, it recreates everything.
    - gitleaks is clean, and `git ls-files | grep -c tfstate` = 0.

- [ ] **T3 — Cilium, the contract and the make targets** (plan §2, §4, §9)
  - `infra/gke/up.sh` installs Cilium (pinned chart, GKE values) with `helm upgrade --install`, waits for the nodes and system pods like `rke2-local/up.sh`, then writes the contract: the kubeconfig via `get-credentials --dns-endpoint`, and `cluster.yaml` with `tls: true` and `domain: gke.<domain>`.
  - `infra/gke/down.sh` runs the cluster module's destroy.
  - New targets: `make infra-destroy ENV=gke CONFIRM=gke`, `make sleep` and `make wake`, dispatched to `infra/<provider>/` like `infra-up`. `rke2-local` gets `sleep.sh` and `wake.sh` too. `infra/<provider>/tools` lists the provider's tools, and `check-tools` reads it, so `multipass` leaves the common list. `make verify` runs `infra/<provider>/verify.sh` if it exists.
  - Update to ADR 0001 (the `tls` key, a second provider).
  - Verify:
    - `make infra-up ENV=gke` from nothing ends with every node `Ready` and `cilium status` OK. `~/.kruzer/gke/kubeconfig` has mode 600 and holds no `token:` or `client-key-data` (exec plugin only). `cluster.yaml` has `tls: true`.
    - `make sleep ENV=gke` leaves 0 nodes, and `make wake ENV=gke` brings 2 back `Ready` (criterion 11).
    - `make infra-destroy` refuses to run without `CONFIRM=gke` (seen once).
    - `make up ENV=local` and `make lint` still pass unchanged. `make check-tools ENV=gke` fails with `tofu` removed from `PATH` (seen once), and `ENV=local` does not ask for it.
    - `grep -rn gcloud Makefile scripts/ apps/ platform/ bootstrap/` finds nothing (criterion 3).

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
    - `bao status` on `gke` shows `Seal Type gcpckms` and `Sealed false`. `helm template` of `clusters/gke` renders the same `listener` and `storage` as `local` plus the `seal` stanza.
    - `kubectl delete pod openbao-0` → it is unsealed again with no command run, and within 5 min every `ExternalSecret` is `Ready` (timestamps recorded) (criterion 6).
    - On `local`: `make up` and `make unseal` still work.
    - The CronJob's fault, made deterministic (seen once): with the CronJob suspended, scale OpenBao to 0 and annotate every `ExternalSecret` with `force-sync`, so they fail and enter ESO's backoff. Scale OpenBao back to 1: some `ExternalSecret` is still not `Ready` after 5 min. Unsuspend the CronJob, and all are `Ready` within 3 min.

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
  - 👤 Juank runs the `make secret-load ENV=gke` commands of S2–S4 once the cluster exists.
  - CloudNativePG clusters set `enablePDB: false` on `gke` (plan §9).
  - `infra/gke/verify.sh`: the load balancer's source ranges equal GitHub's IPv4 `hooks` ranges, and the budget exists.
  - Verify:
    - `make up ENV=gke` from an empty cluster finishes with no manual step other than the secret loads, and a second run changes nothing.
    - `make verify ENV=gke` passes, with every Argo CD app `Synced` and `Healthy`.
    - `make verify ENV=local` still passes, if the VM is up.
    - The sandbox FQDN check passes on `gke`: an allowed host answers, and `example.com` and `api.anthropic.com` fail from a pod in `agent-runs` (criterion 4 on the real cluster).
    - `make sleep ENV=gke` with the platform running reaches 0 nodes in under 10 min (no drain blocked by a PDB), and `make wake` then `make verify` pass.
    - Each GKE-only check fails once on its own planted fault (lesson 0017):
      - HTTPS certificate valid: Traefik's default `TLSStore` pointed at a self-signed secret.
      - `http://` redirects: the redirect middleware removed.
      - UI host on the public IP gets 404: the portal Ingress routed on `webhooks`.
      - The public LB only accepts 443: a second port added to the public Service.
      - LB source ranges match GitHub's: one range removed from the values.
      - Prometheus PVC and 7d: the retention override removed.
      - Capacity dashboard listed: its ConfigMap removed.
      - `secrets-resync` last run succeeded: the CronJob suspended past its schedule.
      - Sandbox FQDN policy: `example.com` added to the allowed list.
      - Each fault is reverted after its check is seen failing.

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
    - The verify check fails on a stale backup, simulated with `BACKUP_MAX_AGE=1m make verify` (seen once), and passes with the default 26 h.

- [ ] **T10 — Data inventory, the runbook, the portability rules and the ADRs** (plan §11, criterion 10)
  - `docs/operations/data-inventory.md` (every stateful component, and `~/.kruzer/` with its encrypted backup procedure).
  - `docs/operations/cloud-migration.md` (the full sequence; the commands are filled in from T11's run).
  - The portability rules in `CLAUDE.md`.
  - ADRs: "Dev environment on GKE", "Exposure: UIs on the tailnet, only webhooks public", and "TLS and DNS: cert-manager and external-dns on Cloudflare". Updates to 0001, 0003, 0006 (the portability rule covers state; D11) and 0013 (the `gke` environment; D12). The ADR index, `mkdocs.yml` nav and `docs/lessons/` for anything non-obvious found so far.
  - Verify:
    - `make lint` passes (every ADR and lesson indexed, nav pages exist).
    - The inventory has a row for every PVC on `gke`: `kubectl get pvc -A` names compared to the table.
    - `CLAUDE.md` has the three rules.
    - `grep -l 'Update' docs/decisions/0001* docs/decisions/0003* docs/decisions/0006* docs/decisions/0013*` finds all four (D11, D12).
    - `docs/architecture.md` no longer says "RDS or Postgres with an operator".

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
