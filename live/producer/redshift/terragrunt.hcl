include "root" {
  path = find_in_parent_folders("root.hcl")
}

include "account" {
  path = find_in_parent_folders("account.hcl")
}

locals {
  env = read_terragrunt_config(find_in_parent_folders("env.hcl")).locals
}

terraform {
  source = "${get_parent_terragrunt_dir("root")}/modules//redshift-serverless"
}

# The producer grants access to the consumer VPC, so the consumer network
# must exist first.
dependency "consumer_network" {
  config_path = "../../consumer/network"

  mock_outputs = {
    vpc_id   = "vpc-00000000"
    vpc_cidr = "10.20.0.0/16"
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan", "init"]
}

inputs = {
  consumer_account_id = local.env.consumer_account_id
  consumer_vpc_id     = dependency.consumer_network.outputs.vpc_id
  consumer_vpc_cidr   = dependency.consumer_network.outputs.vpc_cidr

  vpc_cidr       = try(local.env.producer_vpc_cidr, "10.10.0.0/16")
  database_name  = try(local.env.redshift_database_name, "dev")
  admin_username = try(local.env.redshift_admin_username, "quickadmin")
  base_capacity  = try(local.env.redshift_base_capacity, 8)
  max_capacity   = try(local.env.redshift_max_capacity, 16)
}
