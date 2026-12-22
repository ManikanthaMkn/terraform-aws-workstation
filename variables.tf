variable "project" {
  description = "Project name used in resource tags."
  type        = string
  default     = "roboshop"
}

variable "environment" {
  description = "Environment name used in resource tags."
  type        = string
  default     = "dev"
}

variable "aws_access_key" {
  description = "AWS access key used by the AWS provider and workstation."
  type        = string
  sensitive   = true
}

variable "aws_secret_key" {
  description = "AWS secret key used by the AWS provider and workstation."
  type        = string
  sensitive   = true
}

variable "ssh_password" {
  description = "SSH password for ec2-user, used by the destroy-time provisioner."
  type        = string
  sensitive   = true
}

variable "ssh_allowed_cidr" {
  description = "CIDR allowed to SSH to the workstation. Replace the default with your public IP/32."
  type        = string
  default     = "0.0.0.0/0"
}