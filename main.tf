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
    aws_access_key  = var.aws_access_key
    aws_secret_key  = var.aws_secret_key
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

# This resource depends on the workstation public IP, so Terraform destroys it
# before deleting the EC2 instance. Its destroy provisioner removes EKS first.
resource "terraform_data" "cluster_destroy" {
  input = {
    host     = aws_instance.workstation.public_ip
    password = var.ssh_password
  }

  # Wait for cloud-init (including EKS creation) to finish before apply succeeds.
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
      timeout  = "60m"
    }
  }

  # On destroy, the same ssh_password is used to connect to ec2-user.
  # Any AWS authentication/API error must fail the provisioner; do not silently
  # skip EKS deletion unless AWS explicitly reports that the cluster is absent.
  provisioner "remote-exec" {
    when = destroy

    inline = [
      "set -eu",
      "export HOME=/home/ec2-user",
      "export PATH=/usr/local/bin:/usr/bin:/bin",
      "export AWS_PROFILE=default",
      "export AWS_DEFAULT_REGION=us-east-1",
      "export AWS_SHARED_CREDENTIALS_FILE=/home/ec2-user/.aws/credentials",
      "export AWS_CONFIG_FILE=/home/ec2-user/.aws/config",
      "export AWS_EC2_METADATA_DISABLED=true",
      "test -s /home/ec2-user/.aws/credentials",
      "/usr/local/bin/aws sts get-caller-identity",
      "if /usr/local/bin/aws eks describe-cluster --region us-east-1 --name roboshop >/tmp/roboshop-eks-describe.json 2>/tmp/roboshop-eks-describe.err; then",
      "  test -x /usr/local/bin/eksctl",
      "  /usr/local/bin/eksctl delete cluster --region us-east-1 --name roboshop --wait",
      "else",
      "  if grep -Eq 'ResourceNotFoundException|No cluster found' /tmp/roboshop-eks-describe.err; then",
      "    echo 'EKS cluster roboshop does not exist; skipping cluster deletion.'",
      "  else",
      "    cat /tmp/roboshop-eks-describe.err",
      "    exit 1",
      "  fi",
      "fi"
    ]

    connection {
      type     = "ssh"
      host     = self.input.host
      user     = "ec2-user"
      password = self.input.password
      timeout  = "10m"
    }
  }
}