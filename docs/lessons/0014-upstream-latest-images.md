---
title: "Upstream charts can bring floating images (busybox:latest)"
date: 2026-12-01
area: ci
tags: [helm, images, pinning, lint]
---

# 0014. Upstream charts can bring floating images (busybox:latest)

## Symptom

local-path-provisioner created its helper pods with `busybox:latest`, against the pinned-versions rule, and it was not visible in our values.

## Root cause

The image was inside a ConfigMap of the chart (a pod template as text), not in a field the usual image checks look at.

## Fix

Pin it through the chart values.

## Prevention

`make lint` renders every chart and checks every image it finds, including those embedded in ConfigMaps.

## References

- [`specs/phase-0/plan.md`](../../specs/phase-0/plan.md) §14
- [`scripts/lint.sh`](../../scripts/lint.sh)
