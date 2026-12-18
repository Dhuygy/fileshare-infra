# S3: de bestanden zelf
resource "aws_s3_bucket" "files" {
  bucket        = "${var.project}-files-${data.aws_caller_identity.me.account_id}"
  force_destroy = true # schoolproject: destroy mag ook met bestanden erin
}

resource "aws_s3_bucket_versioning" "files" {
  bucket = aws_s3_bucket.files.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "files" {
  bucket                  = aws_s3_bucket.files.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Weiger alles wat niet via HTTPS komt
data "aws_iam_policy_document" "files_tls" {
  statement {
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.files.arn, "${aws_s3_bucket.files.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "files" {
  bucket     = aws_s3_bucket.files.id
  policy     = data.aws_iam_policy_document.files_tls.json
  depends_on = [aws_s3_bucket_public_access_block.files]
}

# DynamoDB: bestandsnaam en beschrijving
resource "aws_dynamodb_table" "files" {
  name         = "${var.project}-files"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"

  attribute {
    name = "id"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }
}
