module "terraform_enterprise" {
  source  = "hashicorp/terraform-enterprise-hvd/aws"
  version = "~> 0.5.1"

  # Common
  friendly_name_prefix = var.friendly_name_prefix
  common_tags          = var.common_tags

  # Bootstrap secrets (AWS Secrets Manager)
  tfe_license_secret_arn             = var.tfe_license_secret_arn
  tfe_encryption_password_secret_arn = var.tfe_encryption_password_secret_arn
  tfe_database_password_secret_arn   = var.tfe_database_password_secret_arn
  tfe_redis_password_secret_arn      = var.tfe_redis_password_secret_arn
  tfe_tls_cert_secret_arn            = var.tfe_tls_cert_secret_arn
  tfe_tls_privkey_secret_arn         = var.tfe_tls_privkey_secret_arn
  tfe_tls_ca_bundle_secret_arn       = var.tfe_tls_ca_bundle_secret_arn

  # Terraform Enterprise application
  tfe_fqdn                      = var.tfe_fqdn
  tfe_operational_mode          = "active-active"
  tfe_image_tag                 = var.tfe_image_tag
  tfe_image_repository_url      = var.tfe_image_repository_url
  tfe_image_name                = var.tfe_image_name
  tfe_image_repository_username = var.tfe_image_repository_username
  tfe_image_repository_password = var.tfe_image_repository_password
  tfe_run_pipeline_image        = var.tfe_run_pipeline_image
  tfe_iact_subnets              = var.tfe_iact_subnets

  # Networking (every subnet list spans at least two availability zones)
  vpc_id                     = var.vpc_id
  lb_is_internal             = var.lb_is_internal
  lb_subnet_ids              = var.lb_subnet_ids
  ec2_subnet_ids             = var.ec2_subnet_ids
  rds_subnet_ids             = var.rds_subnet_ids
  redis_subnet_ids           = var.redis_subnet_ids
  cidr_allow_ingress_tfe_443 = var.cidr_allow_ingress_tfe_443
  cidr_allow_ingress_ec2_ssh = var.cidr_allow_ingress_ec2_ssh

  # DNS
  create_route53_tfe_dns_record      = var.create_route53_tfe_dns_record
  route53_tfe_hosted_zone_name       = var.route53_tfe_hosted_zone_name
  route53_tfe_hosted_zone_is_private = var.route53_tfe_hosted_zone_is_private

  # Compute
  container_runtime  = var.container_runtime
  ec2_os_distro      = var.ec2_os_distro
  ec2_ami_id         = var.ec2_ami_id
  ec2_instance_size  = var.ec2_instance_size
  ec2_ssh_key_pair   = var.ec2_ssh_key_pair
  ec2_allow_ssm      = var.ec2_allow_ssm
  asg_instance_count = var.asg_instance_count
  asg_max_size       = var.asg_max_size

  # Database (Aurora PostgreSQL, writer and readers in different availability zones)
  rds_aurora_instance_class = var.rds_aurora_instance_class
  rds_aurora_replica_count  = var.rds_aurora_replica_count
  rds_skip_final_snapshot   = var.rds_skip_final_snapshot

  # Redis (ElastiCache Multi-AZ with automatic failover)
  redis_node_type                  = var.redis_node_type
  redis_multi_az_enabled           = true
  redis_automatic_failover_enabled = true
}
