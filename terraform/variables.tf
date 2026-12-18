variable "region" {
  type        = string
  description = "AWS-regio"
  default     = "eu-north-1"
}

variable "project" {
  type        = string
  description = "Prefix voor alle resourcenamen"
  default     = "fileshare"
}

variable "max_upload_mb" {
  type        = number
  description = "Maximale bestandsgrootte in MB"
  default     = 50
}

variable "vpc_cidr" {
  type        = string
  description = "IP-bereik van de VPC (/16)"
  default     = "10.0.0.0/16"
}

variable "nat_per_az" { 
  type        = bool
  description = "true = NAT gateway per AZ (robuuster), false = één NAT gateway (goedkoper)"
  default     = false
}

variable "instance_type" {
  type        = string
  description = "EC2-type van de webservers"
  default     = "t3.micro"
}

variable "alert_email" {
  type        = string
  description = "E-mailadres voor drift-, security- en storingsmeldingen"
}

variable "infra_repo_sub" {
  type        = string
  description = "GitHub OIDC-subject van de infra-repo: repo:OWNER@ID/REPO@ID"
}

variable "app_repo_sub" {
  type        = string
  description = "GitHub OIDC-subject van de app-repo: repo:OWNER@ID/REPO@ID"
}
