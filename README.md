# Week 12: Production Deployment & DevOps Pipeline

> Full-stack ecommerce platform (React + Spring Boot microservices) deployed to AWS EKS with enterprise-grade DevOps practices.

## Architecture

```
GitHub → GitHub Actions CI/CD → AWS EKS (Kubernetes)
                                    ├── React Frontend (nginx)
                                    ├── API Gateway (Spring Boot)
                                    ├── Product Service
                                    ├── Order Service
                                    ├── Payment Service
                                    ├── User Service
                                    ├── Inventory Service
                                    └── Notification Service
                                         ├── RDS PostgreSQL (Multi-AZ + 2 replicas)
                                         ├── ElastiCache Redis (Multi-AZ)
                                         └── CloudFront CDN
```

## Quick Start

### Prerequisites
- AWS CLI configured with appropriate permissions
- kubectl, helm, terraform >= 1.5.0
- Docker

### 1. Provision Infrastructure
```bash
cd infrastructure/terraform/environments/prod
cp terraform.tfvars.example terraform.tfvars
# Edit terraform.tfvars with your values
terraform init
terraform plan -out=tfplan
terraform apply tfplan
```

### 2. Deploy Monitoring Stack
```bash
export GRAFANA_ADMIN_PASSWORD="your-secure-password"
export SLACK_WEBHOOK="https://hooks.slack.com/..."
export PAGERDUTY_KEY="your-key"
./infrastructure/scripts/monitoring.sh
```

### 3. Set Up Vault
```bash
export VAULT_ADDR="http://vault.ecommerce.com"
./security/vault/setup-vault.sh
```

### 4. Deploy Application
```bash
# Manual deploy
./infrastructure/scripts/deploy.sh \
  --env production \
  --tag $(git rev-parse --short HEAD) \
  --strategy canary

# Or trigger via GitHub Actions (preferred):
# Actions → CD - Production → Run workflow
```

## CI/CD Pipeline

| Trigger | Pipeline | Environment |
|---------|----------|-------------|
| Push to `feature/**` | CI (quality gates + security scan) | — |
| Push to `develop` | CI + Auto-deploy | dev |
| Push to `main` | CI + Auto-deploy after CI pass | staging |
| Manual trigger | CD Production (canary / blue-green / rolling) | production |

### Deployment Strategies
- **Canary** (default): 10% traffic → 5-minute monitoring → full rollout
- **Blue-Green**: deploy to inactive slot → smoke test → traffic switch
- **Rolling**: update pods one-by-one with zero downtime

## Security

- Secrets managed by HashiCorp Vault with Kubernetes auth
- Dynamic database credentials (1h TTL via Vault database engine)
- OPA Gatekeeper: blocks `latest` tags in production, enforces resource limits
- Network policies: default-deny with explicit allow rules
- RBAC: least-privilege service accounts per microservice
- Pod Security Standards: `restricted` profile enforced in production namespace
- TLS: Let's Encrypt via cert-manager, auto-renewed
- KMS encryption: Kubernetes Secrets encrypted at rest

## Monitoring

| Tool | URL | Purpose |
|------|-----|---------|
| Grafana | https://metrics.ecommerce.com | Dashboards (12 pre-configured) |
| Prometheus | Internal | Metrics collection, SLO tracking |
| Loki | Internal | Centralized log aggregation (S3-backed) |
| Jaeger | https://tracing.ecommerce.com | Distributed tracing |
| Alertmanager | Internal | Alert routing (PagerDuty + Slack + email) |

### SLOs
- **Availability**: 99.95% per service (≤ 21.9 min/month downtime)
- **Latency p95**: < 500ms for all API endpoints
- **Latency p99**: < 2000ms

## Disaster Recovery

| Metric | Target |
|--------|--------|
| RTO (critical services) | 30 minutes |
| RPO | 15 minutes |
| Database backups | Daily full + hourly incremental (30-day retention) |
| Kubernetes state | Velero daily backup |
| DR region | us-west-2 (standby) |

See [Disaster Recovery Runbook](documentation/runbooks/disaster-recovery.md) for step-by-step procedures for 5 failure scenarios.

## Cost

| Component | Monthly Cost |
|-----------|-------------|
| EKS Compute | ~$400 |
| RDS PostgreSQL | ~$300 |
| Storage (S3/EBS) | ~$200 |
| Network | ~$150 |
| Monitoring | ~$150 |
| **Total** | **~$1,200/month** |

Optimizations active: spot instances (30% savings), S3 Intelligent Tiering, auto-scaling, lifecycle policies.

## Repository Structure

```
.github/workflows/       CI/CD pipeline definitions
infrastructure/
  terraform/             AWS infrastructure as code
  kubernetes/            Helm charts + Kustomize overlays
  scripts/               Deploy and monitoring scripts
monitoring/              Prometheus, Grafana, Loki, Alertmanager configs
security/                Vault policies, RBAC, network policies, OPA Gatekeeper
databases/               Flyway migrations, backup/restore scripts, Velero
documentation/           Architecture, runbooks, deployment guide
```

## Required GitHub Secrets

See [documentation/github-secrets.md](documentation/github-secrets.md) for the full list of secrets to configure before running pipelines.
