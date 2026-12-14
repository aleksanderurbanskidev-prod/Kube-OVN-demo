#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFESTS_DIR="${SCRIPT_DIR}/Manifests"
CLUSTER_NAME="kube-ovn"
KUBE_OVN_VERSION="v1.17.3"
PRELOAD=true

usage() {
  cat <<EOF
Użycie: $(basename "$0") [--no-preload] [-h|--help]

Stawia klaster kind '${CLUSTER_NAME}', instaluje Kube-OVN ${KUBE_OVN_VERSION}
i (domyślnie) ładuje obraz nicolaka/netshoot:latest do klastra.

Opcje:
  --no-preload   Pomiń pobieranie i ładowanie obrazu nicolaka/netshoot:latest
  -h, --help     Wyświetl tę pomoc
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-preload)
      PRELOAD=false
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Nieznana opcja: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

require_cmd() {
  local cmd="$1"
  local hint="$2"
  if ! command -v "${cmd}" >/dev/null 2>&1; then
    echo "Błąd: brak wymaganego narzędzia '${cmd}'. ${hint}" >&2
    exit 1
  fi
}

require_cmd docker "Zainstaluj Docker / Docker Desktop."
require_cmd kind "Zainstaluj kind: https://kind.sigs.k8s.io/"
require_cmd kubectl "Zainstaluj kubectl: https://kubernetes.io/docs/tasks/tools/"
require_cmd helm "Zainstaluj Helm 3: https://helm.sh/docs/intro/install/"

if ! command -v kubectl-ko >/dev/null 2>&1; then
  echo "Uwaga: brak pluginu 'kubectl-ko' w PATH (potrzebny w Scenie 1 i Scenie 4)." >&2
  echo "Pobierz go z: https://github.com/kubeovn/kube-ovn/releases/tag/${KUBE_OVN_VERSION}" >&2
fi

if ! docker info >/dev/null 2>&1; then
  echo "Błąd: demon Dockera nie odpowiada." >&2
  if grep -qi microsoft /proc/version 2>/dev/null; then
    echo "W WSL2 uruchom najpierw: sudo service docker start (lub włącz Docker Desktop)." >&2
  else
    echo "Uruchom Docker Desktop lub usługę dockerd przed ponowną próbą." >&2
  fi
  exit 1
fi

if [[ "$(uname -s)" == "Linux" ]]; then
  if [[ ! -d /sys/module/openvswitch ]] && ! grep -qw openvswitch /proc/modules 2>/dev/null; then
    echo "Błąd: moduł jądra 'openvswitch' nie jest załadowany." >&2
    echo "Uruchom najpierw: sudo modprobe openvswitch" >&2
    exit 1
  fi
fi

if kind get clusters 2>/dev/null | grep -qx "${CLUSTER_NAME}"; then
  echo "==> Klaster kind '${CLUSTER_NAME}' już istnieje — pomijam tworzenie."
  kubectl config use-context "kind-${CLUSTER_NAME}" >/dev/null
else
  echo "==> Tworzenie klastra kind '${CLUSTER_NAME}'..."
  kind create cluster --config "${MANIFESTS_DIR}/kind-config.yaml"
fi

if helm status kube-ovn -n kube-system >/dev/null 2>&1; then
  echo "==> Release Helm 'kube-ovn' jest już zainstalowany — pomijam instalację."
else
  echo "==> Instalacja Kube-OVN ${KUBE_OVN_VERSION} przez Helm..."
  helm install kube-ovn oci://ghcr.io/kubeovn/charts/kube-ovn-v2 \
    --version "${KUBE_OVN_VERSION}" \
    -n kube-system \
    -f "${MANIFESTS_DIR}/values.yaml"
fi

echo "==> Oczekiwanie na gotowość podów w kube-system..."
kubectl -n kube-system wait --for=condition=Ready pod --all --timeout=600s

if [[ "${PRELOAD}" == "true" ]]; then
  echo "==> Przygotowanie obrazu nicolaka/netshoot:latest na węzłach klastra..."
  for node in $(kind get nodes --name "${CLUSTER_NAME}"); do
    if docker exec "${node}" crictl inspecti docker.io/nicolaka/netshoot:latest >/dev/null 2>&1; then
      echo "    ${node}: obraz już obecny"
    else
      echo "    ${node}: pobieranie nicolaka/netshoot:latest..."
      docker exec "${node}" crictl pull docker.io/nicolaka/netshoot:latest
    fi
  done
fi

echo ""
echo "Gotowe! Klaster '${CLUSTER_NAME}' z Kube-OVN działa."
echo "Możesz uruchomić prezentację komendą: ./demo.sh"
