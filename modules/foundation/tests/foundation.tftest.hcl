# Runs with `terraform test`. Uses a fake AWS provider: no account, no cost.

mock_provider "aws" {
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
}

variables {
  environment = "dev"
  account_id  = "111122223333"
  region      = "ap-south-1"
}

run "starts_in_observe_mode" {
  command = plan

  assert {
    condition     = aws_ssm_parameter.autonomy_mode.value == "observe"
    error_message = "A new environment must start in observe mode."
  }
}

run "rejects_unknown_mode" {
  command = plan

  variables {
    autonomy_mode = "yolo"
  }

  expect_failures = [var.autonomy_mode]
}

run "brain_cannot_raise_its_own_autonomy" {
  command = plan

  assert {
    condition = anytrue([
      for s in data.aws_iam_policy_document.boundary.statement :
      s.effect == "Deny" && contains(s.actions, "ssm:PutParameter")
    ])
    error_message = "The boundary must deny ssm:PutParameter."
  }
}
