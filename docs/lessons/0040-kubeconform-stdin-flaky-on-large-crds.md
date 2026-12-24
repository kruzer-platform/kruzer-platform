---
title: "kubeconform: random YAML errors on stdin, and a file without .yaml is skipped"
date: 2026-12-23
area: scripts
tags: [kubeconform, lint, crd, flaky, stdin]
---

# 0040. kubeconform: random YAML errors on stdin, and a file without `.yaml` is skipped

## Symptom

In GKE T5, once `clusters/staging/values.yaml` existed, `make lint` failed almost every run with `CustomResourceDefinition applications.argoproj.io failed validation: error unmarshalling resource: error converting YAML to JSON: yaml: line 940: did not find expected key` (and the same for `clusterpushsecrets.external-secrets.io`). The CRDs were fine. On the same rendered file, three runs gave 2, 3 and 2 errors, on different CRDs and lines. `main`'s render hit it once too, but rarely.

## Root cause

kubeconform 0.8.0 reading from stdin splits large input into documents wrongly at random: it cuts inside a big CRD, so the YAML it parses is broken. `-n 1` (one worker) does not help. Rendering a second environment doubled the CRDs in the stream (about 145,000 lines), so the flake went from rare to almost certain. Read by path, the same file (`r2.yaml`) gave 395 resources and 0 parse errors on every run.

A second trap, found by `qa` right after the first fix: **kubeconform skips a file without a YAML extension, silently.** Lint's temp file was `kruzer-rendered.XXXXXX`, so passing it by path made kubeconform report `0 resource found` and exit 0: "rendered manifests validate" passed without checking anything.

## Fix

`scripts/lint.sh` writes the render to `rendered.yaml` in a private temporary folder and passes that path to kubeconform, never stdin. It fails when kubeconform's summary counts 0 resources.

## Prevention

- The comment over the kubeconform call in `scripts/lint.sh` says why it reads a `.yaml` path.
- Lint fails on "kubeconform checked no resource" (seen failing with the file renamed without `.yaml`), and a broken manifest still fails it (seen with an unknown field planted in an `ExternalSecret`).
- When a check's input changes from stdin to a file, look at what the tool reports it read, not only at its exit code.
- A check that fails on the same input at random is a bug in the check: run it 3–5 times on a saved input before blaming the input.

## References

- `scripts/lint.sh` (step 4, kubeconform)
