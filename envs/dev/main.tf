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

output "autonomy_parameter" {
  value = module.foundation.autonomy_parameter_name
}

output "permissions_boundary_arn" {
  value = module.foundation.permissions_boundary_arn
}
