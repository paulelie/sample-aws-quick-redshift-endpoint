terraform {
  required_version = ">= 1.6"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
    time = {
      source  = "hashicorp/time"
      version = "~> 0.12"
    }
  }
}

variable "name_prefix" {
  type = string
}

variable "subnet_ids" {
  type = list(string)
}

variable "security_group_ids" {
  type = list(string)
}

variable "redshift_host" {
  description = "Redshift-managed VPC endpoint address."
  type        = string
}

variable "redshift_port" {
  type = number
}

variable "redshift_database" {
  type = string
}

variable "redshift_username" {
  type = string
}

variable "redshift_password" {
  type      = string
  sensitive = true
}

variable "principal_arn" {
  description = "Quick user or group ARN granted access to the data source."
  type        = string
}

data "aws_caller_identity" "current" {}

# Role Quick assumes to create ENIs in the consumer VPC.
resource "aws_iam_role" "vpc_connection" {
  name_prefix = "${var.name_prefix}-quick-vpc-"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "quicksight.amazonaws.com" }
      Action    = "sts:AssumeRole"
      Condition = {
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }
      }
    }]
  })
}

resource "aws_iam_role_policy" "vpc_connection" {
  name = "quick-vpc-connection"
  role = aws_iam_role.vpc_connection.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "ec2:CreateNetworkInterface",
        "ec2:ModifyNetworkInterfaceAttribute",
        "ec2:DeleteNetworkInterface",
        "ec2:DescribeSubnets",
        "ec2:DescribeSecurityGroups",
        "ec2:DescribeNetworkInterfaces",
      ]
      Resource = "*"
    }]
  })
}

resource "aws_quicksight_vpc_connection" "this" {
  vpc_connection_id  = "${var.name_prefix}-vpc-connection"
  name               = "${var.name_prefix}-vpc-connection"
  role_arn           = aws_iam_role.vpc_connection.arn
  security_group_ids = var.security_group_ids
  subnet_ids         = var.subnet_ids

  depends_on = [aws_iam_role_policy.vpc_connection]
}

# A new Redshift-managed endpoint reports ACTIVE before it accepts connections
# from Quick. Creating the data source right away fails with
# "GENERIC_SQL_FAILURE: The connection attempt failed". Wait for it to settle.
resource "time_sleep" "endpoint_settle" {
  create_duration = "90s"
  triggers = {
    host = var.redshift_host
    vpc  = aws_quicksight_vpc_connection.this.arn
  }
}

resource "aws_quicksight_data_source" "redshift" {
  depends_on     = [time_sleep.endpoint_settle]
  data_source_id = "${var.name_prefix}-redshift"
  name           = "Redshift Serverless (cross-account)"
  type           = "REDSHIFT"

  parameters {
    redshift {
      host     = var.redshift_host
      port     = var.redshift_port
      database = var.redshift_database
    }
  }

  credentials {
    credential_pair {
      username = var.redshift_username
      password = var.redshift_password
    }
  }

  vpc_connection_properties {
    vpc_connection_arn = aws_quicksight_vpc_connection.this.arn
  }

  ssl_properties {
    disable_ssl = false
  }

  permission {
    principal = var.principal_arn
    actions = [
      "quicksight:DescribeDataSource",
      "quicksight:DescribeDataSourcePermissions",
      "quicksight:PassDataSource",
      "quicksight:UpdateDataSource",
      "quicksight:DeleteDataSource",
      "quicksight:UpdateDataSourcePermissions",
    ]
  }
}

output "vpc_connection_id" {
  value = aws_quicksight_vpc_connection.this.vpc_connection_id
}

output "data_source_id" {
  value = aws_quicksight_data_source.redshift.data_source_id
}

output "data_source_arn" {
  value = aws_quicksight_data_source.redshift.arn
}
