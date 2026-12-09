---
title: "The VM IP changes when it is recreated"
date: 2026-12-01
area: infra
tags: [multipass, nip.io, ip, oauth]
---

# 0012. The VM IP changes when it is recreated

## Symptom

After `make down` + `make up` the VM came back as `.6` instead of `.5`: every URL changed.

## Root cause

Multipass assigns the IP by DHCP when the VM is created.

## Fix

Nothing hardcodes the IP: hostnames are `<name>.<IP>.nip.io`, built from the infra contract (`~/.kruzer/local/cluster.yaml`). The only external place that keeps it is the OAuth App's callback (see 0019); `make up` prints the URL to update.

## Prevention

Portability lint (no IP or domain in the platform layer) and the acceptance run from scratch, which got a new IP and adjusted on its own.

## References

- [`specs/phase-0/plan.md`](../../specs/phase-0/plan.md) §14
- [`docs/troubleshooting.md`](../troubleshooting.md)
