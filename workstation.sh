#!/bin/bash
set -e

# Disk expansion
growpart /dev/nvme0n1 4
lvextend -L +30G /dev/RootVG/varVol
xfs_growfs /var

# Install required packages
dnf install -y git curl wget unzip tar gzip dnf-plugins-core

# Docker
dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
dnf install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

systemctl enable --now docker
usermod -aG docker ec2-user

# AWS CLI v2
curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" \
  -o /tmp/awscliv2.zip

unzip -q /tmp/awscliv2.zip -d /tmp
/tmp/aws/install --update

/usr/local/bin/aws --version

# eksctl
ARCH=amd64
PLATFORM=$(uname -s)_$ARCH

curl -fsSLO "https://github.com/eksctl-io/eksctl/releases/latest/download/eksctl_$${PLATFORM}.tar.gz"
tar -xzf "eksctl_$${PLATFORM}.tar.gz" -C /tmp
rm -f "eksctl_$${PLATFORM}.tar.gz"

install -m 0755 /tmp/eksctl /usr/local/bin/eksctl
rm -f /tmp/eksctl

# kubectl
curl -fsSLO https://s3.us-west-2.amazonaws.com/amazon-eks/1.35.2/2026-02-27/bin/linux/amd64/kubectl
install -m 0755 kubectl /usr/local/bin/kubectl
rm -f kubectl

# kubens
curl -fsSLo /usr/local/bin/kubens \
  https://raw.githubusercontent.com/ahmetb/kubectx/master/kubens
chmod +x /usr/local/bin/kubens

# k9s
curl -fsSLO "https://github.com/derailed/k9s/releases/latest/download/k9s_Linux_amd64.tar.gz"
tar -xzf k9s_Linux_amd64.tar.gz -C /tmp
install -m 0755 /tmp/k9s /usr/local/bin/k9s
rm -f k9s_Linux_amd64.tar.gz /tmp/k9s

# Helm 3
curl -fsSL -o /tmp/get_helm.sh \
  https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3

chmod 700 /tmp/get_helm.sh
/tmp/get_helm.sh

# AWS CLI configure for ec2-user
mkdir -p /home/ec2-user/.aws

cat <<EOF > /home/ec2-user/.aws/credentials
[default]
aws_access_key_id = ${aws_access_key}
aws_secret_access_key = ${aws_secret_key}
EOF

cat <<EOF > /home/ec2-user/.aws/config
[default]
region = us-east-1
output = json
EOF

chown -R ec2-user:ec2-user /home/ec2-user/.aws
chmod 600 /home/ec2-user/.aws/credentials
chmod 600 /home/ec2-user/.aws/config

# Clone eksctl repository
cd /home/ec2-user

sudo -u ec2-user git clone \
  https://github.com/ManikanthaMkn/eksctl.git \
  /home/ec2-user/eksctl

cd /home/ec2-user/eksctl

# Create EKS cluster
sudo -u ec2-user /usr/local/bin/eksctl create cluster -f eks.yaml

# Configure kubectl authentication
sudo -u ec2-user /usr/local/bin/aws eks update-kubeconfig \
  --region us-east-1 \
  --name roboshop

# Verify Kubernetes nodes
sudo -u ec2-user /usr/local/bin/kubectl get nodes


# #!/bin/bash

# growpart /dev/nvme0n1 4
# lvextend -L +30G /dev/RootVG/varVol
# xfs_growfs /var

# # Docker
# dnf -y install dnf-plugins-core
# dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
# dnf install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin -y
# systemctl start docker
# systemctl enable docker
# usermod -aG docker ec2-user

# # eksctl
# ARCH=amd64
# PLATFORM=$(uname -s)_$ARCH

# curl -sLO "https://github.com/eksctl-io/eksctl/releases/latest/download/eksctl_$PLATFORM.tar.gz"
# tar -xzf eksctl_$PLATFORM.tar.gz -C /tmp && rm eksctl_$PLATFORM.tar.gz
# sudo install -m 0755 /tmp/eksctl /usr/local/bin && rm /tmp/eksctl

# # kubectl
# curl -O https://s3.us-west-2.amazonaws.com/amazon-eks/1.35.2/2026-02-27/bin/linux/amd64/kubectl
# chmod +x ./kubectl
# cp kubectl /usr/local/bin/kubectl

# # kubens (part of kubectx)
# curl -sLo /usr/local/bin/kubens https://raw.githubusercontent.com/ahmetb/kubectx/master/kubens
# chmod +x /usr/local/bin/kubens

# # k9s
# curl -sLO "https://github.com/derailed/k9s/releases/latest/download/k9s_Linux_amd64.tar.gz"
# tar -xzf k9s_Linux_amd64.tar.gz -C /tmp && rm k9s_Linux_amd64.tar.gz
# sudo install -m 0755 /tmp/k9s /usr/local/bin && rm /tmp/k9s

# # helm3
# curl -fsSL -o get_helm.sh https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3
# chmod 700 get_helm.sh
# ./get_helm.sh

# # AWS CLI configure for ec2-user
# mkdir -p /home/ec2-user/.aws
# cat <<EOF > /home/ec2-user/.aws/credentials
# [default]
# aws_access_key_id = ${aws_access_key}
# aws_secret_access_key = ${aws_secret_key}
# EOF

# cat <<EOF > /home/ec2-user/.aws/config
# [default]
# region = us-east-1
# output = json
# EOF

# chown -R ec2-user:ec2-user /home/ec2-user/.aws
# chmod 600 /home/ec2-user/.aws/credentials
# chmod 600 /home/ec2-user/.aws/config

# # Clone eksctl repo and create EKS cluster
# cd /home/ec2-user
# sudo -u ec2-user git clone https://github.com/ManikanthaMkn/eksctl.git
# cd eksctl
# sudo -u ec2-user /usr/local/bin/eksctl create cluster -f eks.yaml

# # Authenticate kubectl with the cluster
# sudo -u ec2-user aws eks update-kubeconfig --region us-east-1 --name roboshop
# sudo -u ec2-user /usr/local/bin/kubectl get nodes