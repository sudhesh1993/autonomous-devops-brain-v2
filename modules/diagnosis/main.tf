# New incident -> DynamoDB stream -> Lambda (LangChain agent) -> Bedrock
# The agent reads evidence and recommends a runbook. It cannot change anything.

data "aws_bedrock_inference_profile" "this" {
  inference_profile_id = var.inference_profile_id
}

locals {
  name = "adb-${var.environment}-diagnosis"
}

resource "aws_sqs_queue" "failed" {
  name                      = "${local.name}-failed"
  message_retention_seconds = 1209600
  sqs_managed_sse_enabled   = true
}

resource "aws_cloudwatch_metric_alarm" "failed" {
  alarm_name          = "adb-health-diagnosis-failed"
  alarm_description   = "The AI agent could not diagnose an incident"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.failed.name }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [var.health_topic_arn]
  ok_actions          = [var.health_topic_arn]
}

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "this" {
  name                 = local.name
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  permissions_boundary = var.permissions_boundary_arn
}

data "aws_iam_policy_document" "this" {
  #checkov:skip=CKV_AWS_356:The describe and lookup actions do not support resource level permissions
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.this.arn}:*"]
  }
  statement {
    sid       = "ReadNewIncidents"
    actions   = ["dynamodb:DescribeStream", "dynamodb:GetRecords", "dynamodb:GetShardIterator"]
    resources = [var.incidents_stream_arn]
  }
  statement {
    sid       = "ListStreams"
    actions   = ["dynamodb:ListStreams"]
    resources = ["*"]
  }
  statement {
    sid       = "SaveDiagnosis"
    actions   = ["dynamodb:GetItem", "dynamodb:UpdateItem"]
    resources = [var.incidents_table_arn]
  }
  statement {
    sid       = "ReportFailures"
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.failed.arn]
  }
  statement {
    sid       = "ReadSlackWebhook"
    actions   = ["ssm:GetParameter"]
    resources = ["arn:aws:ssm:${var.region}:${var.account_id}:parameter${var.slack_parameter}"]
  }
  statement {
    sid       = "DecryptSlackWebhook"
    actions   = ["kms:Decrypt"]
    resources = ["arn:aws:kms:${var.region}:${var.account_id}:key/*"]
    condition {
      test     = "StringEquals"
      variable = "kms:ViaService"
      values   = ["ssm.${var.region}.amazonaws.com"]
    }
  }

  # One model only. A cross Region profile needs the profile itself plus
  # the model in every Region it can route to; AWS gives us that list.
  statement {
    sid       = "UseOneInferenceProfile"
    actions   = ["bedrock:InvokeModel"]
    resources = [data.aws_bedrock_inference_profile.this.inference_profile_arn]
  }
  statement {
    sid       = "UseModelOnlyThroughProfile"
    actions   = ["bedrock:InvokeModel"]
    resources = data.aws_bedrock_inference_profile.this.models[*].model_arn
    condition {
      test     = "StringEquals"
      variable = "bedrock:InferenceProfileArn"
      values   = [data.aws_bedrock_inference_profile.this.inference_profile_arn]
    }
  }

  # Evidence. Read only: there is no write action on any resource here.
  statement {
    sid = "ReadEvidence"
    actions = [
      "cloudtrail:LookupEvents",
      "cloudwatch:DescribeAlarms",
      "ec2:DescribeSecurityGroups",
      "ec2:DescribeVolumes",
      "s3:GetBucketPublicAccessBlock",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "this" {
  name   = "diagnosis"
  role   = aws_iam_role.this.id
  policy = data.aws_iam_policy_document.this.json
}

resource "aws_cloudwatch_log_group" "this" {
  #checkov:skip=CKV_AWS_158:Default encryption is enough for dev logs
  #checkov:skip=CKV_AWS_338:14 days is enough for dev; the audit trail comes in Module 7
  name              = "/aws/lambda/${local.name}"
  retention_in_days = 14
}

data "archive_file" "code" {
  type        = "zip"
  source_dir  = "${path.module}/lambda"
  output_path = "${path.module}/build/code.zip"
  excludes    = ["__pycache__"]
}

# Built by scripts/build-layer.sh. A new layer is published only when the
# pinned versions in requirements.txt change.
resource "aws_lambda_layer_version" "langchain" {
  layer_name               = "adb-${var.environment}-langchain"
  filename                 = "${path.module}/build/layer.zip"
  source_code_hash         = filebase64sha256("${path.module}/requirements.txt")
  compatible_runtimes      = ["python3.13"]
  compatible_architectures = ["arm64"]
}

resource "aws_lambda_function" "this" {
  #checkov:skip=CKV_AWS_50:Tracing adds little to a single function
  #checkov:skip=CKV_AWS_115:The stream mapping limits concurrency instead
  #checkov:skip=CKV_AWS_116:The stream mapping sends failures to SQS
  #checkov:skip=CKV_AWS_117:Calls only public AWS APIs and Slack; a VPC would need a NAT gateway
  #checkov:skip=CKV_AWS_173:Environment variables hold names, not secrets
  #checkov:skip=CKV_AWS_272:Code signing is not needed for a one person dev project
  function_name    = local.name
  role             = aws_iam_role.this.arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = "handler.handler"
  filename         = data.archive_file.code.output_path
  source_code_hash = data.archive_file.code.output_base64sha256
  layers           = [aws_lambda_layer_version.langchain.arn]
  timeout          = 120
  memory_size      = 1024

  environment {
    variables = {
      TABLE_NAME        = var.incidents_table
      SLACK_PARAMETER   = var.slack_parameter
      MODEL_ID          = var.inference_profile_id
      LANGSMITH_TRACING = "false" # never send incident data to a third party
    }
  }

  depends_on = [aws_iam_role_policy.this]
}

resource "aws_lambda_event_source_mapping" "incidents" {
  event_source_arn              = var.incidents_stream_arn
  function_name                 = aws_lambda_function.this.arn
  starting_position             = "LATEST"
  batch_size                    = 1
  parallelization_factor        = 5
  maximum_retry_attempts        = 2
  maximum_record_age_in_seconds = 3600

  # Run only when an incident has just opened. Without this filter, the
  # Lambda's own writes would call it again, and each call costs money.
  filter_criteria {
    filter {
      pattern = jsonencode({
        dynamodb = {
          NewImage = {
            status          = { S = ["DETECTED"] }
            notified_status = { S = [{ exists = false }] }
          }
        }
      })
    }
  }

  destination_config {
    on_failure {
      destination_arn = aws_sqs_queue.failed.arn
    }
  }
}
