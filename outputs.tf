output "lb_dns_name" {
  description = "DNS name of the load balancer. Create a CNAME or alias record from `tfe_fqdn` to this value when `create_route53_tfe_dns_record` is `false`."
  value       = module.terraform_enterprise.lb_dns_name
}

output "rds_aurora_cluster_endpoint" {
  description = "Endpoint of the Aurora PostgreSQL cluster used by Terraform Enterprise."
  value       = module.terraform_enterprise.rds_aurora_cluster_endpoint
}

output "s3_bucket_name" {
  description = "Name of the S3 bucket used by Terraform Enterprise as object storage."
  value       = module.terraform_enterprise.s3_bucket_name
}

output "tfe_create_initial_admin_user_url" {
  description = "URL pattern used to create the initial admin user. Replace `<IACT_TOKEN>` with the initial admin creation token."
  value       = module.terraform_enterprise.tfe_create_initial_admin_user_url
}

output "tfe_url" {
  description = "URL to access Terraform Enterprise."
  value       = module.terraform_enterprise.tfe_url
}
