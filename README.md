# Amazon Quick to Redshift Serverless across accounts, over PrivateLink

Terraform and Terragrunt sample that connects an Amazon Quick instance in one AWS account to a Redshift Serverless workgroup in another account. Traffic stays on the AWS network through a Redshift-managed VPC endpoint (AWS PrivateLink). The sample creates no public endpoint, no internet gateway and no NAT.

> **Sample code, not production-ready.** It deploys billable resources in two AWS accounts (Redshift Serverless, a VPC endpoint, a Quick VPC connection) and stores a generated database password in Terraform state. Review the [security notes](#security-notes) and the [costs](#costs-and-cleanup) before you deploy, and run it in non-production accounts first.

- [The problem](#the-problem)
- [Architecture](#architecture)
- [Why it is built this way](#why-it-is-built-this-way)
- [Deployment order](#deployment-order)
- [Repository layout](#repository-layout)
- [Parameters](#parameters)
- [Deploy, verify, destroy](#deploy-verify-destroy)
- [Problems met while building this, and how they were solved](#problems-met-while-building-this-and-how-they-were-solved)
- [Security notes](#security-notes)
- [Costs and cleanup](#costs-and-cleanup)
- [Contributing and license](#contributing-and-license)

## The problem

Amazon Quick can read from Redshift in a private network only through a **Quick VPC connection**. That connection creates network interfaces (ENIs) inside a VPC of the account that owns Quick. If the Redshift Serverless workgroup lives in a different account, Quick has no private route to it by default.

This sample adds that route in three steps:

1. The Redshift account **grants** the Quick account permission to create an endpoint to the workgroup.
2. The Quick account creates a **Redshift-managed VPC endpoint** in its own VPC.
3. Quick's VPC connection and the endpoint share that VPC, so Quick reaches Redshift through private IP addresses.

## Architecture

The two accounts are called **producer** (owns Redshift) and **consumer** (owns Quick). Both are in the same AWS Region.

![Architecture: every AWS component, both accounts](docs/architecture.svg)

Source: [`docs/architecture.svg`](docs/architecture.svg) (self-contained, official AWS Architecture Icons). A PNG copy is in [`docs/architecture.png`](docs/architecture.png). The numbers 1 to 4 are the Terragrunt deployment order.

### Every component, in the order a connection uses them

| # | Component | Account | Created by | Role in the connection |
|---|---|---|---|---|
| 1 | Quick user (IAM Identity Center) | Consumer | Existing | Opens a dataset or runs a query |
| 2 | Amazon Quick, Redshift data source | Consumer | `consumer/quick` | Holds host, port, database, credentials, SSL on, and the VPC connection |
| 3 | IAM role | Consumer | `consumer/quick` | Trusted by `quicksight.amazonaws.com`. Lets Quick create ENIs in the VPC |
| 4 | Quick VPC connection | Consumer | `consumer/quick` | Creates one ENI per subnet. Quick traffic leaves from these ENIs |
| 5 | Consumer VPC and 3 private subnets | Consumer | `consumer/network` (or an existing VPC) | The one VPC shared by the Quick ENIs and the endpoint |
| 6 | Security group `quick` | Consumer | `consumer/network` | Egress TCP 5439 to the `endpoint` group, and DNS 53 inside the VPC |
| 7 | Security group `endpoint` | Consumer | `consumer/network` | Ingress TCP 5439 from the `quick` group only |
| 8 | Amazon Route 53 Resolver (VPC DNS) | Consumer | AWS (VPC default) | Resolves the endpoint hostname to the endpoint ENI private IP |
| 9 | Redshift-managed VPC endpoint and its ENI | Consumer | `consumer/redshift-endpoint` | Interface endpoint (PrivateLink) that targets the producer workgroup |
| 10 | AWS PrivateLink, Redshift-managed endpoint service | Producer side, managed by AWS | AWS | Carries the traffic across accounts, same Region only |
| 11 | Workgroup resource policy | Producer | `producer/redshift` | Lets only the consumer account create endpoints, only from the consumer VPC |
| 12 | Producer VPC and 3 private subnets | Producer | `producer/redshift` | Hosts the workgroup network interfaces |
| 13 | Security group `redshift` | Producer | `producer/redshift` | Ingress TCP 5439 only from the two VPC CIDRs |
| 14 | Amazon Redshift Serverless workgroup and namespace | Producer | `producer/redshift` | The data warehouse, `publicly_accessible = false`, 8 to 16 RPU |
| 15 | AWS Secrets Manager secret | Producer | `producer/redshift` | Stores the admin user name and generated password |

### How the consumer endpoint maps to the producer workgroup

There is no VPC peering and no route between the two VPCs. The link is an AWS PrivateLink endpoint service that Redshift manages for the workgroup.

1. **Grant (producer).** The workgroup resource policy allows the consumer account to create endpoints, only from the consumer VPC (`ArnLike` on `redshift-serverless:AuthorizedVpc`). Nothing is connected yet.
2. **Endpoint (consumer).** `aws_redshiftserverless_endpoint_access` calls `CreateEndpointAccess` with `owner_account` set to the producer account and the workgroup name. Redshift checks the policy, then creates an ordinary EC2 interface VPC endpoint in the consumer VPC. That endpoint:
   - has a service name of the form `com.amazonaws.vpce.<region>.vpce-svc-…`. This is the PrivateLink endpoint service Redshift runs on the producer side for that workgroup, and it is the link between the two accounts;
   - has an ENI with a private IP in a consumer subnet.
3. **Name (DNS).** Quick connects to the endpoint address, `<endpoint>-….<producer-account>.<region>.redshift-serverless.amazonaws.com`. It is an alias of the endpoint's `vpce-….vpce.amazonaws.com` name, which the VPC resolver turns into the endpoint ENI private IP. Quick never sees a producer IP address.
4. **Traffic.** Quick ENI, then endpoint ENI, then PrivateLink, then the workgroup network interfaces in the producer VPC, on port 5439. The hops inside the PrivateLink service are managed by AWS.

| | VPC peering | PrivateLink (this sample) |
|---|---|---|
| What is connected | Two whole VPCs | One consumer ENI to one specific service |
| Route table entries | Required in both VPCs | None |
| Direction | Two-way | One-way, consumer to that service only |
| Overlapping CIDRs | Not allowed | Allowed in principle |
| What the producer exposes | The whole VPC range | One workgroup, port 5439 |

The producer security group allows port 5439 from both VPC CIDRs. This is a conservative choice, not a sign that the VPCs are routed together.

To see the mapping on a deployed stack:

```bash
# Consumer: the endpoint, the service it points at and its ENIs
aws ec2 describe-vpc-endpoints --filters Name=service-name,Values='com.amazonaws.vpce.*' \
  --profile "$CONSUMER_AWS_PROFILE" --region "$AWS_REGION_OVERRIDE" \
  --query 'VpcEndpoints[].[VpcEndpointId,ServiceName,VpcId,NetworkInterfaceIds]'

# Consumer: the Redshift view of the same endpoint (address, ENIs, status)
aws redshift-serverless get-endpoint-access --endpoint-name quick-rs-xaccount-endpoint \
  --profile "$CONSUMER_AWS_PROFILE" --region "$AWS_REGION_OVERRIDE"

# Producer: the workgroup the service fronts
aws redshift-serverless get-workgroup --workgroup-name quick-rs-xaccount-wg \
  --profile "$PRODUCER_AWS_PROFILE" --region "$AWS_REGION_OVERRIDE"
```

### How a query travels

```mermaid
sequenceDiagram
  participant U as Quick user
  participant Q as Quick service
  participant E as Quick VPC connection ENI
  participant V as Redshift-managed endpoint ENI
  participant W as Redshift Serverless workgroup

  U->>Q: Open dataset / run query
  Q->>E: Use the VPC connection
  E->>E: Resolve endpoint hostname (VPC DNS)
  E->>V: TCP 5439 to private IP
  V->>W: PrivateLink to the producer account
  W-->>V: TLS + password authentication
  V-->>E: Result rows
  E-->>Q: Result rows
  Q-->>U: Visual
```

## Why it is built this way

### Redshift-managed VPC endpoint instead of peering, Transit Gateway or a custom endpoint service

| Option | Result |
|---|---|
| **Redshift-managed VPC endpoint** (chosen) | Native feature. The consumer creates the endpoint, the producer only grants permission. No routing between the VPCs and no CIDR planning. |
| VPC peering | Works for the workgroup itself but needs non-overlapping CIDRs, routes in both VPCs, and DNS handling. It is not the VPC endpoint you asked for. |
| Transit Gateway | Same drawbacks as peering, plus cost, for one connection. |
| Own endpoint service with an NLB | Possible, but you must keep the NLB targets in sync with the workgroup IP addresses yourself. |

### One VPC for Quick and the endpoint

An interface endpoint accepts traffic from its own VPC, from on-premises over VPN or Direct Connect, and from another Region over peering. It does **not** accept traffic from a different VPC over same-Region peering. So the Quick VPC connection and the endpoint are placed in the same VPC on purpose. Do not move the endpoint to a "shared services" VPC and peer to it.

### Resource policy as the grant

Redshift Serverless grants cross-account endpoint access with a resource policy on the workgroup (`aws_redshiftserverless_resource_policy`). The policy is deliberately narrow:

- Principal: only the consumer account.
- Actions: only `Create`, `Update`, `Delete` and `GetEndpointAccess`.
- Condition: `ArnLike` on `redshift-serverless:AuthorizedVpc` with the ARN of the consumer VPC. Another VPC in the same account cannot create an endpoint.

That condition is why the consumer network deploys **before** the producer: the policy needs the consumer VPC ID.

### Security groups reference each other

The `quick` security group may send port 5439 only to the `endpoint` security group, and the `endpoint` group accepts port 5439 only from `quick`. No CIDR ranges and no `0.0.0.0/0`. The workgroup security group accepts 5439 only from the two private VPC CIDRs. Security groups created from separate rule resources have no default egress rule, so each needed egress rule is written explicitly.

### Private subnets only

The VPCs this sample creates have no internet gateway and no NAT. Redshift, the endpoint and Quick's ENIs only need private IP addresses. Redshift is not publicly accessible.

### Terragrunt with one provider per account

Each unit gets an AWS provider generated from `env.hcl`: one profile, one Region, and `allowed_account_ids`. If a profile points at the wrong account, Terraform stops before creating anything. Producer and consumer units therefore cannot be mixed up.

### Reuse of an existing VPC

An account has a default quota of 5 VPCs per Region. When it is reached, set `existing_vpc_id` and `existing_subnet_ids` in `env.hcl`. The stack then creates only security groups, the endpoint and the Quick connection inside the VPC you point to, and changes nothing that exists.

## Deployment order

Dependencies are declared with Terragrunt `dependency` blocks.

```mermaid
flowchart LR
  A["1. consumer/network<br/>VPC (or existing), subnets, SGs"] --> B["2. producer/redshift<br/>workgroup + grant for the consumer VPC"]
  B --> C["3. consumer/redshift-endpoint<br/>Redshift-managed VPC endpoint"]
  A --> C
  C --> D["4. consumer/quick<br/>VPC connection + data source"]
  B --> D
```

| Step | Unit | Needs from earlier steps |
|---|---|---|
| 1 | `live/consumer/network` | nothing |
| 2 | `live/producer/redshift` | consumer VPC ID and CIDR, for the grant and the security group |
| 3 | `live/consumer/redshift-endpoint` | workgroup name, consumer subnets and endpoint security group |
| 4 | `live/consumer/quick` | endpoint address, Quick security group, database name and credentials |

## Repository layout

| Path | Purpose |
|---|---|
| `env.hcl` (git-ignored) | Profiles, account IDs, Region, optional existing VPC. Copy from `env.hcl.example` |
| `root.hcl` | State backend (local, or S3 if `state_bucket` is set) and shared inputs |
| `live/producer/account.hcl`, `live/consumer/account.hcl` | Generate the AWS provider for each account, with `allowed_account_ids` |
| `live/consumer/network` | Quick VPC, subnets, security groups |
| `live/producer/redshift` | Redshift Serverless, secret, cross-account grant |
| `live/consumer/redshift-endpoint` | Redshift-managed VPC endpoint |
| `live/consumer/quick` | Quick VPC connection and data source |
| `modules/` | The Terraform code behind each unit, plus a shared `private-vpc` module |
| `docs/architecture.svg`, `docs/architecture.png` | Architecture diagram with every AWS component |
| `scripts/verify.sh` | Read-only checks after deployment |
| `scripts/load-sample-data.sh` | Loads a small demo table through the Redshift Data API |

## Parameters

All settings live in `env.hcl`. Copy `env.hcl.example` to `env.hcl` (git-ignored) and edit it. The values are plain Terragrunt locals, so you can also write `get_env("MY_VAR", "default")` in your own `env.hcl` if you prefer environment variables.

**Required**

| Variable | Meaning |
|---|---|
| `region` | Region for both accounts. It must be the Region of your Quick instance |
| `producer_profile`, `producer_account_id` | AWS CLI profile and account ID of the account that hosts Redshift Serverless |
| `consumer_profile`, `consumer_account_id` | AWS CLI profile and account ID of the account that hosts Amazon Quick |
| `quick_principal_arn` | Quick user or group that can use the data source |

**Optional**

| Variable | Default | Meaning |
|---|---|---|
| `existing_vpc_id`, `existing_subnet_ids` | empty | Reuse a consumer VPC instead of creating one. Subnets are comma-separated, one per AZ |
| `name_prefix` | `quick-rs-xaccount` | Prefix of every resource name |
| `consumer_vpc_cidr` | `10.20.0.0/16` | CIDR of the VPC created for Quick (ignored when reusing a VPC) |
| `producer_vpc_cidr` | `10.10.0.0/16` | CIDR of the Redshift VPC |
| `redshift_database_name` | `dev` | Database created in the namespace |
| `redshift_admin_username` | `quickadmin` | Admin user, also used by the Quick data source |
| `redshift_base_capacity`, `redshift_max_capacity` | `8`, `16` | Redshift Serverless RPU range |
| `state_bucket` | empty | Empty keeps local state under `.state/`. Set an existing S3 bucket name for S3 state |

Each provider pins `allowed_account_ids`, so a profile that points at the wrong account fails before anything is created.

The helper scripts read environment variables instead: `verify.sh` needs `PRODUCER_AWS_PROFILE`, `PRODUCER_AWS_ACCOUNT_ID`, `CONSUMER_AWS_PROFILE`, `CONSUMER_AWS_ACCOUNT_ID`, and optionally `AWS_REGION_OVERRIDE` and `NAME_PREFIX`. `load-sample-data.sh` needs `PRODUCER_AWS_PROFILE` and `ADMIN_SECRET_ARN`, and optionally `REDSHIFT_DATABASE_NAME`.

## Deploy, verify, destroy

Prerequisites: Terraform 1.6 or later, Terragrunt 0.99 or later, AWS CLI v2, admin-level access in both accounts, and an Amazon Quick Enterprise instance in the consumer account and Region.

```bash
cp env.hcl.example env.hcl        # then edit it
terragrunt run --all plan
terragrunt run --all apply        # runs the four units in the order above
```

Verify (read-only). Export the four profile and account variables first:

```bash
./scripts/verify.sh
```

Expected: workgroup `AVAILABLE` and not public, endpoint `ACTIVE`, VPC connection `CREATION_SUCCESSFUL` and `AVAILABLE`, data source `CREATION_SUCCESSFUL`.

Load demo data so Quick has something to show:

```bash
export ADMIN_SECRET_ARN=$(cd live/producer/redshift && terragrunt output -raw admin_secret_arn)
./scripts/load-sample-data.sh
```

In Quick, create a dataset from the data source "Redshift Serverless (cross-account)" and pick `public.sales_demo`.

Destroy:

```bash
terragrunt run --all destroy
```

## Problems met while building this, and how they were solved

These are real failures from the first deployments. Knowing them explains several choices above.

| Symptom | Cause | Fix in this repo |
|---|---|---|
| `VpcLimitExceeded` when creating the consumer VPC | The account was at its quota of 5 VPCs | `existing_vpc_id` and `existing_subnet_ids` reuse a VPC |
| `PutResourcePolicy` → `Resources are not allowed` | The API rejects a `Resource` element, although the AWS docs sample has one | The policy has no `Resource`. It is attached to the workgroup |
| `PutResourcePolicy` → `Invalid condition type` | The API rejects `StringEquals` / `StringLike` with `aws:SourceVpc` and `aws:RequestedRegion`, as shown in the docs | Use `ArnLike` on `redshift-serverless:AuthorizedVpc` with the VPC ARN. Found by testing the API directly |
| Quick data source `GENERIC_SQL_FAILURE: The connection attempt failed` | A new endpoint reports `ACTIVE` before it accepts Quick connections. Network, TLS and credentials were all correct, and the same data source succeeded minutes later | `time_sleep` of 90 seconds before the data source |

How the last one was diagnosed: VPC Reachability Analyzer confirmed security groups, ACLs and routes allow the path. Test data sources then showed that SSL off worked, that SSL on with a wrong password returned an authentication error (so TLS and the connection were fine), and that SSL on with the right password worked a few minutes later.

## Security notes

- Nothing is open to `0.0.0.0/0`. The workgroup is not publicly accessible.
- The admin password is generated by Terraform, stored in Secrets Manager and passed to the Quick data source. It is therefore also in the Terraform state. For anything beyond a demo, use an encrypted S3 backend and create a least-privilege database user for Quick.
- The Quick VPC connection role is limited to the EC2 network interface actions Quick needs, and trusts only the Quick service in the same account.
- The grant allows only the consumer account, only for endpoints created from the consumer VPC.
- Redshift-managed VPC endpoints work within one Region.
- The endpoint appeared with a network interface in only one subnet during testing, even though three were requested. According to the AWS docs, Redshift picks a subnet that has free IP addresses for the endpoint network interface, so the subnet list is a set of candidates and not a one-ENI-per-subnet guarantee. Connections still work across AZs.
- Cost: the workgroup has a base capacity of 8 RPU with a 16 RPU cap, plus the VPC endpoint hours and the Quick VPC connection.

## Costs and cleanup

This sample creates billable resources. Main items, at default sizes:

- Redshift Serverless: 8 RPU base capacity with a 16 RPU cap, billed per second while the workgroup is active, plus storage.
- Interface VPC endpoint (Redshift-managed): hourly charge per endpoint and per Availability Zone, plus data processing.
- Amazon Quick: the usual per-user and per-capacity charges for your subscription. The VPC connection itself has no separate charge.
- Secrets Manager: a small monthly charge for one secret.

Check current prices on the AWS pricing pages. Remove everything when you are done:

```bash
terragrunt run --all destroy
```

The Secrets Manager secret is created with no recovery window, so destroy removes it immediately.

## Contributing and license

See [CONTRIBUTING](CONTRIBUTING.md) and the [Code of Conduct](CODE_OF_CONDUCT.md). To report a security issue, follow the instructions in CONTRIBUTING. Do not open a public issue.

This sample is licensed under the MIT-0 License. See the [LICENSE](LICENSE) file.
