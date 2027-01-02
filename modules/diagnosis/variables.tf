variable "environment" {
  type = string
}

variable "account_id" {
  type = string
}

variable "region" {
  type = string
}

variable "permissions_boundary_arn" {
  type = string
}

variable "incidents_table" {
  type = string
}

variable "incidents_table_arn" {
  type = string
}

variable "incidents_stream_arn" {
  type = string
}

variable "slack_parameter" {
  type = string
}

variable "health_topic_arn" {
  type = string
}

# A variable, because models retire. Version 1 had its model fixed in code.
# The "in." profile keeps requests inside AWS Regions in India.
variable "inference_profile_id" {
  type    = string
  default = "in.anthropic.claude-haiku-5-5"
}
