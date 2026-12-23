# terraform-aws-workstation

Terraform project to provision an AWS EC2 workstation pre-configured
with DevOps tooling (Docker, eksctl, kubectl, kubens, k9s, AWS CLI) and
automatically creates an EKS cluster on startup.

------------------------------------------------------------------------

## What It Does

-   Launches a **RHEL 9** EC2 instance (`t3.micro`, 50 GB gp3 EBS).
-   Opens all inbound/outbound traffic via a dedicated security group.
-   Runs a user-data bootstrap script that installs Docker, eksctl,
    kubectl, kubens, k9s, and AWS CLI (configured for `ec2-user`).
-   Clones the `ManikanthaMkn/eksctl` repo and creates an EKS cluster
    using `eks.yaml`.
-   Authenticates kubectl against the cluster automatically
    (`aws eks update-kubeconfig`).
-   On `terraform destroy`, a destroy-time provisioner attempts to
    delete the EKS cluster.

------------------------------------------------------------------------

## Prerequisites

1.  **Terraform** ---
    [Download](https://developer.hashicorp.com/terraform/downloads) and
    add to `PATH`. Verify with `terraform -version`.

2.  **AWS Account** with permissions to create EC2, Security Groups, and
    the required EKS resources.

3.  **AWS CLI configured** --- run `aws configure` on your laptop before
    applying:

    ``` powershell
    aws configure
    ```

    Provide your Access Key ID, Secret Access Key, default region
    (`us-east-1`), and output format (`json`).

4.  **eksctl** --- install on Windows so you can manage the EKS cluster
    locally. Run Command Prompt as administrator:

    ``` powershell
    choco install eksctl
    ```

    Or download the binary from [eksctl
    releases](https://github.com/eksctl-io/eksctl/releases) and add it
    to `PATH`. Verify with `eksctl version`.

------------------------------------------------------------------------

## Setup

### 1. Clone the repo

``` powershell
git clone https://github.com/ManikanthaMkn/terraform-aws-workstation.git
cd terraform-aws-workstation
```

### 2. Configure variables

Create a `terraform.tfvars` file in the project root:

``` hcl
aws_access_key = "YOUR_AWS_ACCESS_KEY_ID"
aws_secret_key = "YOUR_AWS_SECRET_ACCESS_KEY"
ssh_password   = "YOUR_EC2_SSH_PASSWORD"
```

> **Security Warning:** Never commit `terraform.tfvars` to version
> control. Keep it in `.gitignore`.

### 3. Initialize Terraform

``` powershell
terraform init
```

### 4. Review the plan

``` powershell
terraform plan
```

### 5. Apply

``` powershell
terraform apply
```

Type `yes` when prompted. The workstation EC2 instance will be created
and the EKS cluster provisioned automatically via user-data.

------------------------------------------------------------------------

## Destroying the Infrastructure

### Option 1: Automatic Cleanup

**Where to run:** Open **VS Code → Terminal → New Terminal** (or Git Bash) on your local Windows computer. Make sure the terminal is in the `terraform-aws-workstation` project directory. Do **not** run this command inside the EC2 workstation.

Run:

``` bash
terraform destroy
```

Type `yes` when prompted.

The Terraform destroy-time provisioner is intended to:

1.  Connect to the workstation EC2 instance through SSH.
2.  Verify AWS credentials on the workstation.
3.  Check whether the `roboshop` EKS cluster exists in `us-east-1`.
4.  If it exists, run
    `eksctl delete cluster --region us-east-1 --name roboshop --wait`.
5.  After the provisioner completes, Terraform destroys the workstation
    EC2 instance and other Terraform-managed resources, such as its
    security group.

**Important:** Automatic cleanup depends on successful SSH connectivity,
valid AWS credentials, sufficient AWS permissions, and the workstation
still being reachable. If the provisioner fails, Terraform may stop
before completing infrastructure destruction. Use the manual fallback
below if that happens.

### Option 2: Manual Cleanup (If Automatic Cleanup Fails)

#### Step 1: Delete the EKS cluster (inside the workstation)

**Where to run:** Open an SSH session to the EC2 workstation and run this in the workstation terminal as `ec2-user`. Do **not** run this command in your local VS Code terminal.

Run:

``` bash
sudo -H -u ec2-user env \
HOME=/home/ec2-user \
PATH=/usr/local/bin:/usr/bin:/bin \
AWS_PROFILE=default \
AWS_SHARED_CREDENTIALS_FILE=/home/ec2-user/.aws/credentials \
AWS_CONFIG_FILE=/home/ec2-user/.aws/config \
AWS_EC2_METADATA_DISABLED=true \
/usr/local/bin/eksctl delete cluster \
--region us-east-1 \
--name roboshop \
--wait
```

Wait for the command to finish successfully.

#### Step 2: Verify EKS cluster deletion (inside the workstation)

**Where to run:** Same SSH terminal on the EC2 workstation, as `ec2-user`.

``` bash
sudo -H -u ec2-user env \
HOME=/home/ec2-user \
AWS_SHARED_CREDENTIALS_FILE=/home/ec2-user/.aws/credentials \
AWS_CONFIG_FILE=/home/ec2-user/.aws/config \
AWS_EC2_METADATA_DISABLED=true \
/usr/local/bin/aws eks list-clusters --region us-east-1
```

Expected output when no EKS clusters remain in `us-east-1`:

``` json
{
  "clusters": []
}
```

If other clusters exist in the region, confirm specifically that
`roboshop` is absent.

#### Step 3: Exit the workstation (inside the workstation SSH session)

**Where to run:** Run this in the SSH terminal to disconnect from the EC2 instance and return to your local terminal.

``` bash
exit
```

#### Step 4: Destroy the Terraform-managed workstation (local computer)

**Where to run:** Back in **VS Code → Terminal** or Git Bash on your local computer. Confirm that the current directory is the `terraform-aws-workstation` project directory.

Run:

``` bash
terraform destroy
```

Review the plan and type `yes` when prompted.

Because EKS has already been deleted, the destroy provisioner's
cluster-existence check should skip EKS deletion if the provisioner can
connect and execute. If SSH still fails, resolve the connection issue
before proceeding. Do not manually remove Terraform state entries as a
routine workaround.

### Verify cleanup (local computer)

**Where to run:** Local VS Code terminal or Git Bash, in the Terraform project directory. Run this after `terraform destroy` completes:

``` bash
terraform show
```

Check the AWS Console for remaining resources that may incur charges:

-   **EC2 → Instances:** confirm the workstation instance is terminated.
-   **EC2 → Security Groups:** confirm the workstation security group is
    removed, if Terraform managed it.
-   **EC2 → Volumes:** check for unattached EBS volumes.
-   **EKS → Clusters:** confirm `roboshop` is absent.
-   **EC2 → Load Balancers / Target Groups:** check for leftover
    EKS-created load balancers or target groups.

EKS add-ons, manually created resources, or resources not managed by
this Terraform configuration may require separate cleanup. Do not assume
every AWS resource is removed by deleting the EKS cluster.

------------------------------------------------------------------------

## Quick Copy-Paste Cleanup

### Automatic cleanup (LOCAL COMPUTER — VS Code terminal or Git Bash)

Open a terminal on your Windows computer and change to the Terraform project directory (`terraform-aws-workstation`). Do not run this inside the EC2 workstation:

``` bash
terraform destroy
```

Type `yes` when prompted. The destroy provisioner will attempt to delete
the EKS cluster before Terraform destroys the workstation resources.

### Manual fallback

If automatic cleanup fails because of SSH or provisioner issues, follow these locations in order.

**Step 1 — INSIDE THE EC2 WORKSTATION:** Connect to the workstation using SSH. Run the following in its terminal as `ec2-user`:

``` bash
eksctl delete cluster --region us-east-1 --name roboshop --wait
```

After the cluster deletion succeeds, continue in the same SSH terminal.

**Step 2 — INSIDE THE EC2 WORKSTATION:** Exit the SSH session and return to your local computer:

``` bash
exit
```

**Step 3 — LOCAL COMPUTER (VS Code terminal or Git Bash):** In the local `terraform-aws-workstation` project directory, run:

``` bash
cd /d/devsecops-practice/repos/terraform-aws-workstation

terraform destroy
```

**Cleanup order:** Delete EKS → verify EKS deletion → exit workstation →
destroy Terraform-managed workstation infrastructure.

------------------------------------------------------------------------

## Recreate Workstation After Cleanup

**Where to run all commands in this section:** On your local Windows computer, in **VS Code → Terminal → New Terminal** or Git Bash. Make sure the current directory is the `terraform-aws-workstation` project directory. Do not run these Terraform commands inside the EC2 workstation.

Run:

### 1. Initialize Terraform

``` bash
terraform init
```

### 2. Review the infrastructure plan

``` bash
terraform plan
```

### 3. Create the workstation

``` bash
terraform apply
```

Type `yes` when prompted. The workstation and EKS cluster will be
provisioned using the existing Terraform configuration and bootstrap
scripts.

> **Important:** Keep your Terraform state and remote state bucket. Do
> not delete state files or the remote state bucket as part of routine
> practice cleanup. Check for remaining billable AWS resources after
> every cleanup.

------------------------------------------------------------------------

## Input Variables

  -----------------------------------------------------------------------
  Variable                Description             Default
  ----------------------- ----------------------- -----------------------
  `project`               Project name used in    `roboshop`
                          resource tags           

  `environment`           Environment name used   `dev`
                          in resource tags        

  `aws_access_key`        AWS Access Key ID       ---
                          (sensitive)             

  `aws_secret_key`        AWS Secret Access Key   ---
                          (sensitive)             

  `ssh_password`          SSH password for        ---
                          `ec2-user` (used by     
                          destroy provisioner)    
  -----------------------------------------------------------------------

------------------------------------------------------------------------

## Resources Created

  -----------------------------------------------------------------------
  Resource                            Description
  ----------------------------------- -----------------------------------
  `aws_instance.workstation`          RHEL 9 EC2 instance (`t3.micro`, 50
                                      GB gp3)

  `aws_security_group.workstation`    Security group allowing all
                                      inbound/outbound traffic

  `terraform_data.cluster_destroy`    Destroy-time provisioner intended
                                      to delete the EKS cluster
  -----------------------------------------------------------------------

------------------------------------------------------------------------

## AMI

Uses the latest `Redhat-9-DevOps-Practice` AMI owned by account
`973714476881`, filtered for EBS-backed HVM virtualization.

------------------------------------------------------------------------

## Provider

  Provider          Version    Region
  ----------------- ---------- -------------
  `hashicorp/aws`   `6.33.0`   `us-east-1`