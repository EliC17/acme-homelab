provider "aws" {
  region = "ap-southeast-2"
}

variable "billing_email" {
  type = string
}

resource "random_id" "suffix" {
  byte_length = 4
}

resource "aws_vpc" "acme_cloud" {
  cidr_block           = "172.16.0.0/16"
  enable_dns_hostnames = true
  enable_dns_support   = true
  tags                 = { Name = "acme-corp-cloud-vpc", Environment = "Lab" }
}

resource "aws_subnet" "private_subnet" {
  vpc_id            = aws_vpc.acme_cloud.id
  cidr_block        = "172.16.10.0/24"
  availability_zone = "ap-southeast-2a"
  tags              = { Name = "acme-private-subnet-1a" }
}

resource "aws_s3_bucket" "backups" {
  bucket        = "acme-corp-offsite-backups-${random_id.suffix.hex}"
  force_destroy = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "backups_enc" {
  bucket = aws_s3_bucket.backups.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "backups_block" {
  bucket                  = aws_s3_bucket.backups.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_lifecycle_configuration" "backups_lifecycle" {
  bucket = aws_s3_bucket.backups.id
  rule {
    id     = "expire-old-backups"
    status = "Enabled"
    filter {}
    expiration {
      days = 14
    }
  }
}

resource "aws_iam_user" "backup_agent" {
  name = "acme-onprem-backup-agent"
}

resource "aws_iam_access_key" "backup_agent_key" {
  user = aws_iam_user.backup_agent.name
}

resource "aws_iam_user_policy" "backup_s3_write_only" {
  name = "AllowS3BackupPutOnly"
  user = aws_iam_user.backup_agent.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:PutObject", "s3:ListBucket"]
      Resource = [aws_s3_bucket.backups.arn, "${aws_s3_bucket.backups.arn}/*"]
    }]
  })
}

resource "aws_budgets_budget" "lab_guardrail" {
  name         = "acme-lab-1-dollar-limit"
  budget_type  = "COST"
  limit_amount = "1.0"
  limit_unit   = "USD"
  time_unit    = "MONTHLY"
  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.billing_email]
  }
}

output "s3_bucket_name" {
  value = aws_s3_bucket.backups.bucket
}

output "backup_iam_access_key" {
  value     = aws_iam_access_key.backup_agent_key.id
  sensitive = true
}

output "backup_iam_secret_key" {
  value     = aws_iam_access_key.backup_agent_key.secret
  sensitive = true
}
