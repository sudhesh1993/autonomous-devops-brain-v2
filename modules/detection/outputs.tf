output "incidents_table" {
  value = aws_dynamodb_table.incidents.name
}

output "demo_alarm" {
  value = aws_cloudwatch_metric_alarm.demo.alarm_name
}

output "dead_letter_queue_url" {
  value = aws_sqs_queue.dead_letter.url
}
