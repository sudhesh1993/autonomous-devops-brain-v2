# ADR 003: A queue, a stable key and conditional writes

**Status:** Accepted, 2026-12-27

## Context
In version 1 EventBridge called Lambda directly. Every event got a random ID, so
a repeated event created a second incident. The step that resolved an incident
scanned the table for status `DETECTED`, and missed it once the AI step had
changed the status.

## Decision
- SQS sits between EventBridge and Lambda. Five failures send a message to a
  dead letter queue, which raises an alarm by email.
- The key is `source#rule#resource`, so one problem is always one item.
- Every status change is a DynamoDB conditional write that also compares event
  times. Duplicates and old events are refused.
- An incident can be resolved from any open status.
- The Slack message is recorded as sent. If Slack fails, the retry sends it.

## Consequences
- A crash between sending to Slack and recording it can repeat a message. I
  prefer a repeated alert to a missing one.
- The table holds the latest incident for each problem. Full history comes with
  the audit trail in Module 7.
- An account can have only one AWS Config recorder per region. Another project
  in this account has to share this one.
