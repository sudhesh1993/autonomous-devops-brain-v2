# ADR 004: The agent picks from a list and has read-only access

**Status:** Accepted, 2027-01-02

## Context
Version 1 sent the alert to one model, got back a shell command, and ran it. The
model name was fixed in code, and it stopped working when AWS retired the model.

## Decision
- A LangChain agent calls two evidence tools, then fills in one form.
- The tools take no arguments. Each is fixed to the incident's own resource.
- The form allows only listed runbooks or `escalate`. Code then checks that the
  runbook belongs to the rule that fired, and escalates if it does not.
- The role can read evidence and save its diagnosis. It cannot change resources.
- The model is a Terraform variable. IAM allows only that one model.
- We use the India inference profile, so requests stay in AWS Regions in India.
- `evals/` holds known cases. Run them before changing the model or the prompt.

## Consequences
- Prompt injection can still mislead a diagnosis. It cannot cause an action or
  make the agent read another resource.
- LangChain adds a 46 MB layer, close to the 50 MB upload limit, and a slower cold
  start. For two tools, plain boto3 would also work. LangChain earns its place
  through validated output with retries, and easy model and tool changes.
- The agent forces a tool call on each turn. Claude Haiku 5.5 accepts that, but
  some newer models do not, so changing the model means running the evals first.
- Confidence is the model's own opinion. Module 4 must not trust it alone.
