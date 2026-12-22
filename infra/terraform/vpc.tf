# The network (lesson: Creating VPC and Subnet - here with the official VPC module).
#
#   VPC 10.0.0.0/16, in 2 availability zones:
#   - public subnets:  load balancers + the NAT gateway (have a route to the internet gateway)
#   - private subnets: all EKS nodes (no public IP; go out through NAT)
#
# 2 AZs = if one data center fails, the other keeps running.
module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name = local.name
  cidr = var.vpc_cidr
  azs  = local.azs

  # cidrsubnet = cut the /16 into /20 pieces: 10.0.0.0/20, 10.0.16.0/20, ...
  private_subnets = [for i, az in local.azs : cidrsubnet(var.vpc_cidr, 4, i)]
  public_subnets  = [for i, az in local.azs : cidrsubnet(var.vpc_cidr, 4, i + 8)]

  # One NAT gateway instead of one per AZ: saves ~$32/month.
  # The trade-off: if that AZ fails, private nodes lose internet access.
  enable_nat_gateway = true
  single_nat_gateway = true

  # Tags that tell AWS where to put load balancers...
  public_subnet_tags = {
    "kubernetes.io/role/elb" = 1
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = 1
    # ...and tell Karpenter which subnets new nodes may use
    "karpenter.sh/discovery" = local.name
  }
}
