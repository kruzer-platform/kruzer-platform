---
title: "Local environment: Docker Desktop's disk and network"
date: 2026-12-02
area: local-env
tags: [docker, multipass, disk, macos]
---

# 0028. Local environment: Docker Desktop's disk and network

## Symptom

Image builds failed with "no space left on device"; tests from containers could not reach the cluster.

## Root cause

The BuildKit cache grows with every multi-arch build inside Docker Desktop's own VM disk. Docker Desktop's VM and the Multipass VM are separate networks.

## Fix

`docker builder prune` (only the build cache; never other projects' images or volumes without asking). Anything that needs the cluster is tested in the cluster.

## Prevention

Keep Docker Desktop closed when not building (it also takes memory from the cluster, see docs/architecture.md, capacity). Not yet: a disk check before builds.

## References

- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T14-T15)
