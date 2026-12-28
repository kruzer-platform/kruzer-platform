---
title: "Prometheus' /status/flags keeps the retention it started with, not the one it applies"
date: 2026-12-27
area: observability
tags: [prometheus, prometheus-operator, retention, verify, testing]
---

# 0053. Prometheus' /status/flags keeps the retention it started with, not the one it applies

## Symptom

With `retention: 7d` and `retentionSize: 8GB` removed from Git, `make verify` still said "Prometheus runs the retention in Git (7d, 8GB)". Prometheus was already keeping 10 days with no size limit.

## Root cause

The Prometheus operator now writes the retention in Prometheus' configuration file, which is reloaded without a restart (`TSDB retention updated` in its log). `/api/v1/status/flags`, which the check read, kept the values of the start.

The check had been "seen failing" by changing the value it expected, not what Prometheus runs. That proves the comparison, not that the check reads the truth.

## Fix

`prom_retention` (`scripts/verify.sh`) reads `prometheus_tsdb_retention_limit_seconds` and `prometheus_tsdb_retention_limit_bytes`, the limits Prometheus applies. Seen failing on `staging` with the override removed through Git, while the flags still said `1w`.

## Prevention

- See a check fail by breaking what it watches (skill `see-check-fail`), not by editing the check's expected value.
- For a setting that can be reloaded, read a metric or the running state, not the start flags.

## References

- GKE migration plan §8 and §17 (T7, sixth PR), lesson 0017
