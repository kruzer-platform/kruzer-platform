---
title: "A Service in an early sync wave whose address needs a later app blocks every wave"
date: 2026-12-24
area: argocd
tags: [argocd, sync-waves, traefik, tailscale, loadbalancer, health]
---

# 0041. A Service in an early sync wave whose address needs a later app blocks every wave

## Symptom

Plan §6 put Traefik's main Service on the tailnet (`type: LoadBalancer`, `loadBalancerClass: tailscale`). Traefik and Argo CD are in sync wave -3; the Tailscale operator, which gives that Service its address, needs its OAuth client from an ExternalSecret, so it can only run after ESO (wave -1) and the stores (wave 0). Found while designing GKE T4, before it was deployed: the root app would have stopped at wave -3 forever.

## Root cause

The app of apps waits for every Application of a wave to be `Healthy` before the next wave (the `argoproj.io_Application` health rule in `platform/argocd/values.yaml`). Argo CD reports a `LoadBalancer` Service `Progressing` until `status.loadBalancer.ingress` has an entry, and an Ingress `Progressing` until it has an address, which Traefik copies from its published Service. So a Service whose address comes from a later wave keeps its own app, and every Ingress in an early app (Argo CD's), `Progressing`: a deadlock.

## Fix

Traefik's own Service is the one whose address comes from the cloud alone: the GCP load balancer on the reserved IP (`webhooks` only). The tailnet Service, which selects the same Traefik pods, lives in the `tailscale` app (`platform/tailscale/resources/templates/traefik-tailnet.yaml`), in the same wave as the operator that serves it. Ingress status shows the public IP; DNS does not use it (external-dns reads only the two Services' annotations).

## Prevention

- Before putting a resource in an app, check what makes it `Healthy` and which wave provides that. Anything whose address, certificate or readiness depends on another component goes in that component's wave or later.
- `make up ENV=staging` from an empty cluster (T7) is the end-to-end check: it times out if the waves stop.
