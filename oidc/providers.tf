terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0"
    }
  }
}

# Applied ONCE from your Mac with your own profile
provider "aws" {
  region  = "us-east-1"
  profile = "iykeori"

  default_tags {
    tags = {
      Automation = "terraform"
      Project    = "github-oidc"
    }
  }
}
