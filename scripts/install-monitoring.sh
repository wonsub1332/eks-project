#!/usr/bin/env bash

set -Eeuo pipefail

# ==============================================================================
# PetClinic EKS 3-Tier Project
# Day 5 - Monitoring Stack Installer
#
# Components:
#   - Prometheus
#   - Grafana
#   - Alertmanager
#   - kube-state-metrics
#   - prometheus-node-exporter
#
# Chart:
#   prometheus-community/kube-prometheus-stack
#
# Verified Chart Version:
#   88.1.5
# ==============================================================================

PROJECT_DIR="${HOME}/petclinic-eks-3tier"
VALUES_FILE="${PROJECT_DIR}/manifests/monitoring/monitoring-values.yaml"
DASHBOARD_FILE="${PROJECT_DIR}/manifests/monitoring/petclinic-dashboard.yaml"

RELEASE_NAME="monitoring"
NAMESPACE="monitoring"
CHART_NAME="prometheus-community/kube-prometheus-stack"
CHART_VERSION="88.1.5"

if [[ -t 1 ]]; then
  RESET='\033[0m'
  BOLD='\033[1m'
  BLUE='\033[1;34m'
  CYAN='\033[1;36m'
  GREEN='\033[1;32m'
  YELLOW='\033[1;33m'
  RED='\033[1;31m'
else
  RESET=''
  BOLD=''
  BLUE=''
  CYAN=''
  GREEN=''
  YELLOW=''
  RED=''
fi

section() {
  echo
  echo -e "${BLUE}================================================================${RESET}"
  echo -e "${BOLD}${CYAN}  $1${RESET}"
  echo -e "${BLUE}================================================================${RESET}"
}

success() {
  echo -e "${GREEN}[OK] $1${RESET}"
}

warning() {
  echo -e "${YELLOW}[NOTICE] $1${RESET}"
}

fail() {
  echo -e "${RED}[FAIL] $1${RESET}"
  exit 1
}

require_command() {
  local command_name="$1"

  if ! command -v "${command_name}" >/dev/null 2>&1; then
    fail "${command_name} 명령을 찾을 수 없습니다."
  fi
}

main() {
  section "1. Prerequisite Check"

  require_command kubectl
  require_command helm

  [[ -d "${PROJECT_DIR}" ]] \
    || fail "프로젝트 디렉터리가 존재하지 않습니다: ${PROJECT_DIR}"

  [[ -f "${VALUES_FILE}" ]] \
    || fail "Helm Values 파일이 없습니다: ${VALUES_FILE}"

  [[ -f "${DASHBOARD_FILE}" ]] \
    || fail "Grafana Dashboard 파일이 없습니다: ${DASHBOARD_FILE}"

  cd "${PROJECT_DIR}"

  echo "Project directory : ${PROJECT_DIR}"
  echo "Release name      : ${RELEASE_NAME}"
  echo "Namespace         : ${NAMESPACE}"
  echo "Chart             : ${CHART_NAME}"
  echo "Chart version     : ${CHART_VERSION}"

  echo
  echo "Current context:"
  kubectl config current-context

  kubectl cluster-info >/dev/null
  success "Kubernetes Cluster 연결 확인"

  section "2. Helm Repository"

  if helm repo list 2>/dev/null \
    | awk '{print $1}' \
    | grep -qx "prometheus-community"; then
    warning "prometheus-community Helm Repository가 이미 등록되어 있습니다."
  else
    helm repo add prometheus-community \
      https://prometheus-community.github.io/helm-charts

    success "prometheus-community Repository 등록"
  fi

  helm repo update
  success "Helm Repository 갱신"

  section "3. Helm Template Validation"

  helm template "${RELEASE_NAME}" \
    "${CHART_NAME}" \
    --version "${CHART_VERSION}" \
    --namespace "${NAMESPACE}" \
    -f "${VALUES_FILE}" \
    > /tmp/day5-monitoring-rendered.yaml

  success "Helm Chart 렌더링 성공"

  echo
  echo "Rendered resource kinds:"

  grep '^kind:' /tmp/day5-monitoring-rendered.yaml \
    | sort \
    | uniq -c \
    | sort -nr

  section "4. Install kube-prometheus-stack"

  helm upgrade --install "${RELEASE_NAME}" \
    "${CHART_NAME}" \
    --version "${CHART_VERSION}" \
    --namespace "${NAMESPACE}" \
    --create-namespace \
    -f "${VALUES_FILE}" \
    --wait \
    --timeout 10m

  success "kube-prometheus-stack 설치 완료"

  section "5. Apply PetClinic Dashboard"

  kubectl apply \
    -f "${DASHBOARD_FILE}"

  success "PetClinic Grafana Dashboard 적용 완료"

  section "6. Monitoring Pod Status"

  kubectl get pods \
    -n "${NAMESPACE}" \
    -o wide

  section "7. Monitoring Workloads"

  kubectl get deployment,statefulset,daemonset \
    -n "${NAMESPACE}"

  section "8. Monitoring Services"

  kubectl get service \
    -n "${NAMESPACE}"

  section "9. Persistent Volume Check"

  if kubectl get pvc \
    -n "${NAMESPACE}" \
    --no-headers 2>/dev/null \
    | grep -q .; then

    warning "Monitoring Namespace에 PVC가 존재합니다."

    kubectl get pvc \
      -n "${NAMESPACE}"
  else
    success "Monitoring PVC 없음: 임시 저장소 구성 정상"
  fi

  section "10. Helm Release"

  helm list \
    -n "${NAMESPACE}"

  section "Installation Completed"

  echo "Grafana port-forward:"
  echo
  echo "  kubectl port-forward \\"
  echo "    -n monitoring \\"
  echo "    svc/monitoring-grafana \\"
  echo "    3000:80"
  echo
  echo "Prometheus port-forward:"
  echo
  echo "  kubectl port-forward \\"
  echo "    -n monitoring \\"
  echo "    svc/monitoring-kube-prometheus-prometheus \\"
  echo "    9090:9090"
  echo
  echo "Alertmanager port-forward:"
  echo
  echo "  kubectl port-forward \\"
  echo "    -n monitoring \\"
  echo "    svc/monitoring-kube-prometheus-alertmanager \\"
  echo "    9093:9093"
  echo
  echo "Capture:"
  echo "  day5-02-monitoring-install.png"
  echo "  day5-03-prometheus-stack-pods.png"
}

main "$@"

