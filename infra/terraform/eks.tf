# The Kubernetes cluster (EKS) and its nodes.
# AWS runs the control plane for us; we only define the worker nodes.
module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name               = local.name
  kubernetes_version = var.kubernetes_version

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets # nodes live in the private subnets

  # kubectl from your laptop reaches the API over the internet, but ONLY from
  # the IPs in var.api_allowed_cidrs, and every call still needs IAM credentials.
  # Nodes talk to the API privately, inside the VPC.
  endpoint_public_access       = true
  endpoint_public_access_cidrs = var.api_allowed_cidrs
  endpoint_private_access      = true

  # Whoever runs `terraform apply` becomes cluster admin
  enable_cluster_creator_admin_permissions = true

  # IRSA: lets a Kubernetes ServiceAccount use an IAM role (no access keys in the cluster)
  enable_irsa = true

  # Add-ons AWS installs and keeps updated
  addons = {
    coredns    = {}
    kube-proxy = {}
    vpc-cni = {
      before_compute = true # networking must exist before the first node starts
    }
    eks-pod-identity-agent = {
      before_compute = true # Karpenter uses EKS Pod Identity
    }
    aws-ebs-csi-driver = {
      # Creates EBS disks for PersistentVolumeClaims (Postgres, Prometheus)
      service_account_role_arn = module.ebs_csi_irsa.arn
    }
  }

  # Same split as on minikube: app nodes and a dedicated, tainted DB node
  eks_managed_node_groups = {
    app = {
      instance_types = var.app_instance_types
      min_size       = 2
      max_size       = 4
      desired_size   = 2
      labels = {
        role = "app"
      }
    }

    db = {
      instance_types = [var.db_instance_type]
      min_size       = 1
      max_size       = 1
      desired_size   = 1
      labels = {
        role = "db"
      }
      # Only pods that tolerate this taint (the database) may run here
      taints = {
        database = {
          key    = "workload"
          value  = "database"
          effect = "NO_SCHEDULE"
        }
      }
    }
  }

  # Karpenter finds the security group for its new nodes by this tag
  node_security_group_tags = {
    "karpenter.sh/discovery" = local.name
  }
}

# IAM role for the EBS CSI driver (IRSA): may create/attach/delete EBS volumes
module "ebs_csi_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts"
  version = "6.12.0"

  name                  = "${local.name}-ebs-csi"
  use_name_prefix       = false
  attach_ebs_csi_policy = true

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["kube-system:ebs-csi-controller-sa"]
    }
  }
}
