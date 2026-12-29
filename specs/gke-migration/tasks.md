# GKE migration — Tasks

Plan: [`plan.md`](plan.md), amended on 2026-12-15 (environment `staging`, amd64 E2 nodes, no Mac workarounds). One task at a time. Before a task is marked `[x]`, the `qa` subagent checks its **Verify** line against the real system: no ❌ allowed, and 👤 items go to Juank. Every new check is seen failing once before it is trusted (lesson 0017). PR numbers refer to `plan.md` §1. **No cloud resource exists before this plan is approved**, and PRs 2–6 start after phase 2's T8 and T9 are closed. **Amended on 2026-12-22 after T1** (plan §7, D14–D17, ADR 0024): secrets live on the Mac, and `staging` uses GCP Secret Manager instead of OpenBao, so T2 has no KMS key, T5 is rewritten and T7 has no `secrets-resync` check. T1's results and this amendment go in their own docs PR (`infra/gke-secrets-plan`, plan §1), before PR 2.

**Order from 2026-12-23 (ADR 0026: `local` frozen and stopped, staging-first)**: PR 3b (T4, T6) → PR 3e (T5d) → PR 3d (T5c) → PR 3g (T5e) → PR 3h (T5f) → PR 3i (T5g) → PR 3f (T7). Every task is checked on `staging`; nothing new is checked on `local`. What `local` misses is on the "Local debt" list.

**Before PR 2** — 👤 Juank completes S1 (GCP, billing, project, tools, quota, prices), S2 (domain, Cloudflare token) and S3 (Tailscale, which T1 g needs) from `plan.md` §13; S4 (OAuth App) before T7. Verify: `gcloud config get project` prints the project; `gcloud billing projects describe <project> --format='value(billingEnabled)'` prints `True` (this format never shows the billing account ID); `~/.kruzer/staging/billing-account` exists with mode 600 (checked by mode, never printed); the CPU quota in `us-west4` is ≥ 10; `dig NS <domain>` answers Cloudflare's name servers.

## PR 2 — `kruzer-platform` · `infra/gke-cluster`

- [x] **T1 — Assumption spike on a throwaway cluster** (plan §2, §3, §6, §11; created with `gcloud` by hand, deleted at the end, results in `plan.md` §17)
  - On a zonal cluster without Dataplane V2, with the two Spot pools of plan §3 (1 × `e2-standard-4`, 1 × `e2-standard-2`):
    - (a) Cilium 1.20 with the GKE values and the node taint: nodes `Ready`, `cilium status` OK, and pods get IPs.
    - (b) Phase 2's `agent-run-base` policy, rendered from `platform/agents`: from a pod in `agent-runs`, `go mod download` of the template works, `curl https://example.com` fails, and `curl https://api.anthropic.com` fails.
    - (c) GKE's default `standard-rwo` StorageClass: a 1 Gi PVC like OpenBao's binds and its pod starts; record the disk size it gets (pd-balanced's minimum is 10 GiB).
    - (d) `kubectl` works through the DNS endpoint, and nothing answers on a public IP endpoint. The IP endpoint can be disabled with public nodes; if it cannot, record it, and the plan switches to private nodes with Cloud NAT (plan §4).
    - (e) OpenBao 2.7.3 with a `gcpckms` seal through Workload Identity: init with recovery keys, then delete the pod, and it comes back unsealed. The chart accepts `server.standalone.config` as a map, deep-merged with the override's `seal` (plan §7).
    - (f) What CloudNativePG 1.30.2 supports for backups (Barman Cloud plugin vs in-tree), and one backup to a GCS bucket through Workload Identity.
    - (g) The Tailscale operator gives a Service a tailnet IP, and external-dns reads it.
    - (h) Sizing inputs for plan §3: each node's allocatable CPU and memory (`kubectl describe node`), and the CPU and memory requested by kube-system with Cilium running. If they are worse than §3's estimates, §3 is recomputed before T2.
    - (i) Every image running on `local` has an amd64 manifest (`kubectl get pods -A -o jsonpath` on `local` for the list, `docker manifest inspect` or `crane manifest` for each).
  - If (a) or (b) fails, stop for Juank's decision (plan §2).
  - Verify: `plan.md` §17 has one row per check (a)–(i) with the command and its result. Every ✘ has a decision (fallback taken, or the plan changed with Juank's OK). Nothing is left from the spike:
    - `gcloud container clusters list`, `compute disks list`, `compute forwarding-rules list`, `compute addresses list` and `compute firewall-rules list --filter='name~spike'` are empty.
    - `gcloud storage ls` shows no spike bucket.
    - The spike's IAM bindings are removed.
    - Every spike KMS key version is `DESTROY_SCHEDULED`.

- [x] **T2 — `infra/gke/` in Terraform: foundation and cluster** (plan §4, §7, §9)
  - **`foundation/`**: APIs (Secret Manager's included; no KMS since the 2026-12-22 amendment: the secrets themselves come with T5), the backup bucket (versioning, lifecycle, public access prevention), and the budget (USD 70 from D9, excluding only the promotional credit so it tracks the real cost while the credit lasts: `INCLUDE_SPECIFIED_CREDITS` with every credit type but `PROMOTION`, never `EXCLUDE_ALL_CREDITS`, which would also drop GKE's free tier credit (plan §9); billing account from `~/.kruzer/staging/billing-account` as a `sensitive` variable; `user_project_override`).
  - **`cluster/`**: VPC, the zonal cluster (no Dataplane V2, IP endpoint off and DNS endpoint on, Workload Identity, system-only logging, no managed Prometheus, a "no minor upgrades" maintenance exclusion), the two Spot node pools of plan §3 with the Cilium taint and pd-balanced boot disks, the static IP, and the Workload Identity grants (after the cluster).
  - The state bucket is created by `up.sh` if missing. `clusters/staging/infra.yaml` holds every non-secret parameter. Versions are pinned (providers, `required_version`), and `.terraform.lock.hcl` is committed.
  - `.gitignore` already covers `*.tfstate*` and `.terraform/`.
  - `make lint` gains `terraform fmt -check` and `terraform validate` (after `terraform init -backend=false`) for `infra/gke/*`. CI installs the Terraform version in `required_version` with `hashicorp/setup-terraform`, pinned by full commit SHA. `.terraform.lock.hcl` holds hashes for `darwin_arm64` and `linux_amd64` (`terraform providers lock -platform=…`), so CI and the Mac agree.
  - Verify:
    - `make infra-up ENV=staging` creates everything. A second run reports "No changes" for both modules (idempotent).
    - The budget exists: `gcloud billing budgets list --billing-account="$(cat ~/.kruzer/staging/billing-account)" --format='value(displayName,amount.specifiedAmount.units,budgetFilter.creditTypesTreatment,budgetFilter.creditTypes)'` prints its name, amount, `INCLUDE_SPECIFIED_CREDITS` and a credit list without `PROMOTION`, and never the account ID. `terraform plan` output does not contain the billing account ID (`grep -c` = 0).
    - The CloudNativePG principals have `roles/storage.objectUser` and `roles/storage.legacyBucketReader` on the backup bucket, and hold no other role on it (`gcloud storage buckets get-iam-policy`; T1 f).
    - The bucket has public access prevention `enforced`.
    - `terraform validate` fails on a deliberately broken file (seen once).
    - `make infra-down ENV=staging` destroys the cluster, and the foundation stays.
    - `make infra-up` recreates the cluster with the same state.
    - Criterion 1, the whole cycle, run once now while there is no data: `make infra-destroy ENV=staging CONFIRM=staging` removes the cluster, bucket and budget. `make infra-up` then recreates everything.
    - gitleaks is clean, and `git ls-files | grep -c tfstate` = 0.

- [x] **T3 — Cilium, the contract and the make targets** (plan §2, §4, §9)
  - `infra/gke/up.sh` installs Cilium (pinned chart, GKE values) with `helm upgrade --install`, waits for the nodes and system pods like `rke2-local/up.sh`, then writes the contract: the kubeconfig via `get-credentials --dns-endpoint`, and `cluster.yaml` with `tls: true` and `domain: staging.<domain>`.
  - `infra/gke/down.sh` runs the cluster module's destroy.
  - New targets: `make infra-destroy ENV=staging CONFIRM=staging`, `make sleep` and `make wake`, dispatched to `infra/<provider>/` like `infra-up`. `rke2-local` gets `sleep.sh` and `wake.sh` too. `infra/<provider>/tools` lists the provider's tools, and `check-tools` reads it, so `multipass` leaves the common list. `make verify` runs `infra/<provider>/verify.sh` if it exists.
  - Update to ADR 0001 (the `tls` key, a second provider), next to its 2026-12-15 update (arm64).
  - Verify:
    - `make infra-up ENV=staging` from nothing ends with every node `Ready` and `cilium status` OK. `~/.kruzer/staging/kubeconfig` has mode 600 and holds no `token:` or `client-key-data` (exec plugin only). `cluster.yaml` has `tls: true`.
    - `make sleep ENV=staging` leaves 0 nodes, and `make wake ENV=staging` brings 2 back `Ready` (criterion 11).
    - `make infra-destroy` refuses to run without `CONFIRM=staging` (seen once).
    - `make up ENV=local` and `make lint` still pass unchanged. `make check-tools ENV=staging` fails with `terraform` removed from `PATH` (seen once), and `ENV=local` does not ask for it.
    - `grep -rn gcloud Makefile scripts/ apps/ platform/ bootstrap/` finds nothing (criterion 3).

## PR 3a — `kruzer-platform` · `infra/gke-secrets`

Amended on 2026-12-23: T5 goes first, in its own PR. T4's `ExternalSecret`s (the Cloudflare token, the Tailscale OAuth client) need a secrets store on `staging`, which T5 creates; and T5 also changes `local` (the `~/.kruzer/` layout, OpenBao's keys), so it is reviewed on its own.

- [x] **T5 — Secrets: the Mac as source of truth, Secret Manager on `staging`** (plan §7, D14–D17, ADR 0024; amended on 2026-12-22, replaces "OpenBao auto-unseal and the forced ESO resync")
  - **The catalog**: `platform/secret-stores/catalog.yaml` with every value of the 2026-12-22 inventory (plan §7) plus the staging-only ones. `scripts/lib.sh` reads it, replacing `PROVIDED_SECRETS`. `make lint` checks that every `ExternalSecret`'s `remoteRef.key` is a catalog target, and that no name or key part has `_`.
  - Staging-only catalog entries (moved from T4 on 2026-12-23): `cloudflare-api-token`, `tailscale-oauth-client-id` and `tailscale-oauth-client-secret` (scope `env`, `staging` only). `github-oauth-client-secret` becomes per environment.
  - **The layout on the Mac**: a one-time script moves `~/.kruzer/secrets/*` to `~/.kruzer/shared/secrets/` or `~/.kruzer/local/secrets/` by the catalog's `scope`. It prints names only and refuses to overwrite a file. `make up` and `make secret-load` refuse group- or world-readable secrets files or folders.
  - **Generation on the Mac**: `scripts/secrets-generate.sh` (run by `make up`). `openbao-init.sh` stops generating and only loads from the files; it keeps Shamir and `make unseal` for `local`. `argocd-backstage-token.sh` saves the issued token on the Mac before loading it.
  - **Flat keys (D16)** in every `ExternalSecret`, in the catalog and in the local OpenBao (paths and both policies). `make up ENV=local` writes the new keys from the Mac, and the old paths are deleted once every `ExternalSecret` is `Ready` on the new ones.
  - **Secret Manager on `staging`**:
    - the `gcpsm` provider in `platform/secret-stores` (both stores; `service-secrets` without a namespace in `serviceAccountRef`);
    - the secrets (no versions) in `infra/gke/foundation` and the per-secret bindings (D17) in `infra/gke/cluster`, both from the catalog;
    - `infra/gke/secrets-load.sh`, which writes a new version only when the value's hash differs;
    - the `make up`/`make secret-load` dispatch on `components.secretStores.backend`;
    - OpenBao off on `staging`.
  - **`~/.kruzer/` backup**: `make home-backup`, `make home-restore-test` and `make home-restore` with `age` (plan §7). `age` joins `check-tools`. Documented in `docs/operations.md`.
  - Verify (no value is ever printed: every comparison is by hash or by count):
    - **The layout**: `find ~/.kruzer -path '*/secrets*' \( -type f ! -perm 600 -o -type d ! -perm 700 \)` prints nothing. `~/.kruzer/secrets/` no longer exists. Every catalog entry whose `environments` include `local`, and every shared entry, has its file (a check prints the missing names). `make up` refuses a secrets file made `644`, and separately a secrets folder made `755` (seen once each).
    - **The catalog** (each seen failing once on a planted entry): `make lint` passes, and fails on an `ExternalSecret` key outside the catalog, on a name or key part with `_`, on a name that is not a plain name (`../x`, `-x`), and on a `services_shared_*` target whose entry is not `clusterWide: true`. `secrets-generate.sh` fails on an unknown generator name.
    - **Generation**: a second `secrets-generate.sh` run leaves every file's SHA-256 unchanged (it never replaces a value). A value typed at `make secret-load`'s prompt is in `~/.kruzer/<env>/secrets/<name>` with mode 600 before it reaches the backend.
    - **`local`**: `make up` and `make verify` pass; `bao kv list` shows only flat keys; `make unseal` still works.
    - **`staging`'s values**: Secret Manager holds every catalog target (`gcloud secrets list`, names only). For each target, the SHA-256 of the latest version's payload equals that of the payload rebuilt from the Mac's files (`jq -n -cS --rawfile`), the loader's own comparison. Targets whose values reach the Mac in a later task have no version yet and are named by the loader as not loaded (amended 2026-12-23: `platform_backstage_github-oauth` waits for S4, `platform_backstage_argocd-token` for the portal on `staging` in T4). Each generated value of `staging` differs from `local`'s by hash; the shared values are equal by hash. A second `make up ENV=staging` adds no version (`gcloud secrets versions list` counts before and after).
    - **IAM**: no project-wide Secret Manager role (`gcloud projects get-iam-policy` has no `secretmanager` binding). Each secret's policy names only its store's or its service's principal (`gcloud secrets get-iam-policy`, a sample of each kind). `gcloud container clusters list` in the project shows exactly one cluster.
    - **Criterion 6**: every `ExternalSecret` on `staging` is `Ready`. With ESO scaled to 0, a new version of the demo secret (its `ExternalSecret` refreshes every minute) is written straight to Secret Manager; ESO is scaled back, and the Kubernetes Secret holds the new value (by hash) within its `refreshInterval` plus 2 min, with no other command. Every `ExternalSecret` is `Ready` after the restart. The test ends with `make secret-load ENV=staging NAME=demo-message`, which brings back the Mac's value and leaves one enabled version. (ESO does not refetch on restart: an hourly one picks up a change within its hour.)
    - **A change loaded from the Mac**: a value changed with `make secret-load ENV=staging` reaches its Kubernetes Secret (by hash) within 2 min, because the loader forces a resync. Seen failing once with the resync step skipped (the Secret keeps the old value past 2 min). Each secret keeps one enabled version (`gcloud secrets versions list --filter=state=ENABLED`).
    - **Isolation** (seen once each, with a binding added and then removed):
      - an `ExternalSecret` planted in a service namespace naming a `platform_*` key, then another service's key, is not `Ready`, with a permission error in ESO's logs;
      - a pod in that namespace calling Secret Manager directly with a token from the metadata server is refused for both;
      - ~~a sandbox pod in `agent-runs` cannot reach the metadata server~~ (moved to T7 on 2026-12-23: the minimal overlay has no `agent-runs`);
      - the same check on `local` still gets 403 from OpenBao.
    - **Terraform's state holds no value**: for both `foundation/` and `cluster/`, `terraform state pull | grep -cFf ~/.kruzer/staging/secrets/<name>` is 0 for a sample of non-empty, single-line values (generated passwords and tokens). The pattern comes from the file, `-c` prints only a count, and the state never reaches the terminal. Seen failing once on a scratch state holding a planted test value.
    - **The backup** 👤: Juank runs `make home-backup FILE=…` and then `make home-restore-test FILE=…`, which reports every file identical. The restore test fails when a file of `~/.kruzer/` changes after the backup (seen once). `make home-restore` into a temporary `HOME` gives the same file list, modes and hashes. It refuses when `~/.kruzer/` exists (seen once). `make up` warns about a secrets file newer than `.last-backup` (seen once with `touch`).

## PR 3c — `kruzer-platform` · `infra/sandbox-identity`

- [x] **T5b — The sandboxes' own ServiceAccount** ([ADR 0025](../../docs/decisions/0025-sandbox-service-account.md); Juank's decision of 2026-12-23, before T7)
  - `platform/agents`: ServiceAccount `agent-sandbox` in `agent-runs` (`sandbox.serviceAccount`), token not mounted, nothing bound to it.
  - `make verify` (agents section): every pod in `agent-runs` runs as `agent-sandbox` with no token (passes while no run exists); and the account reads no Secret. Its token is not mounted; in every namespace, `kubectl auth can-i --list` shows only the three self-review rules every account gets, so a grant on Secrets, pods, exec or tokens fails it (`--all-namespaces` alone only sees cluster-wide grants, found when the first version passed with a planted RoleBinding); the name is checked as plain before it reaches kubectl (lint and verify); no OpenBao role names it (every role listed, not a fixed list) and each refuses its token, while `agent-runs/default` still logs in before and after (the positive control). On `gcpsm` the Secret Manager side shows as a KNOWN GAP warning (`services_shared_*` through the `principalSet`).
  - Records: ADR 0025, the "Agent isolation" section of `docs/architecture.md`, phase 2 plan D9 (amended), GKE plan §17.
  - Later, in `kruzer-agent-runtime`: its Job spec sets `serviceAccountName: agent-sandbox` when it is built.
  - Verify:
    - `make verify ENV=local` passes, including the new check.
    - The checks were seen failing once on each planted fault (then removed): a RoleBinding that lets `agent-sandbox` get Secrets in `agent-runs`; one that only allows `create pods/exec`; a new OpenBao role naming `agent-sandbox`; OpenBao's `external-secrets-services` role widened to `agent-sandbox`; a pod in `agent-runs` running as `default`.

## Local debt (ADR 0026)

What `local` misses because it is frozen. Paid when `local` gets its lightweight profile, or dropped then. **`local` is stopped** (`make sleep ENV=local`, 2026-12-24), and Juank deleted its VM on 2026-12-28 (`make down ENV=local`): before it is created again, check this list, and run `make up ENV=local` and `make verify ENV=local`.

- T5c's admission policy, with T5g's rules, reaches `local` through Git when it is woken (it is backend-neutral), but it was never checked there. Its check of who may add ephemeral containers may name RKE2's `kube-system/helm-*` accounts, which its helm-controller binds to `cluster-admin`: allowing them is Juank's decision.

- `shared-secrets` on `local` reuses `service-secrets`' OpenBao role. A dedicated role and policy for the reader (T5d, D18) are missing, and T5d's change was never run on `local` (`make verify ENV=local` when it is woken). Through that role, a namespace naming `shared-secrets` can also read its own `services_<ns>_*` keys; only lint stops it. That reads nothing it could not read already.
- `platform-secrets` on `local` still reads as ESO's own account (T5i, ADR 0029): there, only the rules of admission and of the AppProjects keep a service's own `SecretStore` away. They reach it through Git, unchecked. A dedicated reader and its OpenBao role are missing.
- T5e (added 2026-12-24): the network policy and the admission rules of the service namespaces reach `local` through Git, unchecked. When it comes back: its existing service namespaces need the Pod Security label, and `make verify ENV=local` runs T5e's checks.
- **T5f has to be merged before `local` is woken**: `services` is on there, and a repo named like a platform Application can take it over (plan §10). Its existing service Applications are invalid until each one's project exists (one or two passes of the ApplicationSets). T5f's projects (one per service) reach `local` through Git, unchecked there: its `make verify` checks and `make verify-e2e` have to pass.
- T5b's OpenBao checks exist only on `local`. On `staging`, their counterpart is T5d's IAM checks plus T5b's RBAC checks once T7 brings the agents. T5d replaced the KNOWN GAP warning with `infra/gke/verify.sh`.
- T4 and T6 reach `local` unchecked: the services AppProject's reserved list (`kube-*`, `kruzer-verify-*`, the new platform namespaces, `shared`) and its refusal of `cert-manager.io`/`traefik.io` objects, the capacity dashboard, and the namespace and dashboard checks of `make verify` (backend-neutral, so they run there when it is woken).
- The resync's retry after an unseal (`scripts/openbao-init.sh`, lesson 0060, PR #57) was only tried with a stubbed `kubectl`: once `local` exists again, stop its VM, run `make up ENV=local`, and see it end with no error.
- `make verify ENV=local` gets no new checks after `main` 9c8afe4, except those that need no OpenBao-specific code.

## Technical debt

Work found during the migration and left for later by Juank's decision. It does not block the tasks below.

- **A service's `ServiceMonitor` must say `followRedirects: false`** (Juank, 2026-12-28; closes the redirect ADR 0029 leaves open). Prometheus follows a redirect from a service's `/metrics` to any port of another service's pod, or to the platform's ports it scrapes. The risk is low: a GET without credentials, whose answer the service does not see. Adding the field to the template is not enough, for two reasons: admission refuses it today (`platform/services/templates/admission.yaml`, and the same list, twice, in `scripts/verify.sh`: the policy's expressions and the check of existing monitors), and a service could remove it. In this order, or services stop syncing:
  1. kruzer-platform: admission and `make verify` accept the field, only with the value `false`.
  2. kruzer-portal (the template) and kruzer-agent-runtime: `followRedirects: false` in `deploy/base/servicemonitor.yaml`.
  3. kruzer-platform: `make portal-bump ENV=staging`, merged and deployed before step 4, because the template is inside the portal's image. Service repos created before it get the field by hand.
  4. kruzer-platform, once every service's monitor on `staging` has the field: admission requires it, and so does `make verify` (the policy's expressions, the monitor it expects admitted, and the check of existing monitors: admission does not look at what was there before it). ADR 0029 is updated.
  - Verify: a `ServiceMonitor` without the field, or with `true`, is refused, each seen once; one created before the rule, without the field, makes `make verify` fail (seen once); a planted service's redirect to another scraped destination is not followed; `make verify` and `make verify-e2e` pass on `staging`.

- **CI goes red when kubeconform cannot download a schema** (found in T12): `main` was red from T11's merge until T12's `make verify` saw it. The error is `failed downloading schema at …`, after kubeconform's own 3 attempts. By hand: `gh run rerun <run> --failed`. Two things are missing: the schemas kept in CI's cache, and somebody told when `main` is red.
  - Verify: a second CI run downloads no schema; a red run on `main` reaches Juank.
- **`make sleep` can take up to 30 min** (T11; left as it is by Juank, 2026-12-28): the databases' pods held the drain for about 14 min after Postgres had closed cleanly, probably because of the backup plugin's sidecar (not proven). A lower `stopDelay` on `staging` would cap the wait, but it also cuts the time the last WAL has to reach the bucket. Before changing it, find out what the pod waits for at the next `make sleep`.
  - Verify: a `make sleep` whose last WAL is in the bucket, with the cause written in plan §17.

## PR 3b — `kruzer-platform` · `infra/gke-platform`

- [x] **T4 — The `staging` overlay: storage, ingress, TLS, DNS and Tailscale** (plan §5, §6)
  - `clusters/staging/` (values and overrides), started from the shared base, not copied from `clusters/local/` (plan §5, "No Mac workarounds"). It builds on T5's minimal overlay (Argo CD, ESO, the stores, the demo) and removes `overrides/argocd.yaml`, which turns Argo CD's Ingress off until there is an ingress controller (amended 2026-12-23).
  - New generic components, each with an `enabled` toggle and off on `local`:
    - `cert-manager`, with the `ClusterIssuer`, the wildcard `Certificate` and the Cloudflare token via ExternalSecret.
    - `external-dns` (Cloudflare, domain filter, owner ID).
    - `tailscale` (the operator, with its OAuth client via ExternalSecret).
  - Traefik on `staging`: the `websecure` default entrypoint on the Tailscale Service, `web` redirects, the `webhooks` entrypoint on the public Service (static IP, GitHub hook ranges), the default `TLSStore`, and HSTS.
  - The portability lint gains the GKE patterns.
  - `reservedNamespaces` of the `services` AppProject gains `cert-manager`, `external-dns`, `tailscale`, `shared` and GKE's system namespaces (plan §7). A `make lint` check: every namespace of a platform app is reserved. A `make verify` check: every unlabelled namespace on the cluster is reserved. Both checks match globs (`kube-*`, `gke-*`, `gmp-*`) and count `platformComponents` as reserved, as the AppProject template does. Each seen failing once on a planted namespace (amended 2026-12-22).
  - Uses T5's catalog entries `cloudflare-api-token`, `tailscale-oauth-client-id` and `tailscale-oauth-client-secret` (moved to T5 on 2026-12-23).
  - `docs/operations.md` gets the Tailscale ACL snippet for S3.
  - The portal's tool links (`apps/templates/backstage.yaml`: `ARGOCD_URL`, `GRAFANA_URL`, `OPENBAO_URL`) take their scheme from the contract's `tls`, and `OPENBAO_URL` is not set where OpenBao is off (amended 2026-12-23: they were hardcoded `http://`).
  - Verify:
    - `make lint` passes. A `networking.gke.io` line planted in `platform/` fails the lint (seen once).
    - On `local`: `make up` and `make verify` still pass, and the new apps are absent.
    - On `staging`, Argo CD shows `cert-manager`, `external-dns`, `tailscale` `Synced`/`Healthy`.
    - No Mac workaround in staging: `grep -rnE 'lease-duration|renew-deadline|retry-period|snapshot-controller|[iI]nterval: 60s' clusters/staging/ infra/gke/` finds nothing (seen failing once on a planted `--leader-election-lease-duration` line), and the rendered Prometheus on `staging` has `scrapeInterval: 30s`.
    - The certificate is `Ready` and issued by Let's Encrypt (`openssl s_client` on `argocd.staging.<domain>` from the Mac on the tailnet).
    - `dig +short argocd.staging.<domain>` returns a `100.x` address, and `dig hooks.staging.<domain>` returns the static IP.
    - From outside the tailnet (a phone off Tailscale, or a cloud shell), every UI host times out. A request to the public IP with `Host: portal.staging.<domain>` gets 404, and port 80 on the public IP is closed.
    - On `staging`, the rendered portal Deployment has `https://` Argo CD and Grafana URLs and no `OPENBAO_URL`; on `local` the three are unchanged (`helm template` diff).
    - 👤 Juank opens the portal from the Mac and signs in with GitHub over HTTPS (criterion 5).
  - qa (2026-12-24): 13 ✅, 0 ❌, 2 👤 (the portal sign-in, which needs Backstage on `staging` and S4; the off-tailnet check from a phone), 2 ⏳ (`local` is stopped, ADR 0026: lint and the render stand in; Prometheus' `scrapeInterval` waits for monitoring on `staging`, T6). Results in plan §17. The `scrapeInterval` line passed with T6 (30 s, rendered and running).

- [x] **T6 — Prometheus persistence and the "Kruzer capacity" dashboard** (plan §8)
  - The `staging` monitoring override (10 Gi PVC, 7d, 8GB cap, 2 Gi limit) and the dashboard ConfigMap in `platform/monitoring/`, with the nine panels of §8.
  - Verify:
    - On `staging`, the Prometheus PVC is `Bound`. `/api/v1/status/flags` shows `storage.tsdb.retention.time=7d` and `storage.tsdb.retention.size=8GB`.
    - After `kubectl delete pod` of Prometheus, a series older than the restart is still returned.
    - Grafana's API lists "Kruzer capacity" on both environments, and every panel's query returns data on `staging` (checked through the API, one query per panel).
    - The new `make verify` check fails with the dashboard ConfigMap removed (seen once).
    - Prometheus' memory after 24 h is recorded in §17, and the limit is adjusted if it is far off. *(Amended 2026-12-28, Juank: the reading at 19 h is accepted; 694 Mi of 2 Gi, stable.)*
    - 👤 Juank looks at the dashboard.
  - qa (2026-12-24): 6 ✅, 0 ❌, 1 👤 (Juank looks at the dashboard), 2 ⏳ (`local` is stopped, ADR 0026: the render stands in; Prometheus' memory after 24 h, then this task is ticked). Results in plan §17.
  - qa (2026-12-28, closing): 7 ✅, 0 ❌, 1 👤 (done: Juank looked at the dashboard). The dashboard on `local` is deferred to "Local debt". Recorded evidence, not repeated: the series after a restart, seen on the cluster before the rebuild of 2026-12-28, and the check seen failing.

## PR 3e — `kruzer-platform` · `infra/shared-secrets`

After T4, before T7 (ADR 0026: checked on `staging`).

- [x] **T5d — The `shared-secrets` store** (plan §7, D18)
  - The store, the `shared-secrets-reader` ServiceAccount, the Terraform binding change (no `principalSet`), the `ghcr-pull` move, the lint rule, the `make verify` checks on `staging`, and removing the KNOWN GAP warning.
  - Enables `registryPull` on `staging` (the only consumer). Checks run against a real labelled service namespace: one planted for the test if no service exists there yet.
  - Records: `docs/secrets.md` (the store table; "every pod of the cluster"), the meaning of `clusterWide` in `platform/secret-stores/catalog.yaml` and `scripts/lib.sh`, `infra/gke/cluster/main.tf` (comments; `wi_cluster_set` removed), `platform/agents` (the "known gap" comments), T7's text, `scripts/verify.sh`'s `iso_shared_allowed` (through `shared-secrets`), `docs/architecture.md` (the secrets bullet's two stores and `services_shared_*` through `service-secrets`; "Agent isolation"'s open point, closed by ADR 0027), and ADR 0025's open point.
  - The namespace name `shared` is reserved by T4 (`reservedNamespaces`): a service namespace called `shared` would read `services_shared_*` as its own keys. T5d checks it is reserved.
  - Verify (`staging`):
    - Each `services_shared_*` secret has exactly one member, the reader. No binding names a `principalSet`.
    - The project IAM policy has no Secret Manager role for the `principalSet`, the pool, the reader or `agent-sandbox`. The reader holds only `secretAccessor`, on the shared secrets only.
    - No pod runs as `shared-secrets-reader`. In `external-secrets`, no RBAC allows creating pods or tokens for that account, or acting as ESO, beyond an explicit allowlist: ESO, the control plane, Argo CD, cert-manager and the Prometheus operator (amended 2026-12-24, approved by Juank's merge of #68: "beyond ESO's own grants" could not hold, plan §17).
    - `ghcr-pull` is Ready in every service namespace, and there is at least one.
    - `ExternalSecret`s planted on `shared-secrets` are not Ready, with PermissionDenied in ESO's logs, on keys that **exist** (Secret Manager also answers PermissionDenied for a missing secret, lesson 0006): a real `platform_*` key, and another namespace's `services_<ns>_*` key (planted for the test if no other service has one). Each seen Ready once with a binding added, then removed.
    - Each IAM check seen failing once on a planted fault, then removed: an extra member on `services_shared_ghcr-pull`; a project-level `secretAccessor` for the `principalSet`; a RoleBinding granting `create serviceaccounts/token` on the reader.
    - Lint fails on a `services_shared_*` reference through `service-secrets` (seen once).
    - `local`: its render keeps `service-secrets`' role and account (amended 2026-12-24, approved by Juank's merge of #68: it said `make verify ENV=local`, but `local` is stopped, ADR 0026; that run is on the Local debt list).
  - qa (2026-12-24): 7 ✅, 0 ❌, 6 👤: the three "seen failing once" records (plan §17; qa is read-only), the two amended lines, and `ghcr-pull` in a service namespace, which passed in the `make verify ENV=staging` run after it (65 ✔; 3 ✘: T7's two OpenBao-only checks, and CI before the PR existed). Closed after the merge of #68: on `main` cc19e68, `make verify ENV=staging` gave 66 ✔ and 2 ✘ (the two OpenBao-only checks left to T7, plan §17), CI is green, every app is `Synced`/`Healthy` and a `terraform plan` of the cluster module reports no changes.

## PR 3d — `kruzer-platform` · `infra/sandbox-admission`

After PR 3e, before PR 3f: built before T7, checked on `staging` in T7, when `agent-runs` exists there.


- [x] **T5c — An admission policy: every pod in `agent-runs` runs as `agent-sandbox`** (Juank's request of 2026-12-23; ADR 0025)
  - `ValidatingAdmissionPolicies` and their bindings, in `platform/agents`. Backend-neutral, so they reach `local` at no cost.
    - **Pods** (CREATE and UPDATE) in `agent-runs` are rejected unless `serviceAccountName` is `agent-sandbox`, `automountServiceAccountToken` is not `true`, and they have no projected `serviceAccountToken` volume. (The ServiceAccount already disables the token, and ServiceAccount admission runs first, so an injected token volume would be visible to the policy.)
    - **Secrets** (CREATE and UPDATE) of type `kubernetes.io/service-account-token` are rejected in `agent-runs`. Otherwise the runtime's Role, which may create Secrets there, could create a token Secret for `default`, and a pod could mount it as a plain `secret` volume and pass every pod rule.
    - The bindings match `agent-runs` by its immutable `kubernetes.io/metadata.name` label, not a label someone could remove. `failurePolicy: Fail`, `validationActions: [Deny]`.
    - Out of scope, and recorded as such: ephemeral containers (`pods/ephemeralcontainers`, a separate subresource). They cannot add volumes or change the account, and `make verify` checks who may add them in `agent-runs` (`update` or `patch` on `pods/ephemeralcontainers`; `create` is checked too): only cluster admins, Argo CD and Kubernetes' garbage collector (amended on 2026-12-24, plan §17).
  - Records: `docs/architecture.md` ("Agent isolation": prevented, not only detected), ADR 0025's Consequences, plan §17.
  - `make verify`: the policies and bindings exist, with the namespace match, the operations, `failurePolicy: Fail` and `Deny` as above; `agent-runs` holds no `kubernetes.io/service-account-token` Secret (one made before the policy would stay). It also tries each rule with a server-side dry run (added on 2026-12-24).
  - Result (2026-12-24): built. Every line below was checked on a throwaway kind cluster with Argo CD applying the chart, except `make verify ENV=staging`; `agent-runs` does not exist on `staging` yet (plan §17). The box is ticked in T7, with the lines below.
  - Verify (on `staging`, in T7). A rejection counts only if `agent-runs` exists and the message names the policy:
    - A pod as `default` in `agent-runs` is rejected (`kubectl apply --dry-run=server`).
    - A Job whose pod template uses `default` creates no pod and shows `FailedCreate` (then removed).
    - A `service-account-token` Secret in `agent-runs` is rejected (`--dry-run=server`).
    - A pod that meets the rules, with `automountServiceAccountToken` left unset, is admitted (`--dry-run=server`).
    - A pod as `agent-sandbox` with `automountServiceAccountToken` unset and an explicit projected `serviceAccountToken` volume is rejected by the volume rule (`--dry-run=server`; the message names it). On the T5c test branch, with the ServiceAccount's `automountServiceAccountToken: true`, an automount-unset pod is rejected by the same rule: the policy sees the volume ServiceAccount admission injects, which the relaxed rule relies on.
    - The new `make verify` check fails once with the binding at `[Warn]`, planted on a test branch that `staging` follows for the test (a hand edit would be undone by the `agents` app's self-heal), On the same branch, the "no token Secret in `agent-runs`" check fails on a token Secret planted while the binding is at `[Warn]` (then removed). The ephemeral-containers check fails on a planted RoleBinding granting `patch pods/ephemeralcontainers` in `agent-runs` (then removed). Then `staging` back on `main`.
    - `make verify ENV=staging` passes (T7).

## PR 3g — `kruzer-platform` · `infra/services-network`

After PR 3e (both change `platform/services` and `scripts/verify.sh`), before PR 3f: `services` is not enabled on `staging` without it.

- [x] **T5e — The network policy of the service namespaces** (plan §10, D20, ADR 0028)
  - `platform/services`: the `CiliumClusterwideNetworkPolicy` (without `agent-runs`); `NetworkPolicy` and `cilium.io/*` in both AppProjects' `namespaceResourceBlacklist`; the admission policies for Namespaces, Services, Ingresses and the tracking annotation (a service's repo only touches its own namespace); the Pod Security label in `managedNamespaceMetadata`. `platform/agents`: the runtime's exception, cluster-wide too.
  - `make verify`:
    - The policy has its selector (`agent-runs` excluded), its default deny and its excluded ranges. The cluster's `CiliumClusterwideNetworkPolicies` are exactly the expected set, and no service namespace has a `NetworkPolicy` or `CiliumNetworkPolicy` (`agent-runs` keeps its own).
    - Both AppProjects refuse the kinds (`project_guarded` reads only `services` today).
    - The admission policies and their bindings exist, with `Fail` and `Deny`, and every namespace that is not reserved has both labels.
  - Records: `docs/architecture.md` ("Network of the services": built, not planned), ADR 0028's current state, plan §17.
  - Verify, before the merge, on `staging`, with the rendered resources applied by hand and planted namespaces (all removed afterwards). Each refusal is first seen working without the policy, so the policy is what blocks it:
    - From a pod in a service namespace: DNS resolves and `https://api.github.com` answers. Another service's pod, Prometheus' Service, the metadata server (`169.254.169.254`), the Kubernetes API (its Service and its IP address), a node's kubelet and a public host on port 80 do not.
    - Into it (the outside namespaces are called `kruzer-verify-*`, which is reserved, so admission lets them be unlabelled): a pod of an unlabelled namespace gets no answer, nor does one with Traefik's pod labels outside Traefik's namespace. Traefik (through an Ingress) does, Prometheus' target is `up`, and the pod's probes stay green.
    - In a planted `agent-runs` with `agent-run-base` and the label `kruzer.io/service`: `https://github.com` answers; `https://example.com` and `https://api.anthropic.com` do not, with the new policy on. They do with the exclusion removed (seen once).
    - Refused (`--dry-run=server`, the message names the policy): a Namespace without the label, with another service's name in it, or without Pod Security `restricted`; a `hostNetwork` pod; a `LoadBalancer` Service, a `NodePort` one and one with `externalIPs`; an Ingress of another class, and an update that adds the `kubernetes.io/ingress.class` annotation. The rendered template (Namespace, `deploy/overlays/staging`) is admitted.
  - Result (2026-12-24): built, and the lines above checked on `staging` and on a throwaway kind cluster, with the differences noted in plan §17. The box is ticked in T7, with the lines below.
  - Verify, in T7, with `services` and the agents on `staging`. **Needs both PRs of T8 merged** (done on 2026-12-24) and a portal image that has the template's:
    - A service repo's `NetworkPolicy` is refused by Argo CD, with a message naming the project, and these by the admission policies: a `Namespace` without the label and a `Namespace: agent-runs`. An `ExternalSecret` in another service's namespace is refused by the service's own project (T5f); admission is the second layer, seen on kind with a ConfigMap (plan §17).
    - A pod started by hand in `agent-runs` gets an answer from the runtime's port. A pod started by hand in `kruzer-agent-runtime` with the runtime's pod labels gets an HTTP answer from the Kubernetes API (a 401 or 403 counts: the runtime launches no Job until phase 2's T10, which checks that). A service's pod reaches neither.
    - Each new `make verify` check fails once on its own planted fault, on a test branch that `staging` follows where self-heal would undo a hand edit: an excluded range removed, `agent-runs` no longer excluded, a kind removed from a project's list, a binding at `[Warn]`, an extra cluster-wide policy, and a `NetworkPolicy` in a service namespace. (Seen on kind in T5e; here, at least one on `staging`.)
    - `ghcr-pull` is Ready in a real service namespace with the admission rules on.
    - `make verify-e2e ENV=staging` passes with everything on.

## PR 3h — `kruzer-platform` · `infra/service-projects`

After PR 3g (both change `platform/services` and `scripts/verify.sh`), before PR 3f: `services` is not enabled on `staging` without it. Added on 2026-12-24 (Juank's decision, from the security review of T5e).

- [x] **T5f — One AppProject per service** (ADR 0028)
  - Why: every service shares the AppProject `services`, whose destinations are all the namespaces that are not reserved. A hook, or `Force=true,Replace=true`, on an object named like one in another service's namespace makes Argo CD delete that object first; only then do T5e's admission rules refuse the new one. Admission cannot tell which application asks, but a project can.
  - Goal: each service's Application runs in its own AppProject, whose only destination is the namespace with the service's name and whose only source is the service's repo. It keeps everything `services` refuses today. `platform-components` stays as it is while it has one component; a second one needs the same treatment.
  - **The mechanism is in plan §10 (D21)**; no code before Juank merges that amendment. An ApplicationSet only creates Applications, so something else has to create the projects, with no PR here per service (ADR 0012). It is a second ApplicationSet over the same repos, whose Applications (project `platform`) render one AppProject each from this repo. What it has to hold:
    - Order on creation: the service's Application may exist before its project, and must recover by itself.
    - Order on archive: the project must outlive the service's Application, or its resources may never be deleted.
    - Names: no repo name may produce a project or an Application that already exists (`platform`, `services`, `platform-components`, Argo CD's built-in `default`, another service's). Reserved namespaces stay refused: today that is the `!<namespace>` list of `services` (`reservedNamespaces`, `systemNamespaces` and `platformComponents`), and a project built from the repo's name alone would lose it (a repo called `backstage` would get `backstage`). Admission does not cover this: its rules about what is deployed inside a namespace bind only to those with the service label. The same for a platform component's repo without its topic, which today lands in `services` and is refused.
    - What the Applications in the project `platform` trust: they read only this repo, and take nothing from the service's repo except its name.
    - The cost of the second generator in GitHub API calls.
    - What happens to the shared project `services`: nothing should be able to land in it.
  - `platform/service-project` is `high` in `.github/risk-tiers`, with its `make risk-check` case.
  - **Platform Applications cannot be taken over** (plan §10): `platformApplications` in `platform/services/values.yaml`, excluded in both ApplicationSets, with its `make lint` check (every component enabled).
  - `make verify`: both ApplicationSets are free of errors (`appset_ok` reads only `services`) and have the same filters and exclusions. `project_guarded`, `service_namespaces_labelled` and T5e's check of the projects read `services` by name today; the second would loop over nothing and pass. They find the services by the ApplicationSet that made their Applications (the label is then checked), except those of `platformComponents` (which must be in `platform-components`), and check each one's project instead: its single destination (no `!` entry: alone, it allows everything else), its source, its finalizer, its refused kinds, and that no project allows a reserved namespace. No service's Application is in a shared project.
  - `scripts/verify-e2e.sh`: the cleanup refreshes whatever creates the projects, and fails if the service's project, or what creates it, is still there.
  - Records: `docs/architecture.md`, ADR 0028 (the open point is closed) and ADR 0012's consequences if the mechanism changes them, plan §17. What renaming a repo or using a name again means (plan §10).
  - Verify, before the merge, on a throwaway kind cluster with the real Argo CD. Each attack is first seen working with the shared project:
    - From one service's repo, on an existing object of another service's namespace: a `PreSync` hook with its name, and a `Force=true,Replace=true` resource with its name. Both are refused by the project, and the object keeps its UID.
    - Nothing is deployed from a repo named like a reserved namespace that is not also an Application (`cnpg-system`), one that matches a pattern (`kube-x`), one that matches a `systemNamespaces` entry, or `kruzer-agent-runtime` without its topic.
    - Repos named `platform`, `services`, `platform-components` or `default`, or like the Application that creates another service's project, change nothing that exists (`platform` and `platform-components` may deploy, each in its own namespace): the existing projects and Applications keep their UID and spec. The same for a repo named like a platform Application (`traefik`), first seen taking it over without the exclusion.
    - Repos named `1e3` and `true`: excluded by the name filter, and the chart alone, rendered with those names, keeps them as they are.
    - The chart fails to render, each seen once: without `reservedNamespaces`, with an empty `platformComponents`, and without `systemNamespaces`.
    - A repo with a name of 63 characters gets its project.
    - A compliant service syncs, also when its Application is created before its project.
    - Archiving a service removes its Application, its resources and its project, and leaves nothing stuck on a finalizer.
    - Each new or changed `make verify` check fails once on its own planted fault, at least: a second destination in a service's project, a refused kind removed, a project that allows a reserved namespace, a service namespace without its label, an Application in the shared project, `service-projects` with an error, and the two ApplicationSets with different exclusions.
  - Result (2026-12-24): built, and the lines above checked on kind (plan §17). The box is ticked in T7, with the line below.
  - Verify, in T7, with `services` on `staging`: the GitHub API calls of both ApplicationSets are measured and go in §17; the hook case is refused between two real services, and `make verify-e2e ENV=staging` creates and archives a service with nothing left behind.

## PR 3i — `kruzer-platform` · `infra/sandbox-volumes`

After PR 3h (both change `scripts/verify.sh`), before PR 3f, so T7 checks the final rules on `staging`. Added on 2026-12-25 (Juank's decision, from the security review of T5c).

- [x] **T5g — The volumes a pod in `agent-runs` may use** (ADR 0025)
  - Why: T5c's volume rule names only projected `serviceAccountToken` sources. Other volumes can also carry a credential of the pod: a projected `podCertificate` source, or a CSI driver that asks for the pod's token (`tokenRequests`), inline or through a `persistentVolumeClaim` or `ephemeral` volume. It would be `agent-sandbox`'s, which has nothing bound to it, so it gives no access today. This closes it before anything is bound to that account.
  - `agent-runs-pods` (`platform/agents/templates/admission.yaml`): T5c's volume rule becomes two allowlists, each with its own message. What a later Kubernetes adds is refused by default.
    - A volume is `emptyDir`, `secret`, `configMap`, `downwardAPI` or `projected`. Juank approved refusing inline `csi` on 2026-12-25; the allowlist, which also refuses `persistentVolumeClaim` and `ephemeral`, comes from the security review of this amendment and is approved by its merge. The sandboxes need only `emptyDir` and Secrets (phase 2 plan D3, D9).
    - A projected source is `secret`, `configMap` or `downwardAPI`.
  - Not covered: a pod may still mount any Secret of `agent-runs`. That a run gets only its own LiteLLM key depends on the runtime's Job spec, not on this policy; ADR 0025 must not claim otherwise.
  - `make verify`:
    - `ag_admission_bound` compares the new expressions. `ag_admission_works` probes each refusal with its new message, and a pod with the allowed volumes (admitted).
    - `ag_sandbox_pods` applies the same two allowlists to the pods that already run: admission does not look at them again.
  - Records: ADR 0025's Consequences, `docs/architecture.md` ("Agent isolation"), plan §17.
  - Verify, before the merge, on a throwaway kind cluster with Argo CD applying the chart:
    - Refused (`--dry-run=server`), with the message of its own rule: projected `serviceAccountToken`, `podCertificate` and `clusterTrustBundle` sources; inline `csi`, `persistentVolumeClaim` and `ephemeral` volumes. All but the first are first seen admitted with T5c's rules, and the output (`-o yaml`) still shows the field: the API server silently drops one behind a disabled feature gate, and the probe would then test an empty source. The gates are enabled on kind if needed; what cannot be tested, there or in `make verify` on `staging`, is recorded in plan §17.
    - Admitted: a pod with `emptyDir`, `secret`, `configMap` and `downwardAPI` volumes and a projected one with the three allowed sources. A Job like the runtime's (`emptyDir`, a Secret) completes.
    - With the ServiceAccount's `automountServiceAccountToken: true`, the injected volume is still refused.
    - `ag_admission_bound` and `ag_admission_works` fail once with each rule turned into `true`. `ag_sandbox_pods` fails once per allowlist, on a running pod with a refused volume type and on one with a refused projected source, planted while the binding is at `[Warn]` (then removed).
  - Result (2026-12-25): built, and every line above checked on a throwaway kind cluster (Kubernetes 1.36.4) with Argo CD applying the chart (plan §17). `podCertificate` and `clusterTrustBundle` were tested with their feature gates turned on; on `staging` the gates are off, so `make verify` only tests an empty source there. The box is ticked in T7, with the line below.
  - Verify, in T7: `make verify ENV=staging` passes with these rules, and a Job like the runtime's is admitted (amended on 2026-12-25: T7's text says why). The box is ticked there.

## PR 3j — `kruzer-platform` · `infra/platform-network`

Between T7's third and fourth PRs (Juank, 2026-12-26): before the agents run on `staging`.

- [x] **T5h — The network policy of LiteLLM and the portal** (found in the security review of T7's third PR)
  - `litellm` holds the Anthropic key and `backstage` the GitHub App's, and any pod of a platform namespace reaches their ports. A default-deny policy per namespace (ingress and egress), in each component's chart, for every environment.
  - Ingress, only the known callers: Traefik to the portal; the sandboxes, the runtime and Prometheus to LiteLLM; each app and the CloudNativePG operator to its database; the API server's proxy, which `make verify` uses for LiteLLM.
  - Egress: DNS, each app's own database, the API server where it is used, and the outside hosts each one needs, by name (Anthropic; GitHub). The list comes from what they really call, seen in Hubble, not from memory. The metadata server is not reachable.
  - `cnpg-system` too (decided in the task: its operator reads every namespace's Secrets): the API server calls its webhooks, and it calls every database.
  - Verify:
    - From a throwaway pod in another platform namespace, LiteLLM, both databases and the portal do not answer; the same probe answers before the policy (the control).
    - From a pod in each of the two namespaces, `example.com` and the metadata server do not answer.
    - `make verify ENV=staging` passes, portal and LiteLLM checks included, and Juank signs in to the portal 👤.
    - The new checks of `make verify` are seen failing once.
    - Lint renders the policies on both environments. `local` is stopped (ADR 0026): `make verify ENV=local` only if the VM is up.

## PR 3k — `kruzer-platform` · `infra/services-own-stores`

Between T7's fourth and fifth PRs (Juank, 2026-12-27): before any service is deployed from `main`.

- [x] **T5i — A service gets nothing from an operator's own identity** (ADR 0029; found in the security review of T7's fifth PR)
  - `platform_*` secrets are bound to `external-secrets/platform-secrets-reader`, no longer to ESO's own account (`infra/gke/cluster`, `platform/secret-stores`).
  - In service namespaces and in their AppProjects: of `external-secrets.io`, only `ExternalSecret`s through `service-secrets` or `shared-secrets`; of `monitoring.coreos.com`, only `PrometheusRule`s and `ServiceMonitor`s with an allowlist of fields. A `PrometheusRule` only has alerts. The AppProjects also refuse `Endpoints` and `EndpointSlice`.
  - Prometheus refuses a monitor that names a file, and Grafana loads dashboards only from the platform's namespaces.
  - Verify (on `staging`):
    - Before the change, a `SecretStore` without credentials in a service namespace reads `platform_demo_example`, and a `ServiceMonitor` with `bearerTokenFile` gets Prometheus' token (seen on 2026-12-27; no value printed).
    - After it, both are refused in a service namespace, with a message naming the rule. In a namespace without the label, the store gets `PermissionDenied` and the monitor is never scraped, while a plain monitor is.
    - Terraform changes the `platform_*` bindings and nothing else, and a second run changes nothing.
    - Every `ExternalSecret` of the platform is `Ready` after a forced refresh, and every platform target of Prometheus is still up. Grafana still lists the platform's dashboards ("Kruzer agents" and "Kruzer capacity").
    - Each new `make verify` check is seen failing once, and `make verify ENV=staging` passes from `main` after the merge.

## PR 3l — `kruzer-platform` · `infra/prometheus-egress`

Between T7's fourth and fifth PRs (Juank, 2026-12-27): decided before any service is deployed.

- [x] **T5j — Where Prometheus may connect** (ADR 0029; what T5i left open)
  - Prometheus follows redirects, so a service's `/metrics` can send it to any address. An egress policy lets it reach only what it scrapes, by namespace, pod label and port, with no DNS.
  - Not closed: a redirect to another destination it scrapes.
  - Verify (on `staging`):
    - Before the policy, a planted service whose `/metrics` redirects makes Prometheus call a pod outside the allowed list; after it, that pod gets nothing, and a plain target of the same namespace is still up.
    - Every target of the platform is up, and Prometheus still reaches Alertmanager.
    - From Prometheus' pod, Argo CD, the metadata server and the internet do not answer.
    - The new checks of `make verify` are seen failing once, and it passes from `main` after the merge.

## PR 3f — `kruzer-platform` · `infra/gke-verify`

After PR 3e, PR 3g, PR 3h and PR 3i. PR 3j goes between its third and fourth PRs.

- [x] **T7 — `make up` and `make verify` green on GKE** (spec criteria 2, 3)
  - **Split into six PRs** (Juank, 2026-12-25): (1) the public services' rule, applied without services; (2) the scripts and the GKE-only checks, and `make down`, which must delete the load balancers and the volumes first (§17, not done in T4); (3) CloudNativePG, `argocd-github`, LiteLLM and the portal; (4) the agents; (5) the services; (6) sizing, sleep and wake, one rebuild from an empty cluster (before T11, while no data matters), `qa` and the records.
  - `verify.sh` and `verify-e2e.sh` read `tls` and the domain from the contract (no hardcoded `http://`). `verify-e2e.sh` expects the bump PR to change both dev overlays, `local` and `staging` (T8), not only its own environment's. `make urls` prints `https://` on `staging`. The GKE-only checks of plan §14 are added. `make up ENV=staging` loads Secret Manager from the Mac (T5).
  - 👤 Juank runs the `make secret-load ENV=staging` commands of S2–S4 once the cluster exists.
  - `make verify`'s list of who may act as `shared-secrets-reader` (T5d, `scripts/verify.sh`) gains each operator this task turns on that creates pods or Secrets in every namespace (CloudNativePG); the check fails and names it until then.
  - CloudNativePG clusters set `enablePDB: false` on `staging` (plan §9).
  - `infra/gke/verify.sh` (created by T5d with the IAM checks) gains: the load balancer's source ranges equal GitHub's IPv4 `hooks` ranges, the budget exists, and the project has exactly one GKE cluster (plan §7: Secret Manager bindings hold in every cluster of the project).
  - Verify:
    - `make up ENV=staging` from an empty cluster finishes with no manual step other than the secret loads, and a second run changes nothing. **Accepted by Juank on 2026-12-28 with one part not seen**: no single run has gone from nothing to the end. Two rebuilds each needed a second run, for two causes fixed since (plan §17). T11 was to check it; withdrawn (Juank, 2026-12-28).
    - `make verify ENV=staging` passes, with every Argo CD app `Synced` and `Healthy`.
    - `make verify ENV=local` still passes, if the VM is up.
    - **A hard gate before `agent-runs` runs on `staging`**: a sandbox pod in `agent-runs` cannot reach the metadata server. The pod needs `agent-runs`, so it is checked while `staging` follows a test branch with the agents on, before their PR is merged (Juank, 2026-12-25) (moved from T5 on 2026-12-23: T5's minimal overlay has no `agent-runs`). Since T5b the sandboxes' account is `agent-runs/agent-sandbox`, which holds no binding of its own (the runtime's Job spec must set it; T5b's pod check fails otherwise). Since T5d no Secret Manager binding covers it either (`infra/gke/verify.sh` checks every secret's binding and the project's policy), so the block is defense in depth against the metadata server's other uses. Every pod started by hand in `agent-runs` (the metadata probe, the FQDN checks, sizing runs) runs as `agent-sandbox` with no token: otherwise it probes the wrong identity, and T5b's pod check fails while it exists.
    - **A gate before `services` or the agents run on `staging`** (security review of PR 3b; **approved by Juank on 2026-12-25**, with the host rule and without exceptions): a service namespace cannot make itself public or take a platform host. It is on `main`, applied on `staging` and checked there before either is turned on. In a `kruzer.io/service` namespace, each of these is refused (`--dry-run=server`):
      - an Ingress whose `traefik.ingress.kubernetes.io/router.entrypoints` names `webhooks`, in any case (Traefik also reads `router.entryPoints`);
      - an Ingress with a rule whose host is not `<namespace>.<domain>`, or without a host, or without rules;
      - an Ingress with a `tls` section (added from the review: Traefik would serve its certificate on a platform host);
      - any object with an `external-dns.kubernetes.io/*` or `tailscale.com/*` annotation;
      - a Service of `type: LoadBalancer`, or with any `loadBalancerClass` (T5e's rule, not repeated).
      - A compliant Ingress is admitted. The names of the platform's hosts are reserved (`make lint` compares them). The new `make verify` check is seen failing once.
      - `components.services.applicationSets: false` applies the rules without deploying any service; the PR that turns the services on removes it.
    - T5e's and T5f's lines marked "in T7", above; their boxes are ticked here.
    - T5c's admission checks on `staging`, as T5c's Verify lists them (the `--dry-run=server` cases): a pod as `default`, a `service-account-token` Secret and a pod with a projected token volume are rejected, with messages naming the policy; a compliant pod is admitted. `make verify` runs these. Left by hand: the Job as `default`, the binding at `[Warn]` seen failing, and a Job like the runtime's. T5c's box is ticked here.
    - **The runtime's pods** (amended on 2026-12-25, Juank): the runtime launches no Job until phase 2's T10. T7 creates a Job with phase 2 D9's spec as the runtime's ServiceAccount, and it completes; the real one is a Verify line of phase 2's T10.
    - T5g's rules: `make verify ENV=staging` passes with them and a Job like the runtime's is admitted (above). T5g's box is ticked here.
    - The sandbox FQDN check passes on `staging`: an allowed host answers, and `example.com` and `api.anthropic.com` fail from a pod in `agent-runs` (criterion 4 on the real cluster).
    - From a pod in `agent-runs` run as a sandbox, LiteLLM (4000) and the portal's MCP (7007) answer: T5h's rules for them come from the design, not from traffic seen.
    - Sizing (plan §3): with the platform running and two sandboxes started by hand, the sum of CPU requests is ≤ 85% of the allocatable and memory requests ≤ 80%, and no pod is `Pending`; the numbers go in §17. If memory is over, the `small` pool becomes an `e2-highmem-2`; if CPU is over, an `e2-standard-4` (D2); then this check is run again.
    - `make sleep ENV=staging` with the platform running reaches 0 nodes in under 10 min (no drain blocked by a PDB), and `make wake` then `make verify` pass.
    - Each GKE-only check fails once on its own planted fault (lesson 0017):
      - HTTPS certificate valid: Traefik's default `TLSStore` pointed at a self-signed secret.
      - `http://` redirects: the redirect middleware removed.
      - UI host on the public IP gets 404: the portal Ingress routed on `webhooks`.
      - The public LB only accepts 443: a second port added to the public Service.
      - LB source ranges match GitHub's: one range removed from the values.
      - Prometheus PVC and 7d: the retention override removed.
      - Capacity dashboard listed: its ConfigMap removed.
      - Service isolation on Secret Manager: a binding for a service's `default` ServiceAccount added to a `platform_*` secret (then removed).
      - Sandbox FQDN policy: `example.com` added to the allowed list.
      - One cluster in the project: `gcloud container clusters list` stubbed to return two clusters.
      - Each fault is reverted after its check is seen failing.

## PR 4 — `kruzer-portal` · `infra/gke-overlay`

- [x] **T8 — The Go template deploys to `staging`** (plan §10)
  - `deploy/overlays/staging` in the skeleton. The CI's bump PR sets the tag in every dev overlay (`local`, `staging`). Both places in `ci.yml` that name the overlay change: the bump job, and the "is this push only a merged bump?" check, which must accept exactly the two overlay files (if only the bump job changes, every merged bump builds a new image and opens a new bump PR, a loop). `check-bump.sh` keeps today's strictness for the two files: a bump changes exactly both overlay files, each with only its single `newTag` changed, to the same 40-character SHA. The template's `AGENTS.md` says so.
  - **`kruzer-agent-runtime`** (created before this, plan §10), its own PR: `deploy/overlays/staging`, and its `ci.yml` bump job and its "only a merged bump" check name both overlays, and its `AGENTS.md` says the bump sets both. `scripts/check-bump.sh` stays as strict as today: a bump changes exactly `deploy/overlays/local/kustomization.yaml` and `deploy/overlays/staging/kustomization.yaml`, both of them, each with only its single `newTag` changed, to the same 40-character SHA (anything else would merge with only the bump's approval). `scripts/risk-check.sh` gains `high deploy/overlays/staging/kustomization.yaml` as a fixed case (`.github/risk-tiers` already covers it with `high deploy/*`).
  - Verify:
    - The template's own tests pass.
    - `check-bump.sh` refuses, each seen once: a bump that also touches another file, one that changes only one overlay, and one whose two tags differ.
    - `make verify-e2e ENV=staging` creates a service, waits at its bump PR (👤 Juank approves), sees it `Healthy` on `staging`, and archives it.
    - The runtime's `check-bump.sh` refuses, each seen once: a bump that also touches another file, one that changes only one overlay, and one whose two tags differ.
    - The runtime's next bump PR sets the same tag in `local` and `staging` (👤 Juank approves it), merging it opens no new bump PR, and the Application `kruzer-agent-runtime` is `Synced`/`Healthy` on `staging`. The same holds for the service `make verify-e2e` creates.

## PR 5a — `kruzer-platform` · `infra/gke-backups`

T9 and T10 go in separate PRs (Juank, 2026-12-28).

- [x] **T9 — CloudNativePG backups to GCS, and a tested restore** (plan §11, criterion 8)
  - The backup mechanism chosen in T1 (f), with the `ObjectStore` next to each database (generic CRD; its provider-specific part in `clusters/staging/values.yaml`, amended 2026-12-28), daily scheduled backups and WAL archiving for `litellm-db` and `portal-db`, 7-day retention. The databases' network policies (T5h) only let them reach the API server: the backup needs the bucket's hosts and the metadata server (Workload Identity) opened there, for the database pods alone.
  - A documented restore procedure.
  - A `make verify` check: the last backup of each cluster is less than 26 h old.
  - Verify:
    - `gcloud storage ls gs://<bucket>/` shows base backups and WAL for both clusters.
    - A restore into a scratch namespace reaches `Ready`, and the row count of LiteLLM's spend table matches the source at the backup's time; the scratch namespace is deleted afterwards.
    - The verify check fails on a stale backup (seen once) and passes with the default 26 h. *(Amended 2026-12-28, Juank: with a path whose only backup is old, not with `BACKUP_MAX_AGE=1m`, which changes the expected value: lesson 0053.)*

## PR 5b — `kruzer-platform` · `infra/gke-data-docs`

- [x] **T10 — Data inventory, the runbook, the portability rules and the ADRs** (plan §11, criterion 10)
  - `docs/operations/data-inventory.md` (every stateful component, and `~/.kruzer/` with its encrypted backup procedure). The row for secrets says the Mac is the source of truth, the clusters hold copies (OpenBao on `local`, Secret Manager on `staging`), and the backup is `make home-backup` with a tested restore (amended 2026-12-22).
  - `docs/operations/cloud-migration.md` (the full sequence; the commands are filled in from T11's run, except steps 2 and 3: amended 2026-12-28).
  - The portability rules in `CLAUDE.md`.
  - ADRs: "Dev environment on GKE" (with D13: why Terraform), "Exposure: UIs on the tailnet, only webhooks public", and "TLS and DNS: cert-manager and external-dns on Cloudflare". Updates to 0001, 0003 and 0006 (the portability rule covers state; D11). ADR 0013 is already superseded by 0022 (D12, the amendment PR). The ADR index, `mkdocs.yml` nav and `docs/lessons/` for anything non-obvious found so far.
  - Verify:
    - `make lint` passes (every ADR and lesson indexed, nav pages exist).
    - The inventory has a row for every PVC on `staging`: `kubectl get pvc -A` names compared to the table.
    - `CLAUDE.md` has the three rules.
    - `grep -l 'Update' docs/decisions/0001* docs/decisions/0003* docs/decisions/0006*` finds all three (D11), and ADR 0013's status is `Superseded by 0022` (D12).
    - `docs/architecture.md` no longer says "RDS or Postgres with an operator".

## PR 6 — `kruzer-platform` · `infra/gke-cutover`

- [x] **T11 — The cutover: the first run of the runbook** (spec §5, §6; criteria 7, 11; criterion 9 withdrawn on 2026-12-28)
  - ~~First, a rebuild: `make down ENV=staging` and one `make up` from nothing to the end in a single run.~~ **Withdrawn on 2026-12-28 (Juank)**: `staging` was already rebuilt from nothing twice in T7, each time with a second `make up`, and both causes are fixed. A third rebuild is not worth destroying a healthy cluster. One single run stays **not seen**, until the cluster has to be recreated for a real reason.
  - Follow `cloud-migration.md`, without its steps 2 and 3 (freeze and copy):
    - No data moves: LiteLLM starts empty on `staging` (Juank, 2026-12-28), so `local` is not woken.
    - Switch the portal (the staging OAuth App is already in use) and run `make mcp-setup ENV=staging`.
    - The `kruzer-agents` App's webhook URL stays on smee until phase 2's T14 (plan §6).
    - The Multipass VM is already stopped (2026-12-24) and stays so: kept for one week after the cutover, deleted by 👤 Juank afterwards. *(Deleted by Juank on 2026-12-28, without waiting the week.)*
  - Resilience:
    - Delete one node by hand (simulated Spot reclaim).
    - `make sleep` and `make wake`.
  - Docs:
    - Fill the runbook's commands from what was run.
    - Add the Mermaid diagram (plan §12) to `docs/architecture.md`, and update its "Environments", "Expected differences" and "Phase status" sections.
    - Update `docs/getting-started.md` (which environment to use, `ENV=staging`).
  - Verify:
    - After the node deletion, every app is healthy within 15 min with no manual step, `make verify ENV=staging` then passes, and a row written to Postgres before the deletion is still there (criterion 7). *(Amended 2026-12-28, Juank: the 15 min are the recovery's, without the time `make verify` itself takes.)*
    - After `make sleep` + `make wake`, `make verify` passes (criterion 11).
    - `multipass list` shows `kruzer` `Stopped`.
    - The Mermaid block renders: `mkdocs build --strict` passes, or GitHub's preview if mkdocs has no Mermaid plugin.
    - `make mcp-setup` points Claude Code at `https://portal.staging.<domain>`, and `find_service` answers.
  - qa (2026-12-28): 10 ✅, 1 ❌, 1 👤. The ❌: every app was healthy 4 min 30 s after the node deletion, but `make verify`, which takes about 14 min by itself, ended at 18 min. Juank confirmed the same day that the 15 min are the recovery's, and the line above is amended: met. 👤 Juank looked at the diagram on GitHub (2026-12-28): it renders well. Results in plan §17.

- [x] **T12 — Acceptance by `qa`, and the retro** (spec criterion 12)
  - `qa` produces the acceptance table for criteria 1–12 with evidence (9 is withdrawn). Retro: review PRs 2–6 and §17, add the missing lessons and ADRs, and turn each cheap prevention into a check.
  - Verify: the acceptance table has no ❌, and 👤 items are listed for Juank. Every lesson in §17 has a file or a reason. 👤 Juank checks the bill matches §3's estimate within 20% after the first full week.
  - qa (2026-12-28): 10 ✅, 0 ❌, 1 👤 (criterion 6's `local`, whose VM no longer exists: accepted by Juank), 1 withdrawn (9). Results in plan §17. 👤 Still open: the bill.
