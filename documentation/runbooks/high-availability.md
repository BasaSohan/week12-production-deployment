# High Availability & Incident Response Runbook

## SLO targets

| SLO | Target | Measurement |
|-----|--------|-------------|
| Availability | 99.95% per month | Uptime Robot + Route53 health checks |
| p95 latency | < 500ms | Prometheus `http_server_requests_seconds` |
| Error rate | < 0.1% | HTTP 5xx / total requests |
| Deployment frequency | ≥ 1 per week | GitHub Actions deploys |
| Change fail rate | < 5% | Rollbacks / total deploys |
| MTTR | < 30 minutes | PagerDuty incident duration |

Error budget: 99.95% = 22 minutes downtime per month.

---

## Incident severity levels

| Severity | Definition | Response time | Escalation |
|----------|-----------|--------------|------------|
| P1 | Complete outage / payment down | 5 minutes | PagerDuty immediate |
| P2 | Degraded performance / partial outage | 15 minutes | PagerDuty + Slack |
| P3 | Non-critical service issue | 1 hour | Slack |
| P4 | Minor issue / cosmetic bug | Next business day | Jira ticket |

---

## On-call checklist (first 5 minutes)

```bash
# 1. Check overall health
kubectl get pods -n production | grep -v Running

# 2. Check recent events
kubectl get events -n production --sort-by='.lastTimestamp' | tail -20

# 3. Check ingress and cert
kubectl describe ingress -n production
kubectl get certificates -n production

# 4. Check HPA — is anything maxed out?
kubectl get hpa -n production

# 5. Check node pressure
kubectl describe nodes | grep -A5 "Conditions:"

# 6. Pull logs for the failing service
kubectl logs -n production deploy/api-gateway --since=5m --tail=100

# 7. Check Grafana
# https://metrics.ecommerce.com — look at error rate + latency panels
```

---

## Common failure scenarios

### Scenario A — Pod OOMKilled

**Symptoms**: Pod restarts, exit code 137, `kubectl describe pod` shows OOMKilled.

```bash
# Identify the pod
kubectl get pods -n production | grep OOMKill
kubectl describe pod <pod-name> -n production | grep -A10 "Last State"

# Temporary fix: increase memory limits
kubectl set resources deployment <service> -n production \
  --limits=memory=2Gi --requests=memory=1Gi

# Permanent fix: update values.yaml and redeploy
```

### Scenario B — ImagePullBackOff

**Symptoms**: Pod stuck in ImagePullBackOff state.

```bash
# Check the error
kubectl describe pod <pod-name> -n production | grep -A5 "Warning"

# Verify image exists
docker manifest inspect ghcr.io/your-org/ecommerce/<service>:<tag>

# Verify pull secret
kubectl get secret ghcr-credentials -n production
kubectl describe secret ghcr-credentials -n production

# Recreate pull secret if expired
kubectl create secret docker-registry ghcr-credentials \
  --docker-server=ghcr.io \
  --docker-username=$GITHUB_USER \
  --docker-password=$GITHUB_TOKEN \
  -n production --dry-run=client -o yaml | kubectl apply -f -
```

### Scenario C — Certificate expired

**Symptoms**: Browser shows SSL error, `curl` returns SSL handshake failure.

```bash
# Check cert status
kubectl get certificates -n production
kubectl describe certificate api-gateway-tls -n production

# Force cert-manager to re-issue
kubectl delete certificaterequest -n production \
  $(kubectl get certificaterequest -n production -o name | head -1)

# Check Let's Encrypt rate limits:
# https://crt.sh/?q=ecommerce.com

# Manual renewal if needed
kubectl cert-manager renew api-gateway-tls -n production
```

### Scenario D — HPA not scaling

**Symptoms**: High CPU/memory but replica count not increasing.

```bash
# Check HPA status
kubectl describe hpa -n production

# Check if metrics-server is running
kubectl get pods -n kube-system | grep metrics-server

# Check if resource requests are set (required for HPA)
kubectl get deployment api-gateway -n production -o jsonpath='{.spec.template.spec.containers[0].resources}'

# Force scale manually as temp fix
kubectl scale deployment api-gateway -n production --replicas=6
```

### Scenario E — Redis connection failures

**Symptoms**: Cache miss errors, `redis.exceptions.ConnectionError` in logs.

```bash
# Check Redis replication group
aws elasticache describe-replication-groups \
  --replication-group-id ecommerce-production \
  --query 'ReplicationGroups[0].{Status:Status,PrimaryEndpoint:NodeGroups[0].PrimaryEndpoint}'

# Test connectivity from a pod
kubectl run redis-test --image=redis:7-alpine -n production --rm -it \
  --restart=Never -- redis-cli -h <REDIS_HOST> -p 6379 --tls ping

# Check secret has correct endpoint
kubectl get secret api-gateway-secrets -n production -o jsonpath='{.data.REDIS_URL}' | base64 -d
```

---

## Rollback procedures

### Application rollback (Helm)
```bash
# List revision history
helm history api-gateway -n production

# Roll back to previous revision
helm rollback api-gateway -n production

# Roll back all services
for SVC in frontend api-gateway product-service order-service payment-service user-service inventory-service notification-service; do
  helm rollback $SVC -n production --wait 2>/dev/null && echo "Rolled back $SVC" || echo "Could not roll back $SVC"
done
```

### Infrastructure rollback (Terraform)
```bash
# List state history
aws s3 ls s3://ecommerce-terraform-state/production/ --recursive | sort -r | head -10

# Restore previous state version
aws s3 cp s3://ecommerce-terraform-state/production/terraform.tfstate.backup \
  s3://ecommerce-terraform-state/production/terraform.tfstate

# Plan to confirm drift
terraform plan -var-file=environments/prod/terraform.tfvars
```

---

## Post-incident procedure

1. Mitigate the incident (see above scenarios)
2. Confirm all SLOs are back within target
3. Update status page: https://status.ecommerce.com
4. Notify customer success if users were affected
5. Open post-mortem within 24 hours (use template below)
6. File action items as Jira tickets, assign owners, set deadlines

### Post-mortem template

```
## Incident: <title>
Date: YYYY-MM-DD
Duration: X minutes
Severity: P1/P2/P3
On-call: @name

## Impact
- X users affected
- Y requests failed
- $Z estimated revenue impact

## Timeline (UTC)
- HH:MM — Alert fired
- HH:MM — On-call paged
- HH:MM — Root cause identified
- HH:MM — Fix deployed
- HH:MM — All clear

## Root cause
<5 whys analysis>

## What went well
-
-

## What went poorly
-
-

## Action items
| Item | Owner | Due |
|------|-------|-----|
| | | |
```
