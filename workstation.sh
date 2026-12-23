#!/bin/bash
set -Eeuo pipefail

export HOME=/root
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

# Configure ec2-user with exactly the password Terraform uses for SSH.
# Terraform passes the password as base64 so special shell characters are safe.
SSH_PASSWORD="$(printf '%s' '${ssh_password_b64}' | base64 --decode)"
if [[ -z "$${SSH_PASSWORD}" ]]; then
  echo "ERROR: ssh_password was empty; refusing to continue."
  exit 1
fi
printf 'ec2-user:%s\n' "$${SSH_PASSWORD}" | chpasswd
unset SSH_PASSWORD

install -d -m 0755 /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/00-terraform-password-auth.conf <<'SSHD_EOF'
PasswordAuthentication yes
SSHD_EOF
sshd -t
systemctl enable --now sshd
systemctl restart sshd
SSH_PASSWORD_AUTH="$(sshd -T -C user=ec2-user,host=localhost,addr=127.0.0.1 | awk 'tolower($1)=="passwordauthentication" {print tolower($2); exit}')"
if [[ "$${SSH_PASSWORD_AUTH}" != "yes" ]]; then
  echo "ERROR: effective SSH PasswordAuthentication is not yes."
  exit 1
fi
if passwd -S ec2-user | awk '$2 == "L" { found=1 } END { exit !found }'; then
  usermod -U ec2-user
fi

echo "SSH password authentication configured for ec2-user."

exec > >(tee -a /var/log/workstation-bootstrap.log) 2>&1
trap 'rc=$?; echo "ERROR: workstation bootstrap failed at line $${LINENO} (exit $${rc})"; exit "$${rc}"' ERR

echo "=================================================="
echo " Starting DevOps Workstation Setup"
echo "=================================================="

# 1. Extend /var by 30 GiB when the expected LVM layout is available.
echo "========== Growing /var filesystem =========="
dnf install -y cloud-utils-growpart lvm2 xfsprogs
if [[ -b /dev/nvme0n1 && -b /dev/RootVG/varVol ]]; then
  growpart /dev/nvme0n1 4 || true
  if ! xfs_info /var >/dev/null 2>&1; then
    echo "ERROR: /var is not XFS; cannot grow it with xfs_growfs."
    exit 1
  fi
  FREE_EXTENTS="$(vgs --noheadings -o vg_free_count RootVG | tr -d ' ')"
  if [[ "$${FREE_EXTENTS}" =~ ^[0-9]+$ ]] && (( FREE_EXTENTS > 0 )); then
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

# 4. Install AWS CLI v2, supporting both fresh install and update.
echo "========== Installing AWS CLI v2 =========="
cd /tmp
curl -fL https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip -o awscliv2.zip
unzip -oq awscliv2.zip
if [[ -x /usr/local/aws-cli/v2/current/bin/aws ]]; then
  ./aws/install --update --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin
else
  ./aws/install --install-dir /usr/local/aws-cli --bin-dir /usr/local/bin
fi
rm -rf /tmp/aws /tmp/awscliv2.zip
/usr/local/bin/aws --version

# 5. Configure the same AWS credentials used by the Terraform provider.
echo "========== Configuring AWS credentials =========="
install -d -o ec2-user -g ec2-user -m 0700 /home/ec2-user/.aws
cat > /home/ec2-user/.aws/credentials <<AWS_CREDENTIALS_EOF
[default]
aws_access_key_id = ${aws_access_key}
aws_secret_access_key = ${aws_secret_key}
AWS_CREDENTIALS_EOF
cat > /home/ec2-user/.aws/config <<'AWS_CONFIG_EOF'
[default]
region = us-east-1
output = json
AWS_CONFIG_EOF
chown -R ec2-user:ec2-user /home/ec2-user/.aws
chmod 0600 /home/ec2-user/.aws/credentials /home/ec2-user/.aws/config

run_as_ec2() {
  sudo -H -u ec2-user env \
    HOME=/home/ec2-user \
    PATH=/usr/local/bin:/usr/bin:/bin \
    AWS_PROFILE=default \
    AWS_DEFAULT_REGION=us-east-1 \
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
curl -fL "https://github.com/eksctl-io/eksctl/releases/latest/download/eksctl_$${PLATFORM}.tar.gz" -o eksctl.tar.gz
tar -xzf eksctl.tar.gz -C /tmp
install -m 0755 /tmp/eksctl /usr/local/bin/eksctl
rm -f /tmp/eksctl /tmp/eksctl.tar.gz
/usr/local/bin/eksctl version

# 7. Install k9s.
echo "========== Installing k9s =========="
cd /tmp
curl -fL https://github.com/derailed/k9s/releases/latest/download/k9s_Linux_amd64.tar.gz -o k9s.tar.gz
tar -xzf k9s.tar.gz -C /tmp
install -m 0755 /tmp/k9s /usr/local/bin/k9s
rm -f /tmp/k9s /tmp/k9s.tar.gz
/usr/local/bin/k9s version

# 8. Install Helm 3.
echo "========== Installing Helm 3 =========="
curl -fL https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 -o /tmp/get_helm.sh
chmod 0700 /tmp/get_helm.sh
/tmp/get_helm.sh
rm -f /tmp/get_helm.sh
/usr/local/bin/helm version

# 9. Clone the EKS configuration repository.
echo "========== Cloning eksctl configuration repository =========="
if [[ ! -d /home/ec2-user/eksctl/.git ]]; then
  if [[ -e /home/ec2-user/eksctl ]]; then
    echo "ERROR: /home/ec2-user/eksctl exists but is not a Git repository."
    exit 1
  fi
  run_as_ec2 /usr/bin/git clone https://github.com/ManikanthaMkn/eksctl.git /home/ec2-user/eksctl
fi
chown -R ec2-user:ec2-user /home/ec2-user/eksctl
test -s /home/ec2-user/eksctl/eks.yaml

# 10. Create the EKS cluster if it does not already exist.
echo "========== Creating or checking EKS cluster =========="
if run_as_ec2 /usr/local/bin/aws eks describe-cluster --region us-east-1 --name roboshop >/dev/null 2>&1; then
  echo "EKS cluster roboshop already exists; skipping creation."
else
  run_as_ec2 /usr/local/bin/eksctl create cluster -f /home/ec2-user/eksctl/eks.yaml
fi

# Wait until the EKS control plane is ACTIVE before configuring kubectl.
echo "========== Waiting for EKS cluster to become ACTIVE =========="
CLUSTER_STATUS=""
for attempt in $(seq 1 60); do
  CLUSTER_STATUS="$(run_as_ec2 /usr/local/bin/aws eks describe-cluster \
    --region us-east-1 --name roboshop --query 'cluster.status' --output text)"
  echo "EKS cluster status: $${CLUSTER_STATUS} (check $${attempt}/60)"
  if [[ "$${CLUSTER_STATUS}" == "ACTIVE" ]]; then
    break
  fi
  if [[ "$${CLUSTER_STATUS}" == "FAILED" ]]; then
    echo "ERROR: EKS cluster entered FAILED state."
    exit 1
  fi
  sleep 30
done
if [[ "$${CLUSTER_STATUS}" != "ACTIVE" ]]; then
  echo "ERROR: EKS cluster did not become ACTIVE within 30 minutes."
  exit 1
fi

# 11. Configure kubeconfig.
echo "========== Configuring Kubernetes authentication =========="
run_as_ec2 /usr/local/bin/aws eks update-kubeconfig --region us-east-1 --name roboshop
KUBECONFIG=/home/ec2-user/.kube/config
if [[ -f "$${KUBECONFIG}" ]]; then
  sed -i 's#command: aws#command: /usr/local/bin/aws#g' "$${KUBECONFIG}"
  chown ec2-user:ec2-user "$${KUBECONFIG}"
  chmod 0600 "$${KUBECONFIG}"
fi

# 12. Install kubectl matching the EKS cluster minor version.
echo "========== Installing kubectl =========="
EKS_VERSION="$(run_as_ec2 /usr/local/bin/aws eks describe-cluster \
  --region us-east-1 --name roboshop --query 'cluster.version' --output text)"
KUBECTL_VERSION="$(curl -fsSL "https://dl.k8s.io/release/stable-$${EKS_VERSION}.txt")"
curl -fL "https://dl.k8s.io/release/$${KUBECTL_VERSION}/bin/linux/amd64/kubectl" -o /tmp/kubectl
install -m 0755 /tmp/kubectl /usr/local/bin/kubectl
rm -f /tmp/kubectl
/usr/local/bin/kubectl version --client

# Install kubens only after kubectl is available.
echo "========== Installing kubens =========="
curl -fsSL https://raw.githubusercontent.com/ahmetb/kubectx/master/kubens -o /usr/local/bin/kubens
chmod 0755 /usr/local/bin/kubens
HOME=/root /usr/local/bin/kubens --help >/dev/null
echo "kubens installation successful"

# 13. Verify cluster and worker nodes.
echo "========== Verifying EKS cluster =========="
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