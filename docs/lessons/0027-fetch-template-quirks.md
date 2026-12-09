---
title: "fetch:template: conditional files and the test mock"
date: 2026-12-02
area: templates
tags: [backstage, scaffolder, templates, testing]
---

# 0027. fetch:template: conditional files and the test mock

## Symptom

In the template test, the rendered skeleton ended up mixed into the output directory, and the files of an optional feature (the `/mcp` endpoint) had to be left out when it was off.

## Root cause

`fetch:template` skips a file or directory whose rendered name is empty, which is how optional files are written (`${{ "mcpserver" if values.withMcp }}`). And the mock context of `@backstage/plugin-scaffolder-node-test-utils` returns the workspace itself from `createTemporaryDirectory`, so the skeleton was staged inside the output.

## Fix

Optional files and directories use names that render empty when off; the test overrides `ctx.createTemporaryDirectory` with a real temporary directory.

## Prevention

The template test in CI renders both variants with the real action and runs the generated project's own `make verify`, image build and manifest checks.

## References

- kruzer-portal [#5](https://github.com/kruzer-platform/kruzer-portal/pull/5)
- kruzer-portal packages/template-tests
