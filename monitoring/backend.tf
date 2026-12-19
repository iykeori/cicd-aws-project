# Own state file, so monitoring is a separate project from the app stack.
# No profile here: the pipeline logs in with OIDC. On your Mac: export AWS_PROFILE=iykeori
terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  backend "s3" {
    bucket         = "iykeori-terraform-remote-state"
    key            = "nest/monitoring/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "terraform-state-lock"
  }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Automation  = "terraform"
      Project     = "nest-monitoring"
      Environment = var.environment
    }
  }
}
