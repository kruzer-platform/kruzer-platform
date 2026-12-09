# 0016. Decommissioning services: archive first, an admin deletes

- **Status**: Proposed (cleanup rule accepted 2026-12-09; the portal action and the portal's App split are for phase 4)
- **Date**: 2026-12-09
- **Current state**: [`docs/architecture.md`, "Principle: two interfaces, one platform (UI and MCP)"](../architecture.md#principle-two-interfaces-one-platform-ui-and-mcp)

## Context

Phase 1 creates service repos automatically (portal, MCP, `make verify-e2e`), and test services must be cleaned up. Deleting a repo is irreversible after GitHub's 90-day restore window, and the architecture already lists "deleting services" as a human-only action. Today the `kruzer-platform-app` GitHub App has **Administration: write** on every repo of the org (to create repos), which also lets it delete any of them, including the platform repos; its key lives in Backstage and Argo CD. A personal `gh` token with `delete_repo` for a test script would have the same reach.

## Options considered

- A personal `gh` token with `delete_repo`, used by the scripts
- An App installation token limited to the one repo being deleted, with guards
- A separate sandbox organization for end-to-end tests
- **Archive first (reversible), an admin deletes by hand; a decommission flow for admins later**

## Decision

- **Now (phase 1, accepted by Juank on 2026-12-09)**: scripts only take reversible steps: remove the `kruzer-service` topic (Argo CD prunes the service), archive the repo, delete its namespace and its catalog entry. The final deletion of repos and images is a manual task of an administrator. No script or personal token gets `delete_repo`.
- **Proposed for phase 4** (with Keycloak roles): a **"Decommission service"** action in the portal, admin role only and not exposed through the MCP, that does the steps above and records who did it; and **splitting the GitHub App**: a read-only App on every repo (catalog, TechDocs, Argo CD) and a separate one for creating repos, so the portal's everyday credential cannot delete repos.

## Update (2026-12-09, phase 2 spec)

The App split starts with the **agents**: phase 2 adds a separate `kruzer-agents` GitHub App (no `administration`, tokens narrowed per run), so agents never use `kruzer-platform-app`. Splitting the **portal's** App (read-only vs. repo creation) and the decommission action stay for phase 4.

## Consequences

Archived repos and their images accumulate until an admin deletes them. Nothing automated can destroy a repo by mistake. The App's current reach stays until phase 4, mitigated by GitHub's restore window.
