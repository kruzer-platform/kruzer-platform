---
title: "GKE's currentNodeCount is empty right after the cluster is created"
date: 2026-12-27
area: infra
tags: [gke, bootstrap, race, rebuild]
---

# 0052. GKE's currentNodeCount is empty right after the cluster is created

## Symptom

`make up ENV=staging` from nothing stopped after Terraform with `kruzer-staging is asleep (0 nodes): run make wake`. Both nodes existed and were `RUNNING`. The same command had passed that step on another new cluster a few hours before.

## Root cause

`infra/gke/up.sh` read `currentNodeCount` from `gcloud container clusters describe` to know whether the cluster sleeps. GKE fills that field late: it was still empty after the node pools were created, and said 2 less than a minute later. The script took the empty answer as 0 (`${nodes_now:-0}`).

## Fix

`nodes_wanted` (`infra/gke/gke.sh`) adds the `targetSize` of the pools' instance groups: what `make sleep` changes, known as soon as a pool exists, and the same while a Spot node is being replaced. An empty or failed answer stops the script with its own message.

The same mistake was in two waits of `make up`, found in review and fixed with it: a failed `kubectl` counted as "no ExternalSecret pending" (`bootstrap/bootstrap.sh`), and an unread commit as "the root app is up to date" (`scripts/wait-apps.sh`).

## Prevention

- The check that the answer is a number, in `nodes_wanted`.
- Do not give a default to a value read from an API (`${x:-0}`): "no answer" and "zero" need different messages.
- A race can pass once. One good rebuild does not prove the next one.

## References

- GKE migration plan §17 (T7, sixth PR), lesson 0051
