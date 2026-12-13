#!/usr/bin/env bash
set -euo pipefail

CLUSTER_NAME="kube-ovn"
DELETE_CLUSTER=false

usage() {
  cat <<EOF
Użycie: $(basename "$0") [--cluster|--all] [-h|--help]

Domyślnie usuwa wyłącznie obiekty utworzone podczas demo (Sceny 1-4),
zostawiając gotowy klaster kind '${CLUSTER_NAME}' do kolejnej próby.

Opcje:
  --cluster, --all   Usuwa cały klaster kind '${CLUSTER_NAME}'
  -h, --help         Wyświetl tę pomoc
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --cluster|--all)
      DELETE_CLUSTER=true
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

if [[ "${DELETE_CLUSTER}" == "true" ]]; then
  echo "==> Usuwanie całego klastra kind '${CLUSTER_NAME}'..."
  kind delete cluster --name "${CLUSTER_NAME}"
  exit 0
fi

echo "==> Usuwanie podów i namespace'ów demo..."
kubectl delete pod klient -n default --ignore-not-found --wait=true
kubectl delete ns firma klient-a klient-b --ignore-not-found --wait=true

echo "==> Usuwanie podsieci i VPC..."
kubectl delete subnet firma siec-a siec-b --ignore-not-found
kubectl delete vpc vpc-a vpc-b --ignore-not-found

echo "Posprzątano. Klaster '${CLUSTER_NAME}' jest czysty i gotowy na kolejne ./demo.sh."
