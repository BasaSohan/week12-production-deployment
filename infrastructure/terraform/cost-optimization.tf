# cost-optimization.tf
# AWS Cost Optimization resources: budgets, savings plans recommendations, tagging policies

# ── AWS Budget alert ─────────────────────────────────────────────────────────
resource "aws_budgets_budget" "monthly" {
  name         = "${var.project_name}-${var.environment}-monthly-budget"
  budget_type  = "COST"
  limit_amount = "1500"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  cost_filter {
    name   = "TagKeyValue"
    values = ["user:Project$${var.project_name}"]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = ["platform@ecommerce.com"]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = ["platform@ecommerce.com"]
  }
}

# ── S3 Intelligent Tiering on assets bucket ───────────────────────────────────
resource "aws_s3_bucket_intelligent_tiering_configuration" "assets" {
  bucket = aws_s3_bucket.assets.id
  name   = "EntireAssetsBucket"
  tiering { access_tier = "ARCHIVE_ACCESS";      days = 90 }
  tiering { access_tier = "DEEP_ARCHIVE_ACCESS"; days = 180 }
}

# ── Lifecycle rule on logs bucket ─────────────────────────────────────────────
resource "aws_s3_bucket_lifecycle_configuration" "logs_ia" {
  bucket = aws_s3_bucket.logs.id
  rule {
    id     = "logs-to-ia"
    status = "Enabled"
    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
    expiration { days = 90 }
  }
}

# ── CloudWatch Container Insights for EKS cost visibility ─────────────────────
resource "aws_cloudwatch_log_group" "eks_cluster" {
  name              = "/aws/eks/${var.project_name}-${var.environment}/cluster"
  retention_in_days = 7
}
