#!/usr/bin/env bash
# infrastructure/scripts/monitoring.sh
# Deploy the full monitoring stack using Helm.
# Installs: Prometheus, Grafana, Loki, Alertmanager, Tempo, Node Exporter, kube-state-metrics
set -euo pipefail

AWS_REGION="${AWS_REGION:-us-east-1}"
CLUSTER_NAME="${CLUSTER_NAME:-ecommerce-production}"
MONITORING_NS="monitoring"
GRAFANA_ADMIN_PASSWORD="${GRAFANA_ADMIN_PASSWORD:?GRAFANA_ADMIN_PASSWORD is required}"
SLACK_WEBHOOK="${SLACK_WEBHOOK:-}"
PAGERDUTY_KEY="${PAGERDUTY_KEY:-}"

GREEN='\033[0;32m'; NC='\033[0m'
log() { echo -e "${GREEN}[$(date +%H:%M:%S)] $*${NC}"; }

section() {
  echo ""
  echo -e "${GREEN}══ $* ══${NC}"
}

# ── Setup ─────────────────────────────────────────────────────────────────────
setup() {
  log "Configuring kubectl for $CLUSTER_NAME..."
  aws eks update-kubeconfig --name "$CLUSTER_NAME" --region "$AWS_REGION"

  log "Creating monitoring namespace..."
  kubectl create namespace "$MONITORING_NS" --dry-run=client -o yaml | kubectl apply -f -

  log "Adding Helm repos..."
  helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
  helm repo add grafana              https://grafana.github.io/helm-charts
  helm repo update
}

# ── kube-prometheus-stack (Prometheus + Grafana + Alertmanager) ───────────────
deploy_prometheus_stack() {
  section "Deploying kube-prometheus-stack"

  cat > /tmp/prometheus-values.yaml << EOF
prometheus:
  prometheusSpec:
    retention: 15d
    retentionSize: 45GB
    storageSpec:
      volumeClaimTemplate:
        spec:
          storageClassName: gp3
          resources:
            requests:
              storage: 50Gi
    additionalScrapeConfigs:
      - job_name: spring-boot-apps
        kubernetes_sd_configs:
          - role: pod
            namespaces:
              names: [production, staging]
        relabel_configs:
          - source_labels: [__meta_kubernetes_pod_annotation_prometheus_io_scrape]
            action: keep
            regex: "true"
          - source_labels: [__meta_kubernetes_pod_annotation_prometheus_io_path]
            action: replace
            target_label: __metrics_path__
            regex: (.+)

alertmanager:
  alertmanagerSpec:
    replicas: 3
    storage:
      volumeClaimTemplate:
        spec:
          storageClassName: gp3
          resources:
            requests:
              storage: 10Gi
  config:
    global:
      slack_api_url: "${SLACK_WEBHOOK}"
    route:
      group_by: [alertname, cluster, service]
      group_wait: 30s
      group_interval: 5m
      repeat_interval: 12h
      receiver: slack-default
      routes:
        - match: { severity: critical }
          receiver: pagerduty-critical
    receivers:
      - name: slack-default
        slack_configs:
          - channel: "#alerts-general"
            send_resolved: true
      - name: pagerduty-critical
        pagerduty_configs:
          - service_key: "${PAGERDUTY_KEY}"

grafana:
  adminPassword: "${GRAFANA_ADMIN_PASSWORD}"
  persistence:
    enabled: true
    storageClassName: gp3
    size: 10Gi
  ingress:
    enabled: true
    ingressClassName: nginx
    annotations:
      cert-manager.io/cluster-issuer: letsencrypt-prod
    hosts: [metrics.ecommerce.com]
    tls:
      - secretName: grafana-tls
        hosts: [metrics.ecommerce.com]
  additionalDataSources:
    - name: Loki
      type: loki
      url: http://loki:3100
    - name: Tempo
      type: tempo
      url: http://tempo:3200
  dashboardProviders:
    dashboardproviders.yaml:
      apiVersion: 1
      providers:
        - name: default
          folder: Ecommerce
          type: file
          options:
            path: /var/lib/grafana/dashboards/default
  dashboardsConfigMaps:
    default: grafana-dashboards

nodeExporter:
  enabled: true

kubeStateMetrics:
  enabled: true
EOF

  helm upgrade --install kube-prometheus-stack \
    prometheus-community/kube-prometheus-stack \
    --namespace "$MONITORING_NS" \
    --values /tmp/prometheus-values.yaml \
    --wait --timeout 10m

  log "kube-prometheus-stack deployed"
}

# ── Loki ──────────────────────────────────────────────────────────────────────
deploy_loki() {
  section "Deploying Loki"

  cat > /tmp/loki-values.yaml << EOF
loki:
  auth_enabled: false
  storage:
    type: s3
    s3:
      region: ${AWS_REGION}
      bucketNames:
        chunks: ecommerce-production-logs
        ruler:  ecommerce-production-logs
        admin:  ecommerce-production-logs
  limits_config:
    retention_period: 720h
    ingestion_rate_mb: 16
    ingestion_burst_size_mb: 32

promtail:
  enabled: true
  config:
    clients:
      - url: http://loki:3100/loki/api/v1/push
    scrape_configs:
      - job_name: kubernetes-pods
        kubernetes_sd_configs:
          - role: pod
        pipeline_stages:
          - json:
              expressions:
                level: level
                traceId: traceId
                message: message
          - labels:
              level:
              traceId:
EOF

  helm upgrade --install loki grafana/loki-stack \
    --namespace "$MONITORING_NS" \
    --values /tmp/loki-values.yaml \
    --wait --timeout 10m

  log "Loki deployed"
}

# ── Tempo (distributed tracing) ───────────────────────────────────────────────
deploy_tempo() {
  section "Deploying Tempo"

  helm upgrade --install tempo grafana/tempo \
    --namespace "$MONITORING_NS" \
    --set tempo.storage.trace.backend=s3 \
    --set "tempo.storage.trace.s3.bucket=ecommerce-production-traces" \
    --set "tempo.storage.trace.s3.region=${AWS_REGION}" \
    --wait --timeout 5m

  log "Tempo deployed"
}

# ── Dashboard ConfigMap ────────────────────────────────────────────────────────
deploy_dashboards() {
  section "Deploying Grafana dashboards"

  kubectl create configmap grafana-dashboards \
    --namespace "$MONITORING_NS" \
    --from-file=monitoring/grafana/dashboards/ \
    --dry-run=client -o yaml | kubectl apply -f -

  log "Dashboards deployed"
}

# ── Status ────────────────────────────────────────────────────────────────────
show_status() {
  section "Monitoring stack status"
  kubectl get pods -n "$MONITORING_NS"
  echo ""
  log "Grafana: https://metrics.ecommerce.com (admin / \$GRAFANA_ADMIN_PASSWORD)"
  log "Prometheus: kubectl port-forward svc/kube-prometheus-stack-prometheus 9090:9090 -n monitoring"
  log "Alertmanager: kubectl port-forward svc/kube-prometheus-stack-alertmanager 9093:9093 -n monitoring"
}

# ── Main ──────────────────────────────────────────────────────────────────────
setup
deploy_prometheus_stack
deploy_loki
deploy_tempo
deploy_dashboards
show_status

log "Monitoring stack deployment complete"
