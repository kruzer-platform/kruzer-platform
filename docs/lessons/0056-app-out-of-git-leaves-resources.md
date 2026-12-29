---
title: "Taking a platform app out of Git leaves its resources in the cluster"
date: 2026-12-28
area: gitops
tags: [argocd, finalizer, prune, app-of-apps, testing]
---

# 0056. Taking a platform app out of Git leaves its resources in the cluster

## Symptom

A test branch turned a component on in `staging`. When the cluster went back to `main`, Argo CD removed the Application and everything looked clean: every app `Synced` and `Healthy`. Its resources were still there and still working, among them an admission policy planted to see a check fail. It happened twice (GKE plan T7, first and fourth PRs): `services` left its cluster-wide policies, and `agents` the `agent-runs` namespace and its cluster-wide objects.

## Root cause

The platform's Applications have no `resources-finalizer.argocd.argoproj.io`. Pruning the Application from the root app deletes only the `Application` object, not what it had created. Nothing owns those objects any more, so no app shows them. Without the finalizer, a mistake in Git cannot delete a database either, so adding it everywhere is not the fix.

## Fix

Both times they were deleted by hand, found by Argo CD's tracking annotation.

## Prevention

No automatic check yet: `make verify` would have to read every kind in the cluster, which takes over a minute. When a component is turned off, or `staging` leaves a test branch that had turned one on, list what is left (names only; it is clean when it prints nothing, no `unreadable` line included) and look at it before deleting it:

```sh
app=<name>
kubectl api-resources --verbs=list -o name | while read -r kind; do
  objects="$(kubectl get "$kind" -A -o json 2>/dev/null)" || { echo "unreadable: $kind"; continue; }
  jq -r --arg a "$app:" '.items[]
    | select((.metadata.annotations["argocd.argoproj.io/tracking-id"] // "") | startswith($a))
    | [.kind, .metadata.namespace // "-", .metadata.name] | @tsv' <<<"$objects"
done | sort -u
```

A namespace that Argo CD made with `CreateNamespace` may not have the annotation: look for it by name.

## References

- GKE migration plan §17 (T7, first and fourth PRs), lesson [0048](0048-argocd-leaves-token-secrets.md)
