# Rollen voor GitHub Actions. De OIDC-provider zelf komt uit bootstrap/.
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

locals {
  github_roles = {
    deploy = var.app_repo_sub   # pipeline 2: app uitrollen
    drift  = var.infra_repo_sub # pipeline 3: alleen lezen en rapporteren
  }
}

data "aws_iam_policy_document" "github_trust" {
  for_each = local.github_roles

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["${each.value}:ref:refs/heads/main"]
    }
  }
}

resource "aws_iam_role" "github" {
  for_each           = local.github_roles
  name               = "${var.project}-github-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.github_trust[each.key].json
}

# ---------- Pipeline 2: alleen de app vernieuwen ----------
data "aws_iam_policy_document" "deploy" {
  statement {
    sid       = "LambdaCode"
    actions   = ["lambda:UpdateFunctionCode", "lambda:GetFunction", "lambda:GetFunctionConfiguration"]
    resources = [for f in aws_lambda_function.api : f.arn]
  }
  statement {
    sid       = "WebArtifact"
    actions   = ["s3:PutObject"]
    resources = ["${aws_s3_bucket.artifacts.arn}/web.zip"]
  }
  statement {
    sid       = "ServersVernieuwen"
    actions   = ["autoscaling:StartInstanceRefresh"]
    resources = [aws_autoscaling_group.web.arn]
  }
  statement {
    sid       = "StatusOpvragen" # ondersteunt geen beperking per resource
    actions   = ["autoscaling:DescribeInstanceRefreshes"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "deploy" {
  name   = "permissions"
  role   = aws_iam_role.github["deploy"].id
  policy = data.aws_iam_policy_document.deploy.json
}

# ---------- Pipeline 3: alles lezen, niets wijzigen, wel mailen ----------
resource "aws_iam_role_policy_attachment" "drift_read" {
  role       = aws_iam_role.github["drift"].name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "drift" {
  statement {
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
  }
  # ReadOnlyAccess mag ook objecten lezen, maar geüploade bestanden gaan de pipeline niets aan
  statement {
    effect    = "Deny"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.files.arn}/*"]
  }
}

resource "aws_iam_role_policy" "drift" {
  name   = "permissions"
  role   = aws_iam_role.github["drift"].id
  policy = data.aws_iam_policy_document.drift.json
}
