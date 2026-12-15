# ================================================================
# Let GitHub Actions log in to AWS without stored access keys (OIDC)
# ================================================================

variable "github_repo" {
  description = "owner/repo allowed to use the role"
  type        = string
  default     = "iykeori/cicd-aws-project"
}

variable "github_branch" {
  description = "Only runs from this branch may use the role"
  type        = string
  default     = "main"
}

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
}

# ---------- 1. Trust GitHub's identity tokens (the "ID card office")
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  # GitHub's published thumbprints (AWS now verifies GitHub tokens itself;
  # these are kept for older tooling)
  thumbprint_list = [
    "6938fd4d98bab03faadb97b34396831e3780aea1",
    "1c58a3a8518e8759bf075b76b750d4f2df264fcd",
  ]
}

# ---------- 2. The role the pipeline assumes: only this repo, only main
resource "aws_iam_role" "github_actions" {
  name                 = "github-actions-cicd-aws-project"
  max_session_duration = 3600 # credentials last at most 1 hour
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          "token.actions.githubusercontent.com:sub" = "repo:${var.github_repo}:ref:refs/heads/${var.github_branch}"
        }
      }
    }]
  })
}

# ---------- 3. What the pipeline may do
# Terraform builds VPC, RDS, ECS, ALB, Route 53, ACM, EC2, ECR, S3 state...
# PowerUserAccess covers all AWS services EXCEPT IAM and Organizations.
resource "aws_iam_role_policy_attachment" "power_user" {
  role       = aws_iam_role.github_actions.name
  policy_arn = "arn:aws:iam::aws:policy/PowerUserAccess"
}

# The stack also creates a few IAM roles (ECS task/execution roles, the
# Flyway instance profile). Allow IAM changes ONLY on resources whose names
# contain "nest", plus read-only IAM everywhere.
resource "aws_iam_role_policy" "project_iam" {
  name = "nest-project-iam"
  role = aws_iam_role.github_actions.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ManageProjectRolesOnly"
        Effect = "Allow"
        Action = [
          "iam:CreateRole", "iam:DeleteRole", "iam:UpdateRole", "iam:TagRole", "iam:UntagRole",
          "iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:PutRolePolicy", "iam:DeleteRolePolicy",
          "iam:UpdateAssumeRolePolicy", "iam:PassRole",
          "iam:CreateInstanceProfile", "iam:DeleteInstanceProfile", "iam:TagInstanceProfile",
          "iam:AddRoleToInstanceProfile", "iam:RemoveRoleFromInstanceProfile"
        ]
        Resource = [
          "arn:aws:iam::${local.account_id}:role/*nest*",
          "arn:aws:iam::${local.account_id}:instance-profile/*nest*"
        ]
      },
      {
        Sid      = "ReadIam"
        Effect   = "Allow"
        Action   = ["iam:Get*", "iam:List*"]
        Resource = "*"
      },
      {
        # ECS creates its service-linked role the first time it is used
        Sid      = "ServiceLinkedRoles"
        Effect   = "Allow"
        Action   = "iam:CreateServiceLinkedRole"
        Resource = "*"
      }
    ]
  })
}
