---
title: "The Mac slept during make up, and interrupting the bootstrap made it worse"
date: 2026-12-09
area: local-env
tags: [macos, sleep, multipass, openbao, bootstrap, make-up]
---

# 0033. The Mac slept during make up, and interrupting the bootstrap made it worse

## Symptom

`make up` from scratch was still running after 42 minutes (phase 0 took ~9). The VM reported only 7 minutes of uptime although it had booted 40 minutes earlier, `openbao-0` was in `ImagePullBackOff` (`failed to pull and unpack image "quay.io/openbao/openbao:2.7.3": failed to copy: read …`), and `make up` waited in `openbao-init.sh`. After the OpenBao pod was recreated, `make up` failed: `Get "http://127.0.0.1:8200/v1/sys/internal/ui/mounts/secret": dial tcp 127.0.0.1:8200: connect: connection refused`.

## Root cause

The Mac went to sleep while nobody was at it: the VM was paused (its uptime does not count that time), the image download was cut, and the kubelet backed off before retrying. Then Claude deleted the OpenBao pod to force a retry without checking the latest events: the pull had just finished and `openbao-init.sh` was initializing and seeding OpenBao, so the deletion interrupted it.

## Fix

Run `make up` again: it is idempotent. The init keys were already saved in `~/.kruzer/local/openbao-init.json`, so it unsealed OpenBao, seeded the missing values and finished in 5 minutes. `make verify` passed.

## Prevention

- Long runs (`make up` from scratch, `make verify-e2e`) go under `caffeinate -i` so the Mac does not sleep (`docs/operations.md`).
- Never delete a pod that a running script is waiting for: read its latest events first (`kubectl get events --sort-by=.lastTimestamp`). If the bootstrap is stuck, stop `make up`, fix the cause, and run `make up` again.
- Not yet: `make up` could run itself under `caffeinate` on macOS (cheap, proposed).

## References

- [`specs/phase-1/plan.md`](../../specs/phase-1/plan.md) §15 (T24)
- Lesson [0029](0029-vm-cpu-starved.md): other ways the host starves the VM.
