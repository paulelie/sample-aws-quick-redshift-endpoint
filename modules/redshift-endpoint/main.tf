terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "name_prefix" {
  type = string
}

variable "producer_account_id" {
  description = "Account that owns the Redshift Serverless workgroup."
  type        = string
}

variable "workgroup_name" {
  type = string
}

variable "subnet_ids" {
  description = "Consumer (Quick) VPC subnets for the endpoint ENIs."
  type        = list(string)
}

variable "security_group_ids" {
  type = list(string)
}

# Redshift-managed VPC endpoint (PrivateLink) in the consumer VPC, targeting the
# workgroup in the producer account. The producer's resource policy authorizes
# this call.
resource "aws_redshiftserverless_endpoint_access" "this" {
  endpoint_name          = "${var.name_prefix}-endpoint"
  workgroup_name         = var.workgroup_name
  owner_account          = var.producer_account_id
  subnet_ids             = var.subnet_ids
  vpc_security_group_ids = var.security_group_ids
}

# Redshift creates the underlying EC2 VPC endpoint itself and leaves it without
# a Name tag, and aws_redshiftserverless_endpoint_access has no tags argument.
# Tag the EC2 endpoint so it is recognizable in the VPC console.
resource "aws_ec2_tag" "vpc_endpoint_name" {
  resource_id = one(aws_redshiftserverless_endpoint_access.this.vpc_endpoint[*].vpc_endpoint_id)
  key         = "Name"
  value       = "${var.name_prefix}-redshift-endpoint"
}

output "endpoint_name" {
  value = aws_redshiftserverless_endpoint_access.this.endpoint_name
}

output "address" {
  description = "Private DNS name Quick connects to."
  value       = aws_redshiftserverless_endpoint_access.this.address
}

output "port" {
  value = aws_redshiftserverless_endpoint_access.this.port
}

output "vpc_endpoint_id" {
  value = one(aws_redshiftserverless_endpoint_access.this.vpc_endpoint[*].vpc_endpoint_id)
}
