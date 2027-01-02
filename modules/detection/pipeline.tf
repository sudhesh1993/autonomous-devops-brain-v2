# EventBridge -> SQS -> Lambda -> DynamoDB and Slack
# A message that fails 5 times moves to the dead letter queue.

resource "aws_sqs_queue" "dead_letter" {
  name                      = "adb-${var.environment}-signals-dlq"
  message_retention_seconds = 1209600 # 14 days, the maximum
  sqs_managed_sse_enabled   = true
}

resource "aws_sqs_queue" "signals" {
  name                    = "adb-${var.environment}-signals"
  sqs_managed_sse_enabled = true

  # AWS advises at least 6 times the Lambda timeout, so a message is not
  # handed out again while the first attempt is still working on it.
  visibility_timeout_seconds = 180

  redrive_policy = jsonencode({
    deadLetterTargetArn = aws_sqs_queue.dead_letter.arn
    maxReceiveCount     = 5
  })
}

data "aws_iam_policy_document" "queue" {
  statement {
    actions   = ["sqs:SendMessage"]
    resources = [aws_sqs_queue.signals.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [for rule in aws_cloudwatch_event_rule.signals : rule.arn]
    }
  }
}

resource "aws_sqs_queue_policy" "signals" {
  queue_url = aws_sqs_queue.signals.id
  policy    = data.aws_iam_policy_document.queue.json
}

locals {
  event_patterns = {
    config = {
      source      = ["aws.config"]
      detail-type = ["Config Rules Compliance Change"]
      detail = {
        messageType    = ["ComplianceChangeNotification"]
        configRuleName = [{ prefix = "adb-" }]
      }
    }
    # Only alarms named adb-watch-*. The pipeline's own health alarms are
    # named adb-health-*, so they can never loop back into it.
    alarms = {
      source      = ["aws.cloudwatch"]
      detail-type = ["CloudWatch Alarm State Change"]
      detail = {
        alarmName = [{ prefix = "adb-watch-" }]
        state     = { value = ["ALARM", "OK"] }
      }
    }
  }
}

resource "aws_cloudwatch_event_rule" "signals" {
  for_each      = local.event_patterns
  name          = "adb-${var.environment}-${each.key}"
  event_pattern = jsonencode(each.value)
}

resource "aws_cloudwatch_event_target" "signals" {
  for_each = aws_cloudwatch_event_rule.signals
  rule     = each.value.name
  arn      = aws_sqs_queue.signals.arn
}

resource "aws_dynamodb_table" "incidents" {
  #checkov:skip=CKV_AWS_119:Default encryption is enough for dev; no customer data here
  name         = "adb-${var.environment}-incidents"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "signal_key"

  # The diagnosis module reads new incidents from this stream.
  stream_enabled   = true
  stream_view_type = "NEW_IMAGE"

  attribute {
    name = "signal_key"
    type = "S"
  }

  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  point_in_time_recovery {
    enabled = true
  }
}

data "archive_file" "processor" {
  type        = "zip"
  source_file = "${path.module}/lambda/processor.py"
  output_path = "${path.module}/lambda/processor.zip"
}

data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "processor" {
  name                 = "adb-${var.environment}-processor"
  assume_role_policy   = data.aws_iam_policy_document.lambda_trust.json
  permissions_boundary = var.permissions_boundary_arn
}

locals {
  slack_parameter = "/adb/${var.environment}/slack-webhook"
}

data "aws_iam_policy_document" "processor" {
  statement {
    sid       = "WriteOwnLogs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.processor.arn}:*"]
  }
  statement {
    sid       = "ReadQueue"
    actions   = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueAttributes"]
    resources = [aws_sqs_queue.signals.arn]
  }
  statement {
    sid       = "UpdateIncidents"
    actions   = ["dynamodb:GetItem", "dynamodb:UpdateItem"]
    resources = [aws_dynamodb_table.incidents.arn]
  }
  statement {
    sid       = "ReadSlackWebhook"
    actions   = ["ssm:GetParameter"]
    resources = ["arn:aws:ssm:${var.region}:${var.account_id}:parameter${local.slack_parameter}"]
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
}

resource "aws_iam_role_policy" "processor" {
  name   = "processor"
  role   = aws_iam_role.processor.id
  policy = data.aws_iam_policy_document.processor.json
}

resource "aws_cloudwatch_log_group" "processor" {
  #checkov:skip=CKV_AWS_158:Default encryption is enough for dev logs
  #checkov:skip=CKV_AWS_338:14 days is enough for dev; the audit trail comes in Module 7
  name              = "/aws/lambda/adb-${var.environment}-processor"
  retention_in_days = 14
}

resource "aws_lambda_function" "processor" {
  #checkov:skip=CKV_AWS_50:Tracing adds little to a single function
  #checkov:skip=CKV_AWS_115:The event source mapping limits concurrency instead
  #checkov:skip=CKV_AWS_116:The SQS queue has the dead letter queue
  #checkov:skip=CKV_AWS_117:Calls only public AWS APIs and Slack; a VPC would need a NAT gateway
  #checkov:skip=CKV_AWS_173:Environment variables hold names, not secrets
  #checkov:skip=CKV_AWS_272:Code signing is not needed for a one person dev project
  function_name    = "adb-${var.environment}-processor"
  role             = aws_iam_role.processor.arn
  runtime          = "python3.13"
  architectures    = ["arm64"]
  handler          = "processor.handler"
  filename         = data.archive_file.processor.output_path
  source_code_hash = data.archive_file.processor.output_base64sha256
  timeout          = 30
  memory_size      = 256

  environment {
    variables = {
      TABLE_NAME      = aws_dynamodb_table.incidents.name
      SLACK_PARAMETER = local.slack_parameter
    }
  }

  depends_on = [aws_iam_role_policy.processor]
}

resource "aws_lambda_event_source_mapping" "signals" {
  event_source_arn        = aws_sqs_queue.signals.arn
  function_name           = aws_lambda_function.processor.arn
  batch_size              = 10
  function_response_types = ["ReportBatchItemFailures"]

  scaling_config {
    maximum_concurrency = 5
  }
}
