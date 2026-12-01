# Contributing Guidelines

Thank you for your interest in contributing to this sample. Bug reports, fixes and documentation improvements are welcome.

## Reporting bugs and requesting features

Use GitHub issues. Before you open one, check existing open and recently closed issues. Include:

- What you expected and what happened, with the exact error message.
- The Terraform, Terragrunt and AWS provider versions, and the Region.
- Whether the Redshift and Quick accounts are in the same AWS Organization.
- Redact account IDs, profile names, ARNs and any credentials.

## Contributing code

1. Fork the repository and work on a branch.
2. Keep changes focused. Do not mix a fix with a refactor.
3. Run the checks below and confirm they pass.
4. Open a pull request that describes what changed and why. Respond to review comments.

Checks to run before a pull request:

```bash
terraform fmt -check -recursive modules
terragrunt hcl format --check
terragrunt run --all validate
bash -n scripts/*.sh
```

Never commit `env.hcl`, Terraform state, or any value that identifies an account.

## Security issue notifications

If you discover a potential security issue in this project, notify AWS Security through the
[vulnerability reporting page](https://aws.amazon.com/security/vulnerability-reporting/).
Do not create a public GitHub issue.

## Licensing

See the [LICENSE](LICENSE) file. We ask you to confirm the licensing of your contribution.
