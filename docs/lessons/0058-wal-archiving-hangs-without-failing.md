---
title: "A database cut off from its backup bucket reports no failure: Barman hangs"
date: 2026-12-28
area: scripts
tags: [postgres, cloudnative-pg, barman, wal, backups, verify]
---

# 0058. A database cut off from its backup bucket reports no failure: Barman hangs

## Symptom

`make verify` said that `litellm-db` was sending its WAL to the bucket, while a planted network policy kept it from reaching the bucket at all.

## Root cause

The check read Postgres' counters (`pg_stat_archiver`): no failure after the last success. With its packets dropped, the archive command neither ends nor fails. It hangs, so `failed_count` does not move for a long time, and the last success stays the last event. Meanwhile the WAL piles up on the volume.

## Fix

`bk_archived` (`scripts/verify.sh`) tries it: it writes an empty record, closes the segment (`pg_switch_wal()`) and waits up to 60 s for Postgres to count **that** segment as archived. Seen failing on the same fault.

## Prevention

- The check above, for every database with a backup.
- For anything that sends data out, check that something new arrived, not that no error was counted: a hang is not an error.

## References

- GKE migration plan §17 (T9), [ADR 0030](../decisions/0030-postgres-backups.md), lesson [0053](0053-prometheus-flags-are-stale.md) (another check that read the wrong thing)
