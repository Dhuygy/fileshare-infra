# ---------- Wachtwoord voor de website (zelfde aanpak als de API-sleutel) ----------
ephemeral "random_password" "web" {
  length  = 24
  special = false
}

resource "aws_ssm_parameter" "web_password" {
  name             = "/${var.project}/web-password"
  type             = "SecureString"
  value_wo         = ephemeral.random_password.web.result
  value_wo_version = 2
}

# ---------- Artifacts: wat de instances ophalen bij het opstarten ----------
resource "aws_s3_bucket" "artifacts" {
  bucket        = "${var.project}-artifacts-${data.aws_caller_identity.me.account_id}"
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "artifacts" {
  bucket = aws_s3_bucket.artifacts.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket                  = aws_s3_bucket.artifacts.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "archive_file" "ansible" {
  type             = "zip"
  source_dir       = "${path.module}/../ansible"
  output_path      = "${path.module}/ansible.zip"
  output_file_mode = "0644"
}

data "archive_file" "web" {
  type             = "zip"
  source_dir       = "${path.module}/../app/web"
  output_path      = "${path.module}/web.zip"
  output_file_mode = "0644"
  excludes         = ["__pycache__/**"]
}

locals {
  # Hash van de inhoud: zelfde uitkomst op Windows en in de pipeline
  ansible_hash = sha256(join("", [
    for f in sort(fileset("${path.module}/../ansible", "**")) :
    "${f}:${filesha256("${path.module}/../ansible/${f}")}"
  ]))
}

resource "aws_s3_object" "ansible" {
  bucket      = aws_s3_bucket.artifacts.id
  key         = "ansible.zip"
  source      = data.archive_file.ansible.output_path
  source_hash = local.ansible_hash
  depends_on  = [aws_s3_bucket_versioning.artifacts]
}

# Eerste versie komt uit de submodule, daarna uploadt pipeline 2 nieuwe versies
resource "aws_s3_object" "web" {
  bucket     = aws_s3_bucket.artifacts.id
  key        = "web.zip"
  source     = data.archive_file.web.output_path
  depends_on = [aws_s3_bucket_versioning.artifacts]

  # Geen standaardtags: pipeline 2 vervangt dit bestand, en dan vallen de tags weg.
  # Zonder deze uitzondering meldt pipeline 3 dat telkens als drift.
  override_provider {
    default_tags {
      tags = {}
    }
  }

  lifecycle {
    ignore_changes = [source, source_hash, etag]
  }
}

# ---------- IAM-rol van de webservers ----------
data "aws_iam_policy_document" "ec2_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "web" {
  statement {
    sid     = "LeesBestanden"
    actions = ["s3:GetObject"]
    resources = [
      "${aws_s3_bucket.files.arn}/uploads/*",
      "${aws_s3_bucket.artifacts.arn}/*",
    ]
  }
  statement {
    sid       = "LeesMetadata"
    actions   = ["dynamodb:Scan", "dynamodb:GetItem"]
    resources = [aws_dynamodb_table.files.arn]
  }
  statement {
    sid       = "LeesWachtwoord"
    actions   = ["ssm:GetParameter"]
    resources = [aws_ssm_parameter.web_password.arn]
  }
  # Beheer via Session Manager, dus geen SSH-poort of keys nodig.
  # Deze acties ondersteunen geen beperking per resource.
  statement {
    sid = "SessionManager"
    actions = [
      "ssm:UpdateInstanceInformation",
      "ssmmessages:CreateControlChannel",
      "ssmmessages:CreateDataChannel",
      "ssmmessages:OpenControlChannel",
      "ssmmessages:OpenDataChannel",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role" "web" {
  name               = "${var.project}-web"
  assume_role_policy = data.aws_iam_policy_document.ec2_trust.json
}

resource "aws_iam_role_policy" "web" {
  name   = "permissions"
  role   = aws_iam_role.web.id
  policy = data.aws_iam_policy_document.web.json
}

resource "aws_iam_instance_profile" "web" {
  name = "${var.project}-web"
  role = aws_iam_role.web.name
}

# ---------- EC2: launch template en Auto Scaling Group ----------
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }
}

resource "aws_launch_template" "web" {
  name                   = "${var.project}-web"
  image_id               = data.aws_ami.ubuntu.id
  instance_type          = var.instance_type
  vpc_security_group_ids = [aws_security_group.web.id]
  update_default_version = true

  user_data = base64encode(templatefile("${path.module}/templates/user_data.sh.tftpl", {
    ansible_hash     = local.ansible_hash
    region           = var.region
    artifacts_bucket = aws_s3_bucket.artifacts.bucket
    files_bucket     = aws_s3_bucket.files.bucket
    files_table      = aws_dynamodb_table.files.name
    password_param   = aws_ssm_parameter.web_password.name
  }))

  iam_instance_profile {
    arn = aws_iam_instance_profile.web.arn
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # alleen IMDSv2
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/sda1"
    ebs {
      volume_size = 10
      volume_type = "gp3"
      encrypted   = true
    }
  }

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name    = "${var.project}-web"
      Project = var.project
    }
  }

  # Een nieuwe Ubuntu-image mag de servers niet onverwacht vervangen
  lifecycle {
    ignore_changes = [image_id]
  }
}

resource "aws_autoscaling_group" "web" {
  name                      = "${var.project}-web"
  min_size                  = 2
  max_size                  = 4
  vpc_zone_identifier       = aws_subnet.private[*].id
  target_group_arns         = [aws_lb_target_group.web.arn]
  health_check_type         = "ELB"
  health_check_grace_period = 600

  launch_template {
    id      = aws_launch_template.web.id
    version = aws_launch_template.web.latest_version
  }

  # Nieuwe launch template = servers één voor één vervangen
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 50
      instance_warmup        = 60
    }
  }

  lifecycle {
    ignore_changes = [desired_capacity]
  }

  depends_on = [
    aws_route.private_nat,
    aws_route_table_association.private,
    aws_vpc_endpoint.gateway,
    aws_iam_role_policy.web,
    aws_s3_object.ansible,
    aws_s3_object.web,
    aws_vpc_security_group_egress_rule.web_out,
  ]
}

resource "aws_autoscaling_policy" "cpu" {
  name                   = "${var.project}-cpu"
  autoscaling_group_name = aws_autoscaling_group.web.name
  policy_type            = "TargetTrackingScaling"

  target_tracking_configuration {
    target_value = 60
    predefined_metric_specification {
      predefined_metric_type = "ASGAverageCPUUtilization"
    }
  }
}

# ---------- Interne load balancer ----------
resource "aws_lb" "web" {
  name                       = "${var.project}-web"
  internal                   = true
  load_balancer_type         = "application"
  subnets                    = aws_subnet.private[*].id
  security_groups            = [aws_security_group.alb.id]
  drop_invalid_header_fields = true
}

resource "aws_lb_target_group" "web" {
  name                 = "${var.project}-web"
  port                 = 80
  protocol             = "HTTP"
  vpc_id               = aws_vpc.main.id
  deregistration_delay = 30

  health_check {
    path                = "/health"
    interval            = 15
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "web" {
  load_balancer_arn = aws_lb.web.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.web.arn
  }
}

# ---------- API Gateway ervoor: HTTPS zonder eigen domeinnaam ----------
resource "aws_apigatewayv2_vpc_link" "web" {
  name               = "${var.project}-web"
  subnet_ids         = aws_subnet.private[*].id
  security_group_ids = [aws_security_group.vpc_link.id]
}

resource "aws_apigatewayv2_api" "web" {
  name          = "${var.project}-web"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "web" {
  api_id             = aws_apigatewayv2_api.web.id
  integration_type   = "HTTP_PROXY"
  integration_method = "ANY"
  integration_uri    = aws_lb_listener.web.arn
  connection_type    = "VPC_LINK"
  connection_id      = aws_apigatewayv2_vpc_link.web.id
}

resource "aws_apigatewayv2_route" "web" {
  api_id    = aws_apigatewayv2_api.web.id
  route_key = "$default"
  target    = "integrations/${aws_apigatewayv2_integration.web.id}"
}

resource "aws_apigatewayv2_stage" "web" {
  api_id      = aws_apigatewayv2_api.web.id
  name        = "$default"
  auto_deploy = true

  default_route_settings {
    throttling_rate_limit  = 20
    throttling_burst_limit = 40
  }
}
