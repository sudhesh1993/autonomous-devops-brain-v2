output "incidents_table" {
  value = aws_dynamodb_table.incidents.name
}

output "demo_alarm" {
  value = aws_cloudwatch_metric_alarm.demo.alarm_name
}

output "dead_letter_queue_url" {
  value = aws_sqs_queue.dead_letter.url
}

output "incidents_table_arn" {
  value = aws_dynamodb_table.incidents.arn
}

output "incidents_stream_arn" {
  value = aws_dynamodb_table.incidents.stream_arn
}

output "slack_parameter" {
  value = local.slack_parameter
}

output "health_topic_arn" {
  value = aws_sns_topic.health.arn
}
