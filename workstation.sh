#!/bin/bash

set -Eeuo pipefail

# Set environment variables for cloud-init
export HOME=/root
export PATH="/usr/local/bin:/usr/local/sbin:/usr/bin:/usr/sbin:/bin:/sbin"

# ==================================================
# WORKSTATION INITIALIZATION
# ==================================================

echo "=================================================="
echo " Starting DevOps Workstation Setup"
echo "=================================================="

# ==================================================
# 1. GROW FILESYSTEM
# ==================================================

echo "========== Growing filesystem =========="

growpart /dev/nvme0n1 4
lvextend -L +30G /dev/RootVG/varVol
xfs_growfs /var

# ==================================================
# 2. INSTALL REQUIRED PACKAGES
# ==================================================

echo "========== Installing required packages =========="

dnf install -y \
    dnf-plugins-core \
    curl \
    unzip \
    tar \
    gzip \
    git

# ==================================================
# 3. INSTALL DOCKER
# ==================================================

echo "========== Installing Docker =========="

dnf config-manager --add-repo \
    https://download.docker.com/linux/rhel/docker-ce.repo

dnf install -y \
    docker-ce \
    docker-ce-cli \
    containerd.io \
    docker-buildx-plugin \
    docker-compose-plugin

systemctl enable --now docker

usermod -aG docker ec2-user

docker --version

# ==================================================
# 4. INSTALL AWS CLI V2
# ==================================================

echo "========== Installing AWS CLI v2 =========="

cd /tmp

curl -fL \
    https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip \
    -o awscliv2.zip

unzip -oq awscliv2.zip

./aws/install --update

rm -rf /tmp/aws /tmp/awscliv2.zip

/usr/local/bin/aws --version

# Make AWS CLI accessible to all users
ln -sf /usr/local/bin/aws /usr/bin/aws

# ==================================================
# 5. CONFIGURE AWS CREDENTIALS FOR EC2-USER
# ==================================================

echo "========== Configuring AWS credentials =========="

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

chmod 700 /home/ec2-user/.aws
chmod 600 /home/ec2-user/.aws/credentials
chmod 600 /home/ec2-user/.aws/config

# ==================================================
# 6. VERIFY AWS CREDENTIALS
# ==================================================

echo "========== Verifying AWS credentials =========="

sudo -H -u ec2-user /usr/local/bin/aws sts get-caller-identity

echo "AWS credentials verification successful"

# ==================================================
# 7. INSTALL EKSCTL
# ==================================================

echo "========== Installing eksctl =========="

ARCH=amd64
PLATFORM=$(uname -s)_$ARCH

cd /tmp

curl -fL \
    "https://github.com/eksctl-io/eksctl/releases/latest/download/eksctl_$${PLATFORM}.tar.gz" \
    -o eksctl.tar.gz

tar -xzf eksctl.tar.gz -C /tmp

install -m 0755 /tmp/eksctl /usr/local/bin/eksctl

rm -f /tmp/eksctl /tmp/eksctl.tar.gz

/usr/local/bin/eksctl version

# ==================================================
# 8. INSTALL KUBECTL
# ==================================================

echo "========== Installing kubectl =========="

# Keep kubectl within one minor version of the EKS cluster.
# This URL installs kubectl 1.37.0.

curl -fL \
    https://dl.k8s.io/release/v1.37.0/bin/linux/amd64/kubectl \
    -o /tmp/kubectl

install -m 0755 /tmp/kubectl /usr/local/bin/kubectl

rm -f /tmp/kubectl

/usr/local/bin/kubectl version --client

# ==================================================
# 9. INSTALL KUBENS
# ==================================================

echo "========== Installing kubens =========="

export HOME=/root

curl -fsSL \
    https://raw.githubusercontent.com/ahmetb/kubectx/master/kubens \
    -o /usr/local/bin/kubens

chmod 0755 /usr/local/bin/kubens

/usr/local/bin/kubens --help >/dev/null

echo "kubens installation successful"

# ==================================================
# 10. INSTALL K9S
# ==================================================

echo "========== Installing k9s =========="

cd /tmp

curl -fL \
    https://github.com/derailed/k9s/releases/latest/download/k9s_Linux_amd64.tar.gz \
    -o k9s.tar.gz

tar -xzf k9s.tar.gz -C /tmp

install -m 0755 /tmp/k9s /usr/local/bin/k9s

rm -f /tmp/k9s /tmp/k9s.tar.gz

/usr/local/bin/k9s version

# ==================================================
# 11. INSTALL HELM 3
# ==================================================

echo "========== Installing Helm =========="

curl -fL \
    -o /tmp/get_helm.sh \
    https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3

chmod 700 /tmp/get_helm.sh

/tmp/get_helm.sh

rm -f /tmp/get_helm.sh

/usr/local/bin/helm version

# ==================================================
# 12. CLONE EKSCTL REPOSITORY
# ==================================================

echo "========== Cloning eksctl repository =========="

cd /home/ec2-user

if [ ! -d "/home/ec2-user/eksctl/.git" ]; then
    git clone \
        https://github.com/ManikanthaMkn/eksctl.git \
        /home/ec2-user/eksctl
else
    echo "eksctl repository already exists; skipping clone"
fi

chown -R ec2-user:ec2-user /home/ec2-user/eksctl

# Verify cluster configuration exists
test -f /home/ec2-user/eksctl/eks.yaml

# ==================================================
# 13. CREATE EKS CLUSTER
# ==================================================

echo "========== Creating EKS cluster =========="

sudo -H -u ec2-user /usr/local/bin/eksctl create cluster \
    -f /home/ec2-user/eksctl/eks.yaml

# ==================================================
# 14. CONFIGURE KUBERNETES AUTHENTICATION
# ==================================================

echo "========== Configuring Kubernetes authentication =========="

sudo -H -u ec2-user /usr/local/bin/aws eks update-kubeconfig \
    --region us-east-1 \
    --name roboshop

# ==================================================
# 15. VERIFY EKS CLUSTER STATUS
# ==================================================

echo "========== Verifying EKS cluster status =========="

CLUSTER_STATUS=$(
    sudo -H -u ec2-user /usr/local/bin/aws eks describe-cluster \
        --region us-east-1 \
        --name roboshop \
        --query 'cluster.status' \
        --output text
)

echo "EKS cluster status: $${CLUSTER_STATUS}"

if [ "$${CLUSTER_STATUS}" != "ACTIVE" ]; then
    echo "ERROR: EKS cluster is not ACTIVE"
    exit 1
fi

# ==================================================
# 16. VERIFY KUBERNETES WORKER NODES
# ==================================================

echo "========== Verifying Kubernetes worker nodes =========="

sudo -H -u ec2-user /usr/local/bin/kubectl get nodes

# ==================================================
# 17. VERIFY KUBERNETES PODS
# ==================================================

echo "========== Verifying Kubernetes pods =========="

sudo -H -u ec2-user /usr/local/bin/kubectl get pods -A

# ==================================================
# 18. WORKSTATION SETUP COMPLETED
# ==================================================

echo "=================================================="
echo " WORKSTATION SETUP COMPLETED SUCCESSFULLY"
echo " Docker       : Installed"
echo " AWS CLI v2   : Installed and verified"
echo " eksctl       : Installed"
echo " kubectl      : Installed"
echo " kubens       : Installed"
echo " k9s          : Installed"
echo " Helm         : Installed"
echo " AWS Identity : Verified"
echo " EKS Cluster  : ACTIVE"
echo " Kubernetes   : Verified"
echo "=================================================="