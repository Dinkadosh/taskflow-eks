# Copy to terraform.tfvars and change what you need (terraform.tfvars is git-ignored).
project            = "taskflow"
region             = "us-east-1"
kubernetes_version = "1.36"
app_instance_types = ["t3.medium"]
db_instance_type   = "t3.medium"

# Your public IP (curl ifconfig.me) - only it may reach the Kubernetes API
api_allowed_cidrs = ["203.0.113.10/32"]

# Leave empty if you have no domain in Route53
domain_name = ""
