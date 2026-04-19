# Disaster Recovery Runbook

## Overview

| Property | Value |
|----------|-------|
| RTO (Recovery Time Objective) | 30 minutes for critical services |
| RPO (Recovery Point Objective) | 15 minutes |
| Primary region | us-east-1 |
| DR region | us-west-2 |
| Last tested | See DR drill log |

---

## Scenario 1 — Complete region failure (us-east-1 down)

### Detection
- Route53 health checks fail for primary region
- PagerDuty critical alert fires
- Automatic failover begins after 2 consecutive health check failures (60s)

### Response steps

**Step 1 — Confirm the outage (0–5 min)**
```bash
# Check primary region health
curl -sf https://api.ecommerce.com/actuator/health || echo "PRIMARY DOWN"

# Check AWS status
open https://status.aws.amazon.com

# Confirm Route53 health check status
aws route53 get-health-check-status --health-check-id <HEALTH_CHECK_ID>
```

**Step 2 — Activate DR region (5–15 min)**
```bash
# Point kubectl at DR cluster
aws eks update-kubeconfig --name ecommerce-dr --region us-west-2

# Verify DR cluster is healthy
kubectl get nodes
kubectl get pods -n production

# Scale up DR services (they run at 0 replicas normally)
for SERVICE in frontend api-gateway product-service order-service payment-service user-service inventory-service notification-service; do
  kubectl scale deployment $SERVICE -n production --replicas=2
done

# Verify pods are running
kubectl get pods -n production -w
```

**Step 3 — Switch DNS to DR region (15–20 min)**
```bash
# Update Route53 to point at DR load balancer
DR_LB=$(kubectl get svc ingress-nginx-controller -n ingress-nginx -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')

aws route53 change-resource-record-sets \
  --hosted-zone-id <HOSTED_ZONE_ID> \
  --change-batch "{
    \"Changes\": [{
      \"Action\": \"UPSERT\",
      \"ResourceRecordSet\": {
        \"Name\": \"api.ecommerce.com\",
        \"Type\": \"CNAME\",
        \"TTL\": 60,
        \"ResourceRecords\": [{\"Value\": \"$DR_LB\"}]
      }
    }]
  }"

# Verify DNS propagation
dig api.ecommerce.com
```

**Step 4 — Verify DR is serving traffic (20–30 min)**
```bash
curl -sf https://api.ecommerce.com/actuator/health
curl -sf https://api.ecommerce.com/api/v1/products
curl -sf https://app.ecommerce.com
echo "DR is serving traffic"
```

**Step 5 — Communicate**
- Post in #incidents channel: "Failover to us-west-2 complete. All services healthy."
- Update status page at https://status.ecommerce.com
- Notify customer success team

---

## Scenario 2 — Database failure (RDS primary down)

**Step 1 — Check Multi-AZ failover status**
```bash
aws rds describe-db-instances \
  --db-instance-identifier ecommerce-production \
  --query 'DBInstances[0].{Status:DBInstanceStatus,AZ:AvailabilityZone,SecondaryAZ:SecondaryAvailabilityZone}'
```

**Step 2 — Force failover if not automatic**
```bash
aws rds reboot-db-instance \
  --db-instance-identifier ecommerce-production \
  --force-failover
```

**Step 3 — Verify new primary**
```bash
# Get new endpoint
NEW_ENDPOINT=$(aws rds describe-db-instances \
  --db-instance-identifier ecommerce-production \
  --query 'DBInstances[0].Endpoint.Address' --output text)

echo "New primary: $NEW_ENDPOINT"

# Test connection
psql -h "$NEW_ENDPOINT" -U ecommerce_admin -d ecommerce -c "SELECT 1;"
```

**Step 4 — Update application secrets if endpoint changed**
```bash
kubectl rollout restart deployment -n production
```

---

## Scenario 3 — Restore from backup

**Step 1 — List available backups**
```bash
aws s3 ls s3://ecommerce-production-backups/backups/postgresql/ --recursive \
  | sort -r | head -20
```

**Step 2 — Restore to a target database**
```bash
export DB_HOST=<target-host>
export DB_NAME=ecommerce
export DB_USER=ecommerce_admin
export DB_PASSWORD=<from-secrets-manager>
export S3_BUCKET=ecommerce-production-backups

./databases/scripts/restore.sh --latest
# or a specific backup:
# ./databases/scripts/restore.sh --backup-key backups/postgresql/20240115_020000/ecommerce.sql.gz
```

---

## Scenario 4 — Kubernetes cluster failure

**Step 1 — Restore cluster state with Velero**
```bash
# List available backups
velero backup get

# Restore most recent
velero restore create --from-backup <BACKUP_NAME> \
  --include-namespaces production,monitoring

# Watch restore progress
velero restore describe <RESTORE_NAME> --details
```

**Step 2 — Redeploy if Velero restore insufficient**
```bash
./infrastructure/scripts/deploy.sh \
  --env production \
  --tag $(git rev-parse --short HEAD) \
  --strategy rolling
```

---

## Scenario 5 — Compromised secrets / credential rotation

**Step 1 — Immediately revoke compromised credentials**
```bash
# Rotate DB password
aws secretsmanager rotate-secret \
  --secret-id ecommerce/production/db-password

# Revoke all Vault tokens
vault token revoke -mode=path auth/kubernetes/role/api-gateway
```

**Step 2 — Force pod restarts to pick up new secrets**
```bash
kubectl rollout restart deployment -n production
```

**Step 3 — Audit access logs**
```bash
# CloudTrail
aws cloudtrail lookup-events \
  --lookup-attributes AttributeKey=Username,AttributeValue=<compromised-user> \
  --start-time $(date -u -d "24 hours ago" +%Y-%m-%dT%H:%M:%SZ)
```

---

## Post-incident checklist

- [ ] All services healthy in target region
- [ ] DNS propagated correctly
- [ ] No data loss confirmed (check RPO)
- [ ] Incident timeline documented in Confluence
- [ ] Status page updated
- [ ] Customer communication sent (if user-impacting)
- [ ] Post-mortem scheduled within 48 hours
- [ ] DR runbook updated based on lessons learned

---

## Quarterly DR drill procedure

1. Schedule 2-hour maintenance window
2. Announce to stakeholders 1 week in advance
3. Execute Scenario 1 steps in staging
4. Measure actual RTO and compare to target
5. Document results and update this runbook
6. File any gaps as tickets for the next sprint
