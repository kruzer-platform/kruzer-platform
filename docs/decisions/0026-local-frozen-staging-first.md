# 0026. `local` frozen during the GKE migration: staging-first

- **Status**: Accepted
- **Date**: 2026-12-23
- **Amends**: [0022](0022-environments-local-staging-prod.md) (`local` stays, but frozen while the migration runs) and the GKE migration spec's criterion 6 ("`local` keeps working on OpenBao").
- **Current state**: [`docs/architecture.md`, "Environments"](../architecture.md#environments); [GKE migration spec](../../specs/gke-migration/spec.md) (amendment of 2026-12-23)

## Context

The GKE migration kept `local` working at every step: the spec's criterion 6 and the plan's "the Mac stays a valid, optional target". In T5 and T5b that cost real time:

- T5 had a full OpenBao side to build: moving to flat keys, deleting the old paths, a loader and its checks.
- Most of T5b's review findings were in its OpenBao part, which `staging` does not have (GKE plan §17: the fake revoke, the role list, the auth mounts, glob roles).
- Every in-cluster test meant pointing `local` at the branch, running `make up`, testing and reverting.

Meanwhile `local` is not a usable dev environment. ADR 0022 records that the VM cannot hold the platform, and that `staging` is the main dev environment until `local` gets a lightweight profile.

## Options considered

- **Keep `local` at parity**, as the spec said. Every task pays for two backends and two clusters.
- **Freeze `local`**: keep what works, add nothing new to it, and record what it misses.
- **Drop `local`**: remove `clusters/local/`, OpenBao and `infra/rke2-local/`. That closes the door to a lightweight local profile, which ADR 0022 expects.

## Decision

Freeze `local`, Juank's decision of 2026-12-23.

- **What works on `local` at `main` 9c8afe4 stays working.** A change must not break `make up ENV=local` or `make verify ENV=local`. Lint and render cover `local` as before.
- **New work is designed and checked on `staging` only.** It reaches `local` only when it costs nothing extra: backend-neutral manifests, or checks that need no OpenBao-specific code.
- **What `local` misses goes on the "Local debt" list** in `specs/gke-migration/tasks.md`, so it is paid when `local` gets its lightweight profile, or dropped then.
- **A task's Verify lines name `staging`.** `local` checks are needed only where the task changes something `local` runs. Tasks written before this ADR (T4, T6) keep their `local` lines only where they check that `local` is not broken; a line that would need new `local`-only work is dropped when the task starts, and recorded on the debt list.
- **It lasts until `local` gets its lightweight profile** (ADR 0022). The migration's close (T12) does not thaw it; the retro reviews it. **Reviewed on 2026-12-28 (T12): it stays frozen**, Juank's decision, until that profile exists. Juank deleted its VM the same day (`make down ENV=local`): where this ADR says "woken", read "created again".
- **`local` is stopped** (`make sleep ENV=local`, Juank's decision of 2026-12-24), so nothing runs there with real keys while it misses fixes. Before it is woken, every security fix since the freeze is applied and checked there: `make up ENV=local`, then `make verify ENV=local`. Security fixes are on the debt list only for that reason, never left out.

## Consequences

- Tasks get smaller: one backend, one cluster.
- `local` falls behind `staging`. The debt list says exactly how far.
- Until `local` is revived, nothing is checked on both backends. Where a check exists only for OpenBao (T5b's), `staging` needs its own before it counts there.
