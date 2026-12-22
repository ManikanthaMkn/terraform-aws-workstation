output "workstation_instance_id" {
  description = "EC2 workstation instance ID"
  value       = aws_instance.workstation.id
}

output "workstation_public_ip" {
  description = "EC2 workstation public IP"
  value       = aws_instance.workstation.public_ip
}

output "workstation_public_dns" {
  description = "EC2 workstation public DNS"
  value       = aws_instance.workstation.public_dns
}

output "workstation_ami_id" {
  description = "AMI used for the workstation"
  value       = aws_instance.workstation.ami
}

output "eks_cluster_name" {
  description = "EKS cluster name"
  value       = var.eks_cluster_name
}

output "aws_region" {
  description = "AWS region"
  value       = var.aws_region
}