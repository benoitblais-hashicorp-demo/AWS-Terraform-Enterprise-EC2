# AGENTS.md for Terraform Project

This file provides instructions for AI coding agents working on this Terraform Project.

## Project Overview

This project deploys a Terraform Enterprise (TFE) instance on AWS with the `active-active` operational mode, spread across several availability zones ("Active-active deployment across availability zones" of the HashiCorp Validated Design).

The infrastructure is created by calling the public registry module `hashicorp/terraform-enterprise-hvd/aws` ([registry page](https://registry.terraform.io/modules/hashicorp/terraform-enterprise-hvd/aws/latest)) and does not declare `aws` resources directly. The code uses the `hashicorp/aws` provider.

The code is the AWS, production counterpart of the local lab tool HAL (`hal terraform create`, in `hal-main (1)/`), which runs TFE in containers with PostgreSQL, Redis and an S3 gateway. HAL is only a reference to understand the TFE settings. Do not modify it and do not reuse its default credentials, self-signed certificate or `privileged` container settings.

The code deploys into an existing VPC. The bootstrap secrets (license, passwords, TLS material) are created by the customer in AWS Secrets Manager, outside of Terraform. Only their ARN is an input.

## Module and Repository Structure

Organize your Terraform project as follows:

```text
├── .gitignore
├── LICENSE
├── README.md
├── main.tf
├── outputs.tf
├── providers.tf
├── terraform.tfvars.example
├── variables.tf
├── versions.tf
├── docs/
│   ├── CODE_OF_CONDUCT.md
│   ├── CONTRIBUTING.md
│   ├── PULL_REQUEST_TEMPLATE.md
│   ├── README_footer.md
│   ├── README_header.md
│   ├── SECURITY.md
```

### Required Files and Directories

- `README.md` – Required in the root module. Generated automatically (e.g., via Terraform-Docs). Do not edit manually.
- `docs/README_header.md` - Describe the purpose of the code and provide the complete customer guide.
- `docs/README_footer.md` - Provide links to external documentation used to generate the code. It must start with a top-level heading (`# External Documentation`) to satisfy markdownlint rule MD041.
- `main.tf` – The `terraform-enterprise-hvd/aws` module call and supporting data sources.
- `outputs.tf` – Output value definitions (alphabetical order).
- `providers.tf` – Provider configurations.
- `terraform.tfvars.example` - Annotated example of the input values with placeholders only (the `*.tfvars` files are ignored by git, the `.example` file is not).
- `variables.tf` – Input variable definitions (alphabetical order with required variables at the top).
- `versions.tf` - Terraform version and provider requirements.

## Architecture Rules

- `tfe_operational_mode` is always `active-active`. Do not expose it as a variable and do not add the `external` mode.
- `redis_multi_az_enabled` and `redis_automatic_failover_enabled` are always `true`.
- Every list of subnets (`lb_subnet_ids`, `ec2_subnet_ids`, `rds_subnet_ids`, `redis_subnet_ids`) must contain at least two subnets, in different availability zones. Keep the `validation` blocks that enforce it.
- Keep `rds_aurora_replica_count` at `1` or more by default so that the database can fail over to another availability zone.
- The load balancer is internal by default (`lb_is_internal = true`). A public load balancer is an explicit customer decision.
- Do not create the secrets or the certificate with Terraform. The values would end up in the state. Only accept ARNs.
- Do not pin the AMI, the instance type, the TFE version or the container registry in `main.tf`. They are variables so that each customer can use its own image, size and registry.
- When a module input is added, check its name, type and validations in the module version used (`variables.tf` of the module repository) before exposing it.

## README_header.md

This file is the customer documentation and is rendered at the top of `README.md`. When editing it, keep these sections and keep them accurate with the code:

- **Purpose and architecture**: what is deployed, the multi-AZ design, and the role of each AWS service.
- **Permissions**: the AWS permissions required by the identity running Terraform, including read access to the secrets.
- **Authentication**: how the `aws` provider authenticates (HCP Terraform dynamic credentials with `TFC_AWS_PROVIDER_AUTH` and `TFC_AWS_RUN_ROLE_ARN`, or sensitive environment variables as a last resort).
- **Prerequisites**: license file, VPC and subnets, FQDN, TLS certificate, outbound connectivity, tools.
- **Getting Started**, in order: create the Secrets Manager secrets (license, encryption password, database password, Redis password and the three base64-encoded TLS secrets, with the purpose of each), prepare the TLS certificate, set the workspace variables, deploy (one instance first, then scale), verify the installation, create the initial admin user with the IACT token, configure the SSO (SAML given as an example) and create the first organization.
- **Configuration Reference**: the settings a customer adapts (TFE version, VM size, VM image and OS, container runtime, container registry, networking, DNS, database and Redis sizes).
- **Operations**: upgrade, certificate rotation, change of VM size or image.
- **Manual configurations**: everything that this code does not manage (secrets, DNS when not managed, admin user, SSO and SCIM, organization, backups).

Whenever a variable is added, removed or renamed, or a default changes, update `terraform.tfvars.example` and the configuration tables of this file in the same change. Never put a real ARN, FQDN, license or password in the documentation, use `<placeholders>`.

## README_footer.md

When editing or creating `docs/README_footer.md`, ensure it contains:

- A top-level heading (`# External Documentation`) as the first line.
- Links to relevant external documentation used to develop the code (the HVD module and its docs pinned to the module version, Terraform Enterprise releases, initial admin user, SAML configuration, organizations, HCP Terraform dynamic credentials for AWS, `aws` provider and AWS Secrets Manager).
- Links pinned to the module version (for example `/blob/0.5.1/`) when they point to the module repository. Update them when the module version changes.

## Code Guidelines

Refer to `docs/CONTRIBUTING.md` for general coding guidelines. HashiCorp's Terraform style guide should be applied for all code generated.

## Resource Naming

- Use descriptive nouns separated by underscores.
- Do not include the resource type in the resource name.
- Wrap resource type and name in double quotes.
- Example: `module "terraform_enterprise"` not `module "module_terraform_enterprise"`.
- The module `friendly_name_prefix` must not contain the string `tfe` (the module rejects it).

## Version Management

- Prefer the pessimistic constraint operator (`~>`) for modules and providers to allow safe updates within a compatible version range.
- Avoid using only the equals (`=`) operator unless you must lock to a single version for reproducibility or known issues.
- Pin the Terraform version using `required_version` in the `terraform` block.
- The `aws` provider constraint must stay compatible with the module (`~> 5.100` at module version `0.5.1`). Check `versions.tf` of the module before bumping it.
- When bumping the module version, read its release notes and re-validate the inputs, since the module is still in `0.x` and can introduce breaking changes in a minor release.

## Provider Configuration

- Always include a default provider configuration.
- Define all providers in the same file (`providers.tf`).
- Define the default provider first, then aliased providers.
- Use `alias` as the first parameter in non-default provider blocks.
- The region comes from the `region` variable. Never hardcode it.

## Security and Secrets

- Never commit `.terraform` directories or local state files.
- Never commit the license, certificates, private keys or `*.tfvars` files with real values.
- Access secrets securely via workspace variables.
- Set `sensitive = true` for sensitive variables across all definitions (for example `tfe_image_repository_password`).
- Never hardcode account IDs, ARNs, VPC or subnet IDs, domain names or credentials in code; provide them via variables or environment variables.
- Keep the encryption at rest of EBS, RDS, Redis and S3 enabled (module defaults). Do not disable it.
- Keep `cidr_allow_ingress_tfe_443` documented as a value to restrict in production. Never open SSH (`cidr_allow_ingress_ec2_ssh`) to `0.0.0.0/0`. Prefer SSM (`ec2_allow_ssm`).
- Apply least privilege to the identity that runs Terraform.

## State Management

- Do NOT configure local state backend blocks or manipulate state manually. State is natively stored and handled remotely in HCP Terraform.
- Do not use `terraform.tfvars` files in the repository. The values are set in the HCP Terraform workspace.

## Validation

Before considering a change complete, run from the repository root:

- `terraform fmt -recursive`
- `terraform init -backend=false` and `terraform validate`
- `terraform-docs --config .github/terraform-docs/.tfdocs-config.yml .` to regenerate `README.md` (the documentation workflow does it on the pull request)

Do not run `terraform apply` locally.
