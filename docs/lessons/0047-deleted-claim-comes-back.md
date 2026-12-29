---
title: "A StatefulSet recreates the claim you just deleted, with a new cloud disk"
date: 2026-12-26
area: infra
tags: [gke, storage, statefulset, terraform]
---

# 0047. A StatefulSet recreates the claim you just deleted, with a new cloud disk

## Symptom

`make down` has to delete the disks GKE made for the volumes, which Terraform does not know. Deleting every claim and the pods that use them is not enough: seconds later there is a new claim, a new volume and a new disk. Seen on kind while writing `release_cloud_resources`.

## Root cause

A deleted claim waits until no pod uses it. When its pod is deleted, the StatefulSet (or an operator) creates both again, and the scheduler places the new pod, which provisions a new volume.

## Fix

Cordon every node first. The new pod stays `Pending`, and with `volumeBindingMode: WaitForFirstConsumer` its claim gets no volume. Then wait on the **volumes**, not on the claims: a `Pending` claim without a disk is harmless. Argo CD's controller is stopped before, or it would bring the load balancers back.

## Prevention

- `release_cloud_resources` (`infra/gke/gke.sh`) cordons first and stops `make down` while a volume or a load balancer is left. It was seen failing on kind without the cordon.
- A StorageClass with `Immediate` binding would break it: keep `WaitForFirstConsumer`.

## References

- GKE migration plan §4 and §17 (T4, T7)
