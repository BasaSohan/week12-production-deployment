#!/usr/bin/env bash
# databases/scripts/migrate.sh
# Run Flyway database migrations against any environment.
# Usage: ./migrate.sh --env production|staging|dev [--dry-run] [--repair]
set -euo pipefail

ENV=""
DRY_RUN=false
REPAIR=false
FLYWAY_VERSION="10.4.1"
MIGRATIONS_DIR="$(cd "$(dirname "$0")/../migrations" && pwd)"

GREEN='\033[0;32m'; YELLOW='\033[1;33m'; RED='\033[0;31m'; NC='\033[0m'
log()   { echo -e "${GREEN}[$(date +%H:%M:%S)] $*${NC}"; }
warn()  { echo -e "${YELLOW}[$(date +%H:%M:%S)] WARN: $*${NC}"; }
error() { echo -e "${RED}[$(date +%H:%M:%S)] ERROR: $*${NC}" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case $1 in
    --env)     ENV="$2";    shift 2 ;;
    --dry-run) DRY_RUN=true; shift ;;
    --repair)  REPAIR=true;  shift ;;
    *) error "Unknown argument: $1" ;;
  esac
done

[[ -z "$ENV" ]] && error "--env is required (production|staging|dev)"

# Fetch DB credentials from AWS Secrets Manager
fetch_credentials() {
  local secret_name="ecommerce/$ENV/db-password"
  log "Fetching credentials from Secrets Manager: $secret_name"
  SECRET=$(aws secretsmanager get-secret-value \
    --secret-id "$secret_name" \
    --query SecretString --output text)
  DB_USER=$(echo "$SECRET" | python3 -c "import sys,json; print(json.load(sys.stdin)['username'])")
  DB_PASS=$(echo "$SECRET" | python3 -c "import sys,json; print(json.load(sys.stdin)['password'])")
}

# Get DB endpoint from Terraform output
fetch_endpoint() {
  log "Resolving DB endpoint for $ENV..."
  cd infrastructure/terraform
  DB_HOST=$(terraform output -raw rds_endpoint 2>/dev/null | cut -d: -f1)
  cd - > /dev/null
  [[ -z "$DB_HOST" ]] && error "Could not resolve DB endpoint from Terraform outputs"
  log "DB host: $DB_HOST"
}

run_migrations() {
  local jdbc_url="jdbc:postgresql://${DB_HOST}:5432/ecommerce_${ENV}?sslmode=require"

  local flyway_cmd="flyway \
    -url=$jdbc_url \
    -user=$DB_USER \
    -password=$DB_PASS \
    -locations=filesystem:$MIGRATIONS_DIR \
    -baselineOnMigrate=true \
    -validateOnMigrate=true \
    -outOfOrder=false"

  if [ "$DRY_RUN" = true ]; then
    log "[DRY RUN] Would run: flyway info"
    eval "$flyway_cmd info"
    return
  fi

  if [ "$REPAIR" = true ]; then
    warn "Running Flyway repair — this clears failed migration checksums"
    eval "$flyway_cmd repair"
  fi

  log "Running migrations against $ENV..."
  eval "$flyway_cmd migrate"
  log "Migration complete"
  eval "$flyway_cmd info"
}

log "=== Database Migration: $ENV ==="
fetch_credentials
fetch_endpoint
run_migrations
log "=== Migration finished successfully ==="
