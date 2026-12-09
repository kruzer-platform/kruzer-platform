---
title: "A check must be seen failing before it is trusted"
date: 2026-12-02
area: ci
tags: [verify, ci, testing, negative-checks]
---

# 0017. A check must be seen failing before it is trusted

## Symptom

Several checks were wrong in ways a green run does not show: the store isolation check passed for the wrong reason (0006), the Argo CD read-only check could never pass (0009), and actionlint failed on its first CI run because of an unsupported flag (`-no-color`).

## Root cause

Each check was written and then only run in the case it expected; nobody watched it fail for the right reason.

## Fix

Each one was fixed and re-run against a case that must fail and a case that must pass.

## Prevention

Habit: run every new check once against a known-bad input (as done for `make portal-bump`: a short and an unknown SHA must be refused) and read the tool's output, not just the exit code.

## References

- kruzer-platform [#8](https://github.com/kruzer-platform/kruzer-platform/pull/8), [#12](https://github.com/kruzer-platform/kruzer-platform/pull/12)
- kruzer-portal [#5](https://github.com/kruzer-platform/kruzer-portal/pull/5)
