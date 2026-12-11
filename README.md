# Terraform Enterprise on AWS (Active-Active) | Quick Start

## Description

This repository uses Terraform Community Edition to provision Terraform Enterprise (TFE) infrastructure in an existing AWS VPC. It calls the [HashiCorp Terraform Enterprise AWS HVD module](https://registry.terraform.io/modules/hashicorp/terraform-enterprise-hvd/aws/latest) to deploy EC2 application instances, a Network Load Balancer, Aurora PostgreSQL, ElastiCache Redis, S3, and related AWS resources.

The goal is to help you bring up a working TFE environment quickly, understand the main dependencies, complete the first login and workspace run, and identify the operational work remaining before production use.

This example follows the [HashiCorp Validated Designs installation guidance](https://developer.hashicorp.com/validated-designs/terraform/installation-guide/introduction). It is not a guarantee that every deployment configuration meets your organization's production, security, or regulatory requirements. Read the upstream module documentation and review the Terraform plan before deployment.

## Architecture

The code uses an active-active-capable design with stateless TFE application nodes and managed external services. It initially deploys one TFE application node for bootstrap; additional nodes are enabled after initialization. A single node is not highly available.

```mermaid
flowchart TB
  clients[Users / CLI / VCS webhooks / agents] -->|HTTPS 443| nlb[Internal Network Load Balancer]
  subgraph aws[Existing AWS VPC - one region]
    nlb --> a[TFE on EC2 - AZ A]
    nlb --> b[TFE on EC2 - AZ B]
    nlb --> c[TFE on EC2 - AZ C]
    a & b & c --> db[(Aurora PostgreSQL)]
    a & b & c --> cache[(ElastiCache Redis)]
    a & b & c --> s3[(Amazon S3)]
    a & b & c --> secrets[AWS Secrets Manager]
  end
```

The diagram illustrates the intended multi-zone steady state, not the initial one-node bootstrap. The HVD reference architecture recommends three application nodes across three availability zones for improved resilience. Configure enough subnets and capacity to support the target topology; this repository's minimum input requirements and actual subnet placement must be checked against its Terraform configuration. The application remains single-region, even in active-active mode.

- TFE runs as containers on EC2 (Docker or Podman according to the chosen image/runtime).
- A layer 4 Network Load Balancer forwards TCP traffic; TLS terminates on the TFE nodes, not the load balancer.
- Aurora stores application data, S3 stores state and run artifacts, and Redis supports coordination across active application nodes. Do not configure Redis Cluster mode.
- EC2 application nodes can be replaced, but their shared data and bootstrap secrets must remain available.
- The load balancer is internal by default; exposing TFE directly to the Internet is not recommended by the HVD.

### Main network flows

| Source | Destination | Typical port | Why it is needed |
| --- | --- | --- | --- |
| Users, Terraform CLI, automation | TFE load balancer | TCP 443 | UI and API |
| VCS webhook service | TFE load balancer | TCP 443 | Event delivery for VCS-driven runs, when used |
| TFE application nodes | VCS provider API | TCP 443 | Repository integration |
| Browser and TFE application | Identity provider | TCP 443 | SAML SSO redirects and metadata access; exact flows depend on the IdP |
| TFE agents | TFE load balancer | TCP 443 | Agent registration, polling and run communication |
| TFE agents | TFE endpoint | TCP 7146, conditional | Request forwarding / Hold Your Own Key, only when enabled |
| Agent hosts / run workers | Cloud APIs, target infrastructure, providers and modules | Depends on target | `terraform init`, plan and apply |
| TFE nodes | Aurora PostgreSQL | TCP 5432 | Application database |
| TFE nodes | ElastiCache Redis | TCP 6379, as configured | Shared cache and coordination |
| TFE nodes | S3, Secrets Manager and other AWS APIs | TCP 443 | Object storage and secret retrieval |
| TFE nodes | HashiCorp image registry and release services | TCP 443 | Container images and required binaries |
| TFE / run environment | `registry.terraform.io`, `releases.hashicorp.com` | TCP 443 | Providers, modules and Terraform binaries, as needed |
| TFE nodes | `reporting.hashicorp.services` | TCP 443 | Automated license usage reporting |
| TFE nodes | Cost estimation APIs, if enabled | TCP 443 | Cloud pricing data |
| TFE application nodes | Other TFE application nodes | Configuration-specific | Embedded Vault cluster communication |

This is a logical flow overview, not a complete security-group rule set. Allow only required traffic, and confirm DNS, routing, proxy rules, TLS trust, webhook reachability, and whether each integration is internal or external. An internal load balancer is not automatically reachable by public VCS webhook services. Agents initiate outbound connections to TFE and need separate connectivity to the systems they manage.

Authoritative references: [TFE network requirements](https://developer.hashicorp.com/terraform/enterprise/deploy/configuration/network) and [HVD air-gapped configuration](https://developer.hashicorp.com/validated-designs/terraform/installation-guide/air-gapped-configuration).

## Permissions

### AWS deployment identity

The Terraform operator needs permissions to create and manage EC2, Auto Scaling, load balancing, VPC security groups, Aurora/RDS, ElastiCache, S3, IAM, and optionally Route 53 and KMS. It also needs the required access to existing Secrets Manager secrets. Scope permissions to the intended AWS account and resources using least privilege.

### TFE instance role

The module configures an instance role to access the application data services and retrieve bootstrap secrets. Review the generated policies, including any KMS decrypt permissions, against your security requirements.

### Bootstrap Terraform state

Use a secure remote backend such as encrypted S3 with locking, or another approved backend. Never commit `terraform.tfstate` to Git. In this module, database and Redis password values read through Terraform data sources may be present in state, even though secrets are created outside Terraform. Restrict state access and include it in your backup plan.

## Authentication

### AWS authentication

Use temporary credentials, preferably through AWS IAM Identity Center or an assumed role, rather than static access keys in files.

```bash
aws configure sso
aws sso login --profile <profile>
export AWS_PROFILE=<profile>
aws sts get-caller-identity
```

### Terraform Enterprise authentication

After installation, create the first site administrator with the initial administrator creation token. Corporate SSO is a post-installation configuration step. Use SAML with your identity provider, enable multi-factor authentication through your identity solution, map teams to groups, and test login before disabling any fallback access. Keep an approved emergency-access procedure.

See [TFE SAML configuration](https://developer.hashicorp.com/terraform/enterprise/saml/configuration) and [HVD identity integration](https://developer.hashicorp.com/validated-designs/terraform/installation-guide/identity-integration).

## Prerequisites

- A valid Terraform Enterprise `.hclic` license and an approved, supported TFE image version.
- Terraform Community Edition 1.9 or later, AWS CLI and OpenSSL (or equivalent) on the deployment workstation.
- An existing VPC and appropriate subnets for the load balancer, EC2, Aurora and Redis. Plan three availability zones for the HVD-recommended active-active target.
- A reachable TFE DNS name and a trusted TLS certificate and private key, with a DNS Subject Alternative Name matching the hostname. Self-signed certificates are not recommended.
- Seven AWS Secrets Manager entries created outside Terraform, including the license, encryption password, database and Redis passwords, and TLS materials.
- Access to the required image registries, HashiCorp services, AWS APIs and chosen VCS/identity integrations, or approved private equivalents.
- An approved remote state backend, AWS deployment permissions, and a network route from administrators to the internal TFE endpoint.
- An identity-provider administrator for SSO setup and an operations owner for handover.

### Capacity planning

The HVD VM reference sizing lists `m7i.2xlarge` (8 vCPU / 32 GiB) as the default AWS application node, `m7i.4xlarge` for scaled capacity, and EBS gp3 with at least 3,000 IOPS. Avoid burstable T-family instances and size for actual workspace concurrency. If this repository uses a smaller default such as `m7i.xlarge`, treat that as an example configuration, not the HVD production sizing recommendation. Validate the deployed module inputs and conduct load testing before production.

See [HVD VM deployment sizing](https://developer.hashicorp.com/validated-designs/terraform/installation-guide/deployment-vm-container).

## Getting Started

The deployment is done in two phases. Plan to retrieve the initial administrator creation token within 60 minutes of installation, as described in the HVD. The steps 1 to 5 build the infrastructure, and the steps 6 to 8 are the **first connection to the Terraform Enterprise web page**, which the customer must complete by hand:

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

### Step 8 - Create the first organization and validate a workspace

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

### Step 9 - Validate the first run and scale out

Create a small test workspace with a supported Terraform version, credentials and a VCS, CLI or API workflow. Confirm a plan, an apply (where appropriate), state availability and run history. If using remote agents, test an agent pool separately.

After the initial TFE node is healthy, increase `asg_instance_count` within `asg_max_size` and apply again. For the HVD reference topology, target at least three nodes in three availability zones, then confirm the load balancer's health checks and actual instance distribution. Review all supporting service failover settings before claiming high availability.


## Configuration Reference

Review the [upstream AWS HVD module inputs and outputs](https://registry.terraform.io/modules/hashicorp/terraform-enterprise-hvd/aws/latest) and the variables in this repository before applying. Common settings include:

| Input | Purpose |
| --- | --- |
| `region`, `vpc_id`, `ec2_subnet_ids`, `lb_subnet_ids`, `rds_subnet_ids`, `redis_subnet_ids` | Region and existing network placement |
| `tfe_fqdn`, `tfe_image_tag` | TFE hostname and version |
| `tfe_*_secret_arn` | Seven bootstrap secret references |
| `asg_instance_count`, `asg_max_size` | Application node count and scaling limit |
| `ec2_instance_size`, `ec2_ami_id`, `container_runtime` | Compute image, sizing and runtime |
| `lb_is_internal`, `cidr_allow_ingress_tfe_443` | Network exposure and allowed source ranges |
| `create_route53_tfe_dns_record` | Optional DNS record creation |
| `rds_aurora_instance_class`, `redis_node_type` | Database and cache capacity |

Check the exact defaults in your Terraform files and selected module version. In particular, restrict any permissive ingress CIDR before applying. For detailed descriptions, use the upstream module documentation rather than duplicating generated Terraform input/output tables here.

## Remaining Activities: Operational Readiness

A healthy installation and successful first workspace run prove that the basic platform works. They do not establish production readiness or compliance. The following items require separate implementation, testing and ownership.

- [ ] **Identity and governance:** Corporate SSO and MFA, team roles, least-privilege permissions, break-glass access, project/workspace conventions, policy controls and secure cloud authentication (prefer workload identity over long-lived credentials).
- [ ] **Monitoring and alerting:** Enable and collect TFE metrics (`TFE_METRICS_ENABLE=true` unless already enabled by your chosen module), scrape each application node, monitor load balancer, EC2, Aurora, Redis, S3 and agent health, and assign alert owners. The HVD describes HTTPS metrics on port 9091. Validate collection settings in the deployed module.
- [ ] **Logging and audit:** Configure centralized TFE application and audit logs, host/cloud logs and agent logs. The HVD module does not enable log forwarding by default; consider CloudWatch and S3, with defined retention and access controls.
- [ ] **Backups and recovery:** Define recovery time and recovery point objectives; protect Aurora, S3, deployment state, secrets and configuration; use cloud-native backups and regularly test restoration. The TFE Backup API is primarily intended for migrations between operational modes, not routine cloud backups.
- [ ] **Availability and disaster recovery:** Test application node replacement and AZ failure behavior. Active-active within one AWS region does not provide cross-region disaster recovery; plan a separate recovery architecture if required.
- [ ] **Security hardening:** Review OS CIS baselines, patching, security groups, TLS renewal, KMS, secret lifecycle, audit trails, and restrictions preventing Terraform runs from accessing EC2 instance metadata.
- [ ] **Capacity and lifecycle:** Load-test representative workspaces, validate concurrency and run-worker capacity, document TFE and agent upgrades, and establish a tested change/rollback process.
- [ ] **Operations and support:** Define platform owners, incident procedures, escalation, authorized support contacts, licensing/usage reporting, costs, and periodic operational reviews.

Use the official guides for implementation details:

- [HVD Observability setup](https://developer.hashicorp.com/validated-designs/terraform/installation-guide/observability-setup)
- [HVD Backup and restore initial setup](https://developer.hashicorp.com/validated-designs/terraform/installation-guide/backup-and-restore-initial-setup)
- [HVD Disaster recovery initial setup](https://developer.hashicorp.com/validated-designs/terraform/installation-guide/disaster-recovery-initial-setup)
- [HVD Security hardening](https://developer.hashicorp.com/validated-designs/terraform/installation-guide/security-hardening)
- [HVD Administration Guide](https://developer.hashicorp.com/validated-designs/terraform/administration-guide/introduction)

## Ongoing changes and cleanup

Make infrastructure changes through Terraform with the same protected state. Follow the [upstream module procedures](https://registry.terraform.io/modules/hashicorp/terraform-enterprise-hvd/aws/latest) for version upgrades, TLS certificate rotation and node replacement; these may require planned instance recycling and downtime safeguards beyond `terraform apply`. For deletion, review retention, final snapshots, S3 data, and externally created secrets before running `terraform destroy`.

## Scope

This is a quick-start example built on a HashiCorp-maintained module, not a certification of any particular environment. The validated design is the authoritative architecture guidance; the selected module version, local configuration, customer security controls and operating procedures determine the deployed outcome.
