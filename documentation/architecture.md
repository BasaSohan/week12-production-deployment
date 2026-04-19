# Architecture Documentation

## System Overview

The ecommerce platform is a cloud-native, microservices-based application deployed on AWS using Kubernetes. It follows a GitOps model where all infrastructure and deployment state is managed through code.

## Infrastructure Architecture

```
┌──────────────────────────────────────────────────────────────────┐
│                        Route 53 (DNS)                           │
└───────────────────────────┬──────────────────────────────────────┘
                            │
┌───────────────────────────▼──────────────────────────────────────┐
│              CloudFront CDN (static assets)                      │
└───────────────────────────┬──────────────────────────────────────┘
                            │
┌───────────────────────────▼──────────────────────────────────────┐
│         Application Load Balancer (HTTPS:443 → HTTP:80)         │
└──────────────┬────────────────────────────┬──────────────────────┘
               │                            │
┌──────────────▼────────────┐  ┌────────────▼──────────────────────┐
│   EKS Public Subnets       │  │  EKS Private Subnets              │
│   (Ingress Controller)     │  │  (Application Pods)               │
│   10.0.1.0/24              │  │  10.0.101.0/24                    │
│   10.0.2.0/24              │  │  10.0.102.0/24                    │
│   10.0.3.0/24              │  │  10.0.103.0/24                    │
└────────────────────────────┘  └────────────┬──────────────────────┘
                                             │
               ┌─────────────────────────────┼──────────────────┐
               │                             │                  │
┌──────────────▼──────────┐  ┌───────────────▼───┐  ┌──────────▼──────┐
│ RDS PostgreSQL          │  │ ElastiCache Redis │  │ S3 Buckets      │
│ db.t3.medium Multi-AZ   │  │ cache.t3.small ×2 │  │ logs/backups/   │
│ 10.0.201.0/24 (DB sub.) │  │ Private subnet    │  │ assets          │
│ + 2 read replicas       │  └───────────────────┘  └─────────────────┘
└─────────────────────────┘
```

## Service Architecture

```
Internet
    │
    ▼
┌─────────────────────┐
│   React Frontend    │  Static SPA served via CloudFront
│   (Node/nginx)      │
└──────────┬──────────┘
           │ HTTPS
    ┌──────▼──────────┐
    │   API Gateway   │  Spring Boot – routes, auth, rate limiting
    │   :8080         │
    └──┬──┬──┬──┬──┬──┘
       │  │  │  │  │
       │  │  │  │  └── Notification Service  :8080
       │  │  │  └───── Inventory Service     :8080
       │  │  └──────── Payment Service       :8080
       │  └─────────── Order Service         :8080
       └────────────── Product Service       :8080
       └────────────── User Service          :8080

All services → PostgreSQL (via HikariCP connection pool)
All services → Redis (caching, session storage)
Payment/Order → External payment gateway (Stripe) via egress
```

## CI/CD Pipeline

```
Developer Push
      │
      ▼
┌─────────────┐    ┌──────────────┐    ┌─────────────────┐
│  Quality    │───▶│  Security    │───▶│  Build & Push   │
│  Gates      │    │  Scan        │    │  Docker Images  │
│             │    │              │    │                 │
│ • Lint      │    │ • OWASP DC   │    │ • Multi-arch    │
│ • Unit test │    │ • Snyk       │    │ • Trivy scan    │
│ • Coverage  │    │ • Gitleaks   │    │ • Push GHCR     │
│ • SonarQube │    │ • Checkov    │    │                 │
└─────────────┘    └──────────────┘    └────────┬────────┘
                                                │
              ┌─────────────────────────────────▼────────┐
              │                                          │
       ┌──────▼──────┐                          ┌───────▼──────┐
       │  Dev Deploy │                          │  Staging     │
       │  (auto)     │                          │  Deploy      │
       │             │                          │  (auto on    │
       │ • Rolling   │                          │   main)      │
       │ • Smoke     │                          │ • Smoke test │
       └─────────────┘                          │ • Perf test  │
                                                └──────┬───────┘
                                                       │ Manual approval
                                                ┌──────▼───────┐
                                                │  Production  │
                                                │  Deploy      │
                                                │              │
                                                │ • Canary 10% │
                                                │ • Monitor 5m │
                                                │ • Full roll  │
                                                │ • Smoke test │
                                                └──────────────┘
```

## Kubernetes Cluster Layout

```
Cluster: ecommerce-production (EKS 1.28)
├── Namespace: production
│   ├── frontend              (3 replicas, HPA 2–10)
│   ├── api-gateway           (2 replicas, HPA 2–10)
│   ├── product-service       (3 replicas, HPA 2–10)
│   ├── order-service         (3 replicas, HPA 2–10)
│   ├── payment-service       (2 replicas, HPA 2–10)
│   ├── user-service          (2 replicas, HPA 2–10)
│   ├── inventory-service     (2 replicas, HPA 2–10)
│   └── notification-service  (2 replicas, HPA 2–10)
├── Namespace: monitoring
│   ├── prometheus            (2 replicas)
│   ├── grafana               (1 replica)
│   ├── alertmanager          (3 replicas, HA)
│   ├── loki                  (StatefulSet)
│   ├── tempo                 (1 replica)
│   └── node-exporter         (DaemonSet)
├── Namespace: ingress-nginx
│   └── nginx ingress controller
├── Namespace: cert-manager
│   └── cert-manager + Let's Encrypt ClusterIssuer
└── Namespace: vault
    └── vault (3 replicas, HA, Raft storage)
```

## Security Architecture

- All inter-service traffic is controlled by Kubernetes NetworkPolicies (default deny-all)
- Secrets are stored in HashiCorp Vault; pods receive credentials via the Vault Agent Injector
- All pods run as non-root (UID 1000), with read-only root filesystems and all Linux capabilities dropped
- TLS 1.2+ enforced on all ingress endpoints via Let's Encrypt certificates
- Container images are scanned with Trivy on every build; high/critical vulnerabilities block deployment
- Kubernetes manifests are scanned with Checkov on every push
- Dependency vulnerabilities scanned with OWASP Dependency Check and Snyk

## Disaster Recovery

- **RTO**: 30 minutes for critical services
- **RPO**: 15 minutes (DB incremental backup every 15 min)
- **Primary**: us-east-1 (active, 100% traffic)
- **Secondary**: us-west-2 (warm standby, pre-provisioned cluster at 0 replicas)
- **Failover**: Route53 health checks trigger automatic DNS failover within 60–90 seconds
- **DB backups**: Daily full + hourly incremental, 30-day retention, cross-region replication enabled
- **Kubernetes state**: Velero daily backups to S3

## Monitoring & Observability

| Signal | Tool | Retention |
|--------|------|-----------|
| Metrics | Prometheus | 15 days |
| Logs | Loki → S3 | 30 days |
| Traces | Tempo | 7 days |
| Dashboards | Grafana | N/A |
| Alerting | Alertmanager → Slack/PagerDuty | N/A |

Key SLOs:
- API availability: 99.95% per month (~22 min downtime)
- p95 latency: < 500ms
- Error rate: < 0.1%
