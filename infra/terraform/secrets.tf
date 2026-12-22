# The database password lives in AWS Secrets Manager - not in Git, not in values files.
# ExternalSecrets (running in the cluster) copies it into a Kubernetes Secret
# named db-credentials, the same name the charts already use locally.

resource "random_password" "db" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "db" {
  name        = "${local.name}/db-credentials"
  description = "PostgreSQL credentials for the TaskFlow app"
}

resource "aws_secretsmanager_secret_version" "db" {
  secret_id = aws_secretsmanager_secret.db.id
  secret_string = jsonencode({
    username         = "app"
    password         = random_password.db.result
    "admin-password" = random_password.db_admin.result
  })
}

resource "random_password" "db_admin" {
  length  = 32
  special = false
}

# IRSA role for ExternalSecrets: may READ only this one secret
module "external_secrets_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts"
  version = "6.12.0"

  name            = "${local.name}-external-secrets"
  use_name_prefix = false

  attach_external_secrets_policy        = true
  external_secrets_secrets_manager_arns = [aws_secretsmanager_secret.db.arn]

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["external-secrets:external-secrets"]
    }
  }
}
