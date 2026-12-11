################################################################################
# Required inputs
################################################################################

variable "ec2_subnet_ids" {
  description = "(Required) Private subnet IDs where the Terraform Enterprise EC2 instances are launched. Provide at least two subnets located in different availability zones."
  type        = list(string)

  validation {
    condition     = length(var.ec2_subnet_ids) >= 2
    error_message = "At least two subnets in different availability zones are required."
  }
}

variable "friendly_name_prefix" {
  description = "(Required) Prefix used to name every AWS resource of the deployment (e.g. `prod`). It must not contain the string `tfe`."
  type        = string
}

variable "lb_subnet_ids" {
  description = "(Required) Subnet IDs of the load balancer. Use private subnets when `lb_is_internal` is `true`, public subnets otherwise. Provide at least two subnets located in different availability zones."
  type        = list(string)

  validation {
    condition     = length(var.lb_subnet_ids) >= 2
    error_message = "At least two subnets in different availability zones are required."
  }
}

variable "rds_subnet_ids" {
  description = "(Required) Private subnet IDs of the Aurora PostgreSQL subnet group. Provide at least two subnets located in different availability zones."
  type        = list(string)

  validation {
    condition     = length(var.rds_subnet_ids) >= 2
    error_message = "At least two subnets in different availability zones are required."
  }
}

variable "redis_subnet_ids" {
  description = "(Required) Private subnet IDs of the ElastiCache Redis subnet group. Provide at least two subnets located in different availability zones."
  type        = list(string)

  validation {
    condition     = length(var.redis_subnet_ids) >= 2
    error_message = "At least two subnets in different availability zones are required."
  }
}

variable "region" {
  description = "(Required) AWS region where Terraform Enterprise is deployed (e.g. `ca-central-1`)."
  type        = string
}

variable "tfe_database_password_secret_arn" {
  description = "(Required) ARN of the AWS Secrets Manager plaintext secret holding the Aurora PostgreSQL master password (8 to 128 characters, without `@`, `\"` or `/`)."
  type        = string
}

variable "tfe_encryption_password_secret_arn" {
  description = "(Required) ARN of the AWS Secrets Manager plaintext secret holding the Terraform Enterprise encryption password. It protects the unseal key and root token of the internal Vault. Losing it makes the encrypted data unrecoverable."
  type        = string
}

variable "tfe_fqdn" {
  description = "(Required) Fully qualified domain name of Terraform Enterprise (e.g. `tfe.example.com`). It must match the TLS certificate and resolve to the load balancer."
  type        = string
}

variable "tfe_image_tag" {
  description = "(Required) Tag of the Terraform Enterprise container image (e.g. `v202507-1` or `2.0.5`). See the Terraform Enterprise releases page for the available versions."
  type        = string
}

variable "tfe_license_secret_arn" {
  description = "(Required) ARN of the AWS Secrets Manager plaintext secret holding the raw content of the Terraform Enterprise license file (`.hclic`)."
  type        = string
}

variable "tfe_redis_password_secret_arn" {
  description = "(Required) ARN of the AWS Secrets Manager plaintext secret holding the Redis authentication password (16 to 128 characters, without `@`, `\"` or `/`)."
  type        = string
}

variable "tfe_tls_ca_bundle_secret_arn" {
  description = "(Required) ARN of the AWS Secrets Manager plaintext secret holding the base64-encoded PEM CA bundle that signed the Terraform Enterprise certificate (and the CA of the systems it calls, such as the VCS)."
  type        = string
}

variable "tfe_tls_cert_secret_arn" {
  description = "(Required) ARN of the AWS Secrets Manager plaintext secret holding the base64-encoded PEM TLS certificate (full chain) of `tfe_fqdn`."
  type        = string
}

variable "tfe_tls_privkey_secret_arn" {
  description = "(Required) ARN of the AWS Secrets Manager plaintext secret holding the base64-encoded PEM private key of the TLS certificate (not password protected)."
  type        = string
}

variable "vpc_id" {
  description = "(Required) ID of the existing VPC where Terraform Enterprise is deployed."
  type        = string
}

################################################################################
# Optional inputs
################################################################################

variable "asg_instance_count" {
  description = "(Optional) Desired number of Terraform Enterprise EC2 instances. Start with `1` for the first installation (database initialization), then increase to `2` or more once Terraform Enterprise is healthy so that the instances are spread across the availability zones of `ec2_subnet_ids`."
  type        = number
  default     = 1

  validation {
    condition     = var.asg_instance_count >= 1
    error_message = "The value must be greater than or equal to 1."
  }
}

variable "asg_max_size" {
  description = "(Optional) Maximum number of Terraform Enterprise EC2 instances in the autoscaling group."
  type        = number
  default     = 3

  validation {
    condition     = var.asg_max_size >= 1
    error_message = "The value must be greater than or equal to 1."
  }
}

variable "cidr_allow_ingress_ec2_ssh" {
  description = "(Optional) CIDR ranges allowed to connect with SSH (TCP/22) to the EC2 instances. Leave `null` to block SSH and use `ec2_allow_ssm` instead."
  type        = list(string)
  default     = null
}

variable "cidr_allow_ingress_tfe_443" {
  description = "(Optional) CIDR ranges allowed to reach Terraform Enterprise over HTTPS (TCP/443): users, VCS provider, agents. The default allows everything; restrict it in production."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "common_tags" {
  description = "(Optional) Tags applied to every taggable AWS resource."
  type        = map(string)
  default     = {}
}

variable "container_runtime" {
  description = "(Optional) Container runtime used to run Terraform Enterprise: `docker` or `podman`. `podman` is recommended with `rhel`, `docker` with `ubuntu`."
  type        = string
  default     = "docker"

  validation {
    condition     = contains(["docker", "podman"], var.container_runtime)
    error_message = "The value must be `docker` or `podman`."
  }
}

variable "create_route53_tfe_dns_record" {
  description = "(Optional) Whether to create the Route 53 alias record of `tfe_fqdn` pointing to the load balancer. Requires `route53_tfe_hosted_zone_name`."
  type        = bool
  default     = false
}

variable "ec2_allow_ssm" {
  description = "(Optional) Whether to attach the `AmazonSSMManagedInstanceCore` policy to the instances to allow shell access with AWS Systems Manager Session Manager."
  type        = bool
  default     = false
}

variable "ec2_ami_id" {
  description = "(Optional) ID of a custom AMI (e.g. hardened image of your organization) used instead of the default marketplace image of `ec2_os_distro`. The AMI operating system must match `ec2_os_distro`. Leave `null` to use the default image."
  type        = string
  default     = null
}

variable "ec2_instance_size" {
  description = "(Optional) EC2 instance type of the Terraform Enterprise nodes."
  type        = string
  default     = "m7i.xlarge"
}

variable "ec2_os_distro" {
  description = "(Optional) Operating system of the EC2 instances: `ubuntu`, `rhel` (RHEL 9), `rhel10`, `al2023` or `centos`. `centos` requires `ec2_ami_id`."
  type        = string
  default     = "ubuntu"

  validation {
    condition     = contains(["ubuntu", "rhel", "rhel10", "al2023", "centos"], var.ec2_os_distro)
    error_message = "The value must be `ubuntu`, `rhel`, `rhel10`, `al2023` or `centos`."
  }
}

variable "ec2_ssh_key_pair" {
  description = "(Optional) Name of an existing EC2 key pair attached to the instances for SSH access. Leave `null` to disable SSH key access."
  type        = string
  default     = null
}

variable "lb_is_internal" {
  description = "(Optional) Whether the load balancer is internal (private, recommended) or internet-facing. When `true`, `lb_subnet_ids` must be private subnets."
  type        = bool
  default     = true
}

variable "rds_aurora_instance_class" {
  description = "(Optional) Instance class of the Aurora PostgreSQL instances."
  type        = string
  default     = "db.r6i.xlarge"
}

variable "rds_aurora_replica_count" {
  description = "(Optional) Number of Aurora reader instances in addition to the writer. Keep at least `1` for a database failover across availability zones."
  type        = number
  default     = 1

  validation {
    condition     = var.rds_aurora_replica_count >= 0
    error_message = "The value must be greater than or equal to 0."
  }
}

variable "rds_skip_final_snapshot" {
  description = "(Optional) Whether to skip the final database snapshot when the Aurora cluster is destroyed. Keep `false` in production."
  type        = bool
  default     = false
}

variable "redis_node_type" {
  description = "(Optional) ElastiCache node type of the Redis replication group."
  type        = string
  default     = "cache.m5.large"
}

variable "route53_tfe_hosted_zone_is_private" {
  description = "(Optional) Whether `route53_tfe_hosted_zone_name` is a private hosted zone. It must be `true` when `lb_is_internal` is `true` and `false` otherwise."
  type        = bool
  default     = true
}

variable "route53_tfe_hosted_zone_name" {
  description = "(Optional) Name of the Route 53 hosted zone (e.g. `example.com`) where the `tfe_fqdn` record is created. Required when `create_route53_tfe_dns_record` is `true`."
  type        = string
  default     = null
}

variable "tfe_iact_subnets" {
  description = "(Optional) Comma-separated CIDR ranges (e.g. `10.0.0.0/8`) allowed to retrieve the initial admin creation token (IACT) through the browser or the API. Leave `null` to retrieve it only from the instance shell."
  type        = string
  default     = null
}

variable "tfe_image_name" {
  description = "(Optional) Name of the Terraform Enterprise container image. Change it only when the image is mirrored in a private registry."
  type        = string
  default     = "hashicorp/terraform-enterprise"
}

variable "tfe_image_repository_password" {
  description = "(Optional) Password of the private container registry. Leave `null` with the default HashiCorp registry (the license is used) or with Amazon ECR (the instance profile is used)."
  type        = string
  default     = null
  sensitive   = true
}

variable "tfe_image_repository_url" {
  description = "(Optional) Hostname of the container registry hosting the Terraform Enterprise image. Change it only when the image is mirrored in a private registry such as Amazon ECR."
  type        = string
  default     = "images.releases.hashicorp.com"
}

variable "tfe_image_repository_username" {
  description = "(Optional) Username of the container registry. It must be `terraform` with the default HashiCorp registry and `AWS` with Amazon ECR."
  type        = string
  default     = "terraform"
}

variable "tfe_run_pipeline_image" {
  description = "(Optional) Fully qualified image of the agent container that executes Terraform runs (e.g. `registry.example.com/tfe-agent:latest`). The registry must allow anonymous pulls. Leave `null` to use the default image."
  type        = string
  default     = null
}
