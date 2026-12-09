---
title: "Helm renders large integers from values.yaml in scientific notation"
date: 2026-12-09
area: gitops
tags: [helm, values, argocd, applicationset, github-app]
---

# 0031. Helm renders large integers from values.yaml in scientific notation

## Symptom

The first service created from the portal (`hello`) got its repo and CI, but no Argo CD Application. The `services` ApplicationSet had `ErrorOccurred=True`: `scm provider: error fetching Github app secret: error getting creds for github-app-repo-creds: strconv.ParseInt: parsing "6.016921e+06": invalid syntax`.

## Root cause

Helm parses numbers in values files as `float64`. `github.app.id: 6016921` passed through `{{ ... | quote }}` renders as `"6.016921e+06"`, and the installation ID as `"1.8805528e+08"`. Argo CD (Go) cannot parse that as an integer. The portal had received the same values for weeks without failing, only because JavaScript's `Number("6.016921e+06")` is `6016921`. The server-side dry run before the PR did not catch it: it passed the values with `--set`, which keeps them as integers, unlike the real path through `values.yaml` and the root app.

## Fix

Cast before quoting: `{{ $.Values.github.app.id | int64 | quote }}` (in `apps/templates/argocd-github.yaml` and `apps/templates/backstage.yaml`).

## Prevention

`make lint` fails if any rendered manifest has a number in scientific notation (`scripts/lint.sh`), seen failing on the uncast template. Test renders must go through the same path as Argo CD (`scripts/render.sh`, from `values.yaml`), not `--set`.

## References

- `apps/templates/argocd-github.yaml`, `scripts/lint.sh`
- Lesson [0017](0017-see-a-check-fail-first.md): the new check was seen failing first.
