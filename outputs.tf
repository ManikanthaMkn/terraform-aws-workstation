output "workstation_instance_id" {
  description = "EC2 instance ID of the DevOps workstation."
  value       = aws_instance.workstation.id
}

output "workstation_public_ip" {
  description = "Public IPv4 address for MobaXterm/SSH access to the workstation."
  value       = aws_instance.workstation.public_ip
}

output "workstation_ssh_command" {
  description = "SSH command for connecting to the workstation."
  value       = "ssh ec2-user@${aws_instance.workstation.public_ip}"
}