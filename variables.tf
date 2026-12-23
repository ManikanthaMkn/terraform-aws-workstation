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
  description = "AWS access key used by Terraform and the workstation bootstrap."
  type        = string
  sensitive   = true
}

variable "aws_secret_key" {
  description = "AWS secret key used by Terraform and the workstation bootstrap."
  type        = string
  sensitive   = true
}

variable "ssh_password" {
  description = "Password configured only for ec2-user on the workstation EC2."
  type        = string
  sensitive   = true
}

# Keep this out of terraform.tfvars: the file must contain only the three
# credentials above. For better security, change this default to your public
# IPv4 address followed by /32.
variable "ssh_allowed_cidr" {
  description = "CIDR allowed to SSH to the workstation."
  type        = string
  default     = "0.0.0.0/0"
}