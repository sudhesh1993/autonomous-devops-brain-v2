# Safety controls that exist before any automation does:
#   1. A switch that says how much the brain may do on its own.
#   2. A permissions boundary: the most any brain role can ever be allowed.

terraform {
  required_version = ">= 1.11.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

locals {
  autonomy_parameter_name = "/adb/${var.environment}/autonomy-mode"
  parameter_arn_prefix    = "arn:aws:ssm:${var.region}:${var.account_id}:parameter"
}

# observe = diagnose and report only
# approve = act only after a person approves
# auto    = act alone, on allow listed low risk runbooks only
resource "aws_ssm_parameter" "autonomy_mode" {
  #checkov:skip=CKV2_AWS_34:Not a secret; operators should be able to read it at a glance
  name            = local.autonomy_parameter_name
  description     = "How much the brain may do on its own: observe, approve or auto"
  type            = "String"
  value           = var.autonomy_mode
  allowed_pattern = "^(observe|approve|auto)$"
}

data "aws_iam_policy_document" "boundary" {
  #checkov:skip=CKV_AWS_111:A boundary is a ceiling, not a grant; each role policy names exact resources
  #checkov:skip=CKV_AWS_356:Same reason as above
  #checkov:skip=CKV_AWS_109:Same reason as above
  #checkov:skip=CKV_AWS_108:Same reason as above

  # The ceiling. A role still needs its own policy to get any of these.
  statement {
    sid    = "Ceiling"
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "xray:PutTraceSegments",
      "xray:PutTelemetryRecords",
      "cloudwatch:PutMetricData",
      "dynamodb:GetItem",
      "dynamodb:PutItem",
      "dynamodb:UpdateItem",
      "dynamodb:Query",
      "dynamodb:DescribeStream",
      "dynamodb:GetRecords",
      "dynamodb:GetShardIterator",
      "dynamodb:ListStreams",
      "sqs:SendMessage",
      "sqs:ReceiveMessage",
      "sqs:DeleteMessage",
      "sqs:GetQueueAttributes",
      "events:PutEvents",
      "states:StartExecution",
      "states:SendTaskSuccess",
      "states:SendTaskFailure",
      "lambda:InvokeFunction",
      "bedrock:InvokeModel",
      "bedrock:ApplyGuardrail",
      "config:StartConfigRulesEvaluation",
      "config:GetComplianceDetailsByConfigRule",
      "ssm:GetParameter",
      "kms:Decrypt",
      "ssm:StartAutomationExecution",
      "ssm:GetAutomationExecution",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeSecurityGroupRules",
      "ec2:DescribeVolumes",
      "cloudtrail:LookupEvents",
      "cloudwatch:DescribeAlarms",
      "ec2:RevokeSecurityGroupIngress",
      "s3:GetBucketPublicAccessBlock",
      "s3:PutBucketPublicAccessBlock",
    ]
    resources = ["*"]
  }

  # An explicit deny wins over every allow, so a later mistake in the
  # ceiling or in a role policy cannot undo these.
  statement {
    sid    = "NeverRaiseOwnAutonomy"
    effect = "Deny"
    actions = [
      "ssm:PutParameter",
      "ssm:DeleteParameter",
      "ssm:DeleteParameters",
    ]
    resources = ["${local.parameter_arn_prefix}/adb/*"]
  }

  statement {
    sid    = "NeverTouchIdentityOrAudit"
    effect = "Deny"
    actions = [
      "iam:*",
      "organizations:*",
      "account:*",
      "cloudtrail:StopLogging",
      "cloudtrail:DeleteTrail",
      "cloudtrail:UpdateTrail",
      "config:StopConfigurationRecorder",
      "config:DeleteConfigurationRecorder",
    ]
    resources = ["*"]
  }

  statement {
    sid       = "NeverTouchTerraformState"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = ["arn:aws:s3:::adb-tfstate-*", "arn:aws:s3:::adb-tfstate-*/*"]
  }
}

resource "aws_iam_policy" "boundary" {
  name        = "adb-${var.environment}-permissions-boundary"
  description = "Upper limit for every role the DevOps brain uses"
  policy      = data.aws_iam_policy_document.boundary.json
}
