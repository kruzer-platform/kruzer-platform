# 0011. The platform MCP lives in Backstage; one action for UI and MCP

- **Status**: Accepted
- **Date**: 2026-12-01
- **Current state**: [`docs/architecture.md`, "Where the MCPs live"](../architecture.md#where-the-mcps-live)

## Context

Agents need the platform as tools, and the UI must offer the same capabilities without two implementations drifting apart.

## Options considered

- A separate MCP service reading the catalog
- **Actions in a Backstage plugin, exposed by `plugin-mcp-actions-backend`**

## Decision

The v1 tools (`find_service`, `get_service_docs`, `get_deploy_status`, `list_templates`, `create_service`) are actions of `plugins/kruzer-backend` in `kruzer-portal`, exposed at `/api/mcp-actions/v1`. Authentication in v1: a static token from OpenBao read by Claude Code through a `headersHelper`; per-user identity (CIMD/OAuth) with Keycloak in phase 4.

## Consequences

No extra service or repo. Sensitive actions stay out of the MCP until the permission model exists.
