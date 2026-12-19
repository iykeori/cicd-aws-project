variable "region" {
  description = "AWS region of the app stack"
  type        = string
  default     = "us-east-1"
}

variable "project_name" {
  description = "Same project name as the app stack (used to find its resources)"
  type        = string
  default     = "nest"
}

variable "environment" {
  description = "Same environment as the app stack"
  type        = string
  default     = "dev"
}

# Kept out of Git on purpose: set it as the GitHub repo variable ALERT_EMAIL,
# or locally with: export TF_VAR_alert_email=you@example.com
variable "alert_email" {
  description = "Email address that receives the alarms"
  type        = string
}
