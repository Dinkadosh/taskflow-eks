# Karpenter = adds EC2 nodes when pods are Pending (HPA adds pods, Karpenter adds servers),
# and removes empty nodes to save money.
#
# This creates what Karpenter needs in AWS:
#   - an IAM role for the Karpenter controller (via EKS Pod Identity)
#   - an IAM role + access entry for the nodes it launches
#   - an SQS queue so it hears about Spot interruptions early
# Karpenter itself (the Helm chart) and its NodePool are installed in the cluster afterwards.
module "karpenter" {
  source  = "terraform-aws-modules/eks/aws//modules/karpenter"
  version = "21.30.2"

  cluster_name = module.eks.cluster_name

  # Karpenter runs in kube-system with ServiceAccount "karpenter"
  namespace       = "kube-system"
  service_account = "karpenter"

  create_pod_identity_association = true

  # Nodes Karpenter launches may be managed by SSM (no SSH keys needed)
  node_iam_role_additional_policies = {
    AmazonSSMManagedInstanceCore = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  }
}
