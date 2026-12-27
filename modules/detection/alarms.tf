# An alarm to practise with. Later modules add real ones.
resource "aws_cloudwatch_metric_alarm" "demo" {
  #checkov:skip=CKV_AWS_319:EventBridge receives every state change; no action is needed
  alarm_name          = "adb-watch-demo-errors"
  alarm_description   = "Demo application is returning errors"
  namespace           = "ADB/Demo"
  metric_name         = "Errors"
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}

# Who watches the watcher? If the pipeline breaks it cannot report itself,
# so these alarms go by email and do not touch the queue, Lambda or Slack.
resource "aws_sns_topic" "health" {
  #checkov:skip=CKV_AWS_26:Alarms cannot publish to a topic using the AWS managed key; messages hold no secrets
  name = "adb-${var.environment}-pipeline-health"
}

resource "aws_sns_topic_subscription" "health_email" {
  topic_arn = aws_sns_topic.health.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

resource "aws_cloudwatch_metric_alarm" "dead_letters" {
  alarm_name          = "adb-health-dead-letters"
  alarm_description   = "Events failed 5 times and were not processed"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.dead_letter.name }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.health.arn]
  ok_actions          = [aws_sns_topic.health.arn]
}

resource "aws_cloudwatch_metric_alarm" "backlog" {
  alarm_name          = "adb-health-backlog"
  alarm_description   = "Events have waited more than 10 minutes"
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateAgeOfOldestMessage"
  dimensions          = { QueueName = aws_sqs_queue.signals.name }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 600
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.health.arn]
  ok_actions          = [aws_sns_topic.health.arn]
}
