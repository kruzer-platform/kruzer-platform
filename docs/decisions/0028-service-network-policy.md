# 0028. Service namespaces get their network policy from the platform

- **Status**: Accepted
- **Date**: 2026-12-24
- **Current state**: [architecture](../architecture.md), "Network of the services"; `platform/services` (`network-policy.yaml`, `admission.yaml`, `project.yaml`) and `platform/agents` (the runtime's exception). Checked on `staging` with planted namespaces (GKE plan §17); applied there since T7, before the first service ran.

**Extended by [0029](0029-operators-identities.md)** (2026-12-27): two more admission rules, for what External Secrets and Prometheus would do with their own identity.

## Context

Services created from the template, and `kruzer-agent-runtime`, have no network policy. Any of their pods can reach every other namespace, the nodes and, on GKE, the metadata server. Any pod of the cluster can reach them. Found in the security review of T8, before the first service runs on `staging`. Only `agent-runs` is locked down today.

Network policies only add permissions: a pod may do whatever any policy that selects it allows. So a default policy is worth little if the service's repo can add another one.

## Options considered

- **In the template** (`deploy/base`). Existing repos do not get it, each repo has its own copy, and a service's own PR can change it.
- **One policy per namespace, created by the platform.** It needs something that reacts to each new namespace (a generator or a policy engine), and pods can start before it exists.
- **One cluster-wide Cilium policy that selects the service namespaces by label.** It covers every service, present and future, from its first pod.

## Decision

The third option. Juank decided on 2026-12-24 that the platform owns the policy and that services may reach DNS and the internet; the mechanism is Claude's proposal, approved by Juank's merge of the plan's amendment (D20).

- **The policy**: a `CiliumClusterwideNetworkPolicy` in `platform/services` selects every pod in a namespace with the label `kruzer.io/service`, **except `agent-runs`**, which has that label for its secrets and its own, stricter policy ([phase 2](../../specs/phase-2/plan.md)). Both directions are denied by default.
  - Ingress: only from Traefik's and Prometheus' pods, matched by namespace and pod labels.
  - Egress: cluster DNS, and public IPv4 addresses on TCP 443. Private, link-local (the metadata server) and carrier-grade NAT (the tailnet) ranges are excluded with `except`, never with a deny rule: in Cilium a deny beats every allow, exceptions included.
- **Service repos cannot get around it.** A policy alone does not stop that, so two controls go with it:
  - Each service's AppProject and `platform-components` refuse `NetworkPolicy`, every `cilium.io` kind and Gateway API's.
  - Admission (`ValidatingAdmissionPolicy` and Pod Security, both built into Kubernetes): a namespace that is not reserved for the platform must carry `kruzer.io/service` with its own name and Pod Security `restricted`. In those namespaces, Services are `ClusterIP` without `externalIPs`, and Ingresses use the class `traefik`. A service's repo only creates or changes objects in the namespace with its own name, and Argo CD never deletes a namespace. So no pod runs unselected, or with `hostNetwork` (the node's identity, which no pod policy covers), and nothing opens another way in.
- **A service cannot make itself public or take a platform host** (added on 2026-12-25, Juank's decision, GKE plan T7), also by admission: its Ingresses never name the public entrypoint (`webhooks`), every rule has the host `<namespace>.<domain>`, there is no `tls` section (Traefik would use its certificate for any host it names), and nothing in its namespace has an `external-dns.kubernetes.io` or `tailscale.com` annotation. The names of the platform's hosts are reserved, because a service's host is its name. No exceptions: the runtime's public webhook (phase 2, T14) will need one here.
- **Exceptions live in this repo**, next to what needs them, and are cluster-wide policies too: the namespace may not exist yet. The first is `kruzer-agent-runtime`: results from the sandboxes, and the Kubernetes API to launch their Jobs; since phase 2's T10a (2026-12-29) also LiteLLM, the portal (since 2026-12-30, only its MCP server) and its own database, and the results have their own port.

## Consequences

- A service's repo could still make Argo CD delete an object in another service's namespace: a hook or a forced replace with its name deletes first, and only then is the new one refused by admission. Closed the same day (GKE plan T5f, D21): each service has its own AppProject, limited to its namespace, and Argo CD refuses the sync before touching anything.
- Existing repos are covered with no change, and the template gains nothing to maintain.
- A service cannot call another service or a platform component (LiteLLM, the platform MCP, a database) without an exception here, reviewed by Juank. LiteLLM and the portal also need the caller in their own policy, in their chart (GKE plan T5h). The same for an external API on a port other than 443.
- Outbound 443 to any public host stays open: it does not stop a compromised service from sending its own data out. Limiting hosts per service (`toFQDNs`, as the sandboxes have) is possible later.
- The cluster's DNS-based endpoint on GKE is a public Google address on 443, which an address rule cannot tell apart. IAM protects it, not this policy: it answers 401 to a valid Kubernetes ServiceAccount token.
- It depends on Cilium, already the CNI of every environment ([ADR 0003](0003-cilium-cni.md)).
