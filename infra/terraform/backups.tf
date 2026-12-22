# S3 bucket for the daily database backups + the IAM role the backup pod uses.
# Written with plain resources (no module) so every piece is visible.

resource "aws_s3_bucket" "backups" {
  # Bucket names are global across all of AWS -> add the account ID
  bucket        = "${local.name}-backups-${data.aws_caller_identity.current.account_id}"
  force_destroy = var.backup_bucket_force_destroy
}

# Nobody on the internet can ever read the backups
resource "aws_s3_bucket_public_access_block" "backups" {
  bucket                  = aws_s3_bucket.backups.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# Encrypted at rest
resource "aws_s3_bucket_server_side_encryption_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Lifecycle from the project spec: cheaper storage as backups get older, then delete.
#   day 0-29:  S3 Standard          (restore in seconds)
#   day 30-59: S3 Standard-IA       (cheaper, a fee per read)
#   day 60-89: S3 Glacier Flexible  (much cheaper, restore takes hours)
#   day 90:    deleted
resource "aws_s3_bucket_lifecycle_configuration" "backups" {
  bucket = aws_s3_bucket.backups.id

  rule {
    id     = "backup-retention"
    status = "Enabled"

    filter {
      prefix = "postgres/"
    }

    transition {
      days          = 30
      storage_class = "STANDARD_IA"
    }
    transition {
      days          = 60
      storage_class = "GLACIER"
    }
    expiration {
      days = 90
    }
  }
}

# IRSA role for the backup CronJob (ServiceAccount production/database-backup).
# Least privilege: only this bucket, only the backup folder, no delete.
module "db_backup_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts"
  version = "6.12.0"

  # This exact name is in values/production/database.yaml
  name            = "${local.name}-db-backup"
  use_name_prefix = false

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["production:database-backup"]
    }
  }

  create_inline_policy = true
  inline_policy_permissions = {
    ListBucket = {
      actions   = ["s3:ListBucket"]
      resources = [aws_s3_bucket.backups.arn]
    }
    ReadWriteBackups = {
      actions   = ["s3:PutObject", "s3:GetObject"]
      resources = ["${aws_s3_bucket.backups.arn}/postgres/*"]
    }
  }
}
