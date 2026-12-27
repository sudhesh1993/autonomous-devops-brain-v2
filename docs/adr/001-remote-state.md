# ADR 001: Terraform state in S3 with S3 native locking

**Status:** Accepted, 2026-12-27

## Context
Version 1 stored state in S3 and used a DynamoDB table for locking. The bucket
and the table were created by hand, so nobody could rebuild them from code.
HashiCorp has since deprecated DynamoDB locking in the S3 backend.

## Decision
- A small `bootstrap` folder creates the bucket. Its own state stays local.
- `use_lockfile = true` puts the lock beside the state file in S3.
- Versioning is on and `prevent_destroy` is set.
- Encryption is SSE-S3, not a customer managed KMS key.

## Consequences
- One less resource to run and pay for.
- SSE-S3 has no key policy and no per use audit trail. That is acceptable for
  a dev project. For regulated data I would use a customer managed key, as in
  my PCI payments project.
- If the local bootstrap state is lost, the bucket can be imported again.
