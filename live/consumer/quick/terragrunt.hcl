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
  source = "${get_parent_terragrunt_dir("root")}/modules//quick-redshift"
}

dependency "consumer_network" {
  config_path = "../network"

  mock_outputs = {
    subnet_ids              = ["subnet-00000000"]
    quick_security_group_id = "sg-00000000"
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan", "init"]
}

dependency "endpoint" {
  config_path = "../redshift-endpoint"

  mock_outputs = {
    address = "mock.endpoint.example"
    port    = 5439
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan", "init"]
}

dependency "producer_redshift" {
  config_path = "../../producer/redshift"

  mock_outputs = {
    database_name  = "dev"
    admin_username = "quickadmin"
    admin_password = "placeholder-used-by-validate-and-plan-only" # not a credential
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan", "init"]
  mock_outputs_merge_strategy_with_state  = "shallow"
}

inputs = {
  subnet_ids         = dependency.consumer_network.outputs.subnet_ids
  security_group_ids = [dependency.consumer_network.outputs.quick_security_group_id]
  redshift_host      = dependency.endpoint.outputs.address
  redshift_port      = dependency.endpoint.outputs.port
  redshift_database  = dependency.producer_redshift.outputs.database_name
  redshift_username  = dependency.producer_redshift.outputs.admin_username
  redshift_password  = dependency.producer_redshift.outputs.admin_password
  principal_arn      = local.env.quick_principal_arn
}
