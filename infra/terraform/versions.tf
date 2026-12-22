# Which Terraform and which providers this code needs.
# The versions are pinned, so `terraform init` tomorrow downloads the same code as today
# (the exact provider build is also locked in .terraform.lock.hcl, which is committed).
terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.7"
    }
  }

  # Where Terraform keeps its state (the list of what it created).
  # Local file by default. For a team, keep it in S3 so everyone shares one state,
  # and S3 locking stops two people running `apply` at the same time:
  #
  # backend "s3" {
  #   bucket       = "taskflow-terraform-state-<ACCOUNT_ID>"
  #   key          = "eks/terraform.tfstate"
  #   region       = "us-east-1"
  #   use_lockfile = true
  #   encrypt      = true
  # }
}

provider "aws" {
  region = var.region

  # Every resource gets these tags: easy to find what this project costs.
  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
    }
  }
}
