# Everything you might want to change lives here (lesson: Terraform Variables).
# Override in a terraform.tfvars file (see example.tfvars) instead of editing code.

variable "project" {
  description = "Name used for the cluster and as a prefix for every resource"
  type        = string
  default     = "taskflow"
}

variable "region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "kubernetes_version" {
  description = "EKS Kubernetes version (check: aws eks describe-cluster-versions)"
  type        = string
  default     = "1.36"
}

variable "api_allowed_cidrs" {
  description = "Who may reach the Kubernetes API from the internet - your own IP, e.g. [\"203.0.113.10/32\"] (curl ifconfig.me)"
  type        = list(string)
  # No default on purpose: you must decide this. Found by the Trivy scan (AWS-0041).

  validation {
    condition     = length(var.api_allowed_cidrs) > 0 && !contains(var.api_allowed_cidrs, "0.0.0.0/0")
    error_message = "Give at least one CIDR, and not 0.0.0.0/0 (that opens the API to the whole internet)."
  }
}

variable "vpc_cidr" {
  description = "IP range of the whole VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "app_instance_types" {
  description = "EC2 types for the app nodes (frontend, backend, monitoring)"
  type        = list(string)
  default     = ["t3.medium"]
}

variable "db_instance_type" {
  description = "EC2 type for the database node"
  type        = string
  default     = "t3.medium"
}

variable "domain_name" {
  description = "Route53 hosted zone that ExternalDNS may manage (e.g. example.com). Empty = no DNS"
  type        = string
  default     = ""
}

variable "backup_bucket_force_destroy" {
  description = "Let `terraform destroy` delete the backup bucket even if it has backups. Keep false in real production"
  type        = bool
  default     = false
}
