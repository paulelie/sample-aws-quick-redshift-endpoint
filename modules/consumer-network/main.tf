terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }
}

variable "region" {
  type = string
}

variable "name_prefix" {
  type = string
}

variable "vpc_cidr" {
  type    = string
  default = "10.20.0.0/16"
}

variable "existing_vpc_id" {
  description = "Reuse this VPC instead of creating one (for accounts at their VPC quota). Leave null to create a VPC."
  type        = string
  default     = null
}

variable "existing_subnet_ids" {
  description = "Private subnets (one per AZ) of the existing VPC, used for the endpoint and the Quick VPC connection."
  type        = list(string)
  default     = []
}

variable "redshift_port" {
  type    = number
  default = 5439
}

# Consumer-side network: the VPC where Amazon Quick's VPC connection ENIs and
# the Redshift-managed VPC endpoint both live. They MUST share a VPC: an
# interface endpoint is not reachable from a different VPC over same-region
# VPC peering.
locals {
  create_vpc = var.existing_vpc_id == null
}

module "vpc" {
  count      = local.create_vpc ? 1 : 0
  source     = "../private-vpc"
  name       = "${var.name_prefix}-consumer"
  cidr_block = var.vpc_cidr
}

data "aws_vpc" "existing" {
  count = local.create_vpc ? 0 : 1
  id    = var.existing_vpc_id
}

locals {
  vpc_id     = local.create_vpc ? module.vpc[0].vpc_id : var.existing_vpc_id
  vpc_cidr   = local.create_vpc ? module.vpc[0].vpc_cidr : data.aws_vpc.existing[0].cidr_block
  subnet_ids = local.create_vpc ? module.vpc[0].subnet_ids : var.existing_subnet_ids
}

check "existing_vpc_has_subnets" {
  assert {
    condition     = local.create_vpc || length(var.existing_subnet_ids) > 0
    error_message = "existing_subnet_ids must be set when existing_vpc_id is used."
  }
}

# Security group attached to the ENIs created by the Quick VPC connection.
resource "aws_security_group" "quick" {
  name_prefix = "${var.name_prefix}-quick-"
  description = "Amazon Quick VPC connection ENIs"
  vpc_id      = local.vpc_id
  tags        = { Name = "${var.name_prefix}-quick" }

  lifecycle {
    create_before_destroy = true
  }
}

# Security group attached to the Redshift-managed VPC endpoint.
resource "aws_security_group" "endpoint" {
  name_prefix = "${var.name_prefix}-rs-endpoint-"
  description = "Redshift-managed VPC endpoint"
  vpc_id      = local.vpc_id
  tags        = { Name = "${var.name_prefix}-rs-endpoint" }

  lifecycle {
    create_before_destroy = true
  }
}

# Quick -> endpoint on the Redshift port only, referencing security groups
# instead of CIDRs. Egress must be explicit: SGs managed through separate rule
# resources have no default allow-all egress.
resource "aws_vpc_security_group_egress_rule" "quick_to_endpoint" {
  security_group_id            = aws_security_group.quick.id
  description                  = "Redshift from Quick ENIs to the VPC endpoint"
  ip_protocol                  = "tcp"
  from_port                    = var.redshift_port
  to_port                      = var.redshift_port
  referenced_security_group_id = aws_security_group.endpoint.id
}

resource "aws_vpc_security_group_ingress_rule" "endpoint_from_quick" {
  security_group_id            = aws_security_group.endpoint.id
  description                  = "Redshift from Quick ENIs"
  ip_protocol                  = "tcp"
  from_port                    = var.redshift_port
  to_port                      = var.redshift_port
  referenced_security_group_id = aws_security_group.quick.id
}

# Quick also needs the VPC resolver (DNS over UDP/TCP 53) to resolve the
# endpoint hostname.
resource "aws_vpc_security_group_egress_rule" "quick_dns_udp" {
  security_group_id = aws_security_group.quick.id
  description       = "DNS to the VPC resolver"
  ip_protocol       = "udp"
  from_port         = 53
  to_port           = 53
  cidr_ipv4         = local.vpc_cidr
}

resource "aws_vpc_security_group_egress_rule" "quick_dns_tcp" {
  security_group_id = aws_security_group.quick.id
  description       = "DNS (TCP) to the VPC resolver"
  ip_protocol       = "tcp"
  from_port         = 53
  to_port           = 53
  cidr_ipv4         = local.vpc_cidr
}

output "vpc_id" {
  value = local.vpc_id
}

output "vpc_cidr" {
  value = local.vpc_cidr
}

output "subnet_ids" {
  value = local.subnet_ids
}

output "quick_security_group_id" {
  value = aws_security_group.quick.id
}

output "endpoint_security_group_id" {
  value = aws_security_group.endpoint.id
}
