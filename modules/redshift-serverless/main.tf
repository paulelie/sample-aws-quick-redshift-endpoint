terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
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
  default = "10.10.0.0/16"
}

variable "base_capacity" {
  description = "Base RPUs of the workgroup."
  type        = number
  default     = 8
}

variable "max_capacity" {
  description = "Upper RPU limit, caps the demo cost."
  type        = number
  default     = 16
}

variable "port" {
  type    = number
  default = 5439
}

variable "database_name" {
  type    = string
  default = "dev"
}

variable "admin_username" {
  type    = string
  default = "quickadmin"
}

variable "consumer_account_id" {
  description = "Account hosting Amazon Quick, granted access to the workgroup."
  type        = string
}

variable "consumer_vpc_id" {
  description = "VPC in the consumer account allowed to create the Redshift-managed VPC endpoint."
  type        = string
}

variable "consumer_vpc_cidr" {
  description = "CIDR of the consumer VPC, allowed on the workgroup security group."
  type        = string
}

data "aws_caller_identity" "current" {}

module "vpc" {
  source     = "../private-vpc"
  name       = "${var.name_prefix}-producer"
  cidr_block = var.vpc_cidr
}

resource "aws_security_group" "redshift" {
  name_prefix = "${var.name_prefix}-redshift-"
  description = "Redshift Serverless workgroup"
  vpc_id      = module.vpc.vpc_id
  tags        = { Name = "${var.name_prefix}-redshift" }

  lifecycle {
    create_before_destroy = true
  }
}

# Traffic from the cross-account endpoint arrives through the Redshift-managed
# PrivateLink service, so only the two private VPC ranges are allowed. No
# 0.0.0.0/0 anywhere.
resource "aws_vpc_security_group_ingress_rule" "from_producer_vpc" {
  security_group_id = aws_security_group.redshift.id
  description       = "Redshift from the producer VPC"
  ip_protocol       = "tcp"
  from_port         = var.port
  to_port           = var.port
  cidr_ipv4         = module.vpc.vpc_cidr
}

resource "aws_vpc_security_group_ingress_rule" "from_consumer_vpc" {
  security_group_id = aws_security_group.redshift.id
  description       = "Redshift from the consumer (Quick) VPC"
  ip_protocol       = "tcp"
  from_port         = var.port
  to_port           = var.port
  cidr_ipv4         = var.consumer_vpc_cidr
}

resource "aws_vpc_security_group_egress_rule" "within_vpc" {
  security_group_id = aws_security_group.redshift.id
  description       = "Replies and intra-VPC traffic"
  ip_protocol       = "-1"
  cidr_ipv4         = module.vpc.vpc_cidr
}

# Admin credentials: generated here, kept in Secrets Manager. Because Quick
# data sources take a username and password, the password is also exposed as a
# sensitive output for the Quick unit. Use a dedicated least-privilege database
# user for anything beyond a demo.
resource "random_password" "admin" {
  length           = 32
  special          = true
  override_special = "!#$%^&*()-_=+"
}

resource "aws_secretsmanager_secret" "admin" {
  name_prefix             = "${var.name_prefix}-redshift-admin-"
  description             = "Redshift Serverless admin credentials for the Quick cross-account demo"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "admin" {
  secret_id = aws_secretsmanager_secret.admin.id
  secret_string = jsonencode({
    username = var.admin_username
    password = random_password.admin.result
  })
}

resource "aws_redshiftserverless_namespace" "this" {
  namespace_name      = "${var.name_prefix}-ns"
  db_name             = var.database_name
  admin_username      = var.admin_username
  admin_user_password = random_password.admin.result
}

resource "aws_redshiftserverless_workgroup" "this" {
  workgroup_name       = "${var.name_prefix}-wg"
  namespace_name       = aws_redshiftserverless_namespace.this.namespace_name
  base_capacity        = var.base_capacity
  max_capacity         = var.max_capacity
  port                 = var.port
  publicly_accessible  = false
  subnet_ids           = module.vpc.subnet_ids
  security_group_ids   = [aws_security_group.redshift.id]
  enhanced_vpc_routing = false
}

# Grant: only the consumer account, only for endpoints created from its Quick
# VPC, only the endpoint management actions.
# The API accepts only this shape: an ArnLike condition on the key
# redshift-serverless:AuthorizedVpc with the VPC ARN. It rejects a Resource
# element and the aws:SourceVpc / aws:RequestedRegion keys shown in some docs.
resource "aws_redshiftserverless_resource_policy" "cross_account" {
  resource_arn = aws_redshiftserverless_workgroup.this.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "CrossAccountCrossVPCAccess"
      Effect    = "Allow"
      Principal = { AWS = [var.consumer_account_id] }
      Action = [
        "redshift-serverless:CreateEndpointAccess",
        "redshift-serverless:UpdateEndpointAccess",
        "redshift-serverless:DeleteEndpointAccess",
        "redshift-serverless:GetEndpointAccess",
      ]
      Condition = {
        ArnLike = {
          "redshift-serverless:AuthorizedVpc" = ["arn:aws:ec2:${var.region}:${var.consumer_account_id}:vpc/${var.consumer_vpc_id}"]
        }
      }
    }]
  })
}

output "producer_account_id" {
  value = data.aws_caller_identity.current.account_id
}

output "workgroup_name" {
  value = aws_redshiftserverless_workgroup.this.workgroup_name
}

output "workgroup_arn" {
  value = aws_redshiftserverless_workgroup.this.arn
}

output "namespace_name" {
  value = aws_redshiftserverless_namespace.this.namespace_name
}

output "database_name" {
  value = var.database_name
}

output "port" {
  value = var.port
}

output "admin_username" {
  value = var.admin_username
}

output "admin_password" {
  value     = random_password.admin.result
  sensitive = true
}

output "admin_secret_arn" {
  value = aws_secretsmanager_secret.admin.arn
}
