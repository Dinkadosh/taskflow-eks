# Data sources = READ information that already exists in AWS (lesson: Terraform Data Source).
# Nothing here is created.

# The availability zones of the region, so we don't hard-code "us-east-1a"
data "aws_availability_zones" "available" {
  state = "available"
}

# The account ID - used to make the bucket name unique
data "aws_caller_identity" "current" {}

# The DNS zone ExternalDNS will write records into (only if a domain was given)
data "aws_route53_zone" "this" {
  count = var.domain_name == "" ? 0 : 1
  name  = var.domain_name
}

locals {
  name = var.project
  azs  = slice(data.aws_availability_zones.available.names, 0, 2)
}
