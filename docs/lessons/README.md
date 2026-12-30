# Lessons

What we learned the hard way: problems that were not obvious, why they happened, and what now stops them from happening again. Humans and agents read the same files: check the lessons of the area you touch **before** starting a task, and add one in the same PR when you solve a non-obvious problem (`CLAUDE.md`, Knowledge base).

Decisions (what we chose and why) are not lessons: they go to [`../decisions/`](../decisions/README.md).

## Rules

- **One file per lesson**: `docs/lessons/NNNN-short-slug.md`, numbered in order, never renumbered.
- **Small and self-contained**: one problem per file, readable without the conversation it came from. Quote the exact error message in **Symptom**, so a text search finds it.
- **Prevention is mandatory**: a link to the test, lint rule, `make verify` check, script change or `CLAUDE.md` rule that stops it from happening again. "None yet" is allowed, but it must say why or what would be needed.
- Add the lesson to the index below. `make lint` checks that every file is indexed and has the front matter.

## Template

```markdown
---
title: "Short statement of the problem"
date: YYYY-MM-DD
area: scripts | gitops | secrets | portal | templates | ci | git | github | infra | local-env
tags: [tool, component, ...]
---

# NNNN. Short statement of the problem

## Symptom
What we saw: the exact error message, where, and when.

## Root cause
Why it happened.

## Fix
What changed (link the PR).

## Prevention
What stops it from happening again (link it), or "none yet" and why.

## References
PRs, plan sections, docs.
```

## Index

| # | Lesson | Area | Date |
|---|---|---|---|
| [0001](0001-macos-bash-3-2.md) | macOS bash 3.2: no mapfile, empty arrays fail under set -u, braces expand inside nested quotes | scripts | 2026-12-01 |
| [0002](0002-bsd-vs-gnu-tools.md) | BSD vs GNU tools: mktemp, sed -i, timeout | scripts | 2026-12-01 |
| [0003](0003-grep-q-pipefail-sigpipe.md) | grep -q after a pipe with pipefail fails at random (SIGPIPE) | scripts | 2026-12-01 |
| [0004](0004-yq-in-place-reformats.md) | yq -i reformats a hand-written YAML file | scripts | 2026-12-09 |
| [0005](0005-eso-backoff-after-seal.md) | ESO backs off for up to ~16 minutes after OpenBao was sealed | secrets | 2026-12-01 |
| [0006](0006-eso-generic-status-message.md) | An ExternalSecret's status message does not say why it failed | secrets | 2026-12-01 |
| [0007](0007-argocd-git-polling.md) | Argo CD polls Git every 2-3 minutes: wait for the latest commit | gitops | 2026-12-01 |
| [0008](0008-ignore-injected-ca-drift.md) | Injected CAs look like drift to Argo CD | gitops | 2026-12-01 |
| [0009](0009-argocd-415-before-rbac.md) | Argo CD answers 415 to a body-less request before checking permissions | gitops | 2026-12-02 |
| [0010](0010-image-tag-must-exist.md) | An image tag written by hand: ImagePullBackOff, and the old pod keeps serving | gitops | 2026-12-09 |
| [0011](0011-crd-in-a-later-wave.md) | A resource whose CRD arrives in a later sync wave | gitops | 2026-12-01 |
| [0012](0012-vm-ip-changes.md) | The VM IP changes when it is recreated | infra | 2026-12-01 |
| [0013](0013-cilium-operator-single-node.md) | RKE2 + Cilium on a single node: one operator replica stays Pending | infra | 2026-12-01 |
| [0014](0014-upstream-latest-images.md) | Upstream charts can bring floating images (busybox:latest) | ci | 2026-12-01 |
| [0015](0015-branch-from-origin-main.md) | A branch created from another PR's branch conflicts after a squash merge | git | 2026-12-09 |
| [0016](0016-github-actions-lost-events.md) | GitHub Actions outage: PR events lost | ci | 2026-12-02 |
| [0017](0017-see-a-check-fail-first.md) | A check must be seen failing before it is trusted | ci | 2026-12-02 |
| [0018](0018-github-app-and-ghcr-limits.md) | GitHub: what an App and GHCR cannot do | github | 2026-12-01 |
| [0019](0019-oauth-callback-nip-io.md) | OAuth callback: GitHub does not accept nip.io subdomains | github | 2026-12-01 |
| [0020](0020-backstage-listen-object.md) | The Backstage chart makes backend.listen an object | portal | 2026-12-02 |
| [0021](0021-csp-upgrade-insecure-requests.md) | Black page over HTTP: the CSP upgrades every request to HTTPS | portal | 2026-12-02 |
| [0022](0022-signals-needed-by-storage.md) | Removing the signals plugin breaks core.storage after sign-in | portal | 2026-12-02 |
| [0023](0023-randomuuid-insecure-context.md) | crypto.randomUUID does not exist over plain HTTP, and localhost hides it | portal | 2026-12-09 |
| [0024](0024-startup-probe-readiness.md) | Backstage stuck after a VM restart (DNS not ready) | portal | 2026-12-08 |
| [0025](0025-techdocs-index-md.md) | TechDocs without docs/index.md: the site has no home | portal | 2026-12-02 |
| [0026](0026-backstage-config-traps.md) | Backstage config traps: duplicate keys, APP_CONFIG names, required fields | portal | 2026-12-02 |
| [0027](0027-fetch-template-quirks.md) | fetch:template: conditional files and the test mock | templates | 2026-12-02 |
| [0028](0028-local-docker-and-multipass.md) | Local environment: Docker Desktop's disk and network | local-env | 2026-12-02 |
| [0029](0029-vm-cpu-starved.md) | With 4 vCPUs the VM is CPU-starved and RKE2 restarts in a loop | local-env | 2026-12-09 |
| [0030](0030-argocd-repo-server-stale-git-lock.md) | Argo CD repo-server left with a stale git lock after the VM stopped | gitops | 2026-12-09 |
| [0031](0031-helm-large-ints-as-floats.md) | Helm renders large integers from values.yaml in scientific notation | gitops | 2026-12-09 |
| [0032](0032-private-repos-reveal-app-permissions.md) | Private repos reveal the GitHub App permissions that public repos hide | github | 2026-12-09 |
| [0033](0033-mac-sleep-during-bootstrap.md) | The Mac slept during make up, and interrupting the bootstrap made it worse | local-env | 2026-12-09 |
| [0034](0034-pull-request-target-gate.md) | GitHub blocks pull_request_target on public repos, and a status read right after writing it can lag | ci | 2026-12-09 |
| [0035](0035-medium-data-in-unprompted-scripts.md) | Data from a medium-tier file became code in scripts that run without a prompt | scripts | 2026-12-16 |
| [0036](0036-github-token-prs-run-no-workflows.md) | A required check never runs on a PR opened with GITHUB_TOKEN | ci | 2026-12-21 |
| [0037](0037-commit-status-shared-by-prs.md) | A commit status is shared by every PR with that head commit | ci | 2026-12-21 |
| [0038](0038-terraform-prints-billing-account-in-budget-id.md) | Terraform prints the billing account ID in the budget's resource ID | infra | 2026-12-22 |
| [0039](0039-process-substitution-hides-failures.md) | A failure inside < <(...) does not stop the script | scripts | 2026-12-22 |
| [0040](0040-kubeconform-stdin-flaky-on-large-crds.md) | kubeconform: random YAML errors on stdin, and a file without .yaml is skipped | scripts | 2026-12-23 |
| [0041](0041-sync-wave-blocked-by-a-later-dependency.md) | A Service in an early sync wave whose address needs a later app blocks every wave | gitops | 2026-12-24 |
| [0042](0042-admission-policy-cluster-scoped.md) | A namespaceSelector does not keep an admission policy away from cluster-scoped objects | gitops | 2026-12-24 |
| [0043](0043-appproject-deny-entry-allows-the-rest.md) | In an AppProject, a destination like !x allows everything except x | gitops | 2026-12-24 |
| [0044](0044-ephemeral-containers-rbac-verb.md) | A check on `create pods/ephemeralcontainers` misses who can add an ephemeral container | scripts | 2026-12-24 |
| [0045](0045-dry-run-drops-gated-fields.md) | A server-side dry run silently drops a field behind a disabled feature gate | scripts | 2026-12-25 |
| [0046](0046-traefik-annotation-names-any-case.md) | Traefik reads its annotations' names in any case | gitops | 2026-12-25 |
| [0047](0047-deleted-claim-comes-back.md) | A StatefulSet recreates the claim you just deleted, with a new cloud disk | infra | 2026-12-26 |
| [0048](0048-argocd-leaves-token-secrets.md) | Argo CD leaves a ServiceAccount token Secret in the cluster when it leaves Git | gitops | 2026-12-27 |
| [0049](0049-hook-alone-does-not-sync.md) | A commit that only adds an Argo CD hook does not sync until the next real change | gitops | 2026-12-27 |
| [0050](0050-operators-lend-their-identity.md) | An operator lends its own identity to whoever can create its objects | secrets | 2026-12-27 |
| [0051](0051-first-certificate-after-bootstrap.md) | A bootstrap step that uses a platform URL fails on an empty cluster: the first certificate is not there yet | infra | 2026-12-27 |
| [0052](0052-gke-node-count-lags.md) | GKE's currentNodeCount is empty right after the cluster is created | infra | 2026-12-27 |
| [0053](0053-prometheus-flags-are-stale.md) | Prometheus' /status/flags keeps the retention it started with, not the one it applies | scripts | 2026-12-27 |
| [0054](0054-empty-resource-names-mean-all.md) | An RBAC rule with an empty list of names opens every object: the backup plugin's Role read all Secrets | secrets | 2026-12-28 |
| [0055](0055-headers-helper-has-no-env.md) | Claude Code runs the MCP headersHelper without make's ENV: it asked the wrong cluster for the token | scripts | 2026-12-28 |
| [0056](0056-app-out-of-git-leaves-resources.md) | Taking a platform app out of Git leaves its resources in the cluster | gitops | 2026-12-28 |
| [0057](0057-empty-variable-falls-back-to-the-real-home.md) | A test with an empty KRUZER_HOME ran on the real ~/.kruzer | scripts | 2026-12-28 |
| [0058](0058-wal-archiving-hangs-without-failing.md) | A database cut off from its backup bucket reports no failure: Barman hangs | scripts | 2026-12-28 |
| [0059](0059-can-i-all-namespaces-is-cluster-wide-only.md) | kubectl auth can-i --all-namespaces does not see what a RoleBinding grants | scripts | 2026-12-28 |
| [0060](0060-eso-webhook-not-ready-after-vm-stop.md) | make up failed after a VM stop: the External Secrets webhook did not answer yet | secrets | 2026-12-21 |
| [0061](0061-argocd-synced-with-extra-fields.md) | Argo CD says Synced while a live policy has rules Git does not | gitops | 2026-12-29 |
| [0062](0062-new-catalog-value-needs-make-up.md) | A new value in the secrets' catalog reaches the cluster only with make up | secrets | 2026-12-29 |
| [0063](0063-the-render-is-not-all-argocd-applies.md) | A check on the rendered manifests misses what Argo CD reads and the render does not | gitops | 2026-12-29 |
| [0064](0064-a-key-model-list-is-not-its-whole-limit.md) | A LiteLLM key limited to one model could still reach the provider's own API | secrets | 2026-12-29 |
| [0065](0065-an-http-rule-makes-hubble-keep-credentials.md) | An HTTP network rule makes Hubble keep the credentials of the requests | infra | 2026-12-29 |
