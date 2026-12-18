output "api_url" {
  description = "Endpoint om bestanden te uploaden"
  value       = "${aws_apigatewayv2_api.api.api_endpoint}/files"
}

output "api_key_parameter" {
  description = "SSM-parameter met de API-sleutel"
  value       = aws_ssm_parameter.api_key.name
}

output "app_url" {
  description = "Website met alle bestanden"
  value       = aws_apigatewayv2_api.web.api_endpoint
}

output "web_password_parameter" {
  description = "SSM-parameter met het wachtwoord van de website"
  value       = aws_ssm_parameter.web_password.name
}

output "artifacts_bucket" {
  description = "Bucket waar pipeline 2 de website naartoe uploadt"
  value       = aws_s3_bucket.artifacts.bucket
}

output "alert_topic_arn" {
  description = "SNS-topic voor de rapporten van pipeline 3"
  value       = aws_sns_topic.alerts.arn
}

output "github_role_arns" {
  description = "Rollen voor GitHub Actions"
  value       = { for k, r in aws_iam_role.github : k => r.arn }
}
