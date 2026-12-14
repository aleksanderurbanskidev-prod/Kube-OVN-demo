#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFESTS_DIR="${SCRIPT_DIR}/Manifests"
PAUSE=true
SCENES=()

if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_DIM=$'\033[2m'
  C_CYAN=$'\033[1;36m'
  C_GREEN=$'\033[1;32m'
  C_YELLOW=$'\033[1;33m'
else
  C_RESET=""
  C_BOLD=""
  C_DIM=""
  C_CYAN=""
  C_GREEN=""
  C_YELLOW=""
fi

usage() {
  cat <<EOF
Użycie: $(basename "$0") [--no-pause] [SCENA...]

Interaktywny skrypt prezentacyjny do Kube-OVN (krok po kroku na Enter).
Przed każdym poleceniem wypisuje dokładną komendę, żeby na rzutniku
było widać użycie kubectl / kubectl ko.

Sceny:
  0   Co jest w klastrze (deploy, ds, subnet, vpc)
  1   Prywatna podsieć + śledzenie pakietu (kubectl ko trace)
  2   Stały adres IP i MAC
  3   QoS - limit pasma na żywo bez restartu poda
  4   VPC - dwie sieci z tym samym CIDR (10.0.1.0/24)

Opcje:
  --no-pause   Nie czekaj na Enter między krokami (do szybkiego testu)
  -h, --help   Wyświetl tę pomoc

Przykłady:
  ./demo.sh             # pełne demo (sceny 0-4) z pauzami na Enter
  ./demo.sh 1 4         # tylko scena 1 i scena 4
  ./demo.sh --no-pause  # test automatyczny bez pauz
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --no-pause)
      PAUSE=false
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    0|1|2|3|4)
      SCENES+=("$1")
      shift
      ;;
    *)
      echo "Nieznany argument lub numer sceny: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ ${#SCENES[@]} -eq 0 ]]; then
  SCENES=(0 1 2 3 4)
fi

banner() {
  echo ""
  echo "${C_CYAN}====================================================================${C_RESET}"
  echo "${C_CYAN}  $1${C_RESET}"
  echo "${C_CYAN}====================================================================${C_RESET}"
}

note() {
  echo "${C_YELLOW}# $1${C_RESET}"
}

pause() {
  if [[ "${PAUSE}" == "true" ]]; then
    echo ""
    printf "%s" "${C_DIM}[Enter = dalej, Ctrl+C = wyjdź]${C_RESET}"
    read -r _
  fi
}

show_yaml() {
  local file="$1"
  echo ""
  echo "${C_GREEN}\$ cat ${file}${C_RESET}"
  if command -v bat >/dev/null 2>&1; then
    bat --style=plain --paging=never "${file}"
  else
    cat "${file}"
  fi
}

run() {
  echo ""
  echo "${C_GREEN}\$ $*${C_RESET}"
  "$@"
}

run_shell() {
  local cmd="$1"
  echo ""
  echo "${C_GREEN}\$ ${cmd}${C_RESET}"
  bash -c "${cmd}"
}

run_shell_allow_fail() {
  local cmd="$1"
  echo ""
  echo "${C_GREEN}\$ ${cmd}${C_RESET}"
  set +e
  bash -c "${cmd}"
  local rc=$?
  set -e
  if [[ ${rc} -ne 0 ]]; then
    echo "${C_DIM}(zakończono kodem ${rc} — oczekiwane w tym kroku)${C_RESET}"
  fi
}

wait_for_sa() {
  local ns="$1"
  local i
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    if kubectl -n "${ns}" get sa default >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  echo "Błąd: ServiceAccount 'default' w namespace '${ns}' nie pojawił się na czas." >&2
  return 1
}

if ! kubectl cluster-info >/dev/null 2>&1; then
  echo "Błąd: brak połączenia z klastrem Kubernetes." >&2
  echo "Uruchom najpierw: ./setup.sh" >&2
  exit 1
fi

cd "${MANIFESTS_DIR}"

scene_0() {
  banner "Scena 0: Co jest w klastrze (komponenty OVN + domyślne sieci)"
  note "Control plane (ovn-central, kube-ovn-controller) i data plane na węzłach (ovs-ovn, kube-ovn-cni)"
  run kubectl -n kube-system get deploy,ds
  run kubectl get subnet
  run kubectl get vpc
}

scene_1() {
  banner "Scena 1: Prywatna podsieć + śledzenie pakietu (kubectl ko trace)"
  note "Podsieć 'firma' (10.66.0.0/24) ma private: true -> odizolowana jak VLAN + firewall"
  show_yaml "01a-subnet.yaml"
  pause

  run kubectl apply -f 00-klient.yaml -f 01a-subnet.yaml
  wait_for_sa "firma"
  run kubectl apply -f 01b-aplikacja.yaml

  kubectl wait --for=condition=Ready pod/klient -n default --timeout=120s >/dev/null
  kubectl wait --for=condition=Ready pod/aplikacja -n firma --timeout=120s >/dev/null
  run_shell 'kubectl get pod -A -o wide | grep -E "NAMESPACE|klient|aplikacja"'
  pause

  note "Test połączenia z domyślnej sieci (10.16.x.x) do prywatnej podsieci (10.66.0.2)"
  run_shell_allow_fail 'kubectl exec klient -- ping -c 2 -W 1 10.66.0.2'
  pause

  note "Zamiast zgadywać — pytamy OVN, gdzie i dlaczego pakiet został zrzucony"
  run_shell 'kubectl ko trace -n default pod/klient --target 10.66.0.2 --engine ovn | grep -E "^(ingress|egress)\(|verdict="'
  pause

  note "Otwieramy podsieć 'firma' dla domyślnej sieci 10.16.0.0/16 (allowSubnets)"
  show_yaml "01c-subnet-allow.yaml"
  run kubectl apply -f 01c-subnet-allow.yaml
  sleep 1
  run kubectl exec klient -- ping -c 2 -W 1 10.66.0.2
}

scene_2() {
  banner "Scena 2: Stały adres IP i MAC (przeżywa usunięcie poda)"
  note "Adnotacje ovn.kubernetes.io/ip_address oraz mac_address"
  show_yaml "02-static-ip.yaml"
  pause

  run kubectl apply -f 02-static-ip.yaml -f 03a-qos.yaml
  kubectl -n firma wait --for=condition=Ready pod/serwer pod/iperf-klient --timeout=120s >/dev/null
  run kubectl -n firma get pod serwer -o wide
  pause

  note "Usuwamy poda 'serwer' i tworzymy go ponownie — wraca dokładnie na 10.66.0.100"
  run kubectl -n firma delete pod serwer
  run kubectl apply -f 02-static-ip.yaml
  kubectl -n firma wait --for=condition=Ready pod/serwer --timeout=120s >/dev/null
  run kubectl -n firma get pod serwer -o wide
}

scene_3() {
  banner "Scena 3: QoS — limit pasma na żywo bez restartu poda"
  note "Pomiar przepustowości iperf3 przed nałożeniem limitu"
  run kubectl -n firma exec iperf-klient -- iperf3 -c 10.66.0.100 -t 3
  pause

  note "Zmieniamy tylko adnotacje poda (egress_rate: 20 Mbit/s) — pod nie jest restartowany"
  show_yaml "03b-qos-limit.yaml"
  run kubectl apply -f 03b-qos-limit.yaml
  sleep 2
  run kubectl -n firma exec iperf-klient -- iperf3 -c 10.66.0.100 -t 3
}

scene_4() {
  banner "Scena 4: VPC — dwie sieci z tym samym CIDR (10.0.1.0/24)"
  note "Dwa osobne VPC (jak dwa VRF-y / dwa projekty w chmurze) z nakładającą się adresacją"
  show_yaml "04a-vpc.yaml"
  pause

  run kubectl apply -f 04a-vpc.yaml
  wait_for_sa "klient-a"
  wait_for_sa "klient-b"
  run kubectl apply -f 04b-vpc-pods.yaml

  kubectl -n klient-a wait --for=condition=Ready pod/app --timeout=120s >/dev/null
  kubectl -n klient-b wait --for=condition=Ready pod/app --timeout=120s >/dev/null

  run kubectl get vpc
  run kubectl get pod -n klient-a -o wide
  run kubectl get pod -n klient-b -o wide
  pause

  local klient_ip
  klient_ip="$(kubectl get pod klient -n default -o jsonpath='{.status.podIP}' 2>/dev/null || true)"
  if [[ -z "${klient_ip}" ]]; then
    klient_ip="10.16.0.1"
  fi

  note "Oba pody mają IP 10.0.1.2, ale nie widzą reszty klastra"
  run_shell_allow_fail "kubectl -n klient-a exec app -- ping -c 2 -W 1 ${klient_ip}"
  pause

  note "Podgląd bazy OVN Northbound (switche i routery) oraz natywnego IPAM-u Kube-OVN"
  run kubectl ko exec nbctl -- ls-list
  run kubectl ko exec nbctl -- lr-list
  run kubectl get ip
}

for scene in "${SCENES[@]}"; do
  "scene_${scene}"
  if [[ "${scene}" != "${SCENES[${#SCENES[@]}-1]}" ]]; then
    pause
  fi
done

echo ""
echo "${C_BOLD}Demo zakończone.${C_RESET} Aby wyczyścić zasoby przed kolejną próbą, uruchom: ./cleanup.sh"
