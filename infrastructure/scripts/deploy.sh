#!/usr/bin/env bash
# infrastructure/scripts/deploy.sh
# Manual deployment script for all services.
# Usage: ./deploy.sh --env production --tag abc1234 [--strategy canary|rolling|blue-green]
set -euo pipefail

# ── Defaults ──────────────────────────────────────────────────────────────────
ENVIRONMENT=""
IMAGE_TAG=""
STRATEGY="rolling"
DRY_RUN=false
SERVICES=(frontend api-gateway product-service order-service payment-service user-service inventory-service notification-service)
HELM_DIR="./infrastructure/kubernetes/helm"
AWS_REGION="${AWS_REGION:-us-east-1}"

# ── Colours ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'
log()     { echo -e "${GREEN}[$(date +%H:%M:%S)] $*${NC}"; }
warn()    { echo -e "${YELLOW}[$(date +%H:%M:%S)] WARN: $*${NC}"; }
error()   { echo -e "${RED}[$(date +%H:%M:%S)] ERROR: $*${NC}" >&2; exit 1; }
section() { echo -e "\n${GREEN}══════════════════════════════════════${NC}"; echo -e "${GREEN}  $*${NC}"; echo -e "${GREEN}══════════════════════════════════════${NC}"; }

# ── Argument parsing ──────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case $1 in
    --env)      ENVIRONMENT="$2"; shift 2 ;;
    --tag)      IMAGE_TAG="$2";   shift 2 ;;
    --strategy) STRATEGY="$2";    shift 2 ;;
    --dry-run)  DRY_RUN=true;     shift ;;
    --service)  SERVICES=("$2");  shift 2 ;;
    *) error "Unknown argument: $1" ;;
  esac
done

# ── Validation ────────────────────────────────────────────────────────────────
[[ -z "$ENVIRONMENT" ]] && error "--env is required (dev|staging|production)"
[[ -z "$IMAGE_TAG"   ]] && error "--tag is required"
[[ ! "$ENVIRONMENT" =~ ^(dev|staging|production)$ ]] && error "Invalid env: $ENVIRONMENT"
[[ ! "$STRATEGY" =~ ^(rolling|canary|blue-green)$ ]] && error "Invalid strategy: $STRATEGY"

# ── Cluster config ────────────────────────────────────────────────────────────
CLUSTER_NAME="ecommerce-${ENVIRONMENT}"
NAMESPACE="${ENVIRONMENT}"
[[ "$ENVIRONMENT" == "production" ]] && NAMESPACE="production"

setup_cluster() {
  section "Configuring cluster access"
  log "Cluster: $CLUSTER_NAME | Namespace: $NAMESPACE"
  aws eks update-kubeconfig --name "$CLUSTER_NAME" --region "$AWS_REGION"
  kubectl cluster-info
}

# ── Pre-flight checks ─────────────────────────────────────────────────────────
preflight_checks() {
  section "Pre-flight checks"

  log "Checking node readiness..."
  UNREADY=$(kubectl get nodes --no-headers | grep -v " Ready" | wc -l)
  [[ "$UNREADY" -gt 0 ]] && warn "$UNREADY node(s) not ready"

  log "Checking for unhealthy pods..."
  UNHEALTHY=$(kubectl get pods -n "$NAMESPACE" --no-headers 2>/dev/null \
    | grep -v -E "Running|Completed|Succeeded" | wc -l || echo 0)
  [[ "$UNHEALTHY" -gt 0 ]] && warn "$UNHEALTHY pod(s) not healthy in $NAMESPACE"

  log "Verifying Helm is available..."
  helm version --short

  log "Pre-flight checks complete"
}

# ── Deploy a single service ───────────────────────────────────────────────────
deploy_service() {
  local service=$1
  local chart_dir="$HELM_DIR/$service"
  local values_file="$chart_dir/values.yaml"

  [[ -d "$chart_dir" ]] || { warn "No chart found for $service — skipping"; return; }

  local helm_cmd="helm upgrade --install $service $chart_dir \
    --namespace $NAMESPACE \
    --create-namespace \
    --set image.tag=$IMAGE_TAG \
    --values $values_file \
    --wait \
    --timeout 10m \
    --atomic"

  if [ "$DRY_RUN" = true ]; then
    log "[DRY-RUN] Would deploy $service with tag $IMAGE_TAG"
    helm template "$service" "$chart_dir" --set image.tag="$IMAGE_TAG" --values "$values_file" | head -30
    return
  fi

  log "Deploying $service → $IMAGE_TAG..."
  eval "$helm_cmd"
  log "$service deployed successfully"
}

# ── Rolling deploy ────────────────────────────────────────────────────────────
rolling_deploy() {
  section "Rolling deployment — all services"
  for SERVICE in "${SERVICES[@]}"; do
    deploy_service "$SERVICE"
  done
}

# ── Canary deploy ─────────────────────────────────────────────────────────────
canary_deploy() {
  section "Canary deployment (10% traffic)"
  for SERVICE in "${SERVICES[@]}"; do
    local chart_dir="$HELM_DIR/$SERVICE"
    [[ -d "$chart_dir" ]] || continue

    log "Deploying canary for $SERVICE..."
    if [ "$DRY_RUN" = false ]; then
      helm upgrade --install "${SERVICE}-canary" "$chart_dir" \
        --namespace "$NAMESPACE" \
        --set image.tag="$IMAGE_TAG" \
        --set replicaCount=1 \
        --set canary.enabled=true \
        --values "$chart_dir/values.yaml" \
        --wait --timeout 5m
    else
      log "[DRY-RUN] Would deploy canary for $SERVICE"
    fi
  done

  log "Canary deployed. Monitoring for 5 minutes..."
  if [ "$DRY_RUN" = false ]; then
    sleep 300
    log "Canary monitoring period complete — promoting to full rollout"
    rolling_deploy
    for SERVICE in "${SERVICES[@]}"; do
      helm uninstall "${SERVICE}-canary" --namespace "$NAMESPACE" 2>/dev/null || true
    done
  fi
}

# ── Rollback ──────────────────────────────────────────────────────────────────
rollback_all() {
  warn "Rolling back all services..."
  for SERVICE in "${SERVICES[@]}"; do
    helm rollback "$SERVICE" --namespace "$NAMESPACE" 2>/dev/null && \
      log "Rolled back $SERVICE" || warn "Could not rollback $SERVICE"
  done
}

# ── Verify deployment ─────────────────────────────────────────────────────────
verify_deployment() {
  section "Verifying deployment"
  log "Waiting for all pods to be ready..."
  kubectl wait --for=condition=ready pod \
    -l "app.kubernetes.io/managed-by=Helm" \
    -n "$NAMESPACE" \
    --timeout=300s || { error "Pods not ready after 5 minutes"; rollback_all; }

  log "Pod status:"
  kubectl get pods -n "$NAMESPACE" -o wide

  log "Deployment verification passed"
}

# ── Main ──────────────────────────────────────────────────────────────────────
section "Ecommerce Platform Deployment"
log "Environment : $ENVIRONMENT"
log "Image tag   : $IMAGE_TAG"
log "Strategy    : $STRATEGY"
log "Dry run     : $DRY_RUN"
log "Services    : ${SERVICES[*]}"

trap 'error "Deployment failed — run rollback manually with: helm rollback <service> -n $NAMESPACE"' ERR

setup_cluster
preflight_checks

case "$STRATEGY" in
  rolling)    rolling_deploy ;;
  canary)     canary_deploy ;;
  blue-green) error "Blue-green via script not supported — use GitHub Actions workflow" ;;
esac

[ "$DRY_RUN" = false ] && verify_deployment

section "Deployment complete"
log "Tag $IMAGE_TAG deployed to $ENVIRONMENT via $STRATEGY strategy"
