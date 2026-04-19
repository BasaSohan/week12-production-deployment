# Deployment Guide

## Prerequisites

| Tool | Minimum version | Install |
|------|----------------|---------|
| Terraform | 1.5.0 | https://developer.hashicorp.com/terraform/downloads |
| kubectl | 1.28 | https://kubernetes.io/docs/tasks/tools/ |
| Helm | 3.12 | https://helm.sh/docs/intro/install/ |
| AWS CLI | 2.x | https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html |
| Docker | 24.x | https://docs.docker.com/get-docker/ |

AWS credentials must be configured with permissions for: EKS, RDS, S3, CloudFront, Route53, ElastiCache, SecretsManager, IAM.

---

## Step 1 — Bootstrap Terraform state backend

Run once before any other Terraform command.

```bash
# Create S3 bucket for state
aws s3 mb s3://ecommerce-terraform-state --region us-east-1
aws s3api put-bucket-versioning \
  --bucket ecommerce-terraform-state \
  --versioning-configuration Status=Enabled
aws s3api put-bucket-encryption \
  --bucket ecommerce-terraform-state \
  --server-side-encryption-configuration '{
    "Rules": [{"ApplyServerSideEncryptionByDefault": {"SSEAlgorithm": "aws:kms"}}]
  }'

# Create DynamoDB table for state locking
aws dynamodb create-table \
  --table-name terraform-state-lock \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST \
  --region us-east-1
```

---

## Step 2 — Provision infrastructure

```bash
cd infrastructure/terraform

# Initialise
terraform init

# Plan production
terraform plan \
  -var-file=environments/prod/terraform.tfvars \
  -out=tfplan

# Review the plan, then apply
terraform apply tfplan
```

Expected output: VPC, EKS cluster (3 nodes), RDS PostgreSQL with 2 read replicas, Redis replication group, 3 S3 buckets, CloudFront distribution.

Estimated time: 15–25 minutes.

---

## Step 3 — Configure kubectl

```bash
aws eks update-kubeconfig \
  --name ecommerce-production \
  --region us-east-1

# Verify
kubectl get nodes
# NAME                          STATUS   ROLES    AGE
# ip-10-0-101-12.ec2.internal   Ready    <none>   2m
```

---

## Step 4 — Deploy cluster infrastructure components

```bash
# Create namespaces
kubectl apply -f infrastructure/kubernetes/base/namespaces/namespaces.yaml

# Install nginx ingress controller
helm upgrade --install ingress-nginx ingress-nginx \
  --repo https://kubernetes.github.io/ingress-nginx \
  --namespace ingress-nginx \
  --set controller.service.type=LoadBalancer \
  --wait

# Install cert-manager
helm upgrade --install cert-manager cert-manager \
  --repo https://charts.jetstack.io \
  --namespace cert-manager \
  --set installCRDs=true \
  --wait

# Create Let's Encrypt ClusterIssuer
kubectl apply -f - <<EOF
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: letsencrypt-prod
spec:
  acme:
    server: https://acme-v02.api.letsencrypt.org/directory
    email: platform@ecommerce.com
    privateKeySecretRef:
      name: letsencrypt-prod
    solvers:
      - http01:
          ingress:
            class: nginx
EOF

# Apply network policies
kubectl apply -f infrastructure/kubernetes/base/configs/network-policies.yaml
```

---

## Step 5 — Set up Vault secrets management

```bash
# Install Vault
helm upgrade --install vault vault \
  --repo https://helm.releases.hashicorp.com \
  --namespace vault \
  --set server.ha.enabled=true \
  --wait

# Initialise Vault (save the unseal keys and root token securely!)
kubectl exec -n vault vault-0 -- vault operator init

# Unseal (run 3 times with different keys)
kubectl exec -n vault vault-0 -- vault operator unseal <UNSEAL_KEY_1>
kubectl exec -n vault vault-0 -- vault operator unseal <UNSEAL_KEY_2>
kubectl exec -n vault vault-0 -- vault operator unseal <UNSEAL_KEY_3>

# Run setup script
export VAULT_ADDR=http://localhost:8200
kubectl port-forward svc/vault -n vault 8200:8200 &
export VAULT_TOKEN=<ROOT_TOKEN>
export DB_HOST=$(terraform output -raw rds_endpoint)
export DB_ADMIN_USER=ecommerce_admin
export DB_ADMIN_PASSWORD=<from_secrets_manager>

bash security/vault/setup-vault.sh
```

---

## Step 6 — Deploy monitoring stack

```bash
export GRAFANA_ADMIN_PASSWORD="<strong-password>"
export SLACK_WEBHOOK="https://hooks.slack.com/services/..."
export PAGERDUTY_KEY="<your-pagerduty-key>"
export CLUSTER_NAME="ecommerce-production"

bash infrastructure/scripts/monitoring.sh
```

Access Grafana at https://metrics.ecommerce.com after DNS propagates.

---

## Step 7 — Build and push Docker images

Triggered automatically by CI pipeline on push to `main`. To trigger manually:

```bash
# Build all images
SERVICES=(frontend api-gateway product-service order-service payment-service user-service inventory-service notification-service)
IMAGE_TAG=$(git rev-parse --short HEAD)

for SERVICE in "${SERVICES[@]}"; do
  docker build \
    -t ghcr.io/your-org/ecommerce/$SERVICE:$IMAGE_TAG \
    ./$( [ "$SERVICE" = "frontend" ] && echo "frontend" || echo "backend/$SERVICE" )
  docker push ghcr.io/your-org/ecommerce/$SERVICE:$IMAGE_TAG
done
```

---

## Step 8 — Deploy application services

```bash
IMAGE_TAG=$(git rev-parse --short HEAD)

# Option A — use the deploy script
bash infrastructure/scripts/deploy.sh \
  --env production \
  --tag $IMAGE_TAG \
  --strategy canary

# Option B — use the GitHub Actions workflow
# Go to Actions → "CD - Production" → Run workflow
# Set image_tag and deployment_strategy

# Option C — deploy a single service
helm upgrade --install product-service \
  infrastructure/kubernetes/helm/product-service \
  --namespace production \
  --set image.tag=$IMAGE_TAG \
  --values infrastructure/kubernetes/helm/product-service/values.yaml \
  --wait
```

---

## Step 9 — Configure DNS

```bash
# Get load balancer hostname
LB_HOSTNAME=$(kubectl get svc ingress-nginx-controller \
  -n ingress-nginx \
  -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')

echo "Create these DNS records in Route53:"
echo "  api.ecommerce.com  → CNAME → $LB_HOSTNAME"
echo "  app.ecommerce.com  → CNAME → $LB_HOSTNAME"
echo "  metrics.ecommerce.com → CNAME → $LB_HOSTNAME"
```

---

## Step 10 — Verify production deployment

```bash
# Health checks
curl -sf https://api.ecommerce.com/actuator/health | jq .
curl -sf https://api.ecommerce.com/api/v1/products  | jq '.[0:2]'
curl -sf https://app.ecommerce.com

# Pod status
kubectl get pods -n production

# HPA status
kubectl get hpa -n production

# Certificate status
kubectl get certificates -n production
```

---

## GitHub Actions secrets required

| Secret | Description |
|--------|-------------|
| `AWS_ACCESS_KEY_ID` | IAM access key |
| `AWS_SECRET_ACCESS_KEY` | IAM secret key |
| `SONAR_TOKEN` | SonarQube token |
| `SONAR_HOST_URL` | SonarQube host |
| `SNYK_TOKEN` | Snyk API token |
| `NVD_API_KEY` | NVD API key for OWASP check |
| `SLACK_BOT_TOKEN` | Slack bot token |
| `SLACK_CHANNEL_ID` | Slack channel for notifications |
| `GITLEAKS_LICENSE` | Gitleaks enterprise license |

---

## Rollback procedure

```bash
# Roll back all services to previous Helm revision
SERVICES=(frontend api-gateway product-service order-service payment-service user-service inventory-service notification-service)
for SERVICE in "${SERVICES[@]}"; do
  echo "Rolling back $SERVICE..."
  helm rollback $SERVICE --namespace production
done

# Verify
kubectl get pods -n production
```

---

## Cost summary

| Resource | Type | Monthly est. |
|----------|------|-------------|
| EKS cluster (3 on-demand + 1 spot) | Compute | ~$200 |
| RDS PostgreSQL db.t3.medium Multi-AZ | Database | ~$150 |
| RDS read replicas ×2 | Database | ~$150 |
| ElastiCache Redis cache.t3.small ×2 | Cache | ~$50 |
| S3 (logs + backups + assets) | Storage | ~$50 |
| CloudFront | CDN | ~$30 |
| Route53 + ALB | Network | ~$30 |
| Monitoring (Prometheus storage) | Monitoring | ~$40 |
| **Total** | | **~$700–900/mo** |

Costs scale with traffic. Spot instances save ~30%.
