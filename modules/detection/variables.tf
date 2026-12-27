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
  type        = string
  description = "From the foundation module. Every brain role must carry it."
}

variable "alert_email" {
  type        = string
  description = "Where to send alerts about the pipeline itself."
}
