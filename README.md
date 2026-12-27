# Autonomous DevOps Brain, version 2

Detects infrastructure drift and Kubernetes alerts on AWS, asks an AI model for
the likely cause, and applies a fix only when a fixed set of safety rules allows it.

This is a rebuild of [version 1](https://github.com/sudhesh1993/autonomous-devops-brain).
Version 1 proved the event pipeline. Version 2 fixes what was unsafe or unfinished.

## Progress

A module is ticked only once it has run in AWS.

- [x] 1. Foundation: remote state, autonomy switch, permissions boundary, CI checks
- [ ] 2. Detection: AWS Config and CloudWatch alarms, EventBridge, SQS, Lambda, DynamoDB, Slack
- [ ] 3. AI agent: Python, LangChain and Amazon Bedrock find the likely cause and pick a fix
- [ ] 4. Decision engine: 90% confidence rule, allow list, risk rules, Slack approval
- [ ] 5. Remediation: SSM runbooks and Terraform pull requests, verify and roll back
- [ ] 6. Kubernetes: EKS, Prometheus, Alertmanager, Argo CD, pod and rollout fixes
- [ ] 7. Audit trail in DynamoDB and S3, Grafana dashboard
- [ ] 8. Delivery: GitHub Actions deploys, scheduled Terraform drift check to Slack
- [ ] 9. SageMaker: second confidence score from past incidents
- [ ] 10. Failure testing and demo

## Module 1: run it

```bash
export AWS_PROFILE=pci
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

cd bootstrap
sed "s/<ACCOUNT_ID>/$ACCOUNT_ID/" terraform.tfvars.example > terraform.tfvars
terraform init && terraform plan -out tfplan
terraform apply tfplan

cd ../envs/dev
sed "s/<ACCOUNT_ID>/$ACCOUNT_ID/" terraform.tfvars.example > terraform.tfvars
sed "s/<ACCOUNT_ID>/$ACCOUNT_ID/" backend.hcl.example > backend.hcl
terraform init -backend-config=backend.hcl
terraform plan -out tfplan
terraform apply tfplan
```

Never destroy `bootstrap`: it holds the state for everything else.

## Decisions

- [001: Remote state](docs/adr/001-remote-state.md)
- [002: Safety before autonomy](docs/adr/002-safety-before-autonomy.md)
