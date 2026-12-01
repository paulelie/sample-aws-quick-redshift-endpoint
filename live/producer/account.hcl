# Provider for every unit in the producer account (hosts Redshift Serverless).
locals {
  env = read_terragrunt_config(find_in_parent_folders("env.hcl")).locals
}

generate "provider" {
  path      = "provider.tf"
  if_exists = "overwrite_terragrunt"
  contents  = <<-EOF
    provider "aws" {
      region              = "${local.env.region}"
      profile             = "${local.env.producer_profile}"
      allowed_account_ids = ["${local.env.producer_account_id}"]
    }
  EOF
}
