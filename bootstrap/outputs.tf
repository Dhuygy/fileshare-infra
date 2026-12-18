output "state_bucket" {
  description = "Bucket voor de Terraform state"
  value       = aws_s3_bucket.state.bucket
}

output "infra_role_arn" {
  description = "Rol die de infra-pipeline gebruikt"
  value       = aws_iam_role.infra.arn
}
