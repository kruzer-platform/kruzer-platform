---
title: "Terraform prints the billing account ID in the budget's resource ID"
date: 2026-12-22
area: infra
tags: [terraform, gcp, billing, sensitive, redaction, budget]
---

# 0038. Terraform prints the billing account ID in the budget's resource ID

## Symptom

The billing account ID is personal data and must never be printed (plan §4). Terraform gets it as a `sensitive` variable, so `plan` shows `(sensitive value)` for the attribute. Yet the output of a second `make infra-up ENV=staging` held the ID four times, found by `grep -cFf ~/.kruzer/staging/billing-account` on the log.

## Root cause

`google_billing_budget`'s resource ID is `billingAccounts/<ID>/budgets/<uuid>`. Terraform prints resource IDs in its progress lines (`Refreshing state... [id=...]`, `Modifying... [id=...]`) and in the `id` attribute of a plan. `sensitive` marks a value, not a resource ID built from it.

## Fix

`infra/gke/terraform.sh` pipes the foundation module's Terraform output through `redact_billing`, which replaces the ID with `<billing-account>`. The filter (`perl`) reads the ID from the environment variable Terraform already gets (`TF_VAR_billing_account`), never from argv, which `ps` shows. `pipefail` keeps Terraform's exit code (seen with a failing command: exit 3 through the filter).

## Prevention

- `redact_billing` on every Terraform run of the foundation module (apply and destroy).
- T2's Verify line greps every `make infra-*` log for the ID (`grep -cFf <file>` = 0, the pattern read from the file). It was seen failing: 4 matches before the filter, 0 after.
- For any provider: `sensitive` does not cover resource IDs, import IDs or names built from the value. Before trusting it, grep a real run's output for the value.

## References

- `infra/gke/terraform.sh`
- Plan [§4 and §17](../../specs/gke-migration/plan.md)
