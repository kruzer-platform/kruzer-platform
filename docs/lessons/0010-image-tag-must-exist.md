---
title: "An image tag written by hand: ImagePullBackOff, and the old pod keeps serving"
date: 2026-12-09
area: gitops
tags: [images, ghcr, rollout, portal, argocd]
---

# 0010. An image tag written by hand: ImagePullBackOff, and the old pod keeps serving

## Symptom

After a deploy PR the portal showed an error that had already been fixed (`No API factory … core.storage`). Argo CD reported the app as synced; nothing looked broken at first sight.

## Root cause

The portal tag in `values.yaml` was completed by hand from a 7-character SHA: the image did not exist. The new pod stayed in `ImagePullBackOff`, and the rolling update kept the old pod, with the old image, serving traffic.

## Fix

Point the tag to a commit whose CI run published the image and confirm the manifest in GHCR. `make portal-bump` does both and refuses short or unknown SHAs.

## Prevention

`make portal-bump` (kruzer-platform PR #17). Not yet: a `make verify` check that the pods actually running use the pinned image (today it checks the Deployment spec) (proposed).

## References

- kruzer-platform [#16](https://github.com/kruzer-platform/kruzer-platform/pull/16), [#17](https://github.com/kruzer-platform/kruzer-platform/pull/17)
- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15
