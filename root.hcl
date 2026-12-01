locals {
  env = read_terragrunt_config(find_in_parent_folders("env.hcl")).locals
}

# Local state by default; S3 state when env.hcl sets state_bucket.
remote_state {
  backend = local.env.state_bucket == "" ? "local" : "s3"
  generate = {
    path      = "backend.tf"
    if_exists = "overwrite_terragrunt"
  }
  config = local.env.state_bucket == "" ? {
    path = "${get_parent_terragrunt_dir()}/.state/${path_relative_to_include()}/terraform.tfstate"
    } : {
    bucket       = local.env.state_bucket
    key          = "${path_relative_to_include()}/terraform.tfstate"
    region       = local.env.region
    encrypt      = true
    use_lockfile = true
  }
}

# Values shared by every unit.
inputs = {
  region      = local.env.region
  name_prefix = local.env.name_prefix
}
