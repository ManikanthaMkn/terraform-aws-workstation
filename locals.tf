locals {
  ami_id = data.aws_ami.joindevops.id

  common_tags = {
    Project     = var.project
    Environment = var.environment
    Terraform   = "true"
  }

  workstation_name = "${var.project}-${var.environment}-workstation"
}

# locals {
#   ami_id = data.aws_ami.joindevops.id
#   common_tags = {
#     Project     = var.project
#     Environment = var.environment
#     Terraform   = "true"
#   }
# }