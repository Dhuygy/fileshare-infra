# ---------- API-sleutel ----------
# "ephemeral" + "value_wo": de sleutel komt nooit in de Terraform state.
ephemeral "random_password" "api_key" {
  length  = 40
  special = false
}

resource "aws_ssm_parameter" "api_key" {
  name             = "/${var.project}/api-key"
  type             = "SecureString"
  value_wo         = ephemeral.random_password.api_key.result
  value_wo_version = 1 # verhoog dit getal om een nieuwe sleutel te maken
}

# ---------- Code uit de app-repo (submodule) ----------
data "archive_file" "api" {
  type        = "zip"
  source_dir  = "${path.module}/../app/api"
  output_path = "${path.module}/api.zip"
  excludes    = ["__pycache__/**"]
}

locals {
  # Elke functie krijgt een eigen rol met alleen wat ze nodig heeft
  functions = {
    upload = {
      env = {
        BUCKET        = aws_s3_bucket.files.bucket
        TABLE         = aws_dynamodb_table.files.name
        API_KEY_PARAM = aws_ssm_parameter.api_key.name
        MAX_BYTES     = tostring(var.max_upload_mb * 1024 * 1024)
      }
      permissions = {
        "s3:PutObject"     = "${aws_s3_bucket.files.arn}/uploads/*"
        "dynamodb:PutItem" = aws_dynamodb_table.files.arn
        "ssm:GetParameter" = aws_ssm_parameter.api_key.arn
      }
    }
    confirm = {
      env = {
        TABLE = aws_dynamodb_table.files.name
      }
      permissions = {
        "dynamodb:UpdateItem" = aws_dynamodb_table.files.arn
      }
    }
  }
}

# ---------- IAM ----------
data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "lambda" {
  for_each           = local.functions
  name               = "${var.project}-lambda-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
}

data "aws_iam_policy_document" "lambda" {
  for_each = local.functions

  dynamic "statement" {
    for_each = each.value.permissions
    content {
      actions   = [statement.key]
      resources = [statement.value]
    }
  }

  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.lambda[each.key].arn}:*"]
  }
}

resource "aws_iam_role_policy" "lambda" {
  for_each = local.functions
  name     = "permissions"
  role     = aws_iam_role.lambda[each.key].id
  policy   = data.aws_iam_policy_document.lambda[each.key].json
}

# ---------- Lambda ----------
resource "aws_cloudwatch_log_group" "lambda" {
  for_each          = local.functions
  name              = "/aws/lambda/${var.project}-${each.key}"
  retention_in_days = 14
}

resource "aws_lambda_function" "api" {
  for_each         = local.functions
  function_name    = "${var.project}-${each.key}"
  role             = aws_iam_role.lambda[each.key].arn
  runtime          = "python3.13"
  handler          = "${each.key}.handler"
  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256
  memory_size      = 256
  timeout          = 10

  environment {
    variables = each.value.env
  }

  # Na de eerste keer beheert pipeline 2 (app-repo) de code
  lifecycle {
    ignore_changes = [filename, source_code_hash]
  }

  depends_on = [aws_iam_role_policy.lambda]
}

# ---------- API Gateway ----------
resource "aws_apigatewayv2_api" "api" {
  name          = "${var.project}-api"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "upload" {
  api_id                 = aws_apigatewayv2_api.api.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api["upload"].invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "upload" {
  api_id    = aws_apigatewayv2_api.api.id
  route_key = "POST /files"
  target    = "integrations/${aws_apigatewayv2_integration.upload.id}"
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.api.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_rate_limit  = 10
    throttling_burst_limit = 20
  }
}

resource "aws_lambda_permission" "apigw" {
  statement_id  = "AllowApiGateway"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api["upload"].function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.api.execution_arn}/*/*/files"
}

# ---------- S3-trigger: upload binnen -> status "available" ----------
resource "aws_lambda_permission" "s3" {
  statement_id   = "AllowS3"
  action         = "lambda:InvokeFunction"
  function_name  = aws_lambda_function.api["confirm"].function_name
  principal      = "s3.amazonaws.com"
  source_arn     = aws_s3_bucket.files.arn
  source_account = data.aws_caller_identity.me.account_id
}

resource "aws_s3_bucket_notification" "uploads" {
  bucket = aws_s3_bucket.files.id

  lambda_function {
    lambda_function_arn = aws_lambda_function.api["confirm"].arn
    events              = ["s3:ObjectCreated:*"]
    filter_prefix       = "uploads/"
  }

  depends_on = [aws_lambda_permission.s3]
}
