terraform {
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 5.0" }
  }
  backend "s3" {
    bucket = "health-agent-tf-state"
    key    = "terraform.tfstate"
    region = "eu-west-2"
  }
}

provider "aws" { region = var.aws_region }

data "aws_caller_identity" "current" {}

# ---- Variables ----

variable "aws_region"           { default = "eu-west-2" }
variable "ecr_image_uri"        { description = "Full ECR image URI with tag" }
variable "billing_alert_email"  { description = "Email address for billing alerts" }
variable "monthly_budget_usd"   { default = "20" }
variable "github_repo"          { description = "GitHub \"org/repo\" allowed to assume the CI role, e.g. anatospace/health-agent — update once the repo exists" }

variable "groq_api_key" {
  description = "Groq API key for OpenClaw's small-model provider — kept configured but no longer the active model (Groq's free-tier TPM limits couldn't accommodate OpenClaw's baseline context size for any model tried)"
  sensitive   = true
}
variable "anthropic_api_key" {
  description = "Anthropic API key — active model provider (Claude Haiku), switched to after Groq's free tier proved too restrictive"
  sensitive   = true
}
variable "gateway_token" {
  description = "Bearer token required by OpenClaw's gateway — injected as the OPENCLAW_GATEWAY_TOKEN env var, which OpenClaw reads directly (confirmed via docs.openclaw.ai/gateway's auth precedence table). Used by the React frontend and for manual curl auth."
  sensitive   = true
}
variable "telegram_bot_token" {
  description = "Telegram bot token from BotFather (secondary channel)"
  sensitive   = true
}
variable "telegram_chat_id"    { description = "Your Telegram chat ID (secondary-channel allowlist)" }

# Confirmed against docs.openclaw.ai/gateway: default gateway port is 18789 (overridable via
# --port / OPENCLAW_GATEWAY_PORT / gateway.port). The health-check path below is still a loose
# guess (the health_check block's matcher is intentionally wide — see below — because OpenClaw
# requires auth by default and the ALB can't send the bearer token on its health-check probe).
variable "gateway_port" {
  description = "Port OpenClaw's gateway listens on"
  default     = 18789
}
variable "gateway_health_check_path" {
  description = "HTTP path for the ALB health check — unauthenticated, so a 401 is expected and treated as healthy (see target group's loose matcher)"
  default     = "/"
}

# ---- Networking (two public subnets — an ALB requires >=2 AZs; no NAT Gateway) ----

resource "aws_vpc" "main" {
  cidr_block           = "10.0.0.0/16"
  enable_dns_support   = true
  enable_dns_hostnames = true
  tags = { Name = "health-agent" }
}

resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags   = { Name = "health-agent" }
}

resource "aws_subnet" "public" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.1.0/24"
  availability_zone       = "${var.aws_region}a"
  map_public_ip_on_launch = true
  tags                    = { Name = "health-agent-public-a" }
}

resource "aws_subnet" "public_b" {
  vpc_id                  = aws_vpc.main.id
  cidr_block              = "10.0.2.0/24"
  availability_zone       = "${var.aws_region}b"
  map_public_ip_on_launch = true
  tags                    = { Name = "health-agent-public-b" }
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
  tags = { Name = "health-agent-public" }
}

resource "aws_route_table_association" "public" {
  subnet_id      = aws_subnet.public.id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "public_b" {
  subnet_id      = aws_subnet.public_b.id
  route_table_id = aws_route_table.public.id
}

# AWS-managed prefix list of CloudFront's origin-facing IP ranges — used to lock the ALB
# down so it's only reachable via our CloudFront distribution, not directly over the internet.
data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing"
}

resource "aws_security_group" "alb" {
  name   = "health-agent-alb"
  vpc_id = aws_vpc.main.id

  ingress {
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    prefix_list_ids = [data.aws_ec2_managed_prefix_list.cloudfront.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "aws_security_group" "task" {
  name   = "health-agent-task"
  vpc_id = aws_vpc.main.id

  ingress {
    from_port       = var.gateway_port
    to_port         = var.gateway_port
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# ---- ALB (HTTP only — TLS is CloudFront's job, not the ALB's) ----

resource "aws_lb" "gateway" {
  name               = "health-agent-gateway"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [aws_security_group.alb.id]
  subnets            = [aws_subnet.public.id, aws_subnet.public_b.id]
}

resource "aws_lb_target_group" "gateway" {
  name        = "health-agent-gateway"
  port        = var.gateway_port
  protocol    = "HTTP"
  vpc_id      = aws_vpc.main.id
  target_type = "ip"

  health_check {
    path                = var.gateway_health_check_path
    matcher             = "200-499" # loose until a real health endpoint is confirmed
    interval            = 30
    healthy_threshold   = 2
    unhealthy_threshold = 3
  }
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.gateway.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.gateway.arn
  }
}

# ---- CloudFront (free HTTPS via its default *.cloudfront.net domain, no ACM/domain needed) ----

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_origin_request_policy" "all_viewer" {
  name = "Managed-AllViewer"
}

# CORS: OpenClaw's gateway isn't designed for direct browser access (its own docs say to put a
# reverse proxy with CORS support in front of it) — confirmed the hard way when a real browser
# fetch() got blocked (the gateway 405s on OPTIONS with no CORS headers at all, unlike curl
# which doesn't enforce CORS and never surfaced this). CloudFront is already that reverse proxy,
# so it does the CORS work instead of the origin, via two small CloudFront Functions rather than
# a response-headers-policy: AWS's own `cors_config` policy type has special CORS-aware logic
# that was empirically found to strip headers already set by a function-generated response
# (confirmed by toggling it on/off against a live request), and `custom_headers_config` refuses
# outright to hold CORS-named headers ("InvalidArgument: ... is a CORS header and cannot be set
# as custom header"). Two functions avoids both problems entirely.
#
# access-control-allow-origin is "*" and no credentials mode is used deliberately: the bearer
# token in the Authorization header is the real access control here, not CORS — this is a
# prototype behind a shared secret, not a cookie-based auth model.

# Short-circuits OPTIONS preflight at the edge (never reaches the origin, which would 405 it).
resource "aws_cloudfront_function" "cors_preflight" {
  name    = "health-agent-cors-preflight"
  runtime = "cloudfront-js-2.0"
  comment = "Answers CORS preflight OPTIONS requests directly; the OpenClaw origin returns 405 for OPTIONS"
  publish = true
  code    = <<-EOT
    function handler(event) {
      var request = event.request;
      if (request.method === 'OPTIONS') {
        return {
          statusCode: 204,
          statusDescription: 'No Content',
          headers: {
            'access-control-allow-origin': { value: '*' },
            'access-control-allow-methods': { value: 'GET, HEAD, OPTIONS, POST, PUT, PATCH, DELETE' },
            'access-control-allow-headers': { value: '*' },
            'access-control-max-age': { value: '600' }
          }
        };
      }
      return request;
    }
  EOT
}

# Adds CORS headers to real (non-OPTIONS) responses. viewer-response functions don't run when
# the origin returns 400+, but our real completions return 200, so this is unaffected by that
# restriction (it's only relevant to the OPTIONS/405 case, which the function above short-circuits
# before it ever reaches the origin or this function).
resource "aws_cloudfront_function" "cors_add_headers" {
  name    = "health-agent-cors-add-headers"
  runtime = "cloudfront-js-2.0"
  comment = "Adds CORS headers to real chat-completion responses"
  publish = true
  code    = <<-EOT
    function handler(event) {
      var response = event.response;
      response.headers['access-control-allow-origin'] = { value: '*' };
      response.headers['access-control-expose-headers'] = { value: '*' };
      return response;
    }
  EOT
}

resource "aws_cloudfront_distribution" "gateway" {
  enabled = true
  comment = "health-agent gateway"

  origin {
    domain_name = aws_lb.gateway.dns_name
    origin_id   = "health-agent-alb"

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "http-only"
      origin_ssl_protocols   = ["TLSv1.2"]
      # CloudFront's default origin_read_timeout (30s) was shorter than how long a real chat
      # completion (Groq call + agent processing) can take — confirmed via a live 504 at
      # exactly 30s. 60 is the max settable without an AWS support ticket.
      origin_read_timeout = 60
    }
  }

  default_cache_behavior {
    target_origin_id          = "health-agent-alb"
    viewer_protocol_policy    = "https-only"
    allowed_methods           = ["GET", "HEAD", "OPTIONS", "PUT", "POST", "PATCH", "DELETE"]
    cached_methods             = ["GET", "HEAD"]
    cache_policy_id            = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id   = data.aws_cloudfront_origin_request_policy.all_viewer.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.cors_preflight.arn
    }

    function_association {
      event_type   = "viewer-response"
      function_arn = aws_cloudfront_function.cors_add_headers.arn
    }
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

# ---- ECR ----

resource "aws_ecr_repository" "health_agent" {
  name                 = "health-agent"
  image_tag_mutability = "MUTABLE"
  force_delete         = true
}

resource "aws_ecr_lifecycle_policy" "health_agent" {
  repository = aws_ecr_repository.health_agent.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep last 3 images"
      selection    = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 3 }
      action       = { type = "expire" }
    }]
  })
}

# ---- S3 state bucket ----

resource "aws_s3_bucket" "state" {
  bucket        = "health-agent-state"
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "state" {
  bucket = aws_s3_bucket.state.id
  versioning_configuration { status = "Enabled" }
}

# ---- KMS (medical records — usage restricted to the ECS task role only) ----

resource "aws_kms_key" "medical_records" {
  description             = "Envelope-encryption key for health-agent medical records — usage restricted to the ECS task role only"
  deletion_window_in_days = 30

  # Deliberately no "Enable IAM User Permissions" root-delegation statement: the root
  # principal below gets key ADMINISTRATION only (Describe/Get/List/Put/etc.), not
  # Encrypt/Decrypt/GenerateDataKey. That means no IAM policy elsewhere in this account
  # (including the GitHub Actions role's AdministratorAccess, or the execution role's own
  # kms:Decrypt on the AWS-managed SSM key) can ever decrypt this key's data, regardless of
  # what it's granted — only the ecs_task role, named directly below, can.
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "KeyAdministration"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action = [
          "kms:Describe*", "kms:Get*", "kms:List*", "kms:Put*", "kms:Update*",
          "kms:Revoke*", "kms:Disable*", "kms:Enable*", "kms:Delete*",
          "kms:TagResource", "kms:UntagResource", "kms:ScheduleKeyDeletion",
          "kms:CancelKeyDeletion", "kms:CreateAlias",
        ]
        Resource = "*"
      },
      {
        Sid       = "TaskRoleUsageOnly"
        Effect    = "Allow"
        Principal = { AWS = aws_iam_role.ecs_task.arn }
        Action    = ["kms:Encrypt", "kms:Decrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
        Resource  = "*"
      },
    ]
  })
}

resource "aws_kms_alias" "medical_records" {
  name          = "alias/health-agent-medical-records"
  target_key_id = aws_kms_key.medical_records.key_id
}

# ---- SSM parameters (secrets) ----

resource "aws_ssm_parameter" "groq_api_key" {
  name  = "/health-agent/groq-api-key"
  type  = "SecureString"
  value = var.groq_api_key
}

resource "aws_ssm_parameter" "anthropic_api_key" {
  name  = "/health-agent/anthropic-api-key"
  type  = "SecureString"
  value = var.anthropic_api_key
}

resource "aws_ssm_parameter" "gateway_token" {
  name  = "/health-agent/gateway-token"
  type  = "SecureString"
  value = var.gateway_token
}

resource "aws_ssm_parameter" "telegram_bot_token" {
  name  = "/health-agent/telegram-bot-token"
  type  = "SecureString"
  value = var.telegram_bot_token
}

# ---- IAM ----

resource "aws_iam_role" "ecs_task" {
  name = "health-agent-ecs-task"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "ecs_task" {
  role = aws_iam_role.ecs_task.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject"]
        Resource = [
          "${aws_s3_bucket.state.arn}/forum-posts.jsonl",
          "${aws_s3_bucket.state.arn}/medical-records/*",
        ]
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.state.arn}/openclaw-state/*"
      },
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.state.arn
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Encrypt", "kms:Decrypt", "kms:GenerateDataKey", "kms:DescribeKey"]
        Resource = aws_kms_key.medical_records.arn
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "arn:aws:logs:*:*:*"
      },
      {
        Effect   = "Allow"
        Action   = ["ssmmessages:CreateControlChannel", "ssmmessages:CreateDataChannel",
                    "ssmmessages:OpenControlChannel", "ssmmessages:OpenDataChannel"]
        Resource = "*"
      }
    ]
  })
}

resource "aws_iam_role" "ecs_execution" {
  name = "health-agent-ecs-execution"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ecs-tasks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ecs_execution" {
  role       = aws_iam_role.ecs_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

resource "aws_iam_role_policy" "ecs_execution_ssm" {
  role = aws_iam_role.ecs_execution.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["ssm:GetParameters", "kms:Decrypt"]
      Resource = [
        aws_ssm_parameter.groq_api_key.arn,
        aws_ssm_parameter.anthropic_api_key.arn,
        aws_ssm_parameter.gateway_token.arn,
        aws_ssm_parameter.telegram_bot_token.arn,
        "arn:aws:kms:${var.aws_region}:*:key/*"
      ]
    }]
  })
}

# ---- CloudWatch Logs ----

resource "aws_cloudwatch_log_group" "health_agent" {
  name              = "/ecs/health-agent"
  retention_in_days = 7
}

# ---- ECS Cluster + Service ----

resource "aws_ecs_cluster" "main" {
  name = "health-agent"
}

resource "aws_ecs_task_definition" "health_agent" {
  family                   = "health-agent"
  requires_compatibilities = ["FARGATE"]
  network_mode             = "awsvpc"
  cpu                      = "512"
  memory                   = "1024"
  execution_role_arn       = aws_iam_role.ecs_execution.arn
  task_role_arn            = aws_iam_role.ecs_task.arn

  container_definitions = jsonencode([{
    name      = "health-agent"
    image     = var.ecr_image_uri
    essential = true

    portMappings = [{ containerPort = var.gateway_port, protocol = "tcp" }]

    environment = [
      { name = "STATE_BUCKET",                value = aws_s3_bucket.state.bucket },
      { name = "AWS_DEFAULT_REGION",           value = var.aws_region },
      { name = "MEDICAL_RECORDS_KMS_KEY_ID",   value = aws_kms_alias.medical_records.name },
      { name = "TELEGRAM_CHAT_ID",             value = var.telegram_chat_id },
    ]

    secrets = [
      { name = "GROQ_API_KEY",            valueFrom = aws_ssm_parameter.groq_api_key.arn },
      { name = "ANTHROPIC_API_KEY",       valueFrom = aws_ssm_parameter.anthropic_api_key.arn },
      { name = "OPENCLAW_GATEWAY_TOKEN",  valueFrom = aws_ssm_parameter.gateway_token.arn },
      { name = "TELEGRAM_BOT_TOKEN",      valueFrom = aws_ssm_parameter.telegram_bot_token.arn },
    ]

    logConfiguration = {
      logDriver = "awslogs"
      options = {
        "awslogs-group"         = aws_cloudwatch_log_group.health_agent.name
        "awslogs-region"        = var.aws_region
        "awslogs-stream-prefix" = "ecs"
      }
    }
  }])
}

resource "aws_ecs_service" "health_agent" {
  name            = "health-agent"
  cluster         = aws_ecs_cluster.main.id
  task_definition = aws_ecs_task_definition.health_agent.arn
  desired_count   = 1
  launch_type     = "FARGATE"

  network_configuration {
    subnets          = [aws_subnet.public.id]
    security_groups  = [aws_security_group.task.id]
    assign_public_ip = true
  }

  load_balancer {
    target_group_arn = aws_lb_target_group.gateway.arn
    container_name   = "health-agent"
    container_port   = var.gateway_port
  }

  # Bumped generously while the exact runtime-setup bottleneck is still being diagnosed via
  # the entrypoint's new timing logs (see docker-entrypoint.sh) — unblocks testing now rather
  # than continuing to chase startup time via trial and error.
  health_check_grace_period_seconds = 240

  # desired_count is 1, and both old+new tasks share the same Telegram bot token — a
  # standard rolling deployment (which briefly runs both at once) causes them to fight over
  # Telegram's getUpdates long-poll ("terminated by other getUpdates request"). Stop-then-start
  # avoids that overlap entirely, at the cost of a few seconds of downtime per deploy (fine for
  # a personal single-instance service).
  deployment_minimum_healthy_percent = 0
  deployment_maximum_percent         = 100

  force_new_deployment   = true
  enable_execute_command = true

  depends_on = [aws_iam_role_policy.ecs_task, aws_lb_listener.http]
}

# ---- Billing alarms & guardrails ----

resource "aws_sns_topic" "billing" {
  name = "health-agent-billing-alerts"
}

resource "aws_sns_topic_subscription" "billing_email" {
  topic_arn = aws_sns_topic.billing.arn
  protocol  = "email"
  endpoint  = var.billing_alert_email
}

resource "aws_cloudwatch_metric_alarm" "billing_warning" {
  alarm_name          = "health-agent-billing-warning"
  namespace           = "AWS/Billing"
  metric_name         = "EstimatedCharges"
  statistic           = "Maximum"
  period              = 86400
  evaluation_periods  = 1
  threshold           = var.monthly_budget_usd * 0.8
  comparison_operator = "GreaterThanThreshold"
  alarm_actions       = [aws_sns_topic.billing.arn]
  dimensions          = { Currency = "USD" }
  treat_missing_data  = "notBreaching"
}

resource "aws_budgets_budget" "monthly" {
  name         = "health-agent-monthly"
  budget_type  = "COST"
  time_unit    = "MONTHLY"
  limit_amount = var.monthly_budget_usd
  limit_unit   = "USD"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.billing_alert_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.billing_alert_email]
  }
}

resource "aws_iam_policy" "ecs_deny" {
  name = "health-agent-ecs-deny"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Deny"
      Action   = ["ecs:RunTask", "ecs:StartTask", "ecs:UpdateService"]
      Resource = "*"
    }]
  })
}

resource "aws_iam_role" "budget_action" {
  name = "health-agent-budget-action"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "budgets.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "budget_action_deny" {
  role       = aws_iam_role.budget_action.name
  policy_arn = aws_iam_policy.ecs_deny.arn
}

resource "aws_budgets_budget_action" "ecs_hard_stop" {
  budget_name       = aws_budgets_budget.monthly.name
  action_type       = "APPLY_IAM_POLICY"
  approval_model    = "AUTOMATIC"
  notification_type = "ACTUAL"

  action_threshold {
    action_threshold_type  = "PERCENTAGE"
    action_threshold_value = 120
  }

  definition {
    iam_action_definition {
      policy_arn = aws_iam_policy.ecs_deny.arn
      roles      = [aws_iam_role.ecs_task.name]
    }
  }

  subscriber {
    address           = var.billing_alert_email
    subscription_type = "EMAIL"
  }

  execution_role_arn = aws_iam_role.budget_action.arn
}

# ---- GitHub Actions OIDC ----

# Reused, not created: AWS allows only one OIDC provider per URL per account, and
# job-scout's Terraform already created this one for token.actions.githubusercontent.com.
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

resource "aws_iam_role" "github_actions" {
  name = "health-agent-github-actions"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = data.aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        }
        StringLike = {
          "token.actions.githubusercontent.com:sub" = "repo:${var.github_repo}:ref:refs/heads/main"
        }
      }
    }]
  })
}

# Broad for a personal project — scope down if needed
resource "aws_iam_role_policy_attachment" "github_actions_admin" {
  role       = aws_iam_role.github_actions.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

# ---- Outputs ----

output "ecr_repository_url"      { value = aws_ecr_repository.health_agent.repository_url }
output "ecs_cluster"             { value = aws_ecs_cluster.main.name }
output "state_bucket"            { value = aws_s3_bucket.state.bucket }
output "github_actions_role_arn" { value = aws_iam_role.github_actions.arn }
output "alb_dns_name"            { value = aws_lb.gateway.dns_name }
output "cloudfront_domain_name"  { value = aws_cloudfront_distribution.gateway.domain_name }
output "kms_key_arn"             { value = aws_kms_key.medical_records.arn }
