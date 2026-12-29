# 0032. Exposure: the UIs on the tailnet, only webhooks public

- **Status**: Accepted
- **Date**: 2026-12-28 (decided on 2026-12-15, GKE plan D5; built in T4 and T7)
- **Applies**: [0002](0002-upstream-traefik.md) (one Traefik) to an environment with a public IP
- **Current state**: [architecture](../architecture.md), "Decisions made"; [Operations](../operations.md#staging-the-tailnet-and-the-public-hook-host)

## Context

On the Mac, nothing was reachable from outside. On GKE the platform needs a way in for Juank's browser and Claude Code, and another for GitHub's webhooks. Prometheus and Alertmanager have no login, and Argo CD's admin can deploy anything.

GitHub's sign-in callback does not need to be public: GitHub redirects the browser, and never calls it itself.

## Options considered

- Everything public behind each UI's login, with oauth2-proxy for the ones without: Argo CD's login would face the internet.
- Google's IAP: it needs Google's own load balancer instead of Traefik.
- WireGuard run by us: a public UDP port, and keys to manage.
- **Tailscale for the UIs, and one public host for webhooks.**

## Decision

- **Every UI, and the portal's MCP, answer only on the tailnet.** Tailscale's operator gives the Service `traefik/traefik-tailnet` an address there. Each UI keeps its own login.
- **The only public host is `hooks.<domain>`**: the cloud's load balancer on a reserved IP, port 443, from GitHub's webhook ranges only. It reaches Traefik's `webhooks` entrypoint.
- **An Ingress is on the tailnet unless it names `webhooks`.** A UI's host sent to the public IP gets a 404. A service cannot make itself public: admission refuses it ([0028](0028-service-network-policy.md)).
- **The tailnet's access rules** let only its admins reach the cluster's proxies. They are set by hand in Tailscale's console (Operations has them).
- **Tailscale's control plane is a SaaS**: an accepted exception to "self-hosted first". It is free for this use, and the alternatives cost security. Headscale would be the self-hosted way.

`make verify` checks the public side: the only public Service and forwarding rule, the port, the source ranges against the ones GitHub publishes, and the 404.

## Consequences

- Whoever is not on the tailnet does not see a login page. A new person or device has to join it first.
- **If Tailscale is down, so are the UIs**; the platform keeps running. The way in is then `kubectl port-forward`, through the cluster's DNS endpoint.
- GitHub's servers cannot call anything but the webhook host. Nothing answers there yet: the runtime's Ingress comes with phase 2's T14.
- When GitHub changes its ranges, `make verify` fails until they are updated in Git.
- After `make down`, the operator's device stays in the tailnet and is removed by hand.
- The tailnet Service belongs to the `tailscale` app, not to Traefik's: in Traefik's it would block the first sync waves (lesson [0041](../lessons/0041-sync-wave-blocked-by-a-later-dependency.md)).
