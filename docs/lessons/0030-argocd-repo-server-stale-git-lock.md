---
title: "Argo CD repo-server left with a stale git lock after the VM stopped"
date: 2026-12-09
area: gitops
tags: [argocd, repo-server, git, vm-restart]
---

# 0030. Argo CD repo-server left with a stale git lock after the VM stopped

## Symptom

After `multipass stop kruzer` and `make up`, one app (`local-path`) stayed with sync status `Unknown` while everything else was healthy, and `make verify` failed on "every Application Synced and Healthy". The app's condition: `ComparisonError … git checkout --force FETCH_HEAD failed exit status 128: fatal: Unable to create '<path to cached source>/.git/index.lock': File exists`.

## Root cause

The VM was stopped while the repo-server was running a `git checkout` in its cached clone. The process died and left `.git/index.lock` behind; every later checkout of that source refuses to run while the lock exists. The cache lives in the pod, so it survives the VM restart with the pod.

## Fix

`kubectl -n argocd rollout restart deploy/argocd-repo-server` (a new pod starts with an empty cache), then a hard refresh of the app (`argocd.argoproj.io/refresh=hard`). It changes no configuration.

## Prevention

None in code yet: stopping the VM cannot wait for in-flight git operations. `make verify` catches it (the app is not `Synced`). A cheap guard would be for `make up` to restart the repo-server after the VM boots, or to detect the `index.lock` condition and do it (proposed).

## References

- Lesson [0029](0029-vm-cpu-starved.md): the VM restart that left the lock.
