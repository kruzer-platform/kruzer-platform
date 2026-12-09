# 0007. GitHub organization kruzer-platform, public platform repos, rulesets

- **Status**: Accepted
- **Date**: 2026-12-01
- **Current state**: [`docs/architecture.md`, "Name"](../architecture.md#name)

## Context

Phase 0 lived in a personal account with private repos. A GitHub App cannot create repos in a personal account, and `main` protection on private repos needs a paid plan.

## Options considered

- Personal account, private repos
- **Organization (Free plan), public platform repos**
- Organization on the Team plan, private repos

## Decision

All Kruzer repos live in the `kruzer-platform` org. Platform repos are public with `main` protected by rulesets (PR + green CI, squash merge). Service repos are public by default, private allowed as a template parameter. No license for now (all rights reserved).

## Consequences

Everything pushed is visible at once, including PR branches: gitleaks in pre-commit and CI is the gate. The Team plan is the path if private repos ever need protection.
