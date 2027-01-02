mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }

  mock_data "aws_bedrock_inference_profile" {
    defaults = {
      inference_profile_arn = "arn:aws:bedrock:ap-south-1:111122223333:inference-profile/in.example"
      models = [
        { model_arn = "arn:aws:bedrock:ap-south-1::foundation-model/example" },
        { model_arn = "arn:aws:bedrock:ap-south-2::foundation-model/example" },
      ]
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

  mock_resource "aws_lambda_layer_version" {
    defaults = {
      arn = "arn:aws:lambda:ap-south-1:111122223333:layer:mock:1"
    }
  }
}

variables {
  environment              = "dev"
  account_id               = "111122223333"
  region                   = "ap-south-1"
  permissions_boundary_arn = "arn:aws:iam::111122223333:policy/adb-dev-permissions-boundary"
  incidents_table          = "incidents"
  incidents_table_arn      = "arn:aws:dynamodb:ap-south-1:111122223333:table/incidents"
  incidents_stream_arn     = "arn:aws:dynamodb:ap-south-1:111122223333:table/incidents/stream/2027-01-02T00:00:00.000"
  slack_parameter          = "/adb/dev/slack-webhook"
  health_topic_arn         = "arn:aws:sns:ap-south-1:111122223333:health"
}

run "agent_is_read_only" {
  command = plan

  assert {
    condition     = aws_iam_role.this.permissions_boundary == var.permissions_boundary_arn
    error_message = "The agent role must carry the permissions boundary."
  }

  # The only writes allowed: its own logs, its diagnosis, and its failure queue.
  assert {
    condition = alltrue(flatten([
      for s in data.aws_iam_policy_document.this.statement : [
        for action in s.actions :
        can(regex(":(Get|List|Describe|Lookup)", action)) || contains([
          "logs:CreateLogStream", "logs:PutLogEvents", "dynamodb:UpdateItem",
          "sqs:SendMessage", "kms:Decrypt", "bedrock:InvokeModel",
        ], action)
      ]
    ]))
    error_message = "The agent must not be able to change AWS resources."
  }
}
