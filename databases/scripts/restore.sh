#!/usr/bin/env bash
# databases/scripts/restore.sh
# Restore PostgreSQL database from S3 backup.
# Usage: ./restore.sh [--backup-key s3-key] [--latest] [--dry-run]
set -euo pipefail

DB_HOST="${DB_HOST:?DB_HOST is required}"
DB_PORT="${DB_PORT:-5432}"
DB_NAME="${DB_NAME:?DB_NAME is required}"
DB_USER="${DB_USER:?DB_USER is required}"
PGPASSWORD="${DB_PASSWORD:?DB_PASSWORD is required}"
export PGPASSWORD
S3_BUCKET="${S3_BUCKET:?S3_BUCKET is required}"
S3_PREFIX="${S3_PREFIX:-backups/postgresql}"

BACKUP_KEY=""
USE_LATEST=false
DRY_RUN=false

log()  { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] $*"; }
error(){ echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ERROR $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case $1 in
    --backup-key) BACKUP_KEY="$2"; shift 2 ;;
    --latest)     USE_LATEST=true;  shift ;;
    --dry-run)    DRY_RUN=true;     shift ;;
    *) error "Unknown argument: $1" ;;
  esac
done

resolve_backup_key() {
  if [ "$USE_LATEST" = true ]; then
    log "Resolving latest backup..."
    MANIFEST=$(aws s3 cp "s3://$S3_BUCKET/$S3_PREFIX/latest-manifest.json" -)
    BACKUP_KEY=$(echo "$MANIFEST" | python3 -c "import sys,json; print(json.load(sys.stdin)['s3_key'])")
    log "Latest backup: $BACKUP_KEY"
  fi

  if [ -z "$BACKUP_KEY" ]; then
    error "No backup key specified. Use --backup-key <s3-key> or --latest"
  fi
}

confirm_restore() {
  log "WARNING: This will OVERWRITE the database '$DB_NAME' on $DB_HOST"
  log "Backup source: s3://$S3_BUCKET/$BACKUP_KEY"
  if [ "$DRY_RUN" = true ]; then
    log "DRY RUN — no changes will be made"
    return
  fi
  read -r -p "Type 'yes' to confirm: " CONFIRM
  [ "$CONFIRM" = "yes" ] || error "Restore cancelled"
}

download_backup() {
  LOCAL_FILE="/tmp/restore_$(date +%s).dump"
  log "Downloading s3://$S3_BUCKET/$BACKUP_KEY → $LOCAL_FILE"
  aws s3 cp "s3://$S3_BUCKET/$BACKUP_KEY" "$LOCAL_FILE"
  echo "$LOCAL_FILE"
}

restore_database() {
  local file=$1
  if [ "$DRY_RUN" = true ]; then
    log "DRY RUN: would restore $file to $DB_NAME on $DB_HOST"
    pg_restore --list "$file" | head -20
    return
  fi

  log "Terminating existing connections to $DB_NAME..."
  psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d postgres \
    -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='$DB_NAME' AND pid <> pg_backend_pid();" \
    > /dev/null 2>&1 || true

  log "Dropping and recreating database $DB_NAME..."
  psql -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d postgres \
    -c "DROP DATABASE IF EXISTS $DB_NAME;" \
    -c "CREATE DATABASE $DB_NAME;"

  log "Restoring from backup..."
  pg_restore \
    -h "$DB_HOST" \
    -p "$DB_PORT" \
    -U "$DB_USER" \
    -d "$DB_NAME" \
    --no-owner \
    --no-privileges \
    --verbose \
    "$file"

  log "Restore complete"
}

resolve_backup_key
confirm_restore
LOCAL_FILE=$(download_backup)
restore_database "$LOCAL_FILE"
rm -f "$LOCAL_FILE"
log "=== Restore finished ==="
