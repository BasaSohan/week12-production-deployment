#!/usr/bin/env bash
# vault/setup-vault.sh
# Initialise and configure HashiCorp Vault for the ecommerce platform.
# Run once after Vault is deployed to Kubernetes.
set -euo pipefail

VAULT_ADDR="${VAULT_ADDR:-http://vault:8200}"
NAMESPACE="vault"

echo "=== Vault Setup Script ==="
echo "Target: $VAULT_ADDR"

# ── Wait for Vault to be ready ───────────────────────────────────────────────
wait_for_vault() {
  echo "Waiting for Vault to be ready..."
  for i in $(seq 1 30); do
    if curl -sf "$VAULT_ADDR/v1/sys/health" > /dev/null 2>&1; then
      echo "Vault is ready"
      return 0
    fi
    sleep 5
  done
  echo "ERROR: Vault did not become ready"
  exit 1
}

# ── Enable Kubernetes auth ───────────────────────────────────────────────────
enable_kubernetes_auth() {
  echo "Enabling Kubernetes auth..."
  vault auth enable kubernetes 2>/dev/null || echo "Kubernetes auth already enabled"

  vault write auth/kubernetes/config \
    kubernetes_host="https://${KUBERNETES_PORT_443_TCP_ADDR}:443" \
    token_reviewer_jwt="$(cat /var/run/secrets/kubernetes.io/serviceaccount/token)" \
    kubernetes_ca_cert="$(cat /var/run/secrets/kubernetes.io/serviceaccount/ca.crt)"

  echo "Kubernetes auth configured"
}

# ── Enable secrets engines ───────────────────────────────────────────────────
enable_secrets() {
  echo "Enabling KV secrets engine..."
  vault secrets enable -path=secret kv-v2 2>/dev/null || echo "KV already enabled"

  echo "Enabling database secrets engine..."
  vault secrets enable database 2>/dev/null || echo "Database secrets already enabled"

  vault write database/config/ecommerce-postgres \
    plugin_name=postgresql-database-plugin \
    allowed_roles="ecommerce-app" \
    connection_url="postgresql://{{username}}:{{password}}@${DB_HOST}:5432/ecommerce?sslmode=require" \
    username="${DB_ADMIN_USER}" \
    password="${DB_ADMIN_PASSWORD}"

  vault write database/roles/ecommerce-app \
    db_name=ecommerce-postgres \
    creation_statements="CREATE ROLE '{{name}}' WITH LOGIN PASSWORD '{{password}}' VALID UNTIL '{{expiration}}'; GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO '{{name}}';" \
    default_ttl="1h" \
    max_ttl="24h"
}

# ── Write application policies ───────────────────────────────────────────────
write_policies() {
  echo "Writing policies..."
  vault policy write ecommerce-app /vault/policies/app-policy.hcl
  vault policy write ecommerce-readonly /vault/policies/readonly-policy.hcl
}

# ── Create Kubernetes roles ──────────────────────────────────────────────────
create_k8s_roles() {
  SERVICES=(api-gateway product-service order-service payment-service user-service inventory-service notification-service)
  for SERVICE in "${SERVICES[@]}"; do
    echo "Creating Vault role for $SERVICE..."
    vault write auth/kubernetes/role/$SERVICE \
      bound_service_account_names=$SERVICE \
      bound_service_account_namespaces=production,staging \
      policies=ecommerce-app \
      ttl=1h
  done
}

# ── Seed initial secrets ─────────────────────────────────────────────────────
seed_secrets() {
  echo "Seeding initial secrets structure (values must be replaced)..."
  vault kv put secret/ecommerce/production/jwt \
    secret="REPLACE_WITH_STRONG_JWT_SECRET"

  vault kv put secret/ecommerce/production/api-keys \
    stripe_key="REPLACE_WITH_STRIPE_KEY" \
    sendgrid_key="REPLACE_WITH_SENDGRID_KEY"

  vault kv put secret/ecommerce/production/redis \
    url="REPLACE_WITH_REDIS_URL"

  echo "Secrets structure created — replace placeholder values before deploying!"
}

# ── Main ─────────────────────────────────────────────────────────────────────
wait_for_vault
enable_kubernetes_auth
enable_secrets
write_policies
create_k8s_roles
seed_secrets

echo ""
echo "=== Vault setup complete ==="
