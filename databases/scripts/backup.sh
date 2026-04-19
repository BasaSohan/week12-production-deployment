#!/usr/bin/env bash
# databases/scripts/backup.sh
# Automated PostgreSQL backup to S3 with retention management.
# Designed to run as a Kubernetes CronJob.
set -euo pipefail

# ── Configuration ─────────────────────────────────────────────────────────────
DB_HOST="${DB_HOST:?DB_HOST is required}"
DB_PORT="${DB_PORT:-5432}"
DB_NAME="${DB_NAME:?DB_NAME is required}"
DB_USER="${DB_USER:?DB_USER is required}"
PGPASSWORD="${DB_PASSWORD:?DB_PASSWORD is required}"
export PGPASSWORD

S3_BUCKET="${S3_BUCKET:?S3_BUCKET is required}"
S3_PREFIX="${S3_PREFIX:-backups/postgresql}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"

TIMESTAMP=$(date -u +"%Y%m%d_%H%M%S")
BACKUP_FILE="/tmp/${DB_NAME}_${TIMESTAMP}.sql.gz"
S3_KEY="${S3_PREFIX}/${TIMESTAMP}/${DB_NAME}.sql.gz"

# ── Logging ───────────────────────────────────────────────────────────────────
log()  { echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] INFO  $*"; }
error(){ echo "[$(date -u +%Y-%m-%dT%H:%M:%SZ)] ERROR $*" >&2; }

# ── Health check ──────────────────────────────────────────────────────────────
check_db_connection() {
  log "Checking database connection to $DB_HOST:$DB_PORT/$DB_NAME..."
  pg_isready -h "$DB_HOST" -p "$DB_PORT" -U "$DB_USER" -d "$DB_NAME" -t 30 || {
    error "Cannot connect to database"
    exit 1
  }
  log "Database connection OK"
}

# ── Backup ────────────────────────────────────────────────────────────────────
create_backup() {
  log "Starting backup of $DB_NAME → $BACKUP_FILE"
  pg_dump \
    -h "$DB_HOST" \
    -p "$DB_PORT" \
    -U "$DB_USER" \
    -d "$DB_NAME" \
    --format=custom \
    --compress=9 \
    --no-password \
    --verbose \
    2>&1 | gzip > "$BACKUP_FILE"

  BACKUP_SIZE=$(du -sh "$BACKUP_FILE" | cut -f1)
  log "Backup complete: $BACKUP_FILE ($BACKUP_SIZE)"
}

# ── Upload to S3 ──────────────────────────────────────────────────────────────
upload_to_s3() {
  log "Uploading to s3://$S3_BUCKET/$S3_KEY..."
  aws s3 cp "$BACKUP_FILE" "s3://$S3_BUCKET/$S3_KEY" \
    --storage-class STANDARD_IA \
    --server-side-encryption aws:kms \
    --metadata "db=$DB_NAME,timestamp=$TIMESTAMP,hostname=$(hostname)"

  log "Upload complete"

  # Write manifest
  MANIFEST="{\"db\":\"$DB_NAME\",\"timestamp\":\"$TIMESTAMP\",\"s3_key\":\"$S3_KEY\",\"size\":\"$BACKUP_SIZE\"}"
  echo "$MANIFEST" | aws s3 cp - "s3://$S3_BUCKET/${S3_PREFIX}/latest-manifest.json"
}

# ── Cleanup local file ────────────────────────────────────────────────────────
cleanup_local() {
  rm -f "$BACKUP_FILE"
  log "Local backup file removed"
}

# ── Apply S3 retention ────────────────────────────────────────────────────────
apply_retention() {
  log "Applying $RETENTION_DAYS day retention policy..."
  CUTOFF_DATE=$(date -u -d "$RETENTION_DAYS days ago" +%Y%m%d 2>/dev/null || \
                date -u -v-"${RETENTION_DAYS}"d +%Y%m%d)

  aws s3 ls "s3://$S3_BUCKET/$S3_PREFIX/" --recursive \
    | awk '{print $4}' \
    | grep -E '/[0-9]{8}_[0-9]{6}/' \
    | while read -r key; do
        KEY_DATE=$(echo "$key" | grep -oE '[0-9]{8}' | head -1)
        if [[ "$KEY_DATE" < "$CUTOFF_DATE" ]]; then
          log "Deleting old backup: $key"
          aws s3 rm "s3://$S3_BUCKET/$key"
        fi
      done

  log "Retention policy applied"
}

# ── Verify backup ─────────────────────────────────────────────────────────────
verify_backup() {
  log "Verifying backup integrity..."
  RESTORE_TEST_FILE="/tmp/restore_test_${TIMESTAMP}.sql.gz"
  aws s3 cp "s3://$S3_BUCKET/$S3_KEY" "$RESTORE_TEST_FILE"

  if pg_restore --list "$RESTORE_TEST_FILE" > /dev/null 2>&1; then
    log "Backup integrity verified"
  else
    error "Backup integrity check FAILED"
    rm -f "$RESTORE_TEST_FILE"
    exit 1
  fi

  rm -f "$RESTORE_TEST_FILE"
}

# ── Notify ────────────────────────────────────────────────────────────────────
notify_success() {
  if [ -n "${SLACK_WEBHOOK_URL:-}" ]; then
    curl -s -X POST "$SLACK_WEBHOOK_URL" \
      -H "Content-Type: application/json" \
      -d "{\"text\":\":white_check_mark: DB backup successful: $DB_NAME — $BACKUP_SIZE — $TIMESTAMP\"}"
  fi
}

notify_failure() {
  if [ -n "${SLACK_WEBHOOK_URL:-}" ]; then
    curl -s -X POST "$SLACK_WEBHOOK_URL" \
      -H "Content-Type: application/json" \
      -d "{\"text\":\":fire: DB backup FAILED: $DB_NAME — $TIMESTAMP — check logs immediately\"}"
  fi
  error "Backup failed!"
  exit 1
}

# ── Main ──────────────────────────────────────────────────────────────────────
trap notify_failure ERR

log "=== Backup started: $DB_NAME ==="
check_db_connection
create_backup
upload_to_s3
verify_backup
cleanup_local
apply_retention
notify_success

log "=== Backup completed successfully ==="
