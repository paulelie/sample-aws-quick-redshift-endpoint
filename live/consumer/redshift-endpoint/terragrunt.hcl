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
  source = "${get_parent_terragrunt_dir("root")}/modules//redshift-endpoint"
}

dependency "consumer_network" {
  config_path = "../network"

  mock_outputs = {
    subnet_ids                 = ["subnet-00000000"]
    endpoint_security_group_id = "sg-00000000"
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan", "init"]
}

dependency "producer_redshift" {
  config_path = "../../producer/redshift"

  mock_outputs = {
    workgroup_name = "mock-workgroup"
  }
  mock_outputs_allowed_terraform_commands = ["validate", "plan", "init"]
}

inputs = {
  producer_account_id = local.env.producer_account_id
  workgroup_name      = dependency.producer_redshift.outputs.workgroup_name
  subnet_ids          = dependency.consumer_network.outputs.subnet_ids
  security_group_ids  = [dependency.consumer_network.outputs.endpoint_security_group_id]
}
