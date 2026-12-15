# Paste this into GitHub: Settings > Secrets and variables > Actions > Variables > AWS_ROLE_ARN
output "role_arn" {
  value = aws_iam_role.github_actions.arn
}
