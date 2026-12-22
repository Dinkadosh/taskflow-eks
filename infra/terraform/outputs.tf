# What `terraform apply` prints at the end - the values the next steps need.

output "cluster_name" {
  value = module.eks.cluster_name
}

output "configure_kubectl" {
  description = "Run this to point kubectl at the new cluster"
  value       = "aws eks update-kubeconfig --region ${var.region} --name ${module.eks.cluster_name}"
}

output "backup_bucket" {
  value = aws_s3_bucket.backups.bucket
}

output "db_backup_role_arn" {
  description = "Goes in values/production/database.yaml (backup.serviceAccount annotation)"
  value       = module.db_backup_irsa.arn
}

output "external_secrets_role_arn" {
  value = module.external_secrets_irsa.arn
}

output "external_dns_role_arn" {
  value = var.domain_name == "" ? null : module.external_dns_irsa.arn
}

output "db_secret_name" {
  value = aws_secretsmanager_secret.db.name
}

output "karpenter_node_role_name" {
  description = "Goes in Karpenter's EC2NodeClass (spec.role)"
  value       = module.karpenter.node_iam_role_name
}

output "karpenter_queue_name" {
  description = "Goes in the Karpenter Helm values (settings.interruptionQueue)"
  value       = module.karpenter.queue_name
}
