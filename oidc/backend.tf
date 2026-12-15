# Remote state for the GitHub OIDC trust. Kept SEPARATE from the app's state,
# so a pipeline "destroy" can never delete the role the pipeline logs in with.
terraform {
  backend "s3" {
    bucket         = "iykeori-terraform-remote-state"
    key            = "security/github-oidc/terraform.tfstate"
    region         = "us-east-1"
    dynamodb_table = "terraform-state-lock"
    profile        = "iykeori"
  }
}
