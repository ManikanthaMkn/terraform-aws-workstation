resource "aws_security_group" "workstation" {
  name        = "${local.workstation_name}-sg"
  description = "Security group for the DevOps workstation"

  ingress {
    description = "SSH access to the workstation"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.ssh_allowed_cidr]
  }

  egress {
    description      = "Allow outbound traffic"
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = merge(local.common_tags, {
    Name = "${local.workstation_name}-sg"
  })
}

resource "aws_instance" "workstation" {
  ami                         = local.ami_id
  instance_type               = "t3.micro"
  vpc_security_group_ids      = [aws_security_group.workstation.id]
  associate_public_ip_address = true

  user_data = templatefile("${path.module}/workstation.sh", {
    aws_access_key   = var.aws_access_key
    aws_secret_key   = var.aws_secret_key
    ssh_password_b64 = base64encode(var.ssh_password)
  })

  user_data_replace_on_change = true

  root_block_device {
    volume_size           = 50
    volume_type           = "gp3"
    delete_on_termination = true

    tags = merge(local.common_tags, {
      Name = local.workstation_name
    })
  }

  tags = merge(local.common_tags, {
    Name = local.workstation_name
  })
}

# This resource must be destroyed before the EC2 instance because its input
# references the workstation public IP. It deletes the EKS cluster first.
resource "terraform_data" "cluster_destroy" {
  input = {
    host     = aws_instance.workstation.public_ip
    password = var.ssh_password
  }

  # Wait for cloud-init to finish so apply does not report success while
  # the workstation bootstrap or EKS creation is still running.
  provisioner "remote-exec" {
    inline = [
      "sudo cloud-init status --wait",
      "sudo test -s /var/log/workstation-bootstrap.log",
      "sudo tail -n 25 /var/log/workstation-bootstrap.log"
    ]

    connection {
      type     = "ssh"
      host     = self.input.host
      user     = "ec2-user"
      password = self.input.password
      timeout  = "20m"
    }
  }

  provisioner "remote-exec" {
    when = destroy

    inline = [
      "export HOME=/home/ec2-user",
      "export PATH=/usr/local/bin:/usr/bin:/bin",
      "export AWS_PROFILE=default",
      "export AWS_SHARED_CREDENTIALS_FILE=/home/ec2-user/.aws/credentials",
      "export AWS_CONFIG_FILE=/home/ec2-user/.aws/config",
      "export AWS_EC2_METADATA_DISABLED=true",
      "test -s /home/ec2-user/.aws/credentials",
      "/usr/local/bin/aws sts get-caller-identity",
      "if /usr/local/bin/aws eks describe-cluster --region us-east-1 --name roboshop >/dev/null 2>&1; then /usr/local/bin/eksctl delete cluster --region us-east-1 --name roboshop --wait; else echo 'EKS cluster roboshop does not exist; skipping cluster deletion.'; fi"
    ]

    connection {
      type     = "ssh"
      host     = self.input.host
      user     = "ec2-user"
      password = self.input.password
      timeout  = "5m"
    }
  }
}