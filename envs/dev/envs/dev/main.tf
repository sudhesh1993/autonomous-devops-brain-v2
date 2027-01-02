terraform {
  required_version = ">= 1.11.0"

  # The bucket name comes from backend.hcl, which is not committed.
  backend "s3" {
    key          = "dev/terraform.tfstate"
    encrypt      = true
    use_lockfile = true
  }

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }
}

variable "account_id" {
  type        = string
  description = "The only AWS account this environment may touch."
}

variable "region" {
  type    = string
  default = "ap-south-1"
}

variable "alert_email" {
  type        = string
  description = "Gets an email when the pipeline itself breaks. Kept out of Git."
}

provider "aws" {
  region              = var.region
  allowed_account_ids = [var.account_id]

  default_tags {
    tags = {
      Project     = "autonomous-devops-brain"
      Environment = "dev"
      ManagedBy   = "terraform"
    }
  }
}

module "foundation" {
  source      = "../../modules/foundation"
  environment = "dev"
  account_id  = var.account_id
  region      = var.region
}

module "detection" {
  source                   = "../../modules/detection"
  environment              = "dev"
  account_id               = var.account_id
  region                   = var.region
  permissions_boundary_arn = module.foundation.permissions_boundary_arn
  alert_email              = var.alert_email
}

module "diagnosis" {
  source                   = "../../modules/diagnosis"
  environment              = "dev"
  account_id               = var.account_id
  region                   = var.region
  permissions_boundary_arn = module.foundation.permissions_boundary_arn
  incidents_table          = module.detection.incidents_table
  incidents_table_arn      = module.detection.incidents_table_arn
  incidents_stream_arn     = module.detection.incidents_stream_arn
  slack_parameter          = module.detection.slack_parameter
  health_topic_arn         = module.detection.health_topic_arn
}

output "incidents_table" {
  value = module.detection.incidents_table
}

output "demo_alarm" {
  value = module.detection.demo_alarm
}

output "autonomy_parameter" {
  value = module.foundation.autonomy_parameter_name
}

output "permissions_boundary_arn" {
  value = module.foundation.permissions_boundary_arn
}
