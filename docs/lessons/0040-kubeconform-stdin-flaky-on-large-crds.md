---
title: "kubeconform reports YAML errors at random in large CRDs read from stdin"
date: 2026-12-23
area: lint
tags: [kubeconform, lint, crd, flaky, stdin]
---

# 0040. kubeconform reports YAML errors at random in large CRDs read from stdin

## Symptom

In GKE T5, once `clusters/staging/values.yaml` existed, `make lint` failed almost every run with `CustomResourceDefinition applications.argoproj.io failed validation: error unmarshalling resource: error converting YAML to JSON: yaml: line 940: did not find expected key` (and the same for `clusterpushsecrets.external-secrets.io`). The CRDs were fine. On the same rendered file, three runs gave 2, 3 and 2 errors, on different CRDs and lines. `main`'s render hit it once too, but rarely.

## Root cause

kubeconform 0.8.0 reading from stdin splits large input into documents wrongly at random: it cuts inside a big CRD, so the YAML it parses is broken. `-n 1` (one worker) does not help. Rendering a second environment doubled the CRDs in the stream (about 145,000 lines), so the flake went from rare to almost certain. Read by path, the same file gave 0 errors in 5 runs.

## Fix

`scripts/lint.sh` passes the rendered file to kubeconform as a path argument (`kubeconform … "$rendered"`), never on stdin.

## Prevention

- The comment over the kubeconform call in `scripts/lint.sh` says why it reads a path.
- A check that fails on the same input at random is a bug in the check: run it 3–5 times on a saved input before blaming the input.

## References

- `scripts/lint.sh` (step 4, kubeconform)
