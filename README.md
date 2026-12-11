<!-- BEGIN_TF_DOCS -->
# Terraform Enterprise on AWS (Active-Active)

Quick-start example to deploy Terraform Enterprise (TFE) infrastructure on AWS with the `active-active` operational mode, spread across several availability zones.
It calls the public module [`hashicorp/terraform-enterprise-hvd/aws`](https://registry.terraform.io/modules/hashicorp/terraform-enterprise-hvd/aws/latest), which follows the HashiCorp Validated Designs (HVD), and exposes the settings that usually differ from one customer to another (version, VM size, VM image, networking, DNS, container registry).

The code is run locally with **Terraform Community Edition** (the `terraform` CLI), without HCP Terraform or Terraform Enterprise. It deploys into an **existing VPC** and expects the **secrets and the TLS certificate to already exist in AWS Secrets Manager**. The [Getting Started](#getting-started) section explains each step, from creating the secrets to the first connection, the single sign-on (SSO) and the first organization.

> **Note:** the internal lab tool HAL deploys a local TFE with containers (PostgreSQL, Redis and an S3 gateway) and a self-signed certificate. This code is the AWS equivalent for a real environment: Aurora PostgreSQL, ElastiCache Redis, Amazon S3, an Auto Scaling group and a load balancer.

## Architecture

This repository uses the [HashiCorp Validated Designs installation guide](https://developer.hashicorp.com/validated-designs/terraform/installation-guide/introduction) as its architectural reference. The diagram below illustrates two application nodes; the HVD reference design recommends three nodes across three availability zones for production resilience. Bootstrap with one node, then scale out after validation. A multi-AZ deployment is not cross-region disaster recovery.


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

### Main network flows

| Source | Destination | Typical port | Purpose |
| --- | --- | --- | --- |
| Users, Terraform CLI and automation | TFE load balancer | HTTPS 443 | UI and API |
| VCS webhook service | TFE load balancer | HTTPS 443 | Repository-triggered runs, when configured |
| TFE nodes | VCS provider and identity provider | HTTPS 443 | VCS APIs and SSO-related communication |
| User browser | Identity provider | HTTPS 443 | SAML authentication redirects |
| Terraform agents | TFE endpoint | HTTPS 443 | Agent registration and job communication |
| Agents / TFE execution environment | Cloud APIs, providers, modules and targets | Depends on target | Terraform runs |
| TFE nodes | Aurora PostgreSQL | TCP 5432 | Application database |
| TFE nodes | ElastiCache Redis | TCP 6379, as configured | Shared cache and coordination |
| TFE nodes | S3, Secrets Manager, AWS APIs | HTTPS 443 | Storage and bootstrap |
| TFE nodes and execution environment | HashiCorp image, release and registry services | HTTPS 443 | Images, binaries, providers and modules |
| TFE nodes | `reporting.hashicorp.services` | HTTPS 443 | License usage reporting |
| TFE application nodes | Other TFE application nodes | Configuration-specific | Embedded Vault communication |

Agent request forwarding may require TCP 7146 when that feature is enabled. These are logical flows, not firewall rules: confirm the [official network requirements](https://developer.hashicorp.com/terraform/enterprise/deploy/configuration/network) and restrict inbound sources. An internal load balancer needs private routing for users, agents and webhook providers.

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

Apply the principle of least privilege and scope the permissions to the account and region of the deployment. The secrets are created outside of Terraform, which keeps the license, the encryption password and the TLS material out of the code. Terraform only needs their ARN.

> **Warning:** the module reads the database and Redis passwords from Secrets Manager with a data source, so these two values are written **in clear text in the Terraform state file** (`terraform.tfstate`). See [State file](#state-file).

## Authentication

### AWS Authentication

The `aws` provider only needs the `region` variable. The credentials are the ones of the workstation that runs Terraform. Use the standard AWS credential chain, in this order of preference:

* **AWS IAM Identity Center (SSO)**: `aws configure sso`, then `aws sso login --profile <profile>` and `export AWS_PROFILE=<profile>`. The credentials are temporary.
* **An assumed role**: a profile with `role_arn` and `source_profile` in `~/.aws/config`, selected with `AWS_PROFILE`.
* **Environment variables** `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_SESSION_TOKEN`, only with temporary credentials.

Avoid long-lived access keys. Never write a key in a `.tf` or `.tfvars` file. Check the identity before every run with `aws sts get-caller-identity`.

### State file

Terraform Community Edition stores the state in a local `terraform.tfstate` file. This file contains the database and Redis passwords in clear text, and it is the only record of what was deployed. Therefore:

* Keep it out of version control (`*.tfstate` is already ignored by git) and restrict its access to the administrators.
* Keep it on an encrypted disk and back it up. Losing it makes the next `apply` try to create everything again.
* To share the deployment between several administrators, use a remote backend with encryption and locking, such as an S3 bucket with `use_lockfile = true` (Terraform 1.10 or later) and KMS encryption. Add the `backend "s3"` block in `versions.tf` of **your own copy** of the code, then run `terraform init -migrate-state`.

## Prerequisites

Before using this code, gather the following items:

* A **Terraform Enterprise license file** (`.hclic`) provided by HashiCorp / IBM. It is also used as the password to pull the TFE image from `images.releases.hashicorp.com`.
* An **existing VPC** with at least two subnets, in two different availability zones, for each of: the load balancer, the EC2 instances, the Aurora database and Redis. Use private subnets, except for the load balancer when `lb_is_internal` is `false`.
* **Outbound access** from the EC2 subnets to `images.releases.hashicorp.com` (TFE image), to AWS APIs (Secrets Manager, S3, EC2) and to the Terraform registries and your VCS provider. Without internet access, mirror the image in a private registry (see [Container images](#container-images)) and bake the dependencies in a custom image.
* A **fully qualified domain name** for TFE (for example `tfe.example.com`) and, optionally, the Route 53 hosted zone where to create the record.
* A **TLS certificate** for that FQDN (see [Step 2](#step-2---prepare-the-tls-certificate)).
* **Terraform** 1.9 or later (Community Edition), the **AWS CLI** and `openssl` (or PowerShell) on the workstation that creates the secrets and runs the code.
* An **identity-provider administrator** (Microsoft Entra ID, Okta, Keycloak...) who can create a SAML application, for the SSO configuration of [Step 7](#step-7---configure-the-single-sign-on-sso).
* A way to reach the load balancer. The load balancer is internal by default, so the network of the users, the VCS and the agents must be able to route to it (VPN, Direct Connect, peering).

### Validated Design sizing considerations

The HVD reference sizing recommends `m7i.2xlarge` (8 vCPU / 32 GiB) as a baseline application node and `m7i.4xlarge` for greater capacity, rather than burstable T-family instances. The defaults in this example may be smaller: verify the actual instance size, disk performance, number of availability zones and workload concurrency before production use. Use trusted TLS certificates rather than self-signed certificates.

## Getting Started

The deployment is done in two phases. The steps 1 to 5 build the infrastructure, and the steps 6 to 8 are the **first connection to the Terraform Enterprise web page**, which the customer must complete by hand:

1. Create the secrets in AWS Secrets Manager.
2. Prepare the TLS certificate.
3. Fill in the variables.
4. Deploy with `terraform init`, `plan` and `apply`.
5. Verify the installation.
6. Open the Terraform Enterprise page and create the initial admin user.
7. Configure the SSO.
8. Create the first organization.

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

### Step 3 - Fill in the variables

Copy the example file and replace every `<placeholder>` with the values of your environment:

```bash
cp terraform.tfvars.example terraform.tfvars
```

The minimum is the region, the prefix, the network identifiers, the seven secret ARNs, the FQDN and the TFE version. The file `terraform.tfvars` is ignored by git. It contains no secret value (only ARNs), but keep it out of version control anyway.

Authenticate to AWS (see [AWS Authentication](#aws-authentication)) and check the account:

```bash
aws sts get-caller-identity
```

### Step 4 - Deploy

Start with **one** instance (`asg_instance_count = 1`). The first instance initializes the database schema and the internal Vault. Run the commands below from the directory of the code and review the plan before the apply:

```bash
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

The creation of Aurora and ElastiCache takes around 15 to 25 minutes. When it ends, Terraform prints the outputs `tfe_url` and `lb_dns_name`.

Once TFE is healthy (Step 5), set `asg_instance_count` to `2` or `3` in `terraform.tfvars` and run `terraform plan` then `terraform apply` again. The Auto Scaling group distributes the new instances in the availability zones of `ec2_subnet_ids`, which gives the active-active, multi-AZ topology. The value cannot exceed `asg_max_size`.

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

### Step 6 - Open the page and create the initial admin user

At this point the infrastructure is deployed, but nobody can sign in yet: Terraform Enterprise has no user. The customer must open the web page and create the first administrator.

1. Make sure your workstation reaches the load balancer. It is internal by default, so connect to the VPN (or the Direct Connect or peering network) first.
2. Make sure `tfe_fqdn` resolves to the load balancer: automatic with `create_route53_tfe_dns_record = true` (a private hosted zone is only resolved from inside the network), otherwise create the record yourself.
3. Open `https://<tfe_fqdn>` in a browser. With a certificate issued by a private or self-signed authority, import that authority in your operating system or browser first, otherwise the browser shows a security warning.
4. No account exists yet, so you cannot sign in: create the administrator with the initial admin creation token (IACT) as described below.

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

This creation is only possible while no other user exists in TFE. Keep this local administrator as a **break-glass account** (store its credentials in your password manager). It lets you sign in if the SSO configuration breaks.

### Step 7 - Configure the single sign-on (SSO)

The customer must now connect Terraform Enterprise to its identity provider, so that the users sign in with their corporate account instead of local accounts. As an example, the SSO is configured here with SAML 2.0, by a site administrator, in **Site Admin > SAML** (`https://<tfe_fqdn>/app/admin/saml`). The page is reached from the user menu, **Site Admin**, then **SAML**.

First, create a SAML application in your identity provider (Microsoft Entra ID, Okta, Keycloak and so on) with these values:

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

Sign in with an administrator (through the SSO, or with the break-glass account) and create the first organization. An organization is the top-level container of Terraform Enterprise: it holds the teams, the projects, the workspaces and the private registry of a business unit. Nothing can be deployed with Terraform Enterprise until one exists. In the UI, select **Create organization**, then provide a name and the email of the organization. The same operation is available with the API, with a token created in **User Settings > Tokens**:

```bash
curl --header "Authorization: Bearer <ADMIN_API_TOKEN>" \
  --header "Content-Type: application/vnd.api+json" --request POST \
  --data '{"data":{"type":"organizations","attributes":{"name":"my-org","email":"admin@example.com"}}}' \
  "https://<tfe_fqdn>/api/v2/organizations"
```

Next recommended actions:

* Create teams whose names match the `MemberOf` values sent by the identity provider, and assign them permissions.
* In Terraform Enterprise, create a project and a first workspace, and connect your VCS provider.
* Publish the modules and providers in the private registry of the organization.
* Configure the credentials (for example dynamic provider credentials) that the Terraform Enterprise workspaces use to reach your clouds.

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

## Remaining Activities: Operational Readiness

Completing the first organization and a successful workspace run proves basic functionality, not production readiness. Assign owners and complete the following activities according to your organization's requirements. For detailed procedures, see the [Terraform Administration Guide](https://developer.hashicorp.com/validated-designs/terraform/administration-guide/introduction).

- [ ] **Identity and governance:** SSO, multi-factor authentication, team permissions, emergency access, workspace conventions and secure cloud credentials.
- [ ] **Monitoring and alerting:** Enable TFE application metrics, monitor every application node, run queues, agent health, EC2, Aurora, Redis and load balancer health. Define alerts and incident ownership.
- [ ] **Logging and audit:** Centralize TFE application and audit logs, infrastructure logs and agent logs; define retention and access controls.
- [ ] **Backups and restore:** Protect Aurora, S3, Terraform bootstrap state, configuration and required secrets. Define recovery objectives and test restoration. The TFE Backup API is not a replacement for routine cloud-native backups.
- [ ] **Availability and disaster recovery:** Verify multi-AZ operation and failover. Plan cross-region recovery separately if required.
- [ ] **Security:** Review security groups, IAM, TLS rotation, patching, vulnerability management and isolation of EC2 instance metadata from Terraform runs.
- [ ] **Lifecycle and capacity:** Validate sizing, run concurrency, upgrades, agent maintenance and rollback procedures.
- [ ] **Operations:** Establish ownership, support contacts, licensing and usage reporting, cost monitoring and incident procedures.

Reference: [HashiCorp Validated Designs installation guide](https://developer.hashicorp.com/validated-designs/terraform/installation-guide/introduction).

## Ongoing Infrastructure Changes

Every change is made by editing `terraform.tfvars`, then running `terraform plan` and `terraform apply` from the same directory and with the same `terraform.tfstate`.

### Upgrade Terraform Enterprise

During a maintenance window, so that no run is interrupted: drain the nodes with `tfectl node drain --all` from the TFE container, take a snapshot of the Aurora cluster, change `tfe_image_tag`, apply, then terminate the instances one at a time. The Auto Scaling group replaces them with instances that install the new version.

### Rotate the TLS certificate

Update the value of the three TLS secrets in Secrets Manager (the ARN does not change), then terminate the instances one at a time so that the replacement instances read the new values.

### Change the VM size or image

Change `ec2_instance_size` or `ec2_ami_id`, apply, then terminate the instances one at a time. The Auto Scaling group creates the replacement from the new launch template.

### Destroy the deployment

Run `terraform destroy` from the same directory. With `rds_skip_final_snapshot = false`, a final snapshot of the database is kept. The secrets of Secrets Manager are not managed by this code and must be deleted by hand.

## Manual Configurations

Some configurations are not managed by this code and must be done manually:

1. **Secrets and certificate**: the seven secrets in AWS Secrets Manager (Steps 1 and 2) and the DNS zone are prerequisites created outside of this code.
2. **DNS**: when `create_route53_tfe_dns_record` is `false`, create the record of `tfe_fqdn` to the `lb_dns_name` output.
3. **Access to the page**: the network route to the load balancer and the trust of the certificate authority on the workstations of the users.
4. **Initial admin user**: create it with the IACT token (Step 6).
5. **Single sign-on and SCIM**: configure them in the Site Admin settings and in the identity provider (Step 7).
6. **First organization, teams, projects and workspaces**: create them in Terraform Enterprise (Step 8). They can then be managed with the `tfe` provider.
7. **State file, monitoring and backups**: back up `terraform.tfstate`, enable the Aurora backups, monitor the health endpoint and plan the AWS Backup or snapshot policy according to your recovery objectives.

## Documentation

## Requirements

The following requirements are needed by this module:

- <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) (>= 1.9.0)

- <a name="requirement_aws"></a> [aws](#requirement\_aws) (~> 5.100)

## Modules

The following Modules are called:

### <a name="module_terraform_enterprise"></a> [terraform\_enterprise](#module\_terraform\_enterprise)

Source: hashicorp/terraform-enterprise-hvd/aws

Version: ~> 0.5.1

## Required Inputs

The following input variables are required:

### <a name="input_ec2_subnet_ids"></a> [ec2\_subnet\_ids](#input\_ec2\_subnet\_ids)

Description: (Required) Private subnet IDs where the Terraform Enterprise EC2 instances are launched. Provide at least two subnets located in different availability zones.

Type: `list(string)`

### <a name="input_friendly_name_prefix"></a> [friendly\_name\_prefix](#input\_friendly\_name\_prefix)

Description: (Required) Prefix used to name every AWS resource of the deployment (e.g. `prod`). It must not contain the string `tfe`.

Type: `string`

### <a name="input_lb_subnet_ids"></a> [lb\_subnet\_ids](#input\_lb\_subnet\_ids)

Description: (Required) Subnet IDs of the load balancer. Use private subnets when `lb_is_internal` is `true`, public subnets otherwise. Provide at least two subnets located in different availability zones.

Type: `list(string)`

### <a name="input_rds_subnet_ids"></a> [rds\_subnet\_ids](#input\_rds\_subnet\_ids)

Description: (Required) Private subnet IDs of the Aurora PostgreSQL subnet group. Provide at least two subnets located in different availability zones.

Type: `list(string)`

### <a name="input_redis_subnet_ids"></a> [redis\_subnet\_ids](#input\_redis\_subnet\_ids)

Description: (Required) Private subnet IDs of the ElastiCache Redis subnet group. Provide at least two subnets located in different availability zones.

Type: `list(string)`

### <a name="input_region"></a> [region](#input\_region)

Description: (Required) AWS region where Terraform Enterprise is deployed (e.g. `ca-central-1`).

Type: `string`

### <a name="input_tfe_database_password_secret_arn"></a> [tfe\_database\_password\_secret\_arn](#input\_tfe\_database\_password\_secret\_arn)

Description: (Required) ARN of the AWS Secrets Manager plaintext secret holding the Aurora PostgreSQL master password (8 to 128 characters, without `@`, `"` or `/`).

Type: `string`

### <a name="input_tfe_encryption_password_secret_arn"></a> [tfe\_encryption\_password\_secret\_arn](#input\_tfe\_encryption\_password\_secret\_arn)

Description: (Required) ARN of the AWS Secrets Manager plaintext secret holding the Terraform Enterprise encryption password. It protects the unseal key and root token of the internal Vault. Losing it makes the encrypted data unrecoverable.

Type: `string`

### <a name="input_tfe_fqdn"></a> [tfe\_fqdn](#input\_tfe\_fqdn)

Description: (Required) Fully qualified domain name of Terraform Enterprise (e.g. `tfe.example.com`). It must match the TLS certificate and resolve to the load balancer.

Type: `string`

### <a name="input_tfe_image_tag"></a> [tfe\_image\_tag](#input\_tfe\_image\_tag)

Description: (Required) Tag of the Terraform Enterprise container image (e.g. `v202507-1` or `2.0.5`). See the Terraform Enterprise releases page for the available versions.

Type: `string`

### <a name="input_tfe_license_secret_arn"></a> [tfe\_license\_secret\_arn](#input\_tfe\_license\_secret\_arn)

Description: (Required) ARN of the AWS Secrets Manager plaintext secret holding the raw content of the Terraform Enterprise license file (`.hclic`).

Type: `string`

### <a name="input_tfe_redis_password_secret_arn"></a> [tfe\_redis\_password\_secret\_arn](#input\_tfe\_redis\_password\_secret\_arn)

Description: (Required) ARN of the AWS Secrets Manager plaintext secret holding the Redis authentication password (16 to 128 characters, without `@`, `"` or `/`).

Type: `string`

### <a name="input_tfe_tls_ca_bundle_secret_arn"></a> [tfe\_tls\_ca\_bundle\_secret\_arn](#input\_tfe\_tls\_ca\_bundle\_secret\_arn)

Description: (Required) ARN of the AWS Secrets Manager plaintext secret holding the base64-encoded PEM CA bundle that signed the Terraform Enterprise certificate (and the CA of the systems it calls, such as the VCS).

Type: `string`

### <a name="input_tfe_tls_cert_secret_arn"></a> [tfe\_tls\_cert\_secret\_arn](#input\_tfe\_tls\_cert\_secret\_arn)

Description: (Required) ARN of the AWS Secrets Manager plaintext secret holding the base64-encoded PEM TLS certificate (full chain) of `tfe_fqdn`.

Type: `string`

### <a name="input_tfe_tls_privkey_secret_arn"></a> [tfe\_tls\_privkey\_secret\_arn](#input\_tfe\_tls\_privkey\_secret\_arn)

Description: (Required) ARN of the AWS Secrets Manager plaintext secret holding the base64-encoded PEM private key of the TLS certificate (not password protected).

Type: `string`

### <a name="input_vpc_id"></a> [vpc\_id](#input\_vpc\_id)

Description: (Required) ID of the existing VPC where Terraform Enterprise is deployed.

Type: `string`

## Optional Inputs

The following input variables are optional (have default values):

### <a name="input_asg_instance_count"></a> [asg\_instance\_count](#input\_asg\_instance\_count)

Description: (Optional) Desired number of Terraform Enterprise EC2 instances. Start with `1` for the first installation (database initialization), then increase to `2` or more once Terraform Enterprise is healthy so that the instances are spread across the availability zones of `ec2_subnet_ids`.

Type: `number`

Default: `1`

### <a name="input_asg_max_size"></a> [asg\_max\_size](#input\_asg\_max\_size)

Description: (Optional) Maximum number of Terraform Enterprise EC2 instances in the autoscaling group.

Type: `number`

Default: `3`

### <a name="input_cidr_allow_ingress_ec2_ssh"></a> [cidr\_allow\_ingress\_ec2\_ssh](#input\_cidr\_allow\_ingress\_ec2\_ssh)

Description: (Optional) CIDR ranges allowed to connect with SSH (TCP/22) to the EC2 instances. Leave `null` to block SSH and use `ec2_allow_ssm` instead.

Type: `list(string)`

Default: `null`

### <a name="input_cidr_allow_ingress_tfe_443"></a> [cidr\_allow\_ingress\_tfe\_443](#input\_cidr\_allow\_ingress\_tfe\_443)

Description: (Optional) CIDR ranges allowed to reach Terraform Enterprise over HTTPS (TCP/443): users, VCS provider, agents. The default allows everything; restrict it in production.

Type: `list(string)`

Default:

```json
[
  "0.0.0.0/0"
]
```

### <a name="input_common_tags"></a> [common\_tags](#input\_common\_tags)

Description: (Optional) Tags applied to every taggable AWS resource.

Type: `map(string)`

Default: `{}`

### <a name="input_container_runtime"></a> [container\_runtime](#input\_container\_runtime)

Description: (Optional) Container runtime used to run Terraform Enterprise: `docker` or `podman`. `podman` is recommended with `rhel`, `docker` with `ubuntu`.

Type: `string`

Default: `"docker"`

### <a name="input_create_route53_tfe_dns_record"></a> [create\_route53\_tfe\_dns\_record](#input\_create\_route53\_tfe\_dns\_record)

Description: (Optional) Whether to create the Route 53 alias record of `tfe_fqdn` pointing to the load balancer. Requires `route53_tfe_hosted_zone_name`.

Type: `bool`

Default: `false`

### <a name="input_ec2_allow_ssm"></a> [ec2\_allow\_ssm](#input\_ec2\_allow\_ssm)

Description: (Optional) Whether to attach the `AmazonSSMManagedInstanceCore` policy to the instances to allow shell access with AWS Systems Manager Session Manager.

Type: `bool`

Default: `false`

### <a name="input_ec2_ami_id"></a> [ec2\_ami\_id](#input\_ec2\_ami\_id)

Description: (Optional) ID of a custom AMI (e.g. hardened image of your organization) used instead of the default marketplace image of `ec2_os_distro`. The AMI operating system must match `ec2_os_distro`. Leave `null` to use the default image.

Type: `string`

Default: `null`

### <a name="input_ec2_instance_size"></a> [ec2\_instance\_size](#input\_ec2\_instance\_size)

Description: (Optional) EC2 instance type of the Terraform Enterprise nodes.

Type: `string`

Default: `"m7i.xlarge"`

### <a name="input_ec2_os_distro"></a> [ec2\_os\_distro](#input\_ec2\_os\_distro)

Description: (Optional) Operating system of the EC2 instances: `ubuntu`, `rhel` (RHEL 9), `rhel10`, `al2023` or `centos`. `centos` requires `ec2_ami_id`.

Type: `string`

Default: `"ubuntu"`

### <a name="input_ec2_ssh_key_pair"></a> [ec2\_ssh\_key\_pair](#input\_ec2\_ssh\_key\_pair)

Description: (Optional) Name of an existing EC2 key pair attached to the instances for SSH access. Leave `null` to disable SSH key access.

Type: `string`

Default: `null`

### <a name="input_lb_is_internal"></a> [lb\_is\_internal](#input\_lb\_is\_internal)

Description: (Optional) Whether the load balancer is internal (private, recommended) or internet-facing. When `true`, `lb_subnet_ids` must be private subnets.

Type: `bool`

Default: `true`

### <a name="input_rds_aurora_instance_class"></a> [rds\_aurora\_instance\_class](#input\_rds\_aurora\_instance\_class)

Description: (Optional) Instance class of the Aurora PostgreSQL instances.

Type: `string`

Default: `"db.r6i.xlarge"`

### <a name="input_rds_aurora_replica_count"></a> [rds\_aurora\_replica\_count](#input\_rds\_aurora\_replica\_count)

Description: (Optional) Number of Aurora reader instances in addition to the writer. Keep at least `1` for a database failover across availability zones.

Type: `number`

Default: `1`

### <a name="input_rds_skip_final_snapshot"></a> [rds\_skip\_final\_snapshot](#input\_rds\_skip\_final\_snapshot)

Description: (Optional) Whether to skip the final database snapshot when the Aurora cluster is destroyed. Keep `false` in production.

Type: `bool`

Default: `false`

### <a name="input_redis_node_type"></a> [redis\_node\_type](#input\_redis\_node\_type)

Description: (Optional) ElastiCache node type of the Redis replication group.

Type: `string`

Default: `"cache.m5.large"`

### <a name="input_route53_tfe_hosted_zone_is_private"></a> [route53\_tfe\_hosted\_zone\_is\_private](#input\_route53\_tfe\_hosted\_zone\_is\_private)

Description: (Optional) Whether `route53_tfe_hosted_zone_name` is a private hosted zone. It must be `true` when `lb_is_internal` is `true` and `false` otherwise.

Type: `bool`

Default: `true`

### <a name="input_route53_tfe_hosted_zone_name"></a> [route53\_tfe\_hosted\_zone\_name](#input\_route53\_tfe\_hosted\_zone\_name)

Description: (Optional) Name of the Route 53 hosted zone (e.g. `example.com`) where the `tfe_fqdn` record is created. Required when `create_route53_tfe_dns_record` is `true`.

Type: `string`

Default: `null`

### <a name="input_tfe_iact_subnets"></a> [tfe\_iact\_subnets](#input\_tfe\_iact\_subnets)

Description: (Optional) Comma-separated CIDR ranges (e.g. `10.0.0.0/8`) allowed to retrieve the initial admin creation token (IACT) through the browser or the API. Leave `null` to retrieve it only from the instance shell.

Type: `string`

Default: `null`

### <a name="input_tfe_image_name"></a> [tfe\_image\_name](#input\_tfe\_image\_name)

Description: (Optional) Name of the Terraform Enterprise container image. Change it only when the image is mirrored in a private registry.

Type: `string`

Default: `"hashicorp/terraform-enterprise"`

### <a name="input_tfe_image_repository_password"></a> [tfe\_image\_repository\_password](#input\_tfe\_image\_repository\_password)

Description: (Optional) Password of the private container registry. Leave `null` with the default HashiCorp registry (the license is used) or with Amazon ECR (the instance profile is used).

Type: `string`

Default: `null`

### <a name="input_tfe_image_repository_url"></a> [tfe\_image\_repository\_url](#input\_tfe\_image\_repository\_url)

Description: (Optional) Hostname of the container registry hosting the Terraform Enterprise image. Change it only when the image is mirrored in a private registry such as Amazon ECR.

Type: `string`

Default: `"images.releases.hashicorp.com"`

### <a name="input_tfe_image_repository_username"></a> [tfe\_image\_repository\_username](#input\_tfe\_image\_repository\_username)

Description: (Optional) Username of the container registry. It must be `terraform` with the default HashiCorp registry and `AWS` with Amazon ECR.

Type: `string`

Default: `"terraform"`

### <a name="input_tfe_run_pipeline_image"></a> [tfe\_run\_pipeline\_image](#input\_tfe\_run\_pipeline\_image)

Description: (Optional) Fully qualified image of the agent container that executes Terraform runs (e.g. `registry.example.com/tfe-agent:latest`). The registry must allow anonymous pulls. Leave `null` to use the default image.

Type: `string`

Default: `null`

## Resources

No resources.

## Outputs

The following outputs are exported:

### <a name="output_lb_dns_name"></a> [lb\_dns\_name](#output\_lb\_dns\_name)

Description: DNS name of the load balancer. Create a CNAME or alias record from `tfe_fqdn` to this value when `create_route53_tfe_dns_record` is `false`.

### <a name="output_rds_aurora_cluster_endpoint"></a> [rds\_aurora\_cluster\_endpoint](#output\_rds\_aurora\_cluster\_endpoint)

Description: Endpoint of the Aurora PostgreSQL cluster used by Terraform Enterprise.

### <a name="output_s3_bucket_name"></a> [s3\_bucket\_name](#output\_s3\_bucket\_name)

Description: Name of the S3 bucket used by Terraform Enterprise as object storage.

### <a name="output_tfe_create_initial_admin_user_url"></a> [tfe\_create\_initial\_admin\_user\_url](#output\_tfe\_create\_initial\_admin\_user\_url)

Description: URL pattern used to create the initial admin user. Replace `<IACT_TOKEN>` with the initial admin creation token.

### <a name="output_tfe_url"></a> [tfe\_url](#output\_tfe\_url)

Description: URL to access Terraform Enterprise.

<!-- markdownlint-enable -->
# External Documentation

* [Terraform Enterprise HVD module for AWS (registry)](https://registry.terraform.io/modules/hashicorp/terraform-enterprise-hvd/aws/latest)
* [Terraform Enterprise HVD module for AWS (source code)](https://github.com/hashicorp/terraform-aws-terraform-enterprise-hvd)
* [TFE bootstrap secrets](https://github.com/hashicorp/terraform-aws-terraform-enterprise-hvd/blob/0.5.1/docs/tfe-bootstrap-secrets.md)
* [Deployment customizations (custom AMI, proxy, private registry, KMS)](https://github.com/hashicorp/terraform-aws-terraform-enterprise-hvd/blob/0.5.1/docs/deployment-customizations.md)
* [TFE TLS certificate rotation](https://github.com/hashicorp/terraform-aws-terraform-enterprise-hvd/blob/0.5.1/docs/tfe-cert-rotation.md)
* [TFE version upgrades](https://github.com/hashicorp/terraform-aws-terraform-enterprise-hvd/blob/0.5.1/docs/tfe-version-upgrades.md)
* [Terraform Enterprise releases](https://developer.hashicorp.com/terraform/enterprise/releases)
* [Terraform Enterprise operational modes](https://developer.hashicorp.com/terraform/enterprise/flexible-deployments/install/operation-modes)
* [Create the initial admin user](https://developer.hashicorp.com/terraform/enterprise/deploy/initial-admin-user)
* [Configure SAML single sign-on](https://developer.hashicorp.com/terraform/enterprise/saml/configuration)
* [Terraform Enterprise organizations](https://developer.hashicorp.com/terraform/enterprise/users-teams-organizations/organizations)
* [AWS CLI - configure IAM Identity Center (SSO)](https://docs.aws.amazon.com/cli/latest/userguide/cli-configure-sso.html)
* [Terraform S3 backend](https://developer.hashicorp.com/terraform/language/backend/s3)
* [Terraform - protect sensitive data in the state](https://developer.hashicorp.com/terraform/language/state/sensitive-data)
* [Terraform aws provider](https://registry.terraform.io/providers/hashicorp/aws/latest/docs)
* [AWS Secrets Manager - create a secret](https://docs.aws.amazon.com/secretsmanager/latest/userguide/create_secret.html)
<!-- END_TF_DOCS -->