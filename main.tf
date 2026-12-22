# --------------------------------------------------
# Security Group
# --------------------------------------------------

resource "aws_security_group" "workstation" {
  name        = "${local.workstation_name}-sg"
  description = "Security group for DevOps workstation"
  vpc_id      = data.aws_subnet.workstation.vpc_id

  # SSH access only from the configured public IP/CIDR
  ingress {
    description = "SSH access"
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = [var.ssh_allowed_cidr]
  }

  # Allow outbound traffic for package downloads and AWS access
  egress {
    description      = "Allow all outbound traffic"
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
  }

  tags = merge(
    {
      Name = "${local.workstation_name}-sg"
    },
    local.common_tags
  )

  lifecycle {
    create_before_destroy = true
  }
}


# --------------------------------------------------
# EC2 Workstation
# --------------------------------------------------

resource "aws_instance" "workstation" {
  ami                         = local.ami_id
  instance_type               = "t3.micro"
  subnet_id                   = var.subnet_id
  associate_public_ip_address = true

  vpc_security_group_ids = [
    aws_security_group.workstation.id
  ]

  user_data = templatefile("${path.module}/workstation.sh", {
    aws_access_key_b64 = base64encode(var.aws_access_key)
    aws_secret_key_b64 = base64encode(var.aws_secret_key)
    ssh_password_b64   = base64encode(var.ssh_password)
    eks_repo_url       = var.eks_repo_url
    aws_region         = var.aws_region
    eks_cluster_name   = var.eks_cluster_name
  })

  user_data_replace_on_change = true

  root_block_device {
    volume_size           = 50
    volume_type           = "gp3"
    delete_on_termination = true

    tags = merge(
      {
        Name = local.workstation_name
      },
      local.common_tags
    )
  }

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  tags = merge(
    {
      Name = local.workstation_name
    },
    local.common_tags
  )
}


# --------------------------------------------------
# Workstation Lifecycle
#
# Creation:
# Wait until cloud-init finishes all installations
# and EKS cluster creation.
#
# Destruction:
# Delete EKS cluster before EC2 termination.
# --------------------------------------------------

resource "terraform_data" "cluster_lifecycle" {
  input = {
    host             = aws_instance.workstation.public_ip
    password         = var.ssh_password
    cluster_name     = var.eks_cluster_name
    region           = var.aws_region
  }

  # Wait for the complete workstation bootstrap.
  provisioner "remote-exec" {
    inline = [
      "sudo cloud-init status --wait",
      "sudo cloud-init status --long"
    ]
  }

  # Delete EKS before terminating the EC2 workstation.
  provisioner "remote-exec" {
    when = destroy

    inline = [
      "set -e",
      "CLUSTERS=$(/usr/local/bin/aws eks list-clusters --region ${self.input.region} --query 'clusters[]' --output text)",
      "if printf '%s\\n' \"$CLUSTERS\" | tr '\\t' '\\n' | grep -Fxq '${self.input.cluster_name}'; then echo 'EKS cluster exists. Starting deletion.'; /usr/local/bin/eksctl delete cluster --name ${self.input.cluster_name} --region ${self.input.region} --wait; else echo 'EKS cluster does not exist. Skipping deletion.'; fi"
    ]
  }

  connection {
    type     = "ssh"
    host     = self.input.host
    user     = "ec2-user"
    password = self.input.password
    timeout  = "60m"
  }

  depends_on = [
    aws_instance.workstation
  ]
}

# resource "aws_instance" "workstation" {
#   ami           = local.ami_id
#   instance_type = "t3.micro"

#   # Explicitly select the existing subnet
#   subnet_id = "subnet-0241e18bac093f6cc"

#   vpc_security_group_ids = [aws_security_group.workstation.id]

#   user_data = templatefile("workstation.sh", {
#     aws_access_key = var.aws_access_key
#     aws_secret_key = var.aws_secret_key
#   })

#   root_block_device {
#     volume_size = 50
#     volume_type = "gp3"

#     tags = merge(
#       {
#         Name = "${var.project}-${var.environment}-workstation"
#       },
#       local.common_tags
#     )
#   }

#   tags = merge(
#     {
#       Name = "${var.project}-${var.environment}-workstation"
#     },
#     local.common_tags
#   )
# }

# resource "terraform_data" "cluster_destroy" {
#   input = {
#     host     = aws_instance.workstation.public_ip
#     password = var.ssh_password
#   }

#   provisioner "remote-exec" {
#     when = destroy

#     inline = [
#       "eksctl delete cluster -f /home/ec2-user/eksctl/eks.yaml --wait"
#     ]

#     connection {
#       type     = "ssh"
#       host     = self.input.host
#       user     = "ec2-user"
#       password = self.input.password
#     }
#   }
# }

# resource "aws_security_group" "workstation" {
#   name        = "allow-all-workstation"
#   description = "Allow TLS inbound traffic and all outbound traffic"

#   ingress {
#     from_port        = 0
#     to_port          = 0
#     protocol         = "-1"
#     cidr_blocks      = ["0.0.0.0/0"]
#     ipv6_cidr_blocks = ["::/0"]
#   }

#   egress {
#     from_port        = 0
#     to_port          = 0
#     protocol         = "-1"
#     cidr_blocks      = ["0.0.0.0/0"]
#     ipv6_cidr_blocks = ["::/0"]
#   }

#   tags = {
#     Name = "allow-all-workstation"
#   }

#   lifecycle {
#     create_before_destroy = true
#   }
# }