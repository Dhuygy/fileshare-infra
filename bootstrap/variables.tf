variable "region" {
  type        = string
  description = "AWS-regio"
  default     = "eu-north-1"
}

variable "infra_repo_sub" {
  type        = string
  description = "GitHub OIDC-subject van de infra-repo: repo:OWNER@ID/REPO@ID"
}
