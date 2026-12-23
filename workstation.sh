
#!/bin/bash
set -Eeuo pipefail

export HOME=/root
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

exec > >(tee -a /var/log/workstation-bootstrap.log) 2>&1
trap 'rc=$?; echo "ERROR: workstation bootstrap failed at line $${LINENO} (exit $${rc})"; exit "$${rc}"' ERR

umask 077

echo "=================================================="
echo " Starting DevOps Workstation Setup"
echo "=================================================="

# 1. Configure workstation ec2-user password only.

echo "========== Configuring workstation SSH password =========="

SSH_PASSWORD="$(printf '%s' '${ssh_password_b64}' | base64 --decode)"

if [[ -z "$${SSH_PASSWORD}" ]]; then
    echo "ERROR: SSH password is empty."
    exit 1
fi

printf 'ec2-user:%s\n' "$${SSH_PASSWORD}" | chpasswd
unset SSH_PASSWORD

install -d -m 0755 /etc/ssh/sshd_config.d

cat > /etc/ssh/sshd_config.d/00-terraform-password-auth.conf <<'SSHD_EOF'
PasswordAuthentication yes
UsePAM yes
SSHD_EOF

if ! grep -Eq '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf' /etc/ssh/sshd_config; then
    sed -i '1iInclude /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
fi

sshd -t
systemctl enable --now sshd
systemctl restart sshd

SSH_PASSWORD_AUTH="$(sshd -T -C user=ec2-user,host=localhost,addr=127.0.0.1 | awk 'tolower($1)=="passwordauthentication" {print tolower($2); exit}')"

if [[ "$${SSH_PASSWORD_AUTH}" != "yes" ]]; then
    echo "ERROR: SSH password authentication is not enabled."
    exit 1
fi

ACCOUNT_PASSWORD_STATUS="$(passwd -S ec2-user | awk '{print $2}')"

if [[ "$${ACCOUNT_PASSWORD_STATUS}" == "LK" || "$${ACCOUNT_PASSWORD_STATUS}" == "L" ]]; then
    usermod -U ec2-user
fi

echo "Workstation SSH password configured successfully."

# 2. Install base packages.

echo "========== Installing base packages =========="

dnf install -y \
    dnf-plugins-core \
    curl \
    unzip \
    tar \
    gzip \
    git \
    cloud-utils-growpart \
    lvm2 \
    xfsprogs

# 3. Install AWS CLI v2.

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

# 4. Configure AWS credentials for ec2-user.

echo "========== Configuring AWS credentials =========="

AWS_ACCESS_KEY="$(printf '%s' '${aws_access_key_b64}' | base64 --decode)"
AWS_SECRET_KEY="$(printf '%s' '${aws_secret_key_b64}' | base64 --decode)"

if [[ -z "$${AWS_ACCESS_KEY}" || -z "$${AWS_SECRET_KEY}" ]]; then
    echo "ERROR: AWS credentials are empty."
    exit 1
fi

install -d -o ec2-user -g ec2-user -m 0700 /home/ec2-user/.aws

printf '[default]\naws_access_key_id = %s\naws_secret_access_key = %s\n' \
    "$${AWS_ACCESS_KEY}" "$${AWS_SECRET_KEY}" \
    > /home/ec2-user/.aws/credentials

unset AWS_ACCESS_KEY AWS_SECRET_KEY

printf '[default]\nregion = us-east-1\noutput = json\n' \
    > /home/ec2-user/.aws/config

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

# 5. Install eksctl before disk expansion.
# This allows destroy-time cleanup if a later bootstrap stage fails.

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

# 6. Expand /var using available LVM space.

echo "========== Growing /var filesystem =========="

DISK="/dev/nvme0n1"
PARTITION="/dev/nvme0n1p4"
VAR_LV="/dev/mapper/RootVG-varVol"
TARGET_VAR_GB=32

if [[ ! -b "$DISK" || ! -b "$PARTITION" || ! -b "$VAR_LV" ]]; then
    echo "ERROR: Required disk, partition or /var logical volume not found."
    lsblk -f
    exit 1
fi

# Expand partition 4. Exit code 1 means no change is necessary.

if growpart "$DISK" 4; then
    echo "Partition expanded successfully."
else
    GROWPART_RC=$?

    if [[ "$${GROWPART_RC}" -ne 1 ]]; then
        echo "ERROR: growpart failed with exit code $${GROWPART_RC}"
        exit "$${GROWPART_RC}"
    fi

    echo "Partition already uses available disk space."
fi

# Refresh LVM physical volume size.

pvresize "$PARTITION"

# Check current /var capacity.

CURRENT_VAR_GB="$(df -BG --output=size /var | tail -1 | tr -dc '0-9')"

if (( CURRENT_VAR_GB < TARGET_VAR_GB )); then

    FREE_EXTENTS="$(vgs RootVG --noheadings -o vg_free_count | tr -d ' ')"

    if [[ -z "$${FREE_EXTENTS}" ]] || (( FREE_EXTENTS <= 0 )); then
        echo "ERROR: No free extents available in RootVG."
        vgs
        exit 1
    fi

    echo "Extending /var using available free space."

    lvextend -r -l +100%FREE "$VAR_LV"

else
    echo "/var already has sufficient capacity: $${CURRENT_VAR_GB}G"
fi

df -hT /var

echo "========== /var expansion completed =========="

# 7. Install Docker.

echo "========== Installing Docker =========="

dnf config-manager --add-repo https://download.docker.com/linux/rhel/docker-ce.repo

dnf install -y \
    docker-ce \
    docker-ce-cli \
    containerd.io \
    docker-buildx-plugin \
    docker-compose-plugin

systemctl enable --now docker

usermod -aG docker ec2-user

docker --version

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

curl -fL \
    https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 \
    -o /tmp/get_helm.sh

chmod 0700 /tmp/get_helm.sh

/tmp/get_helm.sh

rm -f /tmp/get_helm.sh

/usr/local/bin/helm version

# 10. Clone EKS configuration repository.

echo "========== Cloning eksctl configuration repository =========="

if [[ ! -d /home/ec2-user/eksctl/.git ]]; then

    if [[ -e /home/ec2-user/eksctl ]]; then
        echo "ERROR: /home/ec2-user/eksctl exists but is not a Git repository."
        exit 1
    fi

    run_as_ec2 /usr/bin/git clone \
        https://github.com/ManikanthaMkn/eksctl.git \
        /home/ec2-user/eksctl
fi

chown -R ec2-user:ec2-user /home/ec2-user/eksctl

test -s /home/ec2-user/eksctl/eks.yaml

# 11. Create EKS cluster if absent.

echo "========== Creating or checking EKS cluster =========="

if run_as_ec2 /usr/local/bin/aws eks describe-cluster \
    --region us-east-1 \
    --name roboshop \
    >/dev/null 2>/tmp/roboshop-eks-describe.err; then

    echo "EKS cluster roboshop already exists."

else

    if grep -Eq 'ResourceNotFoundException|No cluster found' /tmp/roboshop-eks-describe.err; then

        run_as_ec2 /usr/local/bin/eksctl create cluster \
            -f /home/ec2-user/eksctl/eks.yaml

    else
        cat /tmp/roboshop-eks-describe.err
        echo "ERROR: Unable to determine whether EKS cluster exists."
        exit 1
    fi
fi

# 12. Wait for EKS control plane.

echo "========== Waiting for EKS cluster =========="

CLUSTER_STATUS=""

for attempt in $(seq 1 60); do

    CLUSTER_STATUS="$(run_as_ec2 /usr/local/bin/aws eks describe-cluster \
        --region us-east-1 \
        --name roboshop \
        --query 'cluster.status' \
        --output text)"

    echo "EKS status: $${CLUSTER_STATUS} (check $${attempt}/60)"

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

# 13. Install kubectl matching EKS version.

echo "========== Installing kubectl =========="

EKS_VERSION="$(run_as_ec2 /usr/local/bin/aws eks describe-cluster \
    --region us-east-1 \
    --name roboshop \
    --query 'cluster.version' \
    --output text)"

KUBECTL_VERSION="$(curl -fsSL "https://dl.k8s.io/release/stable-$${EKS_VERSION}.txt")"

curl -fL \
    "https://dl.k8s.io/release/$${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
    -o /tmp/kubectl

install -m 0755 /tmp/kubectl /usr/local/bin/kubectl

rm -f /tmp/kubectl

/usr/local/bin/kubectl version --client

# 14. Install kubens.

echo "========== Installing kubens =========="

curl -fsSL \
    https://raw.githubusercontent.com/ahmetb/kubectx/master/kubens \
    -o /usr/local/bin/kubens

chmod 0755 /usr/local/bin/kubens

HOME=/root /usr/local/bin/kubens --help >/dev/null

echo "kubens installation successful."

# 15. Configure kubeconfig.

echo "========== Configuring Kubernetes authentication =========="

run_as_ec2 /usr/local/bin/aws eks update-kubeconfig \
    --region us-east-1 \
    --name roboshop

KUBECONFIG="/home/ec2-user/.kube/config"

if [[ -f "$KUBECONFIG" ]]; then
    sed -i 's#command: aws#command: /usr/local/bin/aws#g' "$KUBECONFIG"
    chown ec2-user:ec2-user "$KUBECONFIG"
    chmod 0600 "$KUBECONFIG"
fi

# 16. Verify worker nodes.

echo "========== Waiting for Kubernetes worker nodes =========="

run_as_ec2 /usr/local/bin/kubectl wait \
    --for=condition=Ready \
    nodes \
    --all \
    --timeout=30m

# 17. Final verification.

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
echo " /var         : Expanded and verified"
echo " EKS Cluster  : ACTIVE"
echo " Kubernetes   : Worker nodes Ready"
echo "=================================================="