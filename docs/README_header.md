# Terraform Enterprise on AWS (Active-Active)

Code which deploys a production-grade Terraform Enterprise (TFE) instance on AWS with the `active-active` operational mode, spread across several availability zones.
It calls the public module [`hashicorp/terraform-enterprise-hvd/aws`](https://registry.terraform.io/modules/hashicorp/terraform-enterprise-hvd/aws/latest), which follows the HashiCorp Validated Designs (HVD), and exposes the settings that usually differ from one customer to another (version, VM size, VM image, networking, DNS, container registry).

The code deploys into an **existing VPC** and expects the **secrets and the TLS certificate to already exist in AWS Secrets Manager**. The [Getting Started](#getting-started) section explains each step, from creating the secrets to configuring the first organization.

> **Note:** the internal lab tool HAL deploys a local TFE with containers (PostgreSQL, Redis and an S3 gateway) and a self-signed certificate. This code is the AWS equivalent for a real environment: Aurora PostgreSQL, ElastiCache Redis, Amazon S3, an Auto Scaling group and a load balancer.

## Architecture

```mermaid
flowchart TB
    users[Users, VCS and agents] -->|HTTPS 443| lb[Load balancer - multi AZ]
    subgraph vpc[Existing VPC]
        lb --> ec2a[TFE EC2 - AZ a]
        lb --> ec2b[TFE EC2 - AZ b]
        ec2a --> aurora[(Aurora PostgreSQL - writer and reader in different AZ)]
        ec2b --> aurora
        ec2a --> redis[(ElastiCache Redis - multi AZ with failover)]
        ec2b --> redis
        ec2a --> s3[(S3 bucket)]
        ec2b --> s3
    end
    sm[AWS Secrets Manager] -.->|bootstrap at boot| ec2a
    sm -.->|bootstrap at boot| ec2b
```

| Layer | AWS service | High availability |
| ----- | ----------- | ----------------- |
| Compute | Auto Scaling group of EC2 instances running the TFE container (Docker or Podman) | Instances are spread across the subnets (availability zones) of `ec2_subnet_ids` |
| Entry point | Network Load Balancer (internal by default) | Subnets of `lb_subnet_ids` in several availability zones |
| Database | Aurora PostgreSQL | One writer and `rds_aurora_replica_count` reader(s) in different availability zones |
| Cache and queue | ElastiCache Redis | Multi-AZ replication group with automatic failover (always enabled by this code) |
| Object storage | Amazon S3 bucket | Regional service, accessed with the instance profile |
| Secrets | AWS Secrets Manager | Read by the instances at boot time |

The EC2 instances are stateless and immutable: every piece of data lives in Aurora, Redis and S3. Upgrades, certificate rotations and image changes are done by replacing the instances.

## Permissions

### AWS Permissions

The identity that runs Terraform needs permissions to create and manage the resources of the module, on the target account:

* Amazon EC2 (launch template, security groups), Auto Scaling and Elastic Load Balancing.
* Amazon RDS (Aurora cluster, instances, subnet group, parameter groups).
* Amazon ElastiCache (replication group, subnet group, parameter group).
* Amazon S3 (TFE bucket) and, when enabled, AWS KMS.
* AWS IAM (instance role, instance profile and inline policies).
* Amazon Route 53 (only when `create_route53_tfe_dns_record` is `true`).
* AWS Secrets Manager: read access (`secretsmanager:GetSecretValue`, `secretsmanager:DescribeSecret`) to the seven bootstrap secrets.

Apply the principle of least privilege and scope the permissions to the account and region of the deployment. No permission is required on the secret **values** other than reading them: the secrets are created outside of Terraform, so their values never appear in the Terraform state.

## Authentication

### AWS Authentication

The `aws` provider only needs the `region` variable. The credentials are provided by the environment. The recommended method is the HCP Terraform dynamic provider credentials for AWS (OpenID Connect), which avoids storing any access key:

* `TFC_AWS_PROVIDER_AUTH` - set to `true` to enable dynamic credentials.
* `TFC_AWS_RUN_ROLE_ARN` - ARN of the IAM role that the workspace assumes. Its trust policy must trust the OIDC provider of your HCP Terraform or Terraform Enterprise instance, for this organization, project and workspace.

Do not store long-lived `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` values in the workspace unless dynamic credentials are impossible. In that case, mark them as sensitive.

## Prerequisites

Before using this code, gather the following items:

* A **Terraform Enterprise license file** (`.hclic`) provided by HashiCorp / IBM. It is also used as the password to pull the TFE image from `images.releases.hashicorp.com`.
* An **existing VPC** with at least two subnets, in two different availability zones, for each of: the load balancer, the EC2 instances, the Aurora database and Redis. Use private subnets, except for the load balancer when `lb_is_internal` is `false`.
* **Outbound access** from the EC2 subnets to `images.releases.hashicorp.com` (TFE image), to AWS APIs (Secrets Manager, S3, EC2) and to the Terraform registries and your VCS provider. Without internet access, mirror the image in a private registry (see [Container images](#container-images)) and bake the dependencies in a custom image.
* A **fully qualified domain name** for TFE (for example `tfe.example.com`) and, optionally, the Route 53 hosted zone where to create the record.
* A **TLS certificate** for that FQDN (see [Step 2](#step-2---prepare-the-tls-certificate)).
* The **AWS CLI** and `openssl` (or PowerShell) on the workstation that creates the secrets.
* A way to reach the load balancer. The load balancer is internal by default, so the network of the users, the VCS and the agents must be able to route to it (VPN, Direct Connect, peering).

## Getting Started

### Step 1 - Create the secrets in AWS Secrets Manager

The EC2 instances read seven **plaintext** secrets at boot time. Create them in the same region as the deployment, **outside of Terraform**, and give their ARN to the code through the variables below.

| Secret | Variable receiving the ARN | Purpose and format |
| ------ | -------------------------- | ------------------ |
| License | `tfe_license_secret_arn` | Raw content of the `.hclic` file. TFE does not start without a valid license, and the license is used to pull the TFE image. |
| Encryption password | `tfe_encryption_password_secret_arn` | Random password that protects the unseal key and the root token of the Vault embedded in TFE, which encrypts the sensitive data (variables, state, credentials). **Never lose or change it**: the encrypted data could not be decrypted anymore. |
| Database password | `tfe_database_password_secret_arn` | Master password of the Aurora PostgreSQL cluster. 8 to 128 characters, without `@`, `"` or `/`. |
| Redis password | `tfe_redis_password_secret_arn` | Authentication password of the ElastiCache replication group. 16 to 128 characters, without `@`, `"` or `/`. |
| TLS certificate | `tfe_tls_cert_secret_arn` | PEM certificate (with the intermediate chain) of the TFE FQDN, **base64-encoded**. |
| TLS private key | `tfe_tls_privkey_secret_arn` | PEM private key, not password protected, **base64-encoded**. |
| TLS CA bundle | `tfe_tls_ca_bundle_secret_arn` | PEM bundle of the certificate authority that signed the certificate, **base64-encoded**. Add the CA of the systems TFE calls when they use a private CA (VCS, SSO identity provider, private registry). |

Create the license secret from the file, then the three generated passwords (bash):

```bash
export AWS_REGION="ca-central-1"

aws secretsmanager create-secret --name tfe/license \
  --secret-string file://terraform.hclic

for name in encryption-password database-password redis-password; do
  aws secretsmanager create-secret --name "tfe/${name}" \
    --secret-string "$(aws secretsmanager get-random-password \
      --password-length 40 --exclude-punctuation \
      --query RandomPassword --output text)"
done
```

On PowerShell, generate the passwords with a cryptographically secure generator:

```powershell
$env:AWS_REGION = "ca-central-1"

aws secretsmanager create-secret --name tfe/license --secret-string file://terraform.hclic

foreach ($name in "encryption-password", "database-password", "redis-password") {
  $bytes = New-Object byte[] 24
  [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
  $value = -join ($bytes | ForEach-Object { $_.ToString("x2") })
  aws secretsmanager create-secret --name "tfe/$name" --secret-string $value
}
```

Each command returns the secret `ARN`. The AWS console works as well: **Store a new secret**, type **Other type of secret**, tab **Plaintext**.

> **Note:** the secrets are encrypted with the default AWS managed key `aws/secretsmanager`. If you use a customer managed KMS key, its key policy must allow the TFE instance role to decrypt with it.

### Step 2 - Prepare the TLS certificate

TFE terminates TLS itself, on the instances, with the certificate stored in Secrets Manager. The load balancer is a layer 4 Network Load Balancer that forwards the encrypted traffic.

Requirements for the certificate:

* The subject alternative name must contain the value of `tfe_fqdn`.
* The file must be in PEM format and contain the full chain (certificate, then intermediates).
* The private key must be in PEM format and **not** protected by a passphrase.
* Production environments should use a certificate issued by your corporate or public certificate authority. A self-signed certificate is acceptable for a proof of concept only, and the users and the agents then have to trust it.

Base64-encode the three PEM files **without line breaks**, then store the result as plaintext secrets:

```bash
aws secretsmanager create-secret --name tfe/tls-cert \
  --secret-string "$(base64 -w 0 tfe_cert.pem)"
aws secretsmanager create-secret --name tfe/tls-privkey \
  --secret-string "$(base64 -w 0 tfe_privkey.pem)"
aws secretsmanager create-secret --name tfe/tls-ca-bundle \
  --secret-string "$(base64 -w 0 tfe_ca_bundle.pem)"
```

On macOS, use `base64` without the `-w 0` option. On PowerShell:

```powershell
foreach ($f in @{ "tls-cert" = "tfe_cert.pem"; "tls-privkey" = "tfe_privkey.pem"; "tls-ca-bundle" = "tfe_ca_bundle.pem" }.GetEnumerator()) {
  $b64 = [Convert]::ToBase64String([IO.File]::ReadAllBytes($f.Value))
  aws secretsmanager create-secret --name "tfe/$($f.Key)" --secret-string $b64
}
```

For a proof of concept only, a self-signed certificate (used as its own CA bundle) can be generated with:

```bash
openssl req -x509 -newkey rsa:4096 -sha256 -days 365 -nodes \
  -keyout tfe_privkey.pem -out tfe_cert.pem \
  -subj "/CN=tfe.example.com" -addext "subjectAltName=DNS:tfe.example.com"
cp tfe_cert.pem tfe_ca_bundle.pem
```

Never commit the certificate files, the private key or the license to the repository.

### Step 3 - Configure the workspace variables

In the HCP Terraform workspace that runs this code, set the Terraform variables listed in `terraform.tfvars.example` and the AWS authentication environment variables (see [AWS Authentication](#aws-authentication)). The minimum is the region, the prefix, the network identifiers, the seven secret ARNs, the FQDN and the TFE version.

The workspace must have a remote execution mode (not local) so that the state is stored by HCP Terraform and not on a workstation.

### Step 4 - Deploy

Start with **one** instance (`asg_instance_count = 1`). The first instance initializes the database schema and the internal Vault. Run the plan, review it, then apply it from HCP Terraform. The creation of Aurora and ElastiCache takes around 15 to 25 minutes.

Once TFE is healthy (Step 5), raise `asg_instance_count` to `2` or `3` and apply again. The Auto Scaling group distributes the new instances in the availability zones of `ec2_subnet_ids`, which gives the active-active, multi-AZ topology. The value cannot exceed `asg_max_size`.

### Step 5 - Verify the installation

If `create_route53_tfe_dns_record` is `false`, create a DNS record (alias or CNAME) from `tfe_fqdn` to the `lb_dns_name` output. Then connect to an instance (SSM Session Manager when `ec2_allow_ssm` is `true`, SSH otherwise) and follow the installation:

```bash
aws ssm start-session --target <instance-id>
sudo tail -f /var/log/tfe-cloud-init.log
```

The installation is complete when the log contains `[INFO] tfe_user_data script finished successfully!`. Then check the health of the application:

```bash
cd /etc/tfe
sudo docker compose exec tfe tfe-health-check-status
```

With Podman, use `sudo podman exec -it <container-name> tfe-health-check-status`. The health endpoint also answers from any workstation that reaches the load balancer: `https://<tfe_fqdn>/_health_check` for the versions before 2.0, and `https://<tfe_fqdn>/api/v1/health/readiness` from 2.0.

### Step 6 - Create the initial admin user

The first administrator is created with an **initial admin creation token** (IACT), valid for 60 minutes after the application starts. If the window has expired, restart the instance. Retrieve the token from the instance:

```bash
cd /etc/tfe
sudo docker compose exec tfe tfectl admin token
```

Then open the following URL in a browser (the output `tfe_create_initial_admin_user_url` gives the pattern) and create the administrator:

```text
https://<tfe_fqdn>/admin/account/new?token=<IACT_TOKEN>
```

If the browser path is refused, either set `tfe_iact_subnets` to the CIDR of your workstation (then apply again), or create the user from the instance with the API:

```bash
curl --header "Content-Type: application/json" --request POST \
  --data '{"username":"admin","email":"admin@example.com","password":"<strong-password>"}' \
  "https://<tfe_fqdn>/admin/initial-admin-user?token=<IACT_TOKEN>"
```

Keep this local administrator as a **break-glass account** (store its credentials in your password manager). It lets you sign in if the SSO configuration breaks. It is only possible while no other user exists in TFE.

### Step 7 - Configure the single sign-on (SAML)

As an example, the SSO is configured with SAML 2.0 by a site administrator, in **Site Admin > SAML** (`https://<tfe_fqdn>/app/admin/saml`).

First, create a SAML application in your identity provider (Microsoft Entra ID, Okta, Authentik and so on) with these values:

| Identity provider field | Value |
| ----------------------- | ----- |
| Audience (entity ID) | `https://<tfe_fqdn>/users/saml/metadata` |
| Recipient and ACS (consumer) URL | `https://<tfe_fqdn>/users/saml/auth` |
| Service provider metadata | `https://<tfe_fqdn>/users/saml/metadata.xml` |

Send these attributes in the assertion: a `Username` attribute, a `MemberOf` attribute (team names, case-sensitive) and, optionally, a boolean `SiteAdmin` attribute.

Then, in TFE, enable **SAML single sign-on** and fill in the **Single Sign-On URL**, the **Single Log-Out URL** and the **IdP Certificate** provided by the identity provider, plus the attribute names above. Save the settings and test the login in a private browser window **before** logging out of the local administrator account.

With SCIM provisioning enabled, SAML is only used for authentication and the users and teams come from the identity provider.

> **Note:** the HAL lab tool shows a working example of this configuration with Authentik (`hal tf saml enable`): attributes `Username` and `MemberOf`, and teams pre-created with names matching the groups.

### Step 8 - Create the first organization

Sign in with an administrator and create the first organization, which holds the teams, projects and workspaces. In the UI, select **Create organization**, then provide a name and the email of the organization. The same operation is available with the API:

```bash
curl --header "Authorization: Bearer <ADMIN_API_TOKEN>" \
  --header "Content-Type: application/vnd.api+json" --request POST \
  --data '{"data":{"type":"organizations","attributes":{"name":"my-org","email":"admin@example.com"}}}' \
  "https://<tfe_fqdn>/api/v2/organizations"
```

Next recommended actions:

* Create teams whose names match the `MemberOf` values sent by the identity provider, and assign them permissions.
* Create a project and a first workspace, and connect your VCS provider.
* Publish the modules and providers in the private registry.
* Configure dynamic provider credentials for the clouds you deploy to.

## Configuration Reference

The variables below are the ones customers usually adapt. The complete list, with types and defaults, is in the generated documentation at the end of this page.

### Terraform Enterprise version

| Variable | Default | Description |
| -------- | ------- | ----------- |
| `tfe_image_tag` | none (required) | Version of TFE to deploy. Both calendar tags (`v202507-1`) and semantic tags (`2.0.5`) are accepted. Choose it on the HashiCorp releases page. |

### Virtual machines

| Variable | Default | Description |
| -------- | ------- | ----------- |
| `ec2_instance_size` | `m7i.xlarge` | EC2 instance type. Increase it to run more concurrent runs. |
| `ec2_os_distro` | `ubuntu` | `ubuntu`, `rhel` (RHEL 9), `rhel10`, `al2023` or `centos`. |
| `container_runtime` | `docker` | `docker` (recommended with `ubuntu`) or `podman` (recommended with `rhel`). `al2023` only supports `docker`. |
| `ec2_ami_id` | `null` | Custom AMI. When `null`, the latest marketplace image of `ec2_os_distro` is used. |
| `asg_instance_count` | `1` | Number of instances. Use `2` or more for the active-active topology. |
| `asg_max_size` | `3` | Maximum size of the Auto Scaling group. |
| `ec2_allow_ssm` | `false` | Attach the SSM policy for shell access without SSH. |
| `ec2_ssh_key_pair` | `null` | Existing key pair for SSH access. |
| `cidr_allow_ingress_ec2_ssh` | `null` | CIDR ranges allowed to connect with SSH. |

#### Custom VM image

Many customers must use a hardened image that comes from their own catalog. Set `ec2_ami_id` to that image and make `ec2_os_distro` match its operating system, otherwise the boot script uses the wrong package manager. The image must:

* Be a Linux image of one of the supported distributions, with cloud-init enabled, since the TFE installation is done by the instance user data.
* Contain, or be able to install at boot, the AWS CLI, `unzip` and the container runtime selected by `container_runtime`. Without internet access to the package repositories, bake them into the image (for example with Packer).
* Allow the instance role to reach AWS Secrets Manager and Amazon S3, directly or through VPC endpoints.
* For `centos`, an AMI ID is mandatory.

The image is an input of the launch template. To roll out a new image, apply the change then replace the instances one at a time.

#### Container images

By default the TFE image comes from `images.releases.hashicorp.com`, authenticated with the license. In a restricted network, mirror it and set `tfe_image_repository_url`, `tfe_image_name`, `tfe_image_repository_username` and, if needed, `tfe_image_repository_password` (sensitive). With Amazon ECR, use the registry URI, the repository name, the username `AWS` and leave the password `null` so that the instance profile is used.

The image that executes the runs can be replaced with `tfe_run_pipeline_image`. The registry that hosts it must allow anonymous pulls.

### Network and access

| Variable | Default | Description |
| -------- | ------- | ----------- |
| `lb_is_internal` | `true` | Internal (recommended) or internet-facing load balancer. |
| `cidr_allow_ingress_tfe_443` | `["0.0.0.0/0"]` | CIDR ranges allowed to reach TFE over HTTPS. Restrict it to the users, the VCS and the agents. |
| `create_route53_tfe_dns_record` | `false` | Create the Route 53 alias record of `tfe_fqdn`. |
| `route53_tfe_hosted_zone_name` | `null` | Hosted zone of the record. |
| `route53_tfe_hosted_zone_is_private` | `true` | Must be `true` for an internal load balancer and `false` otherwise. |
| `tfe_iact_subnets` | `null` | CIDR ranges allowed to retrieve the initial admin token from a browser. |

### Database and cache

| Variable | Default | Description |
| -------- | ------- | ----------- |
| `rds_aurora_instance_class` | `db.r6i.xlarge` | Instance class of the Aurora instances. |
| `rds_aurora_replica_count` | `1` | Number of readers. Keep at least `1` for a database failover. |
| `rds_skip_final_snapshot` | `false` | Keep `false` so that a snapshot is taken before the cluster is destroyed. |
| `redis_node_type` | `cache.m5.large` | ElastiCache node type. |

## Operations

### Upgrade Terraform Enterprise

During a maintenance window, so that no run is interrupted: drain the nodes with `tfectl node drain --all` from the TFE container, take a snapshot of the Aurora cluster, change `tfe_image_tag`, apply, then terminate the instances one at a time. The Auto Scaling group replaces them with instances that install the new version.

### Rotate the TLS certificate

Update the value of the three TLS secrets in Secrets Manager (the ARN does not change), then terminate the instances one at a time so that the replacement instances read the new values.

### Change the VM size or image

Change `ec2_instance_size` or `ec2_ami_id`, apply, then terminate the instances one at a time. The Auto Scaling group creates the replacement from the new launch template.

## Manual Configurations

Some configurations are not managed by this code and must be done manually:

1. **Secrets and certificate**: the seven secrets in AWS Secrets Manager (Steps 1 and 2) and the DNS zone are prerequisites created outside of this code.
2. **DNS**: when `create_route53_tfe_dns_record` is `false`, create the record of `tfe_fqdn` to the `lb_dns_name` output.
3. **Initial admin user**: create it with the IACT token (Step 6).
4. **Single sign-on and SCIM**: configure them in the Site Admin settings and in the identity provider (Step 7).
5. **First organization, teams, projects and workspaces**: create them in TFE (Step 8). They can then be managed with the `tfe` provider.
6. **Monitoring and backups**: enable the Aurora backups, monitor the health endpoint and plan the AWS Backup or snapshot policy according to your recovery objectives.
