---
title: "With 4 vCPUs the VM is CPU-starved and RKE2 restarts in a loop"
date: 2026-12-09
area: local-env
tags: [multipass, qemu, rke2, etcd, capacity, cpu, battery]
---

# 0029. With 4 vCPUs the VM is CPU-starved and RKE2 restarts in a loop

## Symptom

`kubectl` failed with `Unable to connect to the server: net/http: TLS handshake timeout`. Inside the VM the load average was 30-65 on 4 CPUs and CPU pressure (`/proc/pressure/cpu`) 83-97%; Argo CD apps went `Unknown`, the portal pod ended up `Completed`, CloudNativePG in `CrashLoopBackOff`, and controllers had 100+ restarts. The RKE2 log showed `level=fatal msg="leaderelection lost for rke2"` (and `rke2-etcd`), several times an hour. Disk, memory and I/O were fine, there was no OOM, the API received only ~10 requests/s, and the Mac had 8-9 idle cores.

## Root cause

The VM had 4 vCPUs, and `qemu` delivered only ~1.8 host cores to them (each vCPU thread at ~48%, blocked inside qemu, not waiting for a free core). With phase 1 (Backstage, Postgres, CloudNativePG, Argo CD, Prometheus) the cluster ran with no margin: any spike (a portal rollout, a restart) slowed etcd down, RKE2 lost its leader election and restarted, and each restart's resync overloaded it again. On battery qemu got even less (~1.1 cores), which is why it first looked like a battery problem — a first version of this lesson said so, and was wrong: it happened again on AC power.

## Fix

6 vCPUs (`clusters/local/infra.yaml`; on an existing VM: `multipass stop kruzer && multipass set local.kruzer.cpus=6 && make up`). Measured after the change: CPU pressure 3-8% (was 83-95%), load ~4, `kube-apiserver` 165m (was 850m+), no RKE2 restarts, every app `Synced`/`Healthy`.

## Prevention

`clusters/local/infra.yaml` sets 6 vCPUs. To recognise it: high load and CPU pressure in the VM while the Mac is idle, and `ps -M -p $(pgrep -f qemu-system)` showing the vCPU threads well below 100%. Phase 2 adds load (LiteLLM, agent pods): measure CPU pressure, not only memory, in the capacity check before phase 2 (`docs/architecture.md`, capacity). Not yet: a `make verify` check that warns when the VM's CPU pressure stays high (proposed). Running on battery still makes it worse: keep the Mac plugged in while the cluster runs.

Phase 2 brought the loop back with 6 vCPUs (LiteLLM; phase 2 plan §12, T8). Mitigation on the Mac, until the cluster moves to a host with dedicated cores: leader-election leases 4x the defaults for the control plane, Cilium's operator and CloudNativePG; RKE2's unused snapshot-controller disabled; scraping every 60 s ([`infra/rke2-local/rke2-tuning.yaml`](../../infra/rke2-local/rke2-tuning.yaml), [`rke2-cilium-config.yaml`](../../infra/rke2-local/rke2-cilium-config.yaml), `clusters/local/overrides/`). `make up` syncs those files into an existing VM. It makes restarts rarer; it does not make the VM faster.

## References

- [`docs/troubleshooting.md`](../troubleshooting.md), "The VM does not start or RKE2 does not answer"
- Capacity notes: [`docs/architecture.md`](../architecture.md#phase-0-learnings)
