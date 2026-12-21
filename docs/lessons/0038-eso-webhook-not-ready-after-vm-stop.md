---
title: "make up failed after a VM stop: the External Secrets webhook did not answer yet"
date: 2026-12-21
area: secrets
tags: [external-secrets, webhook, openbao, unseal, vm-restart]
---

# 0038. make up failed after a VM stop: the External Secrets webhook did not answer yet

## Symptom

After the VM had been stopped, `make up` unsealed OpenBao and then ended with an error at "Resyncing ExternalSecrets after the unseal": `failed calling webhook "validate.externalsecret.external-secrets.io" … context deadline exceeded`. A second `make up` passed.

## Root cause

The forced resync (lesson 0005) annotates every `ExternalSecret`, and each write goes through External Secrets' validating webhook (`failurePolicy: Fail`). The script only checked that the `ClusterSecretStore` was Ready. Just after a restart that status, like a Deployment's, can be the one saved before the stop, so it does not prove that the webhook answers.

## Fix

`scripts/openbao-init.sh` retries the annotation itself for up to 3 minutes. If it still fails, it warns and goes on: External Secrets resyncs on its own later, and `make up` still waits for every `ExternalSecret`.

## Prevention

- The retry in `resync_external_secrets` (`scripts/openbao-init.sh`).
- After a restart, retry the real operation instead of trusting a saved Ready status.

## References

- Lesson [0005](0005-eso-backoff-after-seal.md)
