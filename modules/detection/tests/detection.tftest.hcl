mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_resource "aws_sns_topic" {
    defaults = {
      arn = "arn:aws:sns:ap-south-1:111122223333:mock"
    }
  }

  mock_resource "aws_sqs_queue" {
    defaults = {
      arn = "arn:aws:sqs:ap-south-1:111122223333:mock"
    }
  }

  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::111122223333:role/mock"
    }
  }

  mock_resource "aws_lambda_function" {
    defaults = {
      arn = "arn:aws:lambda:ap-south-1:111122223333:function:mock"
    }
  }
}

variables {
  environment              = "dev"
  account_id               = "111122223333"
  region                   = "ap-south-1"
  permissions_boundary_arn = "arn:aws:iam::111122223333:policy/adb-dev-permissions-boundary"
  alert_email              = "test@example.com"
}

run "safe_by_design" {
  command = plan

  assert {
    condition     = aws_iam_role.processor.permissions_boundary == var.permissions_boundary_arn
    error_message = "The processor role must carry the permissions boundary."
  }

  assert {
    condition     = aws_sqs_queue.signals.visibility_timeout_seconds >= 6 * aws_lambda_function.processor.timeout
    error_message = "Visibility timeout must be at least 6 times the Lambda timeout."
  }

  assert {
    condition = alltrue([
      for alarm in [aws_cloudwatch_metric_alarm.dead_letters, aws_cloudwatch_metric_alarm.backlog] :
      !startswith(alarm.alarm_name, "adb-watch-")
    ])
    error_message = "Health alarms must not feed back into the pipeline."
  }
}
