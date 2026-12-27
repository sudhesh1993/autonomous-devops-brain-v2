# ADR 002: Safety controls come before automation

**Status:** Accepted, 2026-12-27

## Context
In version 1 the AI returned a shell command. A Lambda ran it with `shell=True`
when the model reported more than 90% confidence, after a check for words such
as "delete". Three problems:
- Alert text goes into the prompt, so anyone who can influence an alert can try
  to influence the command.
- A word list cannot catch every harmful command.
- A model's own confidence score is not a measured probability.

## Decision
- The model will choose from a fixed list of runbooks. It never writes commands.
- An SSM parameter sets the autonomy level: `observe`, `approve` or `auto`.
  Every environment starts at `observe`.
- Every role the brain uses carries one permissions boundary. It denies IAM
  changes, stopping audit logs, touching Terraform state, and changing the
  autonomy parameter.

## Consequences
- New fixes need a new reviewed runbook. That is slower, on purpose.
- A role made without the boundary would escape it, so later modules need a
  CI check that every brain role has one.
