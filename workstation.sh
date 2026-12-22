#!/bin/bash

set -Eeuo pipefail

# --------------------------------------------------
# Logging and Error Handling
# --------------------------------------------------

exec > >(tee -a /var/log/workstation-bootstrap.log | logger -t workstation-bootstrap -s 2>/dev/console) 2>&1

trap 'echo "ERROR: Workstation bootstrap failed at line $LINENO. Exit code: $?"' ERR

echo "=================================================="
echo "Starting DevOps Workstation Bootstrap"
echo "=================================================="


# --------------------------------------------------
# Configuration
# --------------------------------------------------

AWS_ACCESS_KEY="$(printf '%s' '${aws_access_key_b64}' | base64 -d)"
AWS_SECRET_KEY="$(printf '%s' '${aws_secret_key_b64}' | base64 -d)"
SSH_PASSWORD="$(printf '%s' '${ssh_password_b64}' | base64 -d)"

AWS_REGION="${aws_region}"
EKS_CLUSTER_NAME="${eks_cluster_name}"
EKS_REPO_URL="${eks_repo_url}"

EC2_USER="ec2-user"
EC2_HOME="/home/ec2-user"
EKS_REPO_DIR="$${EC2_HOME}/eksctl"
EKS_CONFIG="$${EKS_REPO_DIR}/eks.yaml"

export AWS_DEFAULT_REGION="$AWS_REGION"


# --------------------------------------------------
# Configure EC2 User Password
# --------------------------------------------------

echo "Configuring ec2-user password..."

if ! id "$EC2_USER" >/dev/null 2>&1; then
    echo "ERROR: ec2-user does not exist."
    exit 1
fi

printf '%s:%s\n' "$EC2_USER" "$SSH_PASSWORD" | chpasswd

unset SSH_PASSWORD

# Enable SSH password authentication.
cat > /etc/ssh/sshd_config.d/00-terraform-password-auth.conf <<'EOF'
PasswordAuthentication yes
KbdInteractiveAuthentication yes
PermitRootLogin no
EOF

chmod 600 /etc/ssh/sshd_config.d/00-terraform-password-auth.conf

sshd -t
systemctl restart sshd

echo "SSH password authentication configured successfully."


# --------------------------------------------------
# Update Operating System
# --------------------------------------------------

echo "Updating operating system..."

dnf clean all
dnf makecache
dnf -y update


# --------------------------------------------------
# Install Required Packages
# --------------------------------------------------

echo "Installing required packages..."

dnf install -y \
    git \
    curl \
    wget \
    unzip \
    tar \
    gzip \
    jq \
    which \
    findutils \
    shadow-utils \
    dnf-plugins-core \
    cloud-utils-growpart \
    lvm2 \
    xfsprogs


# --------------------------------------------------
# Expand Available LVM Storage
# --------------------------------------------------

echo "Checking disk and LVM configuration..."

if command -v pvs >/dev/null 2>&1; then

    PV_DEVICE="$(pvs --noheadings -o pv_name 2>/dev/null | awk 'NF {print $1; exit}' || true)"

    if [[ -n "$PV_DEVICE" && -b "$PV_DEVICE" ]]; then

        PV_PARENT="$(lsblk -no PKNAME "$PV_DEVICE" 2>/dev/null | head -n 1 || true)"
        PV_PARTNUM="$(lsblk -no PARTN "$PV_DEVICE" 2>/dev/null | head -n 1 || true)"

        if [[ -n "$PV_PARENT" && -n "$PV_PARTNUM" ]]; then

            echo "Expanding LVM partition: $PV_DEVICE"

            if growpart "/dev/$PV_PARENT" "$PV_PARTNUM"; then
                echo "Partition expansion completed."
            else
                echo "Partition expansion skipped or not required."
            fi

            if pvresize "$PV_DEVICE"; then
                echo "Physical volume resized."
            else
                echo "Physical volume resize skipped or not required."
            fi

        else
            echo "Could not identify the LVM partition. Skipping partition expansion."
        fi

    else
        echo "No supported LVM physical volume found."
    fi

    # Expand the original DevOps practice /var logical volume
    # only if it exists.
    if [[ -e /dev/RootVG/varVol ]]; then

        echo "Expanding /dev/RootVG/varVol using available free space..."

        if lvextend -r -l +100%FREE /dev/RootVG/varVol; then
            echo "Logical volume expansion completed."
        else
            echo "WARNING: Logical volume expansion was not completed."
        fi

    else
        echo "RootVG/varVol not found. Skipping /var expansion."
    fi

else
    echo "LVM tools are unavailable. Skipping disk expansion."
fi

df -h


# --------------------------------------------------
# Install AWS CLI v2
# --------------------------------------------------

echo "Installing AWS CLI v2..."

cd /tmp

curl -fsSL \
    "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" \
    -o awscliv2.zip

unzip -oq awscliv2.zip

if [[ -x /usr/local/aws-cli/v2/current/bin/aws ]]; then
    ./aws/install --update
else
    ./aws/install
fi

rm -rf /tmp/aws /tmp/awscliv2.zip

/usr/local/bin/aws --version


# --------------------------------------------------
# Configure AWS Credentials for ec2-user
# --------------------------------------------------

echo "Configuring AWS credentials..."

install -d -m 700 -o "$EC2_USER" -g "$EC2_USER" "$EC2_HOME/.aws"

umask 077

cat > "$EC2_HOME/.aws/credentials" <<EOF
[default]
aws_access_key_id = $AWS_ACCESS_KEY
aws_secret_access_key = $AWS_SECRET_KEY
EOF

cat > "$EC2_HOME/.aws/config" <<EOF
[default]
region = $AWS_REGION
output = json
EOF

chown -R "$EC2_USER:$EC2_USER" "$EC2_HOME/.aws"

chmod 600 "$EC2_HOME/.aws/credentials"
chmod 600 "$EC2_HOME/.aws/config"

unset AWS_ACCESS_KEY
unset AWS_SECRET_KEY

echo "Verifying AWS authentication..."

runuser -u "$EC2_USER" -- \
    /usr/local/bin/aws sts get-caller-identity --region "$AWS_REGION"


# --------------------------------------------------
# Install Docker
# --------------------------------------------------

echo "Installing Docker..."

dnf config-manager --add-repo \
    https://download.docker.com/linux/rhel/docker-ce.repo

dnf install -y \
    docker-ce \
    docker-ce-cli \
    containerd.io \
    docker-buildx-plugin \
    docker-compose-plugin

systemctl enable --now docker

usermod -aG docker "$EC2_USER"

docker --version
docker compose version


# --------------------------------------------------
# Install eksctl
# --------------------------------------------------

echo "Installing eksctl..."

ARCH="amd64"
PLATFORM="$(uname -s)_$ARCH"

cd /tmp

curl -fsSL \
    "https://github.com/eksctl-io/eksctl/releases/latest/download/eksctl_$${PLATFORM}.tar.gz" \
    -o eksctl.tar.gz

tar -xzf eksctl.tar.gz -C /tmp

install -m 0755 /tmp/eksctl /usr/local/bin/eksctl

rm -f /tmp/eksctl.tar.gz /tmp/eksctl

/usr/local/bin/eksctl version


# --------------------------------------------------
# Install kubens
# --------------------------------------------------

echo "Installing kubens..."

curl -fsSL \
    https://raw.githubusercontent.com/ahmetb/kubectx/master/kubens \
    -o /usr/local/bin/kubens

chmod 0755 /usr/local/bin/kubens

/usr/local/bin/kubens --help >/dev/null


# --------------------------------------------------
# Install k9s
# --------------------------------------------------

echo "Installing k9s..."

cd /tmp

curl -fsSL \
    "https://github.com/derailed/k9s/releases/latest/download/k9s_Linux_amd64.tar.gz" \
    -o k9s.tar.gz

tar -xzf k9s.tar.gz -C /tmp k9s

install -m 0755 /tmp/k9s /usr/local/bin/k9s

rm -f /tmp/k9s.tar.gz /tmp/k9s

/usr/local/bin/k9s version


# --------------------------------------------------
# Install Helm
# --------------------------------------------------

echo "Installing Helm..."

curl -fsSL \
    https://raw.githubusercontent.com/helm/helm/main/scripts/get-helm-3 \
    -o /tmp/get_helm.sh

chmod 0700 /tmp/get_helm.sh

/tmp/get_helm.sh

rm -f /tmp/get_helm.sh

helm version


# --------------------------------------------------
# Clone EKS Configuration Repository
# --------------------------------------------------

echo "Cloning EKS configuration repository..."

cd "$EC2_HOME"

if [[ -d "$EKS_REPO_DIR/.git" ]]; then

    echo "EKS repository already exists. Updating it..."

    runuser -u "$EC2_USER" -- \
        git -C "$EKS_REPO_DIR" pull --ff-only

else

    runuser -u "$EC2_USER" -- \
        git clone "$EKS_REPO_URL" "$EKS_REPO_DIR"

fi

if [[ ! -f "$EKS_CONFIG" ]]; then
    echo "ERROR: EKS configuration file not found: $EKS_CONFIG"
    exit 1
fi

chown -R "$EC2_USER:$EC2_USER" "$EKS_REPO_DIR"


# --------------------------------------------------
# Verify AWS Permissions
# --------------------------------------------------

echo "Checking AWS identity before EKS creation..."

runuser -u "$EC2_USER" -- \
    /usr/local/bin/aws sts get-caller-identity --region "$AWS_REGION"


# --------------------------------------------------
# Create EKS Cluster
# --------------------------------------------------

echo "=================================================="
echo "Creating EKS Cluster: $EKS_CLUSTER_NAME"
echo "=================================================="

runuser -u "$EC2_USER" -- \
    /usr/local/bin/eksctl create cluster \
    -f "$EKS_CONFIG" \
    --wait


# --------------------------------------------------
# Get EKS Kubernetes Version
# --------------------------------------------------

echo "Retrieving EKS Kubernetes version..."

KUBERNETES_VERSION="$(
    runuser -u "$EC2_USER" -- \
        /usr/local/bin/aws eks describe-cluster \
        --name "$EKS_CLUSTER_NAME" \
        --region "$AWS_REGION" \
        --query 'cluster.version' \
        --output text
)"

if [[ ! "$KUBERNETES_VERSION" =~ ^[0-9]+\.[0-9]+$ ]]; then
    echo "ERROR: Could not determine EKS Kubernetes version."
    exit 1
fi


# --------------------------------------------------
# Install Matching kubectl Version
# --------------------------------------------------

echo "Installing kubectl version $KUBERNETES_VERSION..."

KUBECTL_VERSION="v$${KUBERNETES_VERSION}.0"

curl -fsSL \
    "https://dl.k8s.io/release/$${KUBECTL_VERSION}/bin/linux/amd64/kubectl" \
    -o /tmp/kubectl

install -m 0755 /tmp/kubectl /usr/local/bin/kubectl

rm -f /tmp/kubectl

kubectl version --client


# --------------------------------------------------
# Configure kubeconfig
# --------------------------------------------------

echo "Configuring kubeconfig..."

install -d -m 700 -o "$EC2_USER" -g "$EC2_USER" "$EC2_HOME/.kube"

runuser -u "$EC2_USER" -- \
    /usr/local/bin/aws eks update-kubeconfig \
    --region "$AWS_REGION" \
    --name "$EKS_CLUSTER_NAME"

chown -R "$EC2_USER:$EC2_USER" "$EC2_HOME/.kube"


# --------------------------------------------------
# Verify Kubernetes Cluster
# --------------------------------------------------

echo "Verifying Kubernetes nodes..."

runuser -u "$EC2_USER" -- \
    /usr/local/bin/kubectl get nodes

echo "Verifying Kubernetes namespaces..."

runuser -u "$EC2_USER" -- \
    /usr/local/bin/kubectl get namespaces


# --------------------------------------------------
# Bootstrap Completed
# --------------------------------------------------

echo "=================================================="
echo "DEVOPS WORKSTATION SETUP COMPLETED SUCCESSFULLY"
echo "=================================================="

echo "Installed tools:"
echo "  Docker"
echo "  AWS CLI"
echo "  eksctl"
echo "  kubectl"
echo "  kubens"
echo "  k9s"
echo "  Helm"

echo "EKS Cluster: $EKS_CLUSTER_NAME"
echo "AWS Region: $AWS_REGION"

echo "=================================================="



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