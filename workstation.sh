#!/bin/bash
set -Eeuo pipefail

export HOME=/root
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# Configure the same ec2-user password Terraform will use during destroy.
# The password is base64-encoded in template inputs to avoid shell-quoting issues.
echo "========== Configuring SSH password authentication =========="
printf '%s' '${ssh_password_b64}' | base64 -d | { IFS= read -r SSH_PASSWORD; printf 'ec2-user:%s\n' "$SSH_PASSWORD"; } | chpasswd
unset SSH_PASSWORD
install -d -m 0755 /etc/ssh/sshd_config.d
printf '%s\n' 'PasswordAuthentication yes' > /etc/ssh/sshd_config.d/00-terraform-password-auth.conf
sshd -t
systemctl restart sshd
if [ "$(sshd -T | awk 'tolower($1)=="passwordauthentication" {print tolower($2); exit}')" != "yes" ]; then
  echo "ERROR: SSH password authentication is not enabled."
  exit 1
fi
echo "SSH password authentication configured successfully"

exec > >(tee -a /var/log/workstation-bootstrap.log) 2>&1

trap 'rc=$?; echo "ERROR: workstation bootstrap failed at line $${LINENO} (exit $${rc})"; exit "$${rc}"' ERR

echo "=================================================="
echo " Starting DevOps Workstation Setup"
echo "=================================================="

# 1. Extend the /var logical volume by 30 GiB.
echo "========== Growing /var filesystem =========="
dnf install -y cloud-utils-growpart lvm2 xfsprogs
if [ -b /dev/nvme0n1 ] && [ -b /dev/RootVG/varVol ]; then
  growpart /dev/nvme0n1 4 || true
  if ! xfs_info /var >/dev/null 2>&1; then
    echo "ERROR: /var is not an XFS filesystem; cannot grow it with xfs_growfs."
    exit 1
  fi
  FREE_EXTENTS="$(vgs --noheadings -o vg_free_count RootVG | tr -d ' ')"
  if [ "$${FREE_EXTENTS}" -gt 0 ]; then
    lvextend -r -L +30G /dev/RootVG/varVol
  else
    echo "No free extents in RootVG; skipping the additional 30 GiB extension."
  fi
else
  echo "Expected NVMe disk or /dev/RootVG/varVol was not found; skipping filesystem growth."
fi

# 2. Install base packages.
echo "========== Installing required packages =========="
dnf install -y dnf-plugins-core curl unzip tar gzip git

# 3. Install Docker.
echo "========== Installing Docker =========="
dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo
dnf install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker
usermod -aG docker ec2-user
docker --version

# 4. Install AWS CLI v2.
echo "========== Installing AWS CLI v2 =========="
cd /tmp
curl -fL https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o awscliv2.zip
unzip -oq awscliv2.zip
./aws/install --update
rm -rf /tmp/aws /tmp/awscliv2.zip
ln -sf /usr/local/bin/aws /usr/bin/aws
/usr/local/bin/aws --version

# 5. Configure AWS credentials for ec2-user.
echo "========== Configuring AWS credentials =========="
install -d -o ec2-user -g ec2-user -m 700 /home/ec2-user/.aws

cat > /home/ec2-user/.aws/credentials <<EOF
[default]
aws_access_key_id = ${aws_access_key}
aws_secret_access_key = ${aws_secret_key}
EOF

cat > /home/ec2-user/.aws/config <<EOF
[default]
region = us-east-1
output = json
EOF

chown -R ec2-user:ec2-user /home/ec2-user/.aws
chmod 600 /home/ec2-user/.aws/credentials /home/ec2-user/.aws/config

# Use a predictable environment for every AWS/eksctl command run as ec2-user.
run_as_ec2() {
  sudo -H -u ec2-user env \
    HOME=/home/ec2-user \
    PATH=/usr/local/bin:/usr/bin:/bin \
    AWS_PROFILE=default \
    AWS_SHARED_CREDENTIALS_FILE=/home/ec2-user/.aws/credentials \
    AWS_CONFIG_FILE=/home/ec2-user/.aws/config \
    AWS_EC2_METADATA_DISABLED=true \
    "$@"
}

echo "========== Verifying AWS credentials =========="
run_as_ec2 /usr/local/bin/aws sts get-caller-identity

# 6. Install eksctl.
echo "========== Installing eksctl =========="
ARCH=amd64
PLATFORM="$(uname -s)_$${ARCH}"
cd /tmp
curl -fL \
  "https://github.com/eksctl-io/eksctl/releases/latest/download/eksctl_$${PLATFORM}.tar.gz" \
  -o eksctl.tar.gz
tar -xzf eksctl.tar.gz -C /tmp
install -m 0755 /tmp/eksctl /usr/local/bin/eksctl
rm -f /tmp/eksctl /tmp/eksctl.tar.gz
/usr/local/bin/eksctl version

# 8. Install k9s.
echo "========== Installing k9s =========="
cd /tmp
curl -fL \
  https://github.com/derailed/k9s/releases/latest/download/k9s_Linux_amd64.tar.gz \
  -o k9s.tar.gz
tar -xzf k9s.tar.gz -C /tmp
install -m 0755 /tmp/k9s /usr/local/bin/k9s
rm -f /tmp/k9s /tmp/k9s.tar.gz
/usr/local/bin/k9s version

# 9. Install Helm 3.
echo "========== Installing Helm 3 =========="
curl -fL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 \
  -o /tmp/get_helm.sh
chmod 0700 /tmp/get_helm.sh
/tmp/get_helm.sh
rm -f /tmp/get_helm.sh
/usr/local/bin/helm version

# 10. Clone the EKS configuration repository.
echo "========== Cloning eksctl configuration repository =========="
if [ ! -d /home/ec2-user/eksctl/.git ]; then
  run_as_ec2 /usr/bin/git clone \
    https://github.com/ManikanthaMkn/eksctl.git \
    /home/ec2-user/eksctl
fi
chown -R ec2-user:ec2-user /home/ec2-user/eksctl
test -s /home/ec2-user/eksctl/eks.yaml

# 11. Create the EKS cluster if it does not already exist.
echo "========== Creating or checking EKS cluster =========="
if run_as_ec2 /usr/local/bin/aws eks describe-cluster \
    --region us-east-1 --name roboshop >/dev/null 2>&1; then
  echo "EKS cluster roboshop already exists; skipping creation."
else
  run_as_ec2 /usr/local/bin/eksctl create cluster \
    -f /home/ec2-user/eksctl/eks.yaml
fi

# 12. Configure kubeconfig and use an absolute AWS CLI path for exec auth.
echo "========== Configuring Kubernetes authentication =========="
run_as_ec2 /usr/local/bin/aws eks update-kubeconfig \
  --region us-east-1 \
  --name roboshop

KUBECONFIG=/home/ec2-user/.kube/config
if [ -f "$${KUBECONFIG}" ]; then
  sed -i 's#command: aws#command: /usr/local/bin/aws#g' "$${KUBECONFIG}"
  chown ec2-user:ec2-user "$${KUBECONFIG}"
  chmod 600 "$${KUBECONFIG}"
fi

# 13. Install kubectl matching the EKS cluster minor version.
echo "========== Installing kubectl =========="
EKS_VERSION="$(run_as_ec2 /usr/local/bin/aws eks describe-cluster \
  --region us-east-1 --name roboshop \
  --query 'cluster.version' --output text)"
KUBECTL_VERSION="$(curl -fsSL "https://dl.k8s.io/release/stable-$${EKS_VERSION}.txt")"
curl -fL "https://dl.k8s.io/release/$${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
  -o /tmp/kubectl
install -m 0755 /tmp/kubectl /usr/local/bin/kubectl
rm -f /tmp/kubectl
/usr/local/bin/kubectl version --client

# Install kubens after kubectl because kubens checks for kubectl at startup.
echo "========== Installing kubens =========="
curl -fsSL https://raw.githubusercontent.com/ahmetb/kubectx/master/kubens \
  -o /usr/local/bin/kubens
chmod 0755 /usr/local/bin/kubens
HOME=/root /usr/local/bin/kubens --help >/dev/null
echo "kubens installation successful"

# 14. Verify cluster and nodes.
echo "========== Verifying EKS cluster =========="
CLUSTER_STATUS="$(run_as_ec2 /usr/local/bin/aws eks describe-cluster \
  --region us-east-1 --name roboshop \
  --query 'cluster.status' --output text)"
echo "EKS cluster status: $${CLUSTER_STATUS}"
if [ "$${CLUSTER_STATUS}" != "ACTIVE" ]; then
  echo "ERROR: EKS cluster is not ACTIVE."
  exit 1
fi

run_as_ec2 /usr/local/bin/kubectl get nodes
run_as_ec2 /usr/local/bin/kubectl get pods -A

echo "=================================================="
echo " WORKSTATION SETUP COMPLETED SUCCESSFULLY"
echo " Docker       : Installed"
echo " AWS CLI v2   : Installed and verified"
echo " eksctl       : Installed"
echo " kubectl      : Installed"
echo " kubens       : Installed"
echo " k9s          : Installed"
echo " Helm         : Installed"
echo " EKS Cluster  : ACTIVE"
echo " Kubernetes   : Verified"
echo "=================================================="