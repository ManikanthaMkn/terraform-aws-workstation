variable "project" {
  description = "Project name"
  type        = string
  default     = "roboshop"
}

variable "environment" {
  description = "Environment name"
  type        = string
  default     = "dev"
}

variable "aws_access_key" {
  description = "AWS Access Key ID"
  type        = string
  sensitive   = true
}

variable "aws_secret_key" {
  description = "AWS Secret Access Key"
  type        = string
  sensitive   = true
}

variable "ssh_password" {
  description = "SSH password for ec2-user"
  type        = string
  sensitive   = true

  validation {
    condition     = length(var.ssh_password) >= 12
    error_message = "SSH password must contain at least 12 characters."
  }
}

variable "ssh_allowed_cidr" {
  description = "Public IP CIDR allowed to access SSH"
  type        = string
  default     = "REPLACE_WITH_YOUR_PUBLIC_IP/32"
}

variable "subnet_id" {
  description = "Existing AWS subnet ID"
  type        = string
  default     = "subnet-0241e18bac093f6cc"
}

variable "eks_repo_url" {
  description = "EKS configuration repository"
  type        = string
  default     = "https://github.com/ManikanthaMkn/eksctl.git"
}

variable "eks_cluster_name" {
  description = "EKS cluster name"
  type        = string
  default     = "roboshop"
}

variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

# variable "project" {
#   default = "roboshop"
# }

# variable "environment" {
#   default = "dev"
# }

# variable "aws_access_key" {
#   description = "AWS Access Key ID for configuring the workstation"
#   type        = string
#   sensitive   = true
# }

# variable "aws_secret_key" {
#   description = "AWS Secret Access Key for configuring the workstation"
#   type        = string
#   sensitive   = true
# }

# variable "ssh_password" {
#   description = "SSH password for ec2-user to run destroy-time provisioner"
#   type        = string
#   sensitive   = true
# }