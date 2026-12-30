---
title: "An HTTP network rule makes Hubble keep the credentials of the requests"
date: 2026-12-29
area: infra
tags: [cilium, hubble, network-policy, tokens, helm]
---

# 0065. An HTTP network rule makes Hubble keep the credentials of the requests

## Symptom

After the first network policy with `rules.http` (the sandboxes' way to the portal's MCP server), `hubble observe` in Cilium's agent showed every request with its headers, the `Authorization` token included.

## Root cause

An HTTP rule sends the traffic through Cilium's proxy, which reads each request and reports it to Hubble. Hubble is on by default and hides nothing by default. A rule meant to close a path opened a copy of the token.

## Fix

`infra/gke/cilium-values.yaml`: `hubble.redact.enabled` with no list of headers, which hides the value of all of them, and `urlQuery`. Two more settings, found on the way:

- `rollOutCiliumPods: true`. The chart does not restart the agents when only their configuration changes: `make up` would have said it was done, and the agents would have kept the old one. With `maxUnavailable: 1`, because the default restarts two nodes at once and `staging` has two.
- `envoy.httpRetryCount: 0`. The proxy repeats a request that failed up to 3 times, `POST` included.

After it is applied, the tokens that went through are rotated.

## Prevention

- `make verify` looks at what Hubble keeps of a sandbox's requests, and fails if a header is not hidden. It was seen failing on `staging` before the change.
- Before adding `rules.http` to a policy: what the proxy sees, someone keeps. Hubble hides it, but `cilium-dbg monitor` still shows it live, and `debug.verbose: flow` would write it to the agent's log.

## References

- [Phase 2 plan](../../specs/phase-2/plan.md) §12 (T10a), D18
