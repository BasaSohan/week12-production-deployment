# Required GitHub Secrets

Configure these secrets in your GitHub repository under Settings → Secrets and variables → Actions.

## AWS Credentials
| Secret | Description |
|--------|-------------|
| `AWS_ACCESS_KEY_ID` | IAM user or OIDC role access key |
| `AWS_SECRET_ACCESS_KEY` | Corresponding secret key |

## Container Registry
| Secret | Description |
|--------|-------------|
| *(Auto-configured)* | GHCR uses `GITHUB_TOKEN` automatically |

## Kubernetes / EKS
Cluster access is handled via `aws eks update-kubeconfig` using the AWS credentials above.

## Code Quality
| Secret | Description |
|--------|-------------|
| `SONAR_TOKEN` | SonarQube authentication token |
| `SONAR_HOST_URL` | SonarQube server URL (e.g. `https://sonarcloud.io`) |

## Security Scanning
| Secret | Description |
|--------|-------------|
| `SNYK_TOKEN` | Snyk API token for dependency scanning |
| `NVD_API_KEY` | NIST NVD API key for OWASP Dependency Check |
| `GITLEAKS_LICENSE` | Gitleaks license (optional, for advanced rules) |

## Notifications
| Secret | Description |
|--------|-------------|
| `SLACK_BOT_TOKEN` | Slack bot OAuth token |
| `SLACK_CHANNEL_ID` | Target Slack channel ID for deployment notifications |

## Alerting
| Secret | Description |
|--------|-------------|
| `PAGERDUTY_SERVICE_KEY` | PagerDuty integration key for critical alerts |
| `PAGERDUTY_PAYMENTS_KEY` | Separate PagerDuty key for payment service alerts |

## GitHub Environments
Configure these environments with required reviewers in Settings → Environments:
- **dev** — no approval required (auto-deploy on push to `develop`)
- **staging** — no approval required (auto-deploy after CI passes on `main`)  
- **production** — require 1 reviewer approval before deployment

## Rotating Secrets
- AWS credentials: rotate every 90 days
- Snyk/SonarQube tokens: rotate every 180 days
- PagerDuty keys: rotate on team member offboarding
- Never commit secrets to Git — use this secrets mechanism or HashiCorp Vault
