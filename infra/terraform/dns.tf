# IRSA role for ExternalDNS: creates DNS records in Route53 for our Ingresses.
# Only created when a domain is given (var.domain_name), and only for that zone.
module "external_dns_irsa" {
  source  = "terraform-aws-modules/iam/aws//modules/iam-role-for-service-accounts"
  version = "6.12.0"

  create = var.domain_name != ""

  name            = "${local.name}-external-dns"
  use_name_prefix = false

  attach_external_dns_policy    = true
  external_dns_hosted_zone_arns = [for z in data.aws_route53_zone.this : z.arn]

  oidc_providers = {
    main = {
      provider_arn               = module.eks.oidc_provider_arn
      namespace_service_accounts = ["external-dns:external-dns"]
    }
  }
}
