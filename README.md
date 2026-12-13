# Kube-OVN na Kind - pliki z demo

**Kube-OVN** (CNCF Sandbox) to wtyczka sieciowa (CNI) dla Kubernetesa oparta na **OVN / Open vSwitch**. Zamienia płaską sieć podów w pełny SDN: podsieci, routery, ACL, QoS, VPC - wszystko jako zasoby Kubernetesa w YAML-u.

- Repo: https://github.com/kubeovn/kube-ovn
- Dokumentacja: https://kubeovn.github.io/docs/
- CNCF Landscape: Runtime → Cloud Native Network → Kube-OVN

## Pliki

| Plik | Co robi |
|---|---|
| `kind-config.yaml` | klaster: control-plane + worker, **bez domyślnego CNI** (Kube-OVN go zastępuje) |
| `values.yaml` | ustawienia chartu Helm (jedna zmiana - patrz komentarz w pliku) |
| `00-klient.yaml` | pod testowy w domyślnej sieci `10.16.0.0/16` |
| `01a-subnet.yaml` | namespace `firma` + **prywatna podsieć** `10.66.0.0/24` |
| `01b-aplikacja.yaml` | pod w podsieci `firma` |
| `01c-subnet-allow.yaml` | otwiera podsieć `firma` dla domyślnej sieci (`allowSubnets`) |
| `02-static-ip.yaml` | pod ze **stałym IP** `10.66.0.100` (+ serwer iperf3) |
| `03a-qos.yaml` | klient iperf3 bez limitu |
| `03b-qos-limit.yaml` | ten sam pod z **limitem pasma 20 Mbit/s** |
| `04a-vpc.yaml` | **dwa VPC** z tym samym CIDR `10.0.1.0/24` |
| `04b-vpc-pods.yaml` | po jednym podzie w każdym VPC |
| `setup.sh` | automatyczne postawienie klastra, Kube-OVN i pre-load `netshoot` |
| `demo.sh` | interaktywne demo scen `0–4` krok po kroku (na Enter) |
| `cleanup.sh` | czyszczenie zasobów demo (`--cluster` usuwa cały klaster) |

Szybki start ze skryptami: `./setup.sh` → `./demo.sh` → `./cleanup.sh`.

## Instalacja

Wymagania: Docker (min. **4 GB RAM** dla Dockera), [`kind`](https://kind.sigs.k8s.io/), `kubectl`, `helm`. Wszystkie manifesty znajdują się w katalogu `Manifests/`.

```bash
cd Manifests
kind create cluster --config kind-config.yaml
helm install kube-ovn oci://ghcr.io/kubeovn/charts/kube-ovn-v2 --version v1.17.3 -n kube-system -f values.yaml
kubectl -n kube-system wait --for=condition=Ready pod --all --timeout=600s
```

Do `helm install` węzły są `NotReady` - to normalne, nie ma jeszcze sieci.

**Linux / WSL2:** Docker Desktop (macOS/Windows) ma moduł `openvswitch` wbudowany w jądro. Na zwykłym Linuksie i WSL2 najpierw `sudo modprobe openvswitch` (albo usuń ustawienie z `values.yaml`, wtedy Kube-OVN załaduje moduł sam). Działa też na Linuksie/WSL2 x86_64 po `sudo modprobe openvswitch`.

**CLI `kubectl ko`** - pobierz `kubectl-ko-<os>-<arch>.tar.gz` z [release v1.17.3](https://github.com/kubeovn/kube-ovn/releases/tag/v1.17.3), rozpakuj i wrzuć do katalogu w `PATH`. Sprawdzenie: `kubectl ko version`.

## Demo krok po kroku

Pliki stosujemy po kolei. Pliki `a` (sieć) i `b` (pody) są osobno, bo pod w świeżo utworzonym namespace bywa odrzucony (`serviceaccount "default" not found`) - wystarczy chwilę odczekać i powtórzyć.

### 0. Co jest w klastrze

```bash
kubectl -n kube-system get deploy,ds
kubectl get subnet
kubectl get vpc
```

- `ovn-central` - baza topologii sieci ("mózg"), `ovs-ovn` - Open vSwitch na każdym węźle, `kube-ovn-controller` - tłumaczy obiekty K8s na OVN, `kube-ovn-cni` - podpina pody.
- Domyślnie są podsieci `ovn-default` (`10.16.0.0/16`, pody) i `join` (`100.64.0.0/16`, węzły ↔ pody) w VPC `ovn-cluster`.

### 1. Prywatna podsieć + śledzenie pakietu

```bash
kubectl apply -f 00-klient.yaml -f 01a-subnet.yaml
kubectl apply -f 01b-aplikacja.yaml
kubectl get pod -A -o wide | grep -E 'klient|aplikacja'
```
`klient` ma IP `10.16.x.x`, `aplikacja` - `10.66.0.2` (z nowej podsieci).

```bash
kubectl exec klient -- ping -c 2 -W 1 10.66.0.2
```
**100% packet loss** - podsieć `firma` jest prywatna. Dlaczego? Pytamy OVN:

```bash
kubectl ko trace -n default pod/klient --target 10.66.0.2 --engine ovn | grep -E '^(ingress|egress)\(|verdict='
```
Widać drogę pakietu: przełącznik `ovn-default` → router `ovn-cluster` → przełącznik `firma` → **ACL `firma`, `verdict=drop`**.

```bash
kubectl apply -f 01c-subnet-allow.yaml
kubectl exec klient -- ping -c 2 -W 1 10.66.0.2
```
Teraz **0% packet loss**.

### 2. Stały adres IP

```bash
kubectl apply -f 02-static-ip.yaml -f 03a-qos.yaml
kubectl -n firma get pod serwer -o wide
kubectl -n firma delete pod serwer
kubectl apply -f 02-static-ip.yaml
kubectl -n firma get pod serwer -o wide
```
Za każdym razem `10.66.0.100` - adnotacja `ovn.kubernetes.io/ip_address` (oraz stały adres MAC przez `ovn.kubernetes.io/mac_address`). W zwykłym Kubernetesie IP poda jest losowe.

### 3. QoS - limit pasma na żywo

```bash
kubectl -n firma exec iperf-klient -- iperf3 -c 10.66.0.100 -t 3
kubectl apply -f 03b-qos-limit.yaml
kubectl -n firma exec iperf-klient -- iperf3 -c 10.66.0.100 -t 3
```
Z kilkudziesięciu **Gbit/s** do ok. **20 Mbit/s** - bez restartu poda (zmieniły się tylko adnotacje). Wynik może być trochę powyżej 20 przy krótkim teście.

### 4. VPC - dwie sieci, ten sam CIDR

```bash
kubectl apply -f 04a-vpc.yaml
kubectl apply -f 04b-vpc-pods.yaml
kubectl get vpc
kubectl get pod -n klient-a -o wide
kubectl get pod -n klient-b -o wide
```
Oba pody mają **ten sam IP `10.0.1.2`** - są w osobnych VPC (jak dwa VRF-y / dwa projekty w chmurze).

```bash
kubectl -n klient-a exec app -- ping -c 2 -W 1 <IP poda klient>
kubectl ko exec nbctl -- ls-list
kubectl ko exec nbctl -- lr-list
kubectl get ip
```
Brak łączności z resztą klastra. `ls-list` - każda podsieć to logiczny przełącznik w bazie OVN, `lr-list` pokazuje osobne routery dla każdego VPC, a `kubectl get ip` wyświetla tabelę IPAM.

## Sprzątanie

```bash
kubectl delete pod klient
kubectl delete ns firma klient-a klient-b
kubectl delete subnet firma siec-a siec-b
kubectl delete vpc vpc-a vpc-b
```
Cały klaster: `kind delete cluster --name kube-ovn`

## Gdzie się tego używa i z czym się łączy

- **Telco / CNF** - funkcje sieciowe (router, firewall, elementy 5G core) jako pody; stałe IP, QoS, wiele interfejsów.
- **Chmury prywatne / multi-tenant** - VPC per klient, nakładające się adresacje.
- **VM w Kubernetesie** - z **KubeVirt** (IP dla VM, live migration).
- **Multus** - wiele interfejsów w jednym podzie.
- **Cilium** - chaining: Kube-OVN robi L2/L3, Cilium polityki eBPF i obserwowalność (Hubble).
- **MetalLB**, **Submariner** / OVN-IC (multi-cluster), **Prometheus + Grafana** (gotowe metryki).

Przetestowane: Kube-OVN v1.17.3, Kubernetes v1.37.0, kind v0.33.0, Docker Desktop na macOS arm64 oraz Linux/WSL2 x86_64.
