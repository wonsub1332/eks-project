# 프로젝트 작업 일지 - Day 5

## 1. 날짜

2026-08-06

---

## 2. 오늘의 목표

- Day 5 시작 전 EKS Cluster, PetClinic Workload, HPA, Ingress, PVC, NetworkPolicy 상태 점검
- Helm을 사용해 `kube-prometheus-stack` 설치
- Prometheus, Grafana, Alertmanager, kube-state-metrics, Node Exporter 구성
- 실습 환경에 맞춰 Prometheus Metric 보존 기간을 12시간으로 설정
- Prometheus, Grafana, Alertmanager를 비영속 임시 저장소로 구성
- PetClinic 전용 Grafana Dashboard 작성 및 자동 등록
- Prometheus와 Grafana에서 Cluster, Node, Pod, HPA Metric 확인
- 부하 테스트를 통해 PetClinic HPA Scale-out을 `2 → 4 → 6`으로 시각화
- 부하 제거 후 HPA Scale-in을 `6 → 5 → 4 → 3 → 2`로 시각화
- PetClinic Pod 삭제를 통한 Deployment Self Healing 재검증
- PrometheusRule을 이용해 Alert의 `Pending → Firing` 상태 전환 확인
- Prometheus에서 발생한 Alert가 Alertmanager로 전달되는지 검증
- Day 5 관측성 실습 결과와 캡처 자료 정리

---

## 3. 수행한 작업

### 3.1 Day 5 시작 전 Cluster 상태 점검

Day 5 실습을 시작하기 전에 EKS Cluster와 PetClinic Namespace의 전체 상태를 점검했다.

점검용 Shell Script를 작성해 다음 항목을 한 번에 확인했다.

```text
Kubernetes Context
Worker Node
PetClinic Pod
HPA
Ingress
PVC
NetworkPolicy
Node / Pod Metric
Service / Endpoint
외부 HTTPS 응답
```

주요 확인 명령:

```bash
kubectl get nodes
kubectl get pods -n petclinic -o wide
kubectl get hpa -n petclinic
kubectl get ingress -n petclinic
kubectl get pvc -n petclinic
kubectl get networkpolicy -n petclinic
kubectl top nodes
kubectl top pods -n petclinic
curl -I https://www.godgpt.cloud
```

확인 결과:

```text
Worker Node 3대 모두 Ready
Nginx Pod 2개 Running
PetClinic Pod 2개 Running
MySQL Pod 1개 Running
모든 Pod Restart 0
HPA min 2 / max 6 / 현재 2
MySQL PVC Bound
NetworkPolicy 7개 적용
HTTPS 응답 200
```

Day 5 관측성 구성 전 기준 상태가 정상임을 확인했다.

---

### 3.2 Endpoint API 사용 중단 예정 경고 확인

Service와 Endpoint를 확인하는 과정에서 다음 경고가 출력되었다.

```text
Warning: v1 Endpoints is deprecated in v1.33+;
use discovery.k8s.io/v1 EndpointSlice
```

이는 장애가 아니라 Kubernetes 1.33 이상에서 기존 `v1 Endpoints` API가 사용 중단 예정임을 알리는 경고였다.

향후에는 다음 명령을 사용하는 것이 적절함을 확인했다.

```bash
kubectl get endpointslice \
  -n petclinic \
  -o wide
```

현재 Service와 Pod 간 연결에는 문제가 없었다.

---

### 3.3 Monitoring 설치 전 조건 확인

`kube-prometheus-stack`을 설치하기 전에 Helm, 기존 Monitoring 구성, Node Capacity, StorageClass를 점검했다.

확인 명령:

```bash
helm version --short
helm list --all-namespaces
kubectl get namespace monitoring
kubectl get pods --all-namespaces \
  | grep -Ei 'prometheus|grafana|alertmanager|node-exporter|kube-state-metrics'
kubectl get nodes \
  -o custom-columns='NAME:.metadata.name,CPU:.status.capacity.cpu,MEMORY:.status.capacity.memory,MAX-PODS:.status.capacity.pods,AZ:.metadata.labels.topology\.kubernetes\.io/zone'
kubectl describe nodes \
  | sed -n '/Allocated resources:/,/Events:/p'
kubectl get storageclass
kubectl get pv
```

확인 결과:

```text
Helm v3.21.3 설치 완료
기존 Monitoring Helm Release 없음
monitoring Namespace 없음
기존 Prometheus / Grafana Pod 없음
Worker Node 3대 모두 t3.medium
각 Node CPU 2 Core
각 Node Memory 약 3.7GiB
gp3 StorageClass 사용 가능
기존 MySQL PV 1개 Bound
```

현재 Node의 실제 CPU와 Memory 사용률은 낮았지만, 일부 Node의 Memory Limit 합계가 90% 이상으로 설정되어 있어 기본값보다 경량화된 Monitoring 설정이 필요하다고 판단했다.

---

### 3.4 kube-prometheus-stack Chart 버전 확인

Prometheus Community Helm Repository를 등록하고 설치 가능한 Chart 버전을 확인했다.

```bash
helm repo add prometheus-community \
  https://prometheus-community.github.io/helm-charts

helm repo update

helm search repo \
  prometheus-community/kube-prometheus-stack \
  --versions \
  | head -10
```

확인된 최신 버전:

```text
Chart Version: 88.1.5
App Version: v0.93.0
```

실습 재현성을 위해 Chart Version을 `88.1.5`로 고정했다.

---

### 3.5 Monitoring 저장 정책 결정

처음에는 Prometheus Metric을 3일간 보존하는 구성을 검토했다.

하지만 이번 Day 5가 마지막 실습이며, 당일 실습 후 Monitoring Stack과 EKS 환경을 정리할 예정이었다.

따라서 다음과 같이 결정했다.

```text
Prometheus Retention: 12시간
Prometheus Storage: 비영속
Grafana Storage: 비영속
Alertmanager Storage: 비영속
추가 PVC: 없음
추가 EBS: 없음
```

Prometheus Pod가 재생성되면 이전 Metric이 소실될 수 있지만, 오늘 실습에서는 Prometheus 자체 장애 주입이 목적이 아니므로 실습 범위에 적합하다고 판단했다.

---

### 3.6 monitoring-values.yaml 작성

다음 파일을 작성했다.

```text
manifests/monitoring/monitoring-values.yaml
```

주요 설정:

```yaml
grafana:
  enabled: true
  defaultDashboardsEnabled: true
  defaultDashboardsTimezone: Asia/Seoul
  persistence:
    enabled: false

prometheus:
  enabled: true
  prometheusSpec:
    replicas: 1
    retention: 12h
    retentionSize: 2GB
    scrapeInterval: 30s
    evaluationInterval: 30s

alertmanager:
  enabled: true
  alertmanagerSpec:
    replicas: 1
```

Amazon EKS Control Plane의 `etcd`, `kube-scheduler`, `kube-controller-manager`는 AWS 관리 영역에 존재해 Worker Node의 Prometheus Pod가 일반적인 방식으로 직접 수집하기 어렵다.

불필요한 Down Target과 Alert를 줄이기 위해 다음 항목을 비활성화했다.

```yaml
kubeEtcd:
  enabled: false

kubeScheduler:
  enabled: false

kubeControllerManager:
  enabled: false
```

Worker Node에서 동작하는 `kube-proxy`는 Monitoring 대상으로 유지했다.

```yaml
kubeProxy:
  enabled: true
```

---

### 3.7 Helm Template 렌더링 검증

실제 설치 전에 Chart와 Values 파일을 렌더링해 YAML 구조와 생성 리소스를 검증했다.

```bash
helm template monitoring \
  prometheus-community/kube-prometheus-stack \
  --version 88.1.5 \
  --namespace monitoring \
  -f manifests/monitoring/monitoring-values.yaml \
  > /tmp/day5-monitoring-rendered.yaml
```

생성 리소스 종류 확인:

```bash
grep '^kind:' /tmp/day5-monitoring-rendered.yaml \
  | sort \
  | uniq -c \
  | sort -nr
```

확인 결과:

```text
PrometheusRule       31개
ConfigMap            29개
ServiceMonitor       10개
Service               8개
ServiceAccount        7개
ClusterRoleBinding    5개
ClusterRole           5개
Deployment            3개
Secret                2개
Job                   2개
Prometheus            1개
DaemonSet             1개
Alertmanager          1개
```

렌더링이 정상 완료되어 실제 설치를 진행할 수 있음을 확인했다.

---

### 3.8 kube-prometheus-stack 설치

다음 명령으로 Monitoring Stack을 설치했다.

```bash
helm upgrade --install monitoring \
  prometheus-community/kube-prometheus-stack \
  --version 88.1.5 \
  --namespace monitoring \
  --create-namespace \
  -f manifests/monitoring/monitoring-values.yaml \
  --wait \
  --timeout 10m
```

설치 후 상태 확인:

```bash
helm list -n monitoring
kubectl get pods -n monitoring -o wide
kubectl get deployment,statefulset,daemonset -n monitoring
kubectl get svc -n monitoring
kubectl get pvc -n monitoring
```

확인된 주요 구성:

```text
Grafana
Prometheus Operator
kube-state-metrics
Prometheus Node Exporter ×3
Prometheus
Alertmanager
```

모든 주요 Pod가 Running 상태였다.

Node Exporter는 DaemonSet으로 Worker Node 3대에 각각 1개씩 배치되었다.

---

### 3.9 Monitoring PVC 미생성 확인

Monitoring Stack에 영속 스토리지를 설정하지 않았으므로 PVC가 없어야 했다.

```bash
kubectl get pvc -n monitoring
```

결과:

```text
No resources found in monitoring namespace.
```

의도한 대로 Prometheus, Grafana, Alertmanager가 임시 저장소를 사용하며 추가 EBS가 생성되지 않았음을 확인했다.

---

### 3.10 Grafana 접속

Grafana Service는 ClusterIP로 구성했으므로 EKS Admin EC2에서 Port Forwarding을 실행했다.

```bash
kubectl port-forward \
  -n monitoring \
  svc/monitoring-grafana \
  3000:80
```

MacBook에서는 SSH Tunnel을 열었다.

```bash
ssh -N \
  -L 3000:127.0.0.1:3000 \
  eks-admin
```

브라우저 접속:

```text
http://localhost:3000
```

Grafana 관리자 비밀번호 확인:

```bash
kubectl get secret \
  -n monitoring \
  monitoring-grafana \
  -o jsonpath='{.data.admin-password}' \
  | base64 -d

echo
```

기본 관리자 계정:

```text
admin
```

Grafana 로그인 후 kube-prometheus-stack에서 제공하는 Kubernetes 기본 Dashboard가 자동 등록되어 있음을 확인했다.

---

### 3.11 PetClinic 전용 Grafana Dashboard 작성

기본 Dashboard 외에 PetClinic 운영 상황을 한 화면에서 확인하기 위한 전용 Dashboard를 작성했다.

파일:

```text
manifests/monitoring/petclinic-dashboard.yaml
```

구성 방식:

```text
ConfigMap
+ grafana_dashboard=1 Label
+ Grafana Dashboard JSON
```

주요 Label:

```yaml
metadata:
  labels:
    grafana_dashboard: "1"
```

Grafana Sidecar가 해당 ConfigMap을 감지해 Dashboard로 자동 등록하도록 구성했다.

Dashboard 이름:

```text
PetClinic EKS Observability
```

---

### 3.12 PetClinic Dashboard 구성 항목

전용 Dashboard에 다음 Panel을 구성했다.

```text
PetClinic Current Replicas
HPA Desired Replicas
PetClinic Ready
MySQL StatefulSet Ready
Running Pods
Restarts in 15m
PetClinic CPU Utilization vs Request
HPA Replica History
PetClinic CPU by Pod
PetClinic Memory by Pod
PetClinic Network Receive
PetClinic Network Transmit
PetClinic Namespace Pod Readiness
```

Dashboard 기본 설정:

```text
Time Range: Last 30 minutes
Refresh: 10 seconds
Namespace: petclinic
Timezone: Asia/Seoul
```

부하 테스트 전 기준 상태:

```text
PetClinic Current Replicas: 2
HPA Desired Replicas: 2
PetClinic Ready: READY
MySQL StatefulSet: READY
Running Pods: 5
Restarts in 15m: 0
```

부하 전 기준선이 정상적으로 표시되는 것을 확인했다.

---

### 3.13 첫 번째 부하 테스트 실패

처음에는 BusyBox Pod에서 `nginx-service`로 HTTP 요청을 반복해 부하를 발생시키려 했다.

```bash
kubectl run load-gen \
  -n petclinic \
  --labels='app.kubernetes.io/name=nginx' \
  --restart=Never \
  --image=busybox:1.36 \
  -- sh -c '
    while true; do
      wget -qO- http://nginx-service/ >/dev/null
    done
  '
```

하지만 HPA는 다음 상태를 유지했다.

```text
cpu: 0%/60%
REPLICAS: 2
```

부하 Pod는 Running 상태였지만 CPU 사용량은 0m에 가까웠다.

```bash
kubectl top pod load-gen -n petclinic
```

결과:

```text
load-gen   0m   1Mi
```

PetClinic Pod CPU도 약 4~5m 수준으로 거의 증가하지 않았다.

---

### 3.14 NetworkPolicy로 인한 부하 경로 차단 확인

부하 Pod에서 `nginx-service`로 직접 요청을 보내 통신 여부를 확인했다.

```bash
kubectl exec -n petclinic load-gen -- \
  wget -S -O /dev/null \
  http://nginx-service/
```

결과:

```text
Connecting to nginx-service ...
```

이후 응답이 오지 않았다.

원인은 `load-gen` Pod에 Nginx Label을 부여하면서 NetworkPolicy가 해당 Pod를 Web Tier로 인식했기 때문이다.

현재 Web Tier Egress 정책은 다음 경로만 허용한다.

```text
Nginx 계층
→ PetClinic TCP 8080
```

반면 요청 경로는 다음과 같았다.

```text
load-gen
→ nginx-service TCP 80
```

Web Tier Pod에서 같은 Web Tier Service로 나가는 TCP 80 Egress는 허용되지 않았기 때문에 요청이 차단되었다.

NetworkPolicy가 의도대로 동작한 결과였다.

---

### 3.15 부하 대상 Service 변경

HPA 검증 목적에 맞춰 부하 대상을 `nginx-service`에서 `was-service:8080`으로 변경했다.

통신 확인:

```bash
kubectl exec -n petclinic load-gen -- \
  wget -S -O /dev/null \
  http://was-service:8080/actuator/health
```

결과:

```text
HTTP/1.1 200
```

최종 부하 경로:

```text
load-gen
→ was-service:8080
→ PetClinic Pod
```

NetworkPolicy에서 허용된 Nginx 계층의 App Tier Egress 경로를 이용하므로 정상 통신했다.

---

### 3.16 강한 병렬 부하 생성

HPA가 최대 Replica까지 확장될 수 있도록 BusyBox 내부에서 다수의 병렬 Worker를 실행했다.

```bash
kubectl run load-gen \
  -n petclinic \
  --labels='app.kubernetes.io/name=nginx' \
  --restart=Never \
  --image=busybox:1.36 \
  -- sh -c '
    i=1

    while [ "$i" -le 100 ]; do
      (
        while true; do
          wget -q -T 5 -O /dev/null \
            "http://was-service:8080/owners?lastName="

          wget -q -T 5 -O /dev/null \
            "http://was-service:8080/vets.html"
        done
      ) &

      i=$((i + 1))
    done

    wait
  '
```

HPA와 Pod 자원 사용량을 실시간으로 관찰했다.

```bash
watch -n 3 '
echo "===== HPA ====="
kubectl get hpa -n petclinic

echo
echo "===== PetClinic CPU ====="
kubectl top pod -n petclinic \
  -l app.kubernetes.io/name=petclinic

echo
echo "===== PetClinic Pods ====="
kubectl get pods -n petclinic \
  -l app.kubernetes.io/name=petclinic
'
```

---

### 3.17 Grafana에서 HPA Scale-out 확인

부하 발생 후 PetClinic CPU 사용률이 목표치인 60%를 초과했다.

Grafana에서 관찰된 흐름:

```text
CPU 약 0%
→ 78%
→ 200% 이상
```

HPA Replica 변화:

```text
2
→ 4
→ 6
```

Grafana의 `HPA Replica History` Panel에서 Current와 Desired Replica가 계단식으로 증가하는 모습을 확인했다.

최대 부하 상태:

```text
Current Replicas: 6
Desired Replicas: 6
HPA Maximum Replicas: 6
```

PetClinic CPU by Pod Panel에서도 새로 생성된 Pod가 CPU 부하를 분산 처리하는 모습을 확인했다.

Running Pod 수는 다음과 같이 증가했다.

```text
5
→ 10
```

대략적인 구성:

```text
MySQL ×1
Nginx ×2
PetClinic ×6
load-gen ×1
```

Prometheus와 Grafana를 통해 HPA Scale-out을 시각적으로 검증했다.

---

### 3.18 부하 종료 및 HPA Scale-in 확인

최대 Replica 6개까지 확장된 것을 확인한 뒤 부하 Pod를 삭제했다.

```bash
kubectl delete pod \
  load-gen load-gen-2 \
  -n petclinic \
  --ignore-not-found
```

부하 종료 후 CPU 사용률이 다시 0%에 가깝게 감소했다.

HPA Scale-in 흐름:

```text
6
→ 5
→ 4
→ 3
→ 2
```

Grafana에서 다음 항목을 확인했다.

```text
CPU 급상승 후 감소
Current Replica 감소
Desired Replica 감소
Running Pod 10 → 5
Pod별 CPU 사용률 감소
```

Day 4에서는 터미널로 HPA 동작을 확인했지만, Day 5에서는 동일한 흐름을 Prometheus Metric과 Grafana 시계열 그래프로 검증했다.

---

### 3.19 Deployment Self Healing 재검증

PetClinic Deployment가 관리하는 Pod 하나를 삭제해 Self Healing을 다시 확인했다.

삭제 대상 Pod 선택:

```bash
POD=$(kubectl get pod -n petclinic \
  -l app.kubernetes.io/name=petclinic \
  -o jsonpath='{.items[0].metadata.name}')

echo "$POD"
```

Pod 상태 관찰:

```bash
watch -n 1 '
kubectl get pods -n petclinic -o wide

echo
kubectl get deployment petclinic -n petclinic
'
```

Pod 삭제:

```bash
kubectl delete pod "$POD" \
  -n petclinic
```

관찰된 흐름:

```text
기존 Pod Terminating
→ 신규 Pod 생성
→ Deployment READY 1/2
→ 신규 Pod Running
→ Deployment READY 2/2
```

Grafana의 Running Pod 수는 거의 변하지 않았다.

이는 Deployment Controller가 새 Pod를 매우 빠르게 생성했고, Prometheus Scrape 주기와 Grafana Refresh 간격 사이에 순간적인 Pod 수 감소가 지나갔기 때문이다.

따라서 Self Healing의 주 증거는 Grafana가 아니라 터미널의 Pod 이름 변화와 Deployment `1/2 → 2/2` 상태로 남겼다.

---

### 3.20 실습용 PrometheusRule 작성

Prometheus에서 Alert 상태를 생성하고 Alertmanager로 전달되는 흐름을 검증하기 위해 실습용 Rule을 작성했다.

파일:

```text
manifests/monitoring/day5-test-alert.yaml
```

주요 설정:

```yaml
apiVersion: monitoring.coreos.com/v1
kind: PrometheusRule

metadata:
  name: day5-test-alert
  namespace: monitoring
  labels:
    release: monitoring

spec:
  groups:
    - name: day5-test-alert.rules
      rules:
        - alert: Day5MonitoringTestAlert
          expr: vector(1)
          for: 1m
```

`vector(1)`은 항상 참이므로 실제 장애를 만들지 않고 Alert Pipeline을 확인할 수 있다.

Alert Label:

```text
severity: warning
project: petclinic
environment: lab
```

---

### 3.21 PrometheusRule 적용 및 Operator 검증

Rule 적용:

```bash
kubectl apply \
  -f manifests/monitoring/day5-test-alert.yaml
```

상태 확인:

```bash
kubectl get prometheusrule \
  day5-test-alert \
  -n monitoring \
  -o yaml
```

확인된 Annotation:

```text
prometheus-operator-validated: "true"
```

Prometheus Operator가 Rule 문법을 검증하고 정상 수용했음을 확인했다.

---

### 3.22 Prometheus와 Alertmanager 동시 접속

Prometheus Port Forwarding:

```bash
kubectl port-forward \
  -n monitoring \
  svc/monitoring-kube-prometheus-prometheus \
  9090:9090
```

Alertmanager Port Forwarding:

```bash
kubectl port-forward \
  -n monitoring \
  svc/monitoring-kube-prometheus-alertmanager \
  9093:9093
```

MacBook에서는 두 포트를 한 번에 SSH Tunnel로 전달했다.

```bash
ssh -N \
  -L 9090:127.0.0.1:9090 \
  -L 9093:127.0.0.1:9093 \
  eks-admin
```

브라우저 접속:

```text
Prometheus:
http://localhost:9090/alerts

Alertmanager:
http://localhost:9093
```

---

### 3.23 Alert Firing과 Alertmanager 전달 확인

Rule 적용 직후 Alert는 Pending 상태가 되고, `for: 1m` 조건을 만족한 뒤 Firing 상태로 전환된다.

확인된 흐름:

```text
PrometheusRule 생성
→ Pending
→ 1분 경과
→ Firing
→ Alertmanager 전달
```

Prometheus Alerts 화면에서 확인:

```text
Day5MonitoringTestAlert
State: FIRING
```

Alertmanager 화면에서 확인:

```text
1 alert
Day5MonitoringTestAlert
severity=warning
project=petclinic
environment=lab
```

Prometheus가 Rule을 평가해 Alert를 발생시키고, Alertmanager가 이를 수신하는 전체 경로를 검증했다.

---

## 4. 트러블슈팅

### 4.1 부하 Pod는 Running이지만 HPA CPU가 0%

#### 문제

`load-gen` Pod는 Running 상태였지만 HPA는 다음 상태를 유지했다.

```text
cpu: 0%/60%
REPLICAS: 2
```

PetClinic CPU도 약 4~5m 수준으로 거의 증가하지 않았다.

#### 원인

`load-gen` Pod에 Nginx Label을 부여하면서 NetworkPolicy가 해당 Pod를 Web Tier로 분류했다.

Web Tier의 Egress는 PetClinic TCP 8080만 허용되어 있었지만, 부하 요청은 `nginx-service:80`으로 향하고 있었다.

```text
허용 경로:
Web Tier → PetClinic TCP 8080

실제 요청:
load-gen → nginx-service TCP 80
```

따라서 NetworkPolicy가 요청을 차단했다.

#### 해결

부하 대상을 다음과 같이 변경했다.

```text
nginx-service:80
→ was-service:8080
```

통신 확인:

```bash
kubectl exec -n petclinic load-gen -- \
  wget -S -O /dev/null \
  http://was-service:8080/actuator/health
```

#### 검증

```text
HTTP/1.1 200
```

이후 PetClinic CPU가 증가하고 HPA가 최대 6개까지 Scale-out 했다.

---

### 4.2 단일 반복 요청으로 부하가 충분하지 않음

#### 문제

단일 BusyBox 반복 요청으로는 PetClinic CPU가 HPA 목표치 60%까지 충분히 증가하지 않았다.

#### 원인

순차적인 `wget` 요청은 요청량이 제한적이며, Spring PetClinic의 CPU를 충분히 사용하지 못했다.

#### 해결

BusyBox 내부에서 100개의 병렬 Worker를 실행했다.

```text
100개 Worker
×
owners / vets 반복 요청
```

#### 검증

Grafana에서 CPU가 200% 이상까지 상승하고 HPA가 다음과 같이 확장되었다.

```text
2 → 4 → 6
```

---

### 4.3 Grafana에서 Self Healing 중 Pod 수 변화가 보이지 않음

#### 문제

PetClinic Pod를 삭제했지만 Grafana의 Running Pods 값이 5에서 감소하지 않았다.

#### 원인

Deployment Controller가 삭제된 Pod를 매우 빠르게 대체했다.

Prometheus의 Scrape Interval은 30초, Grafana Refresh는 10초였기 때문에 순간적인 Pod 수 감소가 Metric 수집 사이에 지나갔다.

#### 해결

Self Healing 검증의 주 관찰 도구를 Grafana에서 터미널로 변경했다.

```bash
watch -n 1 '
kubectl get pods -n petclinic -o wide
echo
kubectl get deployment petclinic -n petclinic
'
```

#### 검증

```text
기존 Pod Terminating
신규 Pod 생성
Deployment READY 1/2
Deployment READY 2/2
```

Pod 이름이 변경되고 Deployment가 원하는 Replica 수를 다시 만족하는 것을 확인했다.

---

### 4.4 Prometheus SSH Tunnel Connection Refused

#### 문제

Prometheus Port Forwarding 후 MacBook 브라우저 접속 시 다음 오류가 반복되었다.

```text
channel 3: open failed:
connect failed:
Connection refused
```

#### 원인

`kubectl port-forward`가 실행된 EKS Admin EC2와 MacBook의 SSH Tunnel이 연결된 EC2가 다르거나, 원격 EC2의 `127.0.0.1:9090`에 Port Forwarding이 열려 있지 않은 상태였다.

Port Forwarding은 실행한 Host의 Loopback Interface에만 열린다.

#### 해결

Prometheus와 Alertmanager의 `kubectl port-forward`를 동일한 EKS Admin EC2에서 실행했다.

MacBook의 SSH Tunnel도 같은 EC2로 연결했다.

```bash
ssh -N \
  -L 9090:127.0.0.1:9090 \
  -L 9093:127.0.0.1:9093 \
  eks-admin
```

#### 검증

Prometheus와 Alertmanager 화면에 동시에 접속할 수 있었다.

---

### 4.5 Prometheus, Alertmanager, Grafana의 역할 혼동

#### 문제

Grafana의 Alert 메뉴와 Prometheus `/alerts`, Alertmanager의 역할이 혼동되었다.

#### 정리

```text
Prometheus
→ Metric 수집
→ Rule 평가
→ Pending / Firing 결정

Alertmanager
→ Alert 수신
→ Grouping / Routing / Silence
→ Slack, Email, Webhook 등의 알림 전달

Grafana
→ Dashboard 시각화
→ 별도의 Grafana Alerting Engine도 제공
```

이번 실습에서 사용한 Alert는 Grafana Alerting이 아니라 `PrometheusRule → Prometheus → Alertmanager` 구조였다.

---

## 5. 오늘 이해한 핵심 개념

### 5.1 Prometheus

Prometheus는 Exporter와 Kubernetes Target에서 Metric을 주기적으로 Pull 방식으로 수집한다.

```text
Node Exporter
kube-state-metrics
Kubernetes Components
Application Target

→ Prometheus
```

수집한 시계열 데이터는 PromQL로 조회하며 Alert Rule 평가에도 사용한다.

---

### 5.2 Grafana

Grafana는 Prometheus를 Data Source로 사용해 Metric을 Dashboard로 시각화한다.

```text
Prometheus
→ Grafana Data Source
→ Panel
→ Dashboard
```

Grafana는 Metric을 직접 수집하는 도구가 아니라, 수집된 데이터를 조회하고 시각화하는 역할을 한다.

---

### 5.3 Alertmanager

Alertmanager는 Prometheus가 발생시킨 Alert를 전달받아 Grouping, Routing, Silence, Inhibition을 수행한다.

```text
Prometheus Rule
→ Pending
→ Firing
→ Alertmanager
→ Slack / Email / Webhook
```

이번 실습에서는 외부 알림 채널까지 연결하지 않고 Alertmanager 수신 화면까지 검증했다.

---

### 5.4 kube-state-metrics

`kube-state-metrics`는 Kubernetes API Object의 상태를 Metric으로 변환한다.

예:

```text
Deployment Replica
HPA Desired Replica
Pod Phase
Pod Ready
StatefulSet 상태
Container Restart 횟수
```

PetClinic 전용 Dashboard의 Replica, HPA, Pod Ready Panel은 `kube-state-metrics`에서 제공하는 Metric을 사용했다.

---

### 5.5 Node Exporter

Node Exporter는 각 Worker Node에서 Linux 시스템 Metric을 수집한다.

DaemonSet으로 실행되므로 Worker Node 3대에 각각 하나씩 배치된다.

```text
Node CPU
Node Memory
Filesystem
Network
Load Average
```

---

### 5.6 ServiceMonitor

ServiceMonitor는 Prometheus Operator에게 어떤 Kubernetes Service를 어떤 Port와 Path로 Scrape할지 선언하는 CRD이다.

```text
Service
→ ServiceMonitor
→ Prometheus Target
```

kube-prometheus-stack은 기본 Kubernetes Monitoring을 위한 ServiceMonitor를 함께 생성한다.

---

### 5.7 PrometheusRule

PrometheusRule은 Prometheus Operator가 관리하는 Alert Rule 또는 Recording Rule CRD이다.

```yaml
expr: vector(1)
for: 1m
```

이번 실습에서는 `vector(1)`을 사용해 실제 장애 없이 Alert Pipeline을 안전하게 검증했다.

---

### 5.8 HPA와 Prometheus의 역할 차이

HPA는 Metrics Server의 Resource Metrics API를 사용해 Replica를 조절한다.

Grafana와 Prometheus는 HPA 동작과 CPU 변화를 시각화한다.

```text
Metrics Server
→ HPA 의사결정

Prometheus
→ 장기 시계열 수집

Grafana
→ HPA 변화 시각화
```

Prometheus가 HPA를 직접 제어한 것은 아니다.

---

### 5.9 Scale-out과 Scale-in 시각화

부하 발생 시:

```text
CPU 상승
→ HPA Desired 증가
→ Deployment Replica 증가
→ 새 Pod 생성
```

부하 제거 시:

```text
CPU 감소
→ 안정화 시간 경과
→ Desired 감소
→ Pod 수 단계적 감소
```

Grafana의 HPA Replica History를 통해 `2 → 4 → 6 → 5 → 4 → 3 → 2` 흐름을 시각적으로 확인했다.

---

### 5.10 비영속 Monitoring Stack

이번 실습에서는 Prometheus, Grafana, Alertmanager에 PVC를 사용하지 않았다.

장점:

```text
추가 EBS 비용 없음
실습 종료 후 정리 간단
PVC와 AZ 종속성 없음
```

단점:

```text
Pod 재생성 시 Metric 및 임시 상태 소실 가능
장기 보존 불가
```

당일 실습 후 삭제하는 환경에는 적합하지만 운영 환경에서는 Prometheus와 Grafana의 영속 스토리지, 백업, 고가용성을 별도로 설계해야 한다.

---

### 5.11 Scrape Interval과 순간 상태

Prometheus는 설정된 Scrape Interval마다 상태를 수집한다.

```text
실제 상태 변화가 매우 짧음
<
Scrape Interval

→ Metric에 기록되지 않을 수 있음
```

Self Healing처럼 수 초 안에 복구되는 이벤트는 Grafana보다 `kubectl get pods -w`나 Kubernetes Event가 더 적합한 증거가 될 수 있다.

---

## 6. 산출물

### Monitoring Stack

```text
kube-prometheus-stack
├── Prometheus
├── Grafana
├── Alertmanager
├── Prometheus Operator
├── kube-state-metrics
└── Node Exporter ×3
```

### Helm Version

```text
Chart Version: 88.1.5
App Version: v0.93.0
```

### Prometheus 설정

```text
Retention: 12h
Retention Size: 2GB
Scrape Interval: 30s
Evaluation Interval: 30s
Replica: 1
PVC: 없음
```

### Grafana Dashboard

```text
PetClinic EKS Observability
```

### 프로젝트 파일

```text
manifests/monitoring/
├── monitoring-values.yaml
├── petclinic-dashboard.yaml
└── day5-test-alert.yaml

diary/day05.md
```

### 캡처 대상

```text
day5-01-cluster-status.png
day5-02-monitoring-render-check.png
day5-03-prometheus-stack-pods.png
day5-04-grafana-dashboard-list.png
day5-05-petclinic-custom-dashboard-baseline.png
day5-06-hpa-scale-out.png
day5-07-hpa-scale-out-max.png
day5-08-hpa-scale-in.png
day5-09-self-healing-recovery-start.png
day5-10-self-healing-recovery-complete.png
day5-11-prometheus-alertmanager-verification.png
```

---

## 7. 진행 상태

### 완료

- Day 5 시작 전 Cluster 상태 점검
- Worker Node 3대 Ready 확인
- PetClinic Pod와 HPA 기준 상태 확인
- MySQL PVC Bound 확인
- NetworkPolicy 7개 적용 상태 확인
- HTTPS 200 확인
- Helm 설치 상태 확인
- Monitoring 기존 리소스 충돌 여부 확인
- Node Capacity와 Allocated Resource 확인
- kube-prometheus-stack Chart Version 확인
- 경량 Monitoring Values 작성
- Prometheus Retention 12시간 설정
- Prometheus, Grafana, Alertmanager 비영속 구성
- Helm Template 렌더링 검증
- kube-prometheus-stack 설치
- Prometheus 설치
- Grafana 설치
- Alertmanager 설치
- kube-state-metrics 설치
- Node Exporter 3개 배포
- Monitoring PVC 미생성 확인
- Grafana Port Forwarding과 SSH Tunnel 구성
- Grafana 기본 Dashboard 확인
- PetClinic 전용 Dashboard 작성
- PetClinic Dashboard 자동 등록
- CPU, Memory, Network, HPA, Replica Panel 확인
- 부하 전 기준 상태 확인
- NetworkPolicy로 인한 부하 차단 원인 분석
- 부하 대상을 `was-service:8080`으로 변경
- 100개 병렬 Worker 부하 생성
- HPA Scale-out `2 → 4 → 6` 검증
- HPA Scale-in `6 → 5 → 4 → 3 → 2` 검증
- Grafana에서 CPU와 Replica 변화 시각화
- PetClinic Deployment Self Healing 재검증
- Self Healing 시작과 완료 캡처
- PrometheusRule 작성
- Operator Rule 검증 확인
- Prometheus Alert Firing 확인
- Alertmanager Alert 수신 확인
- Day 5 캡처 자료 정리

### 미완료

- Day 5 Git Commit 및 Push
- Pull Request 생성 및 Merge
- 전체 프로젝트 README 업데이트
- Day 1~5 최종 포트폴리오 문서 작성
- 전체 트러블슈팅 문서 통합
- Monitoring Stack 삭제
- EKS Cluster 및 AWS 비용 발생 리소스 정리

### 다음 작업

- Day 5 작업 내용 Git 반영
- Day 5 문서와 캡처 업로드
- 프로젝트 README 최종 업데이트
- 5일간 트러블슈팅 통합
- 테스트 PrometheusRule 삭제
- Monitoring Helm Release 제거
- monitoring Namespace 삭제
- Ingress / ALB 삭제
- MySQL 데이터 백업 여부 결정
- PVC / EBS 잔여 리소스 확인
- EKS Cluster와 Node Group 삭제
- NAT Gateway, Elastic IP, ECR 등 잔여 과금 리소스 확인

---

## 8. 회고

오늘은 Day 4에서 운영 기능을 검증한 EKS 기반 Spring PetClinic 3-Tier 환경에 Prometheus, Grafana, Alertmanager를 추가해 관측성 체계를 구축했다.

먼저 Worker Node, PetClinic Pod, HPA, Ingress, PVC, NetworkPolicy, Metrics Server, HTTPS 상태를 점검해 Monitoring 설치 전 기준 상태를 확보했다.

현재 Worker Node는 `t3.medium` 3대로 구성되어 있어 kube-prometheus-stack 기본값을 그대로 적용하기보다 CPU와 Memory Request를 낮춘 경량 설정을 사용했다.

오늘 실습 후 환경을 삭제할 예정이므로 Prometheus Metric 보존 기간은 12시간으로 설정했고, Prometheus, Grafana, Alertmanager에는 PVC를 생성하지 않았다. 이를 통해 추가 EBS 비용 없이 당일 관측성 실습에 필요한 데이터를 확보했다.

Helm Template을 먼저 렌더링해 PrometheusRule, ServiceMonitor, Deployment, DaemonSet, Prometheus, Alertmanager 등의 리소스가 정상 생성되는지 검증한 뒤 Chart Version `88.1.5`를 고정해 설치했다.

설치 후 Grafana 기본 Dashboard가 자동 등록된 것을 확인했고, PetClinic 운영 상태를 한 화면에서 보기 위해 `PetClinic EKS Observability` Dashboard를 직접 작성했다.

전용 Dashboard에서는 PetClinic Replica, HPA Desired Replica, Pod Ready, MySQL Ready, Running Pod, Restart, CPU, Memory, Network Metric을 함께 확인할 수 있도록 구성했다.

부하 테스트에서는 처음 `load-gen` Pod가 Running 상태였음에도 HPA CPU가 0%에서 증가하지 않았다.

원인을 확인한 결과, 부하 Pod에 Nginx Label을 부여하면서 NetworkPolicy가 해당 Pod를 Web Tier로 분류했고, Web Tier에서 `nginx-service:80`으로 나가는 Egress가 허용되지 않아 요청이 차단되고 있었다.

이는 부하 테스트 실패가 아니라 Day 4에서 구성한 NetworkPolicy가 의도대로 동작한 결과였다.

부하 대상을 NetworkPolicy에서 허용한 `was-service:8080`으로 변경한 뒤 HTTP 200을 확인했고, BusyBox 내부에서 100개의 병렬 Worker를 실행해 PetClinic CPU를 충분히 증가시켰다.

그 결과 CPU 사용률이 HPA 목표치 60%를 초과했고, PetClinic Replica가 `2 → 4 → 6`으로 확장되는 과정을 Grafana에서 실시간으로 확인했다.

부하를 제거한 뒤에는 CPU가 다시 감소했고, HPA Scale-down 정책에 따라 Replica가 `6 → 5 → 4 → 3 → 2`로 복귀했다.

Day 4에서는 HPA 동작을 주로 터미널로 확인했지만, Day 5에서는 Prometheus가 수집한 시계열 데이터를 Grafana Dashboard에서 확인함으로써 자동 확장과 축소의 전체 흐름을 시각적인 운영 증거로 남길 수 있었다.

Self Healing 검증에서는 Pod 삭제 후 Grafana의 Running Pod 수가 변하지 않았다.

Deployment Controller가 빠르게 새 Pod를 생성했고, 순간적인 상태 변화가 Prometheus Scrape Interval 사이에 지나갔기 때문이다.

이에 따라 Self Healing은 Grafana보다 터미널에서 기존 Pod의 Terminating, 신규 Pod 생성, Deployment READY `1/2 → 2/2` 흐름을 관찰하는 방식이 더 적합하다는 점을 이해했다.

마지막으로 `vector(1)` 조건을 사용한 실습용 PrometheusRule을 생성해 실제 장애 없이 Alert Pipeline을 검증했다.

Prometheus에서 Alert가 Pending 상태를 거쳐 Firing으로 전환되는 것을 확인했고, Alertmanager가 해당 Alert를 수신하는 것까지 확인했다.

이를 통해 다음 역할 분담을 실제 환경에서 확인했다.

```text
Prometheus
→ Metric 수집 및 Rule 평가

Grafana
→ Metric 시각화

Alertmanager
→ 발생한 Alert 수신 및 전달 관리
```

Day 5를 통해 단순히 Grafana 화면을 보는 수준을 넘어, Metric 수집, Dashboard 설계, HPA 시각화, NetworkPolicy 기반 트러블슈팅, Self Healing 관찰 방식 선택, Alert Pipeline 검증까지 EKS 운영 환경의 관측성 전 과정을 직접 구성하고 검증했다.

Day 4가 Kubernetes의 운영 기능과 보안을 검증한 날이었다면, Day 5는 그 운영 상태를 지속적으로 관찰하고 문제 상황을 탐지할 수 있는 관측성 체계를 완성한 날이었다.
