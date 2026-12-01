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
  source = "${get_parent_terragrunt_dir("root")}/modules//consumer-network"
}

inputs = {
  existing_vpc_id     = try(local.env.existing_vpc_id, "") == "" ? null : local.env.existing_vpc_id
  existing_subnet_ids = try(local.env.existing_subnet_ids, "") == "" ? [] : split(",", local.env.existing_subnet_ids)
  vpc_cidr            = try(local.env.consumer_vpc_cidr, "10.20.0.0/16")
}
