# 0033. TLS and DNS: cert-manager and external-dns on Cloudflare

- **Status**: Accepted
- **Date**: 2026-12-28 (decided on 2026-12-15, GKE plan D6 and §6; built in T4)
- **Current state**: [architecture](../architecture.md), "Decisions made"; `platform/cert-manager`, `platform/external-dns`

## Context

`local` uses nip.io over plain HTTP. `staging` has a real domain, and its UIs are on a private network ([0032](0032-uis-on-the-tailnet.md)), so Let's Encrypt cannot reach them to check who owns the name. The addresses change with every new cluster.

## Options considered

For DNS:

- The cloud provider's DNS: one more thing to move with the cloud.
- Records written by Terraform: it does not know the tailnet's address, which exists only once the platform runs. It was the plan's fallback.
- **Cloudflare, with external-dns writing the records from the cluster.**

For certificates:

- The provider's managed certificates: tied to its load balancer.
- HTTP-01: it needs the hosts to be public.
- **cert-manager with Let's Encrypt over DNS-01.**

## Decision

- **The domain and its DNS are on Cloudflare**, outside any cloud. An environment lives under its own subdomain (`staging.<domain>`).
- **external-dns publishes two records**: `*.<environment's domain>` with the tailnet address, and `hooks.` with the public one. It reads only the Services of the `traefik` namespace, so nothing else in the cluster can publish a name. It deletes the records it owns when their Service goes. They are DNS only: Cloudflare's proxy cannot reach a tailnet address.
- **One wildcard certificate per environment**, served by Traefik by default. No Ingress has a `tls` section. HTTP only redirects to HTTPS, and answers carry HSTS.
- **One Cloudflare token** for both, limited to editing the DNS of that zone. Like every secret, its source is the Mac ([0024](0024-secrets-source-on-the-mac-backend-per-environment.md)).
- `local` keeps nip.io without TLS. The contract's `tls` key tells the scripts which one it is ([0001](0001-two-layers-with-a-contract.md)).

## Consequences

- A new cluster publishes its own addresses and gets its own certificate: nobody edits DNS. Two clusters under the same name would fight over the records ([runbook](../operations/cloud-migration.md)).
- **The first certificate takes minutes on a new cluster.** A script that uses a platform URL has to wait for it (lesson [0051](../lessons/0051-first-certificate-after-bootstrap.md)).
- **The token can change the whole zone**, not only the environment's subdomain: Cloudflare limits it by zone. Only cert-manager and external-dns get it.
- The public DNS shows the tailnet address of the UIs. Without being on the tailnet, it leads nowhere.
- Let's Encrypt and Cloudflare are external services. Without Let's Encrypt, the current certificate works until it expires; without Cloudflare's API, the current records stay.
