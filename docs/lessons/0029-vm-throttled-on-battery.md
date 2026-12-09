---
title: "On battery the VM is starved of CPU and RKE2 restarts in a loop"
date: 2026-12-09
area: local-env
tags: [multipass, rke2, etcd, macos, battery, cpu]
---

# 0029. On battery the VM is starved of CPU and RKE2 restarts in a loop

## Symptom

`kubectl` failed with `Unable to connect to the server: net/http: TLS handshake timeout`. Inside the VM the load average was 45-65 on 4 CPUs, CPU pressure ~97%, and Argo CD apps went `Unknown`; the portal pod ended up `Completed`. The RKE2 log showed `level=fatal msg="leaderelection lost for rke2"` and `failed to start controllers`, 12 restarts in 6 hours. Disk (22%) and memory were fine, there was no OOM, and the Mac itself was idle (load 6 on 12 cores).

## Root cause

The Mac was running on battery. The VM's process (`qemu-system-aarch64`) got only ~1.1 cores of its 4, so etcd answered too slowly, RKE2 lost its leader election and restarted, and every restart re-listed everything and overloaded the node again. With phase 1 (Backstage, Postgres, CloudNativePG) the cluster has no margin for that.

## Fix

Plug the Mac in, then `multipass stop kruzer && make up`. On AC power `qemu` got ~2.3 cores during the boot, RKE2 had no fatal errors, every app was `Synced`/`Healthy` within minutes and `make verify` passed.

## Prevention

Keep the Mac on power while the cluster runs (`docs/troubleshooting.md`). None in code yet: `make up` and `make verify` could warn when the Mac is on battery (`pmset -g batt`) — cheap, proposed. To tell it apart from other overloads: high load in the VM, an idle Mac, and `ps -Ao pcpu,comm -r` showing `qemu` well below the VM's CPU count.

## References

- [`docs/troubleshooting.md`](../troubleshooting.md), "The VM does not start or RKE2 does not answer"
- Capacity notes: [`docs/architecture.md`](../architecture.md#phase-0-learnings)
