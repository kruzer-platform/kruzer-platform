---
title: "A check on the rendered manifests misses what Argo CD reads and the render does not"
date: 2026-12-29
area: gitops
tags: [argocd, helm, lint, network-policy, risk-tier]
---

# 0063. A check on the rendered manifests misses what Argo CD reads and the render does not

## Symptom

The first version of the lint check "only `platform/agents` decides the network of the sandboxes" passed with a policy that opened them to the world. Its two reviews found several ways, all from medium tier files, which merge with no human approval. Found before the merge; nothing was deployed.

## Root cause

- `scripts/render.sh` read only `*.yaml` in a folder of manifests. Argo CD also applies `.yml`, `.json` and hidden files, reads `.argocd-source*.yaml` over a source, and deploys an Application found inside a component.
- Helm keeps one template per name, the last one it reads: any file in `apps/templates` could redefine a helper of `_helpers.tpl` (high tier) and change the source or the destination of every Application.

## Fix

`render.sh` stops at anything Argo CD would read and it would not, and at a `define` or `block` in `apps/` outside `_helpers.tpl`. The check compares the source, destination and values of the Applications it trusts, not only their names.

## Prevention

- Those stops in `render.sh`, and the check in `lint.sh`, each seen failing with a planted case.
- A check that trusts an object by its name must also check what defines it.
- Not covered: a template that renders something else in the cluster (`.Capabilities`, or a comparison with lint's fake domain). Only a check in the cluster sees it: for network policies, the admission rules `agent-runs-network-policies` and `cluster-network-policies` (`platform/agents`). A hidden object that replaces those rules is seen only by `make verify`: Kubernetes exempts them from admission.

## References

- [Phase 2 plan](../../specs/phase-2/plan.md) Q3, [ADR 0017](../decisions/0017-risk-based-pr-approval.md), lesson [0061](0061-argocd-synced-with-extra-fields.md)
