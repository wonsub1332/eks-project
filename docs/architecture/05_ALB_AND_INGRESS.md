# 05. ALB와 Ingress 이해

## PetClinic EKS 3-Tier 프로젝트 기술 문서

이 문서는 기존에 분리되어 있던 다음 자료를 하나로 통합하고 중복을 정리한 최신본이다.

```text
05_ALB_AND_INGRESS_PART1-1.md
05_ALB_AND_INGRESS_PART1-2.md
05_ALB_AND_INGRESS_PART1-3.md
05_ALB_AND_INGRESS_PART1-3_추가본.md
05_ALB_AND_INGRESS_PART1-3_추가2.md
05_ALB_AND_INGRESS_PART1-3_확장.md
```

문서의 목표는 단순히 Ingress YAML 사용법을 외우는 것이 아니다.

```text
Pod와 Service
→ Service Data Plane
→ Ingress
→ AWS Load Balancer Controller
→ ALB
→ HTTPS
→ Nginx
→ PetClinic
→ MySQL
```

이 전체 흐름을 하나의 연결된 시스템으로 이해하는 것이 목표다.

---

## 전체 목차

1. Part 1. Pod 네트워크, Service, ClusterIP
2. Part 2. kube-proxy, EndpointSlice, CoreDNS, Amazon VPC CNI
3. Part 3. Ingress, Controller Pattern, AWS Load Balancer Controller
4. Part 4. PetClinic 프로젝트 실제 적용
5. Part 5. 트러블슈팅 가이드
6. Part 6. 운영 설계와 개선안
7. 부록 A. 확인 명령어
8. 부록 B. 면접 질문
9. 공식 참고 자료

---

## 전체 아키텍처

```text
Client
  │ HTTPS
  ▼
Route 53
  ▼
Application Load Balancer
  │ Listener / Rule / Target Group
  ▼
Nginx Pod
  ▼
was-service
  ▼
PetClinic Pod
  ▼
mysql-service
  ▼
mysql-0
  ▼
EBS gp3
```

Kubernetes Control Plane과 Controller 흐름:

```text
kubectl apply
  ▼
API Server
  ▼
Ingress / Service / Endpoint 상태
  ▼
AWS Load Balancer Controller
  ▼
AWS API
  ▼
ALB / Listener / Rule / Target Group
```

---

## Part 1. Pod 네트워크, Service, ClusterIP

이 문서는 PetClinic EKS 3-Tier 프로젝트에서 외부 요청이 Kubernetes 내부 Workload까지 도달하는 과정을 이해하기 위한 첫 번째 장이다.

Part 1-1에서는 ALB나 Ingress로 바로 넘어가지 않는다.

먼저 다음 질문부터 해결한다.

```text
Pod는 왜 고정 IP를 사용할 수 없는가?

Pod IP가 바뀌는데 다른 Pod는 어떻게 대상을 찾는가?

Service는 실제 Proxy인가?

ClusterIP는 실제 네트워크 인터페이스에 할당되는 IP인가?

Service가 Pod를 선택하지 못하면 어떤 일이 생기는가?

EndpointSlice는 왜 필요한가?

CoreDNS는 Service와 어떤 관계인가?
```

이번 프로젝트에서 다룰 실제 대상:

```text
nginx-service
→ Nginx Pod ×2

was-service
→ PetClinic Pod ×2~6

mysql-service
→ mysql-0 StatefulSet Pod
```

---


Kubernetes에서 Container는 보통 Pod 안에서 실행된다.

```text
Pod
├── Container A
└── Container B
```

같은 Pod 안의 Container들은 Network Namespace, Pod IP, Loopback Interface, Port 공간을 공유한다.

따라서 같은 Pod 안의 Container끼리는 `localhost`로 통신할 수 있다.

```text
Container A
→ localhost:8080
→ Container B
```

서로 다른 Pod는 서로 다른 Pod IP를 사용한다.

```text
Nginx Pod
10.0.10.38

PetClinic Pod
10.0.11.72
```

---

### 2. Pod IP는 왜 바뀔 수 있는가

Pod는 영구 서버가 아니다. Kubernetes는 Pod를 교체 가능한 실행 단위로 본다.

다음 상황에서 Pod가 새로 생성될 수 있다.

```text
Deployment Rolling Update
Pod 직접 삭제
Worker Node 장애
Liveness Probe 실패
HPA Scale-out
ReplicaSet 교체
Scheduler 재배치
```

예:

```text
기존 Pod
petclinic-7ddf979b59-xdc8g
IP: 10.0.10.181

Pod 삭제

새 Pod
petclinic-7ddf979b59-6j5zw
IP: 10.0.11.55
```

애플리케이션이 `10.0.10.181`을 직접 기억하고 있다면 새 Pod와 통신할 수 없다.

---

### 3. Service가 필요한 이유

Service는 변하는 Pod 집합 앞에 안정적인 접근 지점을 제공한다.

```text
Client Pod
  │
  ▼
Service
  │
  ├── Pod A
  ├── Pod B
  └── Pod C
```

Service는 다음을 제공한다.

```text
안정적인 Service 이름
안정적인 ClusterIP
Pod 집합 선택
Endpoint 목록 관리
여러 Pod로 트래픽 분산
```

Pod는 바뀌어도 Service 이름은 유지된다.

```text
was-service
```

PetClinic Pod가 교체되어도 Nginx는 계속 다음 주소를 사용한다.

```text
http://was-service:8080
```

---

### 4. Service는 Pod를 어떻게 찾는가

Service는 Label Selector를 사용한다.

```yaml
apiVersion: v1
kind: Service

metadata:
  name: was-service
  namespace: petclinic

spec:
  selector:
    app.kubernetes.io/name: petclinic
```

PetClinic Pod:

```yaml
metadata:
  labels:
    app.kubernetes.io/name: petclinic
```

두 값이 일치하면 Service Backend 후보가 된다.

```text
Service Selector
app.kubernetes.io/name=petclinic

Pod Label
app.kubernetes.io/name=petclinic

→ 선택됨
```

---

### 5. Selector가 일치하지 않으면

Service 자체는 생성될 수 있다.

```bash
kubectl get service was-service \
  -n petclinic
```

그러나 연결할 Pod가 없다.

```text
Service 존재
하지만 Endpoint 없음
```

이 상태에서 요청하면 다음 문제가 발생할 수 있다.

```text
Connection Timeout
Connection Refused
503 Service Unavailable
Upstream 연결 실패
```

확인:

```bash
kubectl get pods \
  -n petclinic \
  --show-labels
```

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service
```

---

### 6. Service Port와 Target Port

Service에는 보통 `port`와 `targetPort`가 있다.

```yaml
ports:
  - name: http
    protocol: TCP
    port: 8080
    targetPort: 8080
```

의미:

```text
Service가 받는 Port
→ port

Pod Container로 전달할 Port
→ targetPort
```

예:

```text
Client
→ was-service:80
→ PetClinic Pod:8080
```

이라면:

```yaml
port: 80
targetPort: 8080
```

이번 프로젝트에서는 PetClinic Service와 Container가 모두 8080을 사용했다.

---

### 7. ClusterIP란 무엇인가

ClusterIP는 Cluster 내부에서 Service를 대표하는 Virtual IP다.

예:

```text
was-service
ClusterIP: 172.20.148.23
```

Client는 Pod IP 대신 ClusterIP에 접근할 수 있다.

```text
Nginx Pod
→ 172.20.148.23:8080
→ PetClinic Pod 중 하나
```

하지만 일반적으로 IP를 직접 쓰지 않고 DNS 이름을 사용한다.

```text
was-service:8080
```

---

### 8. ClusterIP는 실제 NIC에 할당되는가

일반적인 Linux Kubernetes Service 구현에서 ClusterIP는 특정 Pod나 Node의 실제 Network Interface에 일반 IP처럼 할당된 주소가 아니다.

```text
ClusterIP
≠
특정 서버 NIC의 고정 주소
```

ClusterIP는 Service Proxy 규칙이 인식하는 Virtual IP다.

요청이 ClusterIP로 전송되면 Node의 Service Proxy 구현이 실제 Backend Endpoint로 전달한다.

```text
ClusterIP 요청
→ Service Proxy 규칙
→ Endpoint 선택
→ Pod IP로 전달
```

---

### 9. Service ClusterIP 생성 과정

개념적 흐름:

```text
1. 사용자가 Service YAML 적용
2. API Server가 Service 검증
3. Cluster Service CIDR에서 ClusterIP 할당
4. Service 정보 저장
5. EndpointSlice Controller가 Backend Pod 탐색
6. EndpointSlice 생성 또는 갱신
7. kube-proxy 또는 대체 구현이 Service 규칙 반영
8. CoreDNS가 Service DNS 응답 제공
```

각 구성 요소는 서로 다른 역할을 한다.

---

### 10. Service CIDR

ClusterIP는 Cluster 생성 시 정한 Service CIDR 범위에서 할당된다.

예:

```text
Service CIDR
172.20.0.0/16
```

이 범위는 Pod CIDR이나 VPC Subnet CIDR과 구분된다.

```text
VPC CIDR
10.0.0.0/16

Pod IP
10.0.10.x / 10.0.11.x

Service ClusterIP
172.20.x.x
```

실제 값은 Cluster 구성에 따라 다르다.

확인 예:

```bash
kubectl get service \
  -A \
  -o wide
```

---

### 11. ClusterIP는 Cluster 밖에서 사용할 수 있는가

ClusterIP는 기본적으로 Cluster 내부 접근용이다.

```text
Cluster 내부 Pod
→ 접근 가능

일반 인터넷 Client
→ 직접 접근 불가
```

외부 공개를 위해 다음 중 하나가 필요하다.

```text
NodePort
LoadBalancer Service
Ingress
Gateway API
Port Forward
```

이번 프로젝트는 ALB Ingress를 사용했다.

---

### 12. Kubernetes Service DNS 이름

같은 Namespace:

```text
was-service
```

Namespace 포함:

```text
was-service.petclinic
```

전체 FQDN:

```text
was-service.petclinic.svc.cluster.local
```

형식:

```text
<Service Name>
.<Namespace>
.svc
.<Cluster Domain>
```

---

### 13. CoreDNS의 역할

CoreDNS는 Kubernetes 내부 DNS Server 역할을 한다.

Pod가 다음 이름을 질의한다.

```text
was-service
```

CoreDNS는 Kubernetes API의 Service와 Endpoint 정보를 바탕으로 응답한다.

```text
Pod
→ DNS Query
→ CoreDNS
→ Service ClusterIP 반환
```

Headless Service라면 Pod Endpoint IP를 반환할 수 있다.

---

### 14. DNS 조회 확인

```bash
kubectl run dns-test \
  -n petclinic \
  --rm -it \
  --restart=Never \
  --image=busybox:1.36 \
  -- nslookup was-service
```

FQDN:

```bash
kubectl run dns-test \
  -n petclinic \
  --rm -it \
  --restart=Never \
  --image=busybox:1.36 \
  -- nslookup was-service.petclinic.svc.cluster.local
```

NetworkPolicy가 Default Deny라면 DNS Egress 허용 정책이 필요하다.

---

### 15. Endpoint란 무엇인가

Service가 실제로 전달할 네트워크 대상을 Endpoint라고 한다.

일반적으로 Backend Pod IP와 Port다.

```text
was-service
  ├── 10.0.10.181:8080
  └── 10.0.11.55:8080
```

Service는 안정적인 Front Door다.

Endpoint는 실제 Backend 목록이다.

---

### 16. EndpointSlice란 무엇인가

EndpointSlice는 Service Backend Endpoint 목록을 효율적으로 표현하는 Kubernetes API다.

기존 `Endpoints` 리소스는 Backend 수가 매우 많을 때 하나의 큰 객체를 반복 갱신해야 하는 한계가 있었다.

EndpointSlice는 Endpoint 목록을 여러 조각으로 나눠 관리할 수 있다.

```text
Service
  ├── EndpointSlice A
  │     ├── Pod 1
  │     └── Pod 2
  └── EndpointSlice B
        ├── Pod 3
        └── Pod 4
```

---

### 17. EndpointSlice가 갱신되는 상황

```text
Pod 생성
Pod 삭제
Pod Label 변경
Readiness 변경
HPA Scale-out
HPA Scale-in
Rolling Update
```

예:

```text
PetClinic Pod 2개
→ HPA Scale-out
→ 6개
→ EndpointSlice에 Endpoint 추가
```

---

### 18. EndpointSlice 확인

```bash
kubectl get endpointslice \
  -n petclinic
```

PetClinic Service만 확인:

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service
```

상세:

```bash
kubectl describe endpointslice \
  -n petclinic \
  <ENDPOINT_SLICE_NAME>
```

---

### 19. Readiness와 Endpoint

Pod가 Running이라고 반드시 Service 트래픽을 받는 것은 아니다.

```text
Pod Running
하지만 Readiness False
```

Readiness 조건이 충족되지 않은 Pod는 일반적인 Service의 Ready Endpoint에서 제외될 수 있다.

```text
Pod 생성
→ Container 시작
→ Readiness Probe 성공
→ Ready Endpoint 등록
→ Service 트래픽 수신
```

---

### 20. kube-proxy란 무엇인가

kube-proxy는 각 Node에서 Service Virtual IP와 Backend Endpoint 사이의 트래픽 전달 규칙을 관리하는 구성 요소다.

```text
Service 변경 감지
EndpointSlice 변경 감지
Node의 Packet Processing Rule 갱신
```

일반적으로 DaemonSet 형태로 각 Worker Node에서 실행된다.

확인:

```bash
kubectl get daemonset kube-proxy \
  -n kube-system
```

---

### 21. kube-proxy가 실제 User-space Proxy인가

이름은 Proxy지만 현대적인 Linux 구성에서는 모든 요청을 User-space Process가 직접 받아 전달하는 방식만을 의미하지 않는다.

대개 Kernel Packet Processing 기능을 사용한다.

대표 구현 방식:

```text
iptables
IPVS
nftables
```

Cluster와 Kubernetes 버전, 설정에 따라 다를 수 있다.

---

### 22. Amazon VPC CNI와 kube-proxy의 역할 차이

##### Amazon VPC CNI

```text
Pod Network Interface와 IP 할당
VPC Routing 가능한 Pod IP 제공
```

##### kube-proxy

```text
Service ClusterIP와 Endpoint 전달 규칙 관리
```

핵심:

```text
VPC CNI
→ Pod가 어떤 IP를 가질지

kube-proxy
→ Service 요청을 어떤 Pod로 보낼지
```

---

### 23. Headless Service란 무엇인가

Headless Service는 ClusterIP를 만들지 않는 Service다.

```yaml
spec:
  clusterIP: None
```

DNS 질의 시 단일 ClusterIP 대신 Backend Endpoint IP를 반환할 수 있다.

```text
일반 Service
DNS → ClusterIP

Headless Service
DNS → Pod IP
```

---

### 24. 왜 MySQL에 Headless Service를 사용했는가

StatefulSet은 고정된 Pod 식별자와 DNS를 활용할 수 있다.

```text
mysql-0.mysql-service.petclinic.svc.cluster.local
```

구조:

```text
<StatefulSet Pod Name>
.<Headless Service Name>
.<Namespace>
.svc.cluster.local
```

이번 프로젝트의 MySQL Pod:

```text
mysql-0
```

Headless Service:

```text
mysql-service
```

---

### 25. 일반 Service와 Headless Service 비교

| 항목 | 일반 ClusterIP Service | Headless Service |
|---|---|---|
| ClusterIP | 있음 | 없음 |
| DNS 응답 | ClusterIP | Endpoint IP 가능 |
| Client Load Balancing | Service Proxy | Client/DNS 기반 가능 |
| 사용 예 | Web/API | StatefulSet, Discovery |
| 이번 프로젝트 | Nginx, PetClinic | MySQL |

---

### 26. 이번 프로젝트의 Nginx Service 흐름

```text
ALB
→ nginx-service Backend 정의
→ Nginx Pod Endpoint
```

AWS Load Balancer Controller가 `target-type: ip`를 사용할 때는 Service가 선택한 Pod IP를 Target Group에 등록한다.

즉, Service는 여전히 Backend Pod 집합을 정의하는 중요한 역할을 한다.

---

### 27. 이번 프로젝트의 PetClinic Service 흐름

Nginx ConfigMap:

```nginx
upstream petclinic_backend {
    server was-service:8080;
}
```

흐름:

```text
Nginx
→ was-service DNS 조회
→ ClusterIP
→ Ready PetClinic Endpoint 선택
→ PetClinic Pod:8080
```

HPA로 Pod가 2개에서 6개로 늘어나면 EndpointSlice가 갱신된다.

---

### 28. 이번 프로젝트의 MySQL Service 흐름

PetClinic 설정:

```text
jdbc:mysql://mysql-service:3306/petclinic
```

흐름:

```text
PetClinic Pod
→ mysql-service DNS
→ mysql-0 Endpoint
→ MySQL:3306
```

NetworkPolicy는 PetClinic에서 MySQL로의 TCP 3306만 허용한다.

---

### 29. Service와 NetworkPolicy 관계

Service가 연결 경로를 정의해도 NetworkPolicy가 차단하면 통신은 실패한다.

```text
Service DNS 정상
Endpoint 존재
하지만 NetworkPolicy 차단
→ 연결 실패
```

이번 프로젝트:

```text
Nginx Egress
→ PetClinic TCP 8080 허용

PetClinic Ingress
← Nginx TCP 8080 허용
```

---

### 30. Service 상태 확인 명령

전체:

```bash
kubectl get service \
  -n petclinic
```

상세:

```bash
kubectl describe service was-service \
  -n petclinic
```

YAML:

```bash
kubectl get service was-service \
  -n petclinic \
  -o yaml
```

---

### 31. EndpointSlice 상세 확인

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service \
  -o wide
```

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service \
  -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]}{"\tready="}{.conditions.ready}{"\n"}{end}'
```

---

### 32. Service 연결 테스트

Nginx에서 PetClinic:

```bash
kubectl exec \
  -n petclinic \
  <NGINX_POD> \
  -- wget -qO- \
  http://was-service:8080/actuator/health
```

PetClinic에서 MySQL Port:

```bash
kubectl exec \
  -n petclinic \
  <PETCLINIC_POD> \
  -- sh -c \
  'nc -z -w 5 mysql-service 3306'
```

---

### 33. Service가 존재하지만 접속되지 않을 때 점검 순서

```text
1. Service 이름과 Namespace 확인
2. Service Port 확인
3. Selector 확인
4. Pod Label 확인
5. EndpointSlice 확인
6. Endpoint Ready 상태 확인
7. Pod Container Port 확인
8. Readiness Probe 확인
9. DNS 확인
10. NetworkPolicy 확인
11. Application Listen Address 확인
```

---

### 34. HPA Scale-out 시 Service 변화

```text
PetClinic 2개
→ 부하 증가
→ HPA Desired Replicas 6
→ 새 Pod 4개 생성
→ Ready 통과
→ EndpointSlice 갱신
→ Service Backend 6개
```

Service YAML 자체는 바뀌지 않는다.

Backend Endpoint 목록만 바뀐다.

---

### 35. Rolling Update 시 Service 변화

```text
기존 ReplicaSet Pod
→ Endpoint에 존재

새 ReplicaSet Pod 생성
→ Readiness 성공
→ Endpoint 추가

기존 Pod 종료
→ Endpoint 제거
```

Service가 양쪽 ReplicaSet Pod를 Label 기준으로 선택할 수 있다.

---

### 36. Service가 Host와 Path를 모르는 이유

Service 정의:

```text
IP
Port
Protocol
Endpoint
```

Service는 다음을 기준으로 Routing하지 않는다.

```text
Host Header
URL Path
Cookie
HTTP Method
Query String
```

이 기능은 L7 Proxy나 ALB가 담당한다.

---

### 37. Service에서 Ingress로 넘어가는 이유

요구사항:

```text
www.godgpt.cloud/
→ Nginx

api.godgpt.cloud/
→ API

www.godgpt.cloud/admin
→ Admin
```

Service만으로는 이러한 L7 Rule을 표현하기 어렵다.

따라서 다음 계층이 필요하다.

```text
Ingress Resource
Ingress Controller
ALB
```

---

### 38. 이번 프로젝트의 Service 요약

| Service | Type | Port | Backend | 역할 |
|---|---|---:|---|---|
| `nginx-service` | ClusterIP | 80 | Nginx Pod | ALB Backend 정의 |
| `was-service` | ClusterIP | 8080 | PetClinic Pod | Nginx → Application |
| `mysql-service` | Headless | 3306 | `mysql-0` | Application → DB |

---

### 39. 운영 Best Practice

##### Label 규칙 일관성

```text
app.kubernetes.io/name
app.kubernetes.io/component
app.kubernetes.io/part-of
```

##### Named Port 사용

Service, Probe, Container Port 연결을 명확히 한다.

##### Readiness Probe 필수

준비되지 않은 Pod로 Traffic이 전달되지 않게 한다.

##### Service 이름 안정성

내부 종속성을 고려해 함부로 변경하지 않는다.

##### Endpoint 모니터링

Ready Endpoint가 0이 되는 상황을 Alert한다.

##### DNS 모니터링

CoreDNS 장애와 Latency를 관찰한다.

---

### 40. 문제 해결 흐름

```text
Service 연결 실패
↓
Service 존재?
↓
Port와 targetPort 일치?
↓
Selector와 Pod Label 일치?
↓
EndpointSlice에 IP 존재?
↓
Endpoint Ready인가?
↓
Pod IP 직접 연결 가능한가?
↓
DNS 이름 해석 가능한가?
↓
NetworkPolicy 허용?
↓
Application이 올바른 Port에 Listen?
```

---

---

## Part 2. kube-proxy, EndpointSlice, CoreDNS, Amazon VPC CNI

이 문서는 `05_ALB_AND_INGRESS_PART1-1.md`에서 설명한 Pod, Service, ClusterIP를 바탕으로 Kubernetes 내부 패킷이 실제 Backend Pod까지 전달되는 과정을 더 깊게 정리한 문서다.

Part 1-1에서 확인한 구조:

```text
Client Pod
→ Service DNS
→ ClusterIP
→ Service Backend
→ Pod
```

Part 1-2에서는 위 한 줄을 다음 수준으로 분해한다.

```text
애플리케이션
→ DNS Resolver
→ CoreDNS Service
→ CoreDNS Pod
→ Service ClusterIP
→ kube-proxy가 관리하는 규칙
→ EndpointSlice
→ Backend Pod IP
→ Amazon VPC CNI 네트워크
→ 대상 Pod
```

이 장의 핵심 질문:

```text
kube-proxy는 실제로 모든 패킷을 직접 중계하는가?

ClusterIP는 어떻게 Backend Pod IP로 변환되는가?

iptables, IPVS, nftables 모드는 무엇이 다른가?

EndpointSlice는 누가 만들고 누가 사용하는가?

CoreDNS에 대한 DNS 요청도 Service를 통과하는가?

Amazon VPC CNI와 kube-proxy는 각각 무엇을 담당하는가?

같은 Node와 다른 Node에 있는 Pod로 갈 때 경로가 어떻게 달라지는가?

이번 EKS 프로젝트에서 실제 모드는 무엇인지 어떻게 확인하는가?
```

---


Service 통신은 하나의 구성 요소가 단독으로 처리하지 않는다.

```text
Kubernetes API Server
EndpointSlice Controller
CoreDNS
kube-proxy
CNI Plugin
Linux Kernel Networking
Application Pod
```

각 역할:

| 구성 요소 | 주요 역할 |
|---|---|
| API Server | Service와 EndpointSlice 상태 제공 |
| EndpointSlice Controller | Service Selector에 맞는 Backend Endpoint 관리 |
| CoreDNS | Service 이름을 ClusterIP 등으로 해석 |
| kube-proxy | Service Virtual IP를 Endpoint로 전달하는 규칙 관리 |
| Amazon VPC CNI | Pod에 VPC IP를 할당하고 Pod 네트워크 구성 |
| Linux Kernel | 실제 패킷 Routing, NAT, Connection Tracking 처리 |
| Pod Application | Service DNS 또는 IP로 연결 요청 |

---

### 2. kube-proxy란 무엇인가

kube-proxy는 Kubernetes Service의 Virtual IP와 Port가 실제 Backend Endpoint로 연결되도록 각 Node의 네트워크 규칙을 관리하는 구성 요소다.

개념:

```text
Service
172.20.148.23:8080

Backend Endpoint
10.0.10.181:8080
10.0.11.55:8080
```

kube-proxy가 관리해야 하는 관계:

```text
172.20.148.23:8080
→ Backend Endpoint 중 하나
```

중요:

```text
kube-proxy라는 이름 때문에
모든 패킷이 kube-proxy Process를 통과한다고 생각하기 쉽다.

하지만 일반적인 Linux 구현에서는
kube-proxy가 Kernel 규칙을 구성하고,
실제 패킷 처리는 Linux Kernel이 담당한다.
```

---

### 3. kube-proxy는 어디에서 실행되는가

일반적으로 각 Worker Node에서 DaemonSet으로 실행된다.

```text
Worker Node A
└── kube-proxy

Worker Node B
└── kube-proxy

Worker Node C
└── kube-proxy
```

이번 프로젝트 확인 명령:

```bash
kubectl get daemonset kube-proxy \
  -n kube-system
```

예상 형태:

```text
NAME         DESIRED   CURRENT   READY
kube-proxy   3         3         3
```

Pod 확인:

```bash
kubectl get pods \
  -n kube-system \
  -l k8s-app=kube-proxy \
  -o wide
```

Worker Node 3대에 각각 하나씩 실행되는지 확인한다.

---

### 4. kube-proxy가 감시하는 리소스

kube-proxy는 Kubernetes API를 통해 다음 정보를 감시한다.

```text
Service
EndpointSlice
Node
```

Service에서 확인하는 정보:

```text
ClusterIP
Port
Protocol
Session Affinity
Internal Traffic Policy
External Traffic Policy
```

EndpointSlice에서 확인하는 정보:

```text
Backend IP
Backend Port
Ready 상태
Serving 상태
Terminating 상태
Zone 정보
Node 정보
```

---

### 5. kube-proxy의 Reconciliation

kube-proxy도 Controller와 유사한 반복 동작을 수행한다.

```text
Kubernetes API의 Service/Endpoint 상태
↓
현재 Node의 네트워크 규칙
↓
차이 비교
↓
규칙 생성·수정·삭제
```

예:

```text
HPA Scale-out
→ PetClinic Pod 2개에서 6개
→ EndpointSlice에 4개 추가
→ kube-proxy가 Backend 규칙 갱신
```

```text
Rolling Update
→ 기존 Pod Endpoint 제거
→ 새 Pod Endpoint 추가
→ kube-proxy 규칙 갱신
```

---

### 6. kube-proxy Proxy Mode

Linux에서 kube-proxy는 버전과 설정에 따라 여러 Proxy Mode를 사용할 수 있다.

대표 Mode:

```text
iptables
IPVS
nftables
```

주의:

```text
이번 프로젝트가 어떤 Mode인지
문서 작성자가 추측해서는 안 된다.

실제 Cluster 설정으로 확인해야 한다.
```

---

### 7. 실제 kube-proxy Mode 확인

ConfigMap 확인:

```bash
kubectl get configmap kube-proxy \
  -n kube-system \
  -o yaml
```

검색:

```bash
kubectl get configmap kube-proxy \
  -n kube-system \
  -o yaml \
  | grep -n 'mode'
```

kube-proxy Pod Argument 확인:

```bash
kubectl get daemonset kube-proxy \
  -n kube-system \
  -o yaml
```

로그 확인:

```bash
kubectl logs \
  -n kube-system \
  -l k8s-app=kube-proxy \
  --tail=100
```

Container마다 출력이 섞일 수 있으므로 특정 Pod를 선택할 수 있다.

```bash
KUBE_PROXY_POD=$(kubectl get pods \
  -n kube-system \
  -l k8s-app=kube-proxy \
  -o jsonpath='{.items[0].metadata.name}')

kubectl logs \
  -n kube-system \
  "$KUBE_PROXY_POD" \
  --tail=200
```

---

### 8. Mode 값이 비어 있을 때

ConfigMap에서 `mode`가 빈 문자열일 수 있다.

```yaml
mode: ""
```

이 경우 kube-proxy가 플랫폼과 버전에 따른 기본 Mode를 선택할 수 있다.

따라서 다음을 함께 확인한다.

```text
ConfigMap
DaemonSet Argument
kube-proxy Log
Node Kernel Rule
EKS Kubernetes Version
```

문서에는 확인한 실제 결과를 기록해야 한다.

---

### 9. iptables 모드

iptables 모드에서는 kube-proxy가 Linux netfilter/iptables 규칙을 구성해 Service ClusterIP와 Port를 Backend Endpoint로 변환한다.

개념:

```text
Client Pod
→ 172.20.148.23:8080
→ iptables NAT Rule
→ 10.0.10.181:8080
```

핵심 동작:

```text
Service VIP와 Port Match
→ Endpoint 선택
→ Destination NAT
→ Backend Pod로 Routing
```

---

### 10. DNAT란 무엇인가

DNAT는 Destination Network Address Translation의 약자다.

패킷의 목적지 주소를 변경한다.

변경 전:

```text
Destination
172.20.148.23:8080
```

변경 후:

```text
Destination
10.0.10.181:8080
```

Client Application은 ClusterIP로 요청했지만 Kernel 규칙이 Backend Pod IP로 바꾼다.

---

### 11. iptables Chain 개념

kube-proxy는 Kubernetes Service와 Endpoint를 위한 Chain을 구성한다.

대표적으로 보일 수 있는 이름:

```text
KUBE-SERVICES
KUBE-SVC-...
KUBE-SEP-...
```

개념:

```text
KUBE-SERVICES
→ Service별 Chain

KUBE-SVC-...
→ Endpoint 선택

KUBE-SEP-...
→ 특정 Endpoint로 DNAT
```

정확한 Chain 이름과 구현은 버전에 따라 달라질 수 있다.

---

### 12. iptables Rule 확인 주의

Worker Node에서 확인할 수 있다.

```bash
sudo iptables-save \
  -t nat \
  | grep KUBE-SERVICES
```

특정 ClusterIP 검색:

```bash
SERVICE_IP=$(kubectl get service was-service \
  -n petclinic \
  -o jsonpath='{.spec.clusterIP}')

sudo iptables-save \
  -t nat \
  | grep "$SERVICE_IP"
```

주의:

- EKS Admin EC2가 아니라 Worker Node에서 실행해야 함
- Worker Node SSH 접근 권한 필요
- OS와 kube-proxy Mode에 따라 출력이 다를 수 있음
- nftables Backend를 사용하는 iptables 명령과 Native nftables Mode는 구분해야 함

---

### 13. iptables Mode의 특성

장점:

- 오래 사용된 구현
- Linux 환경 호환성이 넓음
- Kubernetes에서 오랫동안 기본 방식으로 활용됨

한계:

- Service와 Endpoint 수가 매우 많으면 Rule 수가 증가
- 전체 Rule 동기화 비용이 커질 수 있음
- 대규모 Cluster에서 성능과 변경 비용을 고려해야 함

학습 환경이나 일반 규모에서는 충분히 사용할 수 있다.

---

### 14. IPVS 모드

IPVS는 Linux Kernel의 L4 Load Balancing 기능이다.

개념:

```text
Virtual Server
172.20.148.23:8080

Real Server
10.0.10.181:8080
10.0.11.55:8080
```

Service ClusterIP를 Virtual Server로, Pod Endpoint를 Real Server로 등록한다.

---

### 15. IPVS의 자료구조

IPVS는 Load Balancing을 목적으로 설계된 Kernel 기능이다.

iptables의 순차 Rule Matching과 달리 효율적인 조회 구조를 사용한다.

과거에는 Service와 Endpoint가 많은 대규모 Cluster에서 장점이 있다고 설명됐다.

---

### 16. IPVS와 iptables 관계

IPVS 모드에서도 iptables가 완전히 사라지는 것은 아니다.

일부 Packet 처리, Marking, Masquerade 등에 iptables API가 함께 사용될 수 있다.

즉:

```text
IPVS Mode
≠
iptables를 전혀 사용하지 않음
```

---

### 17. IPVS Mode의 현재 상태 주의

최신 Kubernetes 문서에서는 IPVS Proxy Mode의 수명 주기 변화가 진행되고 있다.

Kubernetes v1.35 문서 기준으로 IPVS Mode는 Deprecated 상태로 표시된다.

따라서 신규 설계 문서에서 다음처럼 단정하면 위험하다.

```text
"대규모 Cluster에서는 무조건 IPVS가 최신 권장 방식이다."
```

현재는 Kubernetes 버전과 배포판 지원 상태를 확인해야 한다.

신규 환경에서는 nftables Mode도 함께 검토해야 한다.

---

### 18. nftables 모드

nftables는 Linux의 현대적인 Packet Filtering Framework다.

kube-proxy nftables Mode는 Service Proxy 규칙을 nftables로 구현한다.

개념:

```text
Service VIP
→ nftables Set/Map
→ Endpoint
```

목표:

- iptables Mode의 대규모 Rule 관리 한계 개선
- 보다 효율적인 Rule Update
- 현대 Linux Networking Framework 활용

---

### 19. nftables와 iptables-nft 차이

두 개념을 혼동하기 쉽다.

##### iptables-nft Backend

```text
iptables 명령 사용
→ 내부적으로 nftables Backend 활용
```

하지만 kube-proxy는 여전히 iptables Mode 논리로 규칙을 구성할 수 있다.

##### kube-proxy nftables Mode

```text
kube-proxy 자체가
Native nftables 방식으로 Service Proxy 구현
```

이 둘은 같은 의미가 아니다.

---

### 20. nftables Mode의 버전 의존성

nftables Mode는 비교적 최근 Kubernetes에서 발전했다.

사용하려면 다음을 확인해야 한다.

```text
Kubernetes Version
Linux Kernel Version
배포판 지원
Cloud Provider 지원 정책
EKS Version과 Add-on 호환성
```

EKS에서 임의로 Mode를 변경하기 전 공식 지원 상태와 Upgrade 영향을 확인해야 한다.

---

### 21. 세 Mode 비교

| 항목 | iptables | IPVS | nftables |
|---|---|---|---|
| 기반 | netfilter iptables | Kernel IPVS + 일부 iptables | Native nftables |
| 역사 | 오래된 기본 구현 | 대규모 최적화 목적으로 사용 | 비교적 최신 |
| Rule 관리 | Service/Endpoint 증가 시 커짐 | Hash 기반 Load Balancing | Set/Map 기반 효율화 목표 |
| 최신 상태 | 계속 사용 | 최신 버전에서 Deprecated 진행 | 신규 권장 흐름으로 발전 |
| 실제 EKS 사용 | 반드시 확인 | 반드시 확인 | 지원 버전 확인 |
| 이번 프로젝트 | 추측 금지 | 추측 금지 | 추측 금지 |

---

### 22. User-space Proxy Mode

초기 Kubernetes에는 User-space Proxy Mode가 있었다.

개념:

```text
Client
→ kube-proxy Process
→ Backend Pod
```

현대 일반 환경에서는 Kernel 기반 Mode를 사용한다.

이 역사 때문에 `kube-proxy`라는 이름이 남아 있지만 실제 Packet이 Process를 직접 통과한다고 단정하면 안 된다.

---

### 23. Service 연결의 Connection Tracking

Linux netfilter는 Connection Tracking(conntrack)을 사용해 연결 상태를 추적할 수 있다.

첫 Packet에서 Backend가 선택되면 같은 Connection의 후속 Packet은 같은 흐름을 따른다.

```text
TCP Connection 생성
→ Endpoint A 선택
→ 해당 Connection은 Endpoint A로 유지
```

Service Load Balancing은 매 HTTP Request마다 반드시 다른 Pod를 선택하는 L7 Load Balancing과 다르다.

---

### 24. HTTP Keep-Alive와 Service 분산

Nginx가 `was-service`로 하나의 TCP Keep-Alive Connection을 오래 유지하면 같은 PetClinic Pod로 여러 HTTP Request가 전달될 수 있다.

```text
Nginx
→ TCP Connection
→ PetClinic Pod A
→ 여러 HTTP Request 재사용
```

따라서 Pod 수가 늘어도 Application Connection Pool과 Keep-Alive 설정에 따라 Traffic 분산이 즉시 균등하지 않을 수 있다.

---

### 25. Service Load Balancing은 완전한 균등 분산인가

항상 정확히 같은 비율을 보장하지 않는다.

영향 요소:

```text
Proxy Mode
Connection 수
Connection 지속 시간
Client 수
Keep-Alive
Session Affinity
Endpoint Ready 시점
Traffic Policy
Topology
```

단순히 Pod가 2개이므로 Request가 정확히 50:50이라고 가정하면 안 된다.

---

### 26. EndpointSlice 구조

EndpointSlice는 Service Backend를 표현한다.

개념적 YAML:

```yaml
apiVersion: discovery.k8s.io/v1
kind: EndpointSlice

metadata:
  labels:
    kubernetes.io/service-name: was-service

addressType: IPv4

ports:
  - name: http
    protocol: TCP
    port: 8080

endpoints:
  - addresses:
      - 10.0.10.181

    conditions:
      ready: true
      serving: true
      terminating: false

    nodeName: ip-10-0-10-183...

    zone: ap-northeast-2a
```

---

### 27. addressType

EndpointSlice의 주소 유형:

```text
IPv4
IPv6
FQDN
```

일반적인 EKS IPv4 Cluster에서는 Pod IPv4 주소가 등록된다.

---

### 28. Endpoint Condition

대표 Condition:

```text
ready
serving
terminating
```

##### ready

일반적인 Traffic을 받을 준비가 되었는지 나타낸다.

##### serving

Endpoint가 Traffic을 처리할 수 있는지를 표현한다.

##### terminating

Pod가 종료 과정에 있는지 나타낸다.

버전과 Controller가 이 정보를 어떻게 활용하는지 확인해야 한다.

---

### 29. Ready가 False인 Endpoint

Readiness Probe가 실패하면:

```text
Pod Running
Endpoint ready=false
```

일반적인 Service Traffic 대상에서 제외될 수 있다.

확인:

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service \
  -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]}{" ready="}{.conditions.ready}{" serving="}{.conditions.serving}{" terminating="}{.conditions.terminating}{"\n"}{end}'
```

---

### 30. publishNotReadyAddresses

특정 Stateful Workload는 Ready가 아니어도 DNS Discovery가 필요할 수 있다.

Service 설정:

```yaml
publishNotReadyAddresses: true
```

이 설정은 Stateful Cluster Bootstrap 등 특수한 경우에 사용한다.

MySQL 단일 Pod 학습 구성에서는 필요성을 신중히 검토해야 한다.

---

### 31. EndpointSlice를 누가 생성하는가

Selector가 있는 Service의 EndpointSlice는 일반적으로 Kubernetes Controller가 관리한다.

```text
Service Selector
→ Pod Label 탐색
→ Pod IP와 Port 수집
→ EndpointSlice 생성·갱신
```

사용자가 자동 관리되는 EndpointSlice를 수동 편집하면 Controller가 다시 원하는 상태로 되돌릴 수 있다.

---

### 32. EndpointSlice가 여러 개가 되는 이유

Backend 수가 많으면 하나의 거대한 객체보다 여러 Slice로 나누는 것이 효율적이다.

장점:

- 변경 범위 축소
- API Server와 Watch Traffic 감소
- 대규모 Endpoint 관리 개선
- Dual-stack과 Topology 정보 지원

---

### 33. Endpoints API와 EndpointSlice

과거에는 `Endpoints` 리소스가 널리 사용됐다.

```bash
kubectl get endpoints \
  -n petclinic
```

최신 Kubernetes의 Service Backend 관리 중심은 EndpointSlice다.

신규 기능과 대규모 확장성을 고려하면 EndpointSlice를 기준으로 이해하는 것이 적절하다.

---

### 34. Endpoints API의 제한

하나의 Endpoints 객체에 많은 Backend를 모두 저장하면 다음 문제가 있다.

```text
객체 크기 증가
작은 변경에도 큰 객체 갱신
Watch Traffic 증가
대규모 Service 확장 한계
```

EndpointSlice는 이를 완화한다.

---

### 35. HPA와 EndpointSlice

이번 프로젝트 HPA 흐름:

```text
PetClinic Pod 2개
→ CPU 증가
→ HPA Desired Replicas 6
→ 새 Pod 생성
→ Readiness 성공
→ EndpointSlice에 Endpoint 추가
→ Service Backend 6개
```

Scale-in:

```text
Pod 종료
→ terminating 상태
→ Endpoint 제거
→ kube-proxy 규칙 갱신
```

---

### 36. Rolling Update와 EndpointSlice

```text
기존 ReplicaSet Pod
→ ready=true

새 ReplicaSet Pod 생성
→ Readiness 통과 전 ready=false
→ 통과 후 ready=true
→ Service Backend 포함

기존 Pod 종료
→ terminating=true
→ Backend에서 제외
```

Readiness가 부정확하면 Rolling Update 중 Traffic 오류가 발생할 수 있다.

---

### 37. EndpointSlice와 Zone 정보

Endpoint에는 Zone 정보가 포함될 수 있다.

```text
ap-northeast-2a
ap-northeast-2c
```

이 정보는 Topology-aware Routing이나 Traffic Distribution 기능에서 활용될 수 있다.

---

### 38. Topology-aware Routing 개념

가능하면 Client와 같은 Zone의 Endpoint를 우선 사용해 Cross-AZ Traffic을 줄이는 접근이다.

```text
Client Pod
AZ A

Backend A
AZ A

Backend B
AZ C

→ 조건에 따라 Backend A 우선 고려
```

실제 동작은 Kubernetes 버전, Feature, Service 설정, Endpoint 분포를 확인해야 한다.

이번 프로젝트에서는 기본 동작을 사용했다.

---

### 39. trafficDistribution

최신 Kubernetes Service에는 Traffic Distribution 관련 기능이 발전하고 있다.

예:

```yaml
spec:
  trafficDistribution: PreferClose
```

이는 Version과 Feature State에 따라 지원 여부를 확인해야 한다.

프로젝트 문서에는 실제 적용하지 않은 설정을 적용했다고 기록하지 않는다.

---

### 40. CoreDNS란 무엇인가

CoreDNS는 Kubernetes Cluster DNS로 사용할 수 있는 확장 가능한 DNS Server다.

Kubernetes Service와 Pod 이름 해석을 담당한다.

```text
Application Pod
→ DNS Query
→ CoreDNS
→ Service IP 응답
```

---

### 41. EKS의 CoreDNS

Amazon EKS에서 CoreDNS는 Add-on으로 관리할 수 있다.

확인:

```bash
kubectl get deployment coredns \
  -n kube-system
```

Pod:

```bash
kubectl get pods \
  -n kube-system \
  -l k8s-app=kube-dns \
  -o wide
```

Service:

```bash
kubectl get service kube-dns \
  -n kube-system
```

Service 이름은 일반적으로 `kube-dns`지만 Backend Pod는 CoreDNS다.

---

### 42. 왜 Service 이름은 kube-dns인가

Kubernetes DNS Service의 호환성을 위해 Service 이름과 Label에 `kube-dns`가 사용될 수 있다.

```text
Service
kube-dns

Backend
CoreDNS Pod
```

이름만 보고 과거 kube-dns 구현을 사용한다고 단정하면 안 된다.

---

### 43. Pod DNS Policy

일반 Pod 기본 DNS Policy:

```yaml
dnsPolicy: ClusterFirst
```

의미:

```text
Cluster Domain 질의
→ Cluster DNS 사용

외부 Domain 질의
→ CoreDNS가 Upstream Resolver로 전달
```

---

### 44. ClusterFirstWithHostNet

`hostNetwork: true`인 Pod가 Cluster DNS를 사용하려면 다음 Policy를 검토할 수 있다.

```yaml
dnsPolicy: ClusterFirstWithHostNet
```

일반 Pod에는 `ClusterFirst`가 사용된다.

---

### 45. Default DNS Policy

```yaml
dnsPolicy: Default
```

Pod가 Node의 DNS 설정을 상속하는 방식이다.

Cluster Service Discovery가 필요한 일반 Workload에서는 `ClusterFirst`가 더 일반적이다.

---

### 46. None DNS Policy

```yaml
dnsPolicy: None
```

사용자가 `dnsConfig`를 직접 정의한다.

특수한 DNS 요구가 있을 때 사용한다.

---

### 47. Pod의 `/etc/resolv.conf`

확인:

```bash
kubectl exec \
  -n petclinic \
  <POD_NAME> \
  -- cat /etc/resolv.conf
```

예상 개념:

```text
nameserver 172.20.0.10
search petclinic.svc.cluster.local svc.cluster.local cluster.local
options ndots:5
```

실제 IP와 옵션은 Cluster 환경에 따라 다르다.

---

### 48. Service 짧은 이름 해석

Nginx Pod가 다음을 질의한다.

```text
was-service
```

Resolver가 Search Domain을 적용할 수 있다.

```text
was-service.petclinic.svc.cluster.local
```

CoreDNS가 Service ClusterIP를 반환한다.

---

### 49. 다른 Namespace Service

```text
prometheus.monitoring.svc.cluster.local
```

같은 Namespace가 아니면 다음처럼 Namespace를 포함하는 것이 명확하다.

```text
prometheus.monitoring
```

---

### 50. ndots 옵션

예:

```text
options ndots:5
```

이름에 포함된 Dot 수가 기준보다 적으면 Search Domain을 먼저 붙여 질의할 수 있다.

외부 FQDN 질의가 많을 때 DNS Query 수에 영향을 줄 수 있다.

FQDN 끝에 점을 붙이면 Absolute Name으로 처리할 수 있다.

```text
example.com.
```

애플리케이션과 Resolver 동작을 함께 고려해야 한다.

---

### 51. CoreDNS Kubernetes Plugin

CoreDNS는 Kubernetes Plugin을 통해 Kubernetes API의 Service와 Endpoint 정보를 기반으로 DNS Record를 제공한다.

개념:

```text
CoreDNS
→ Kubernetes API Watch
→ Service/Endpoint 정보 Cache
→ DNS Query 응답
```

---

### 52. 일반 ClusterIP Service DNS 응답

```text
Query
was-service.petclinic.svc.cluster.local

Answer
Service ClusterIP
```

Client는 응답받은 ClusterIP로 연결한다.

```text
DNS
→ ClusterIP

Service Proxy
→ Endpoint
```

---

### 53. Headless Service DNS 응답

```yaml
clusterIP: None
```

Headless Service는 Service ClusterIP 대신 Endpoint IP를 반환할 수 있다.

```text
Query
mysql-service.petclinic.svc.cluster.local

Answer
mysql-0 Pod IP
```

StatefulSet Pod별 DNS Record도 제공할 수 있다.

---

### 54. StatefulSet Pod DNS

예:

```text
mysql-0.mysql-service.petclinic.svc.cluster.local
```

구조:

```text
Pod Hostname
.
Headless Service
.
Namespace
.
svc.cluster.local
```

---

### 55. DNS Query도 Service를 통과하는가

일반 Pod의 Nameserver는 CoreDNS Service ClusterIP를 가리킬 수 있다.

```text
Pod
→ kube-dns Service ClusterIP:53
→ kube-proxy Service Rule
→ CoreDNS Pod
```

즉 DNS 요청 자체도 Kubernetes Service Proxy 경로를 사용할 수 있다.

---

### 56. DNS와 UDP/TCP 53

일반 DNS Query는 주로 UDP 53을 사용한다.

다음 경우 TCP 53이 사용될 수 있다.

```text
큰 DNS 응답
UDP 응답 Truncated
특정 재시도
Zone Transfer 등 특수 기능
```

NetworkPolicy에서는 UDP와 TCP 53을 모두 허용하는 것이 일반적이다.

이번 프로젝트:

```text
allow-dns
→ UDP 53
→ TCP 53
```

---

### 57. Default Deny와 DNS 장애

Default Deny Egress 적용 후 DNS를 허용하지 않으면:

```text
was-service
→ 해석 실패

mysql-service
→ 해석 실패
```

증상:

```text
UnknownHostException
bad address
Name or service not known
```

IP 직접 연결은 될 수 있으나 DNS 이름은 실패할 수 있다.

---

### 58. CoreDNS 장애 증상

- Service 이름 해석 실패
- 외부 Domain 해석 실패
- 애플리케이션 시작 실패
- Database Host 이름 해석 실패
- Nginx Upstream Resolution 실패

CoreDNS는 Cluster 핵심 구성 요소다.

---

### 59. CoreDNS 상태 확인

```bash
kubectl get deployment coredns \
  -n kube-system
```

```bash
kubectl get pods \
  -n kube-system \
  -l k8s-app=kube-dns
```

```bash
kubectl get service kube-dns \
  -n kube-system
```

```bash
kubectl logs \
  -n kube-system \
  deployment/coredns \
  --tail=200
```

---

### 60. DNS Debug Pod

공식 DNS Utility Image나 BusyBox를 사용할 수 있다.

예:

```bash
kubectl run dns-test \
  -n petclinic \
  --rm -it \
  --restart=Never \
  --image=busybox:1.36 \
  -- nslookup was-service
```

주의:

```text
Default Deny NetworkPolicy 때문에
진단 Pod가 DNS Egress 또는 대상 Service 접근을 못 할 수 있다.
```

테스트 Pod Label과 Policy를 확인한다.

---

### 61. DNS 문제 분리 진단

```text
1. /etc/resolv.conf 확인

2. kube-dns Service IP Ping이 아니라 Port 53 접근 확인

3. kubernetes.default.svc.cluster.local 조회

4. 같은 Namespace Service 조회

5. FQDN 조회

6. 외부 Domain 조회

7. CoreDNS Log 확인

8. NetworkPolicy 확인
```

---

### 62. `kubernetes.default` 조회

Cluster DNS 기본 확인:

```bash
nslookup kubernetes.default
```

성공하면 Cluster Service DNS 기본 경로가 동작하는지 판단하는 데 도움이 된다.

---

### 63. NodeLocal DNSCache

NodeLocal DNSCache는 각 Node에 DNS Cache Agent를 실행하는 구성이다.

개념:

```text
Pod
→ 같은 Node의 DNS Cache
→ Cache Hit이면 즉시 응답
→ Cache Miss이면 CoreDNS
```

장점:

- DNS Latency 감소
- CoreDNS 부하 감소
- UDP conntrack 관련 문제 완화
- Node 로컬 Cache 활용

이번 프로젝트에는 기본 구성만 사용했으며 NodeLocal DNSCache 적용 여부는 별도 확인이 필요하다.

---

### 64. NodeLocal DNSCache가 없을 때

```text
Pod
→ kube-dns Service ClusterIP
→ kube-proxy Rule
→ CoreDNS Pod
```

NodeLocal DNSCache가 있을 때:

```text
Pod
→ Node Local DNS Agent
→ CoreDNS
```

환경마다 `/etc/resolv.conf`와 DaemonSet 구성이 달라질 수 있다.

---

### 65. Amazon VPC CNI란 무엇인가

Amazon VPC CNI는 EKS Pod Networking을 구현하는 CNI Plugin이다.

주요 역할:

```text
Worker Node에 ENI 관리
Pod에 VPC Private IP 할당
Pod Network Interface 구성
VPC Routing과 통합
```

공식 EKS 환경에서 EC2 Node의 Pod Networking에 사용된다.

---

### 66. CNI란 무엇인가

CNI는 Container Network Interface의 약자다.

Container Runtime과 Network Plugin 사이의 표준 Interface다.

Pod Sandbox가 생성될 때:

```text
Container Runtime
→ CNI Plugin 호출
→ Network Interface 생성
→ IP 할당
→ Route 설정
```

---

### 67. VPC CNI 구성 요소

`aws-node` DaemonSet이 각 Worker Node에서 실행된다.

확인:

```bash
kubectl get daemonset aws-node \
  -n kube-system
```

Pod:

```bash
kubectl get pods \
  -n kube-system \
  -l k8s-app=aws-node \
  -o wide
```

이번 프로젝트에서는 Worker Node 3대에 각각 실행됐다.

---

### 68. ipamd

Amazon VPC CNI의 IP Address Management 구성 요소가 Node의 ENI와 IP Pool을 관리한다.

개념:

```text
Node
→ Secondary ENI
→ Secondary Private IP 또는 Prefix
→ Pod에 할당
```

구현 세부사항과 Container 구조는 VPC CNI 버전에 따라 달라질 수 있다.

---

### 69. Pod IP가 VPC IP라는 의미

일반적인 VPC CNI IPv4 구성에서 Pod는 VPC Subnet의 Private IP를 사용한다.

```text
Worker Node IP
10.0.10.183

Pod IP
10.0.10.38
```

VPC 관점에서도 Pod IP를 인식할 수 있다.

이 특성은 ALB `target-type: ip`와 연결된다.

```text
ALB Target Group
→ Pod IP 직접 등록
```

---

### 70. Overlay와 Underlay 개념

##### Overlay Network

```text
기존 Physical/VPC Network 위에
별도 Encapsulation Network 구성
```

##### VPC CNI의 기본 접근

Pod가 VPC Addressing과 Routing에 직접 통합되는 Underlay 성격을 가진다.

```text
Pod IP
→ VPC Private IP
```

따라서 별도 Overlay Encapsulation 없이 VPC Routing을 활용할 수 있다.

---

### 71. VPC CNI와 Service CIDR

VPC CNI가 Pod IP를 할당한다고 해서 Service ClusterIP까지 VPC Subnet IP로 만드는 것은 아니다.

```text
Pod IP
→ VPC CNI 담당
→ 10.0.x.x

Service ClusterIP
→ Kubernetes Service CIDR
→ 172.20.x.x 예시
```

Service ClusterIP는 kube-proxy 또는 대체 Service Proxy가 처리한다.

---

### 72. VPC CNI와 kube-proxy 비교

| 항목 | Amazon VPC CNI | kube-proxy |
|---|---|---|
| 핵심 역할 | Pod 네트워크와 IP | Service VIP 전달 규칙 |
| 대상 | Pod Interface | Service와 Endpoint |
| 실행 형태 | `aws-node` DaemonSet | `kube-proxy` DaemonSet |
| AWS 연동 | ENI, VPC IP | 주로 Kubernetes Service 상태 |
| 이번 프로젝트 | Pod IP 할당 | ClusterIP → Pod 전달 |

기억하기:

```text
CNI
→ Pod가 네트워크에 참여하게 함

kube-proxy
→ Service를 통해 Pod를 찾게 함
```

---

### 73. Pod IP 고갈

VPC CNI는 VPC Subnet IP를 Pod에 사용하므로 Subnet 가용 IP가 부족하면 Pod Scheduling이나 Network 설정에 문제가 생길 수 있다.

```text
HPA Scale-out
→ 새 Pod 필요
→ 가용 VPC IP 부족
→ Pod 생성 실패 가능
```

모니터링 항목:

- Subnet Available IP
- Node별 할당 가능 Pod 수
- ENI Limit
- Prefix Delegation
- Warm IP Pool 설정

---

### 74. Node별 최대 Pod 수

EC2 Instance Type별 ENI와 IP 제한에 따라 Node에서 실행 가능한 Pod 수에 제한이 있다.

관리형 Node Group 설정과 VPC CNI 구성에 따라 최대 Pod 수가 결정된다.

HPA `maxReplicas: 6`은 현재 Node 3대 환경에서 충분했지만 운영 확장 시 IP와 Node Capacity를 함께 봐야 한다.

---

### 75. Prefix Delegation

VPC CNI는 Prefix Delegation을 사용해 Node에 IPv4 Prefix를 할당하고 Pod IP 확장성을 높일 수 있다.

적용 전 확인:

- VPC CNI Version
- Subnet 연속 IP 공간
- EC2 Instance 지원
- Node 교체와 Rollout 계획

이번 프로젝트에 적용했다고 가정하지 않는다.

---

### 76. Custom Networking

Custom Networking은 Node Primary Subnet과 다른 Subnet에서 Pod IP를 할당하는 구성을 지원할 수 있다.

사용 이유:

- Primary Subnet IP 부족
- Pod와 Node 주소 공간 분리
- Pod용 별도 Security Group/Network 설계

이번 프로젝트는 기본 VPC CNI 구성을 사용했다.

---

### 77. Security Groups for Pods

Amazon VPC CNI는 특정 환경에서 Pod별 Security Group 기능을 제공할 수 있다.

```text
Pod
→ Branch ENI
→ Pod 전용 Security Group
```

Kubernetes NetworkPolicy와 AWS Security Group을 함께 사용할 수 있다.

이번 프로젝트는 VPC CNI NetworkPolicy와 일반 AWS Security Group 계층을 사용했고, Pod별 Security Group 적용 여부는 별도 확인이 필요하다.

---

### 78. VPC CNI NetworkPolicy Agent

이번 프로젝트에서 `aws-node` Pod에 다음 Container가 실행되는 것을 확인했다.

```text
aws-node
aws-eks-nodeagent
```

`aws-eks-nodeagent`는 Amazon VPC CNI NetworkPolicy 기능 시행에 관여한다.

확인 명령:

```bash
kubectl -n kube-system get pods \
  -l k8s-app=aws-node \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].name}{"\n"}{end}'
```

---

### 79. CNI NetworkPolicy와 kube-proxy

두 기능은 다른 문제를 해결한다.

```text
kube-proxy
→ 어디로 전달할지

NetworkPolicy Agent
→ 전달을 허용할지
```

예:

```text
Nginx
→ was-service
→ Endpoint PetClinic Pod 선택
→ NetworkPolicy가 TCP 8080 허용
→ 전달 성공
```

```text
Nginx
→ mysql-service
→ Endpoint mysql-0 선택
→ NetworkPolicy가 차단
→ 연결 실패
```

---

### 80. 같은 Node의 Pod 통신

개념적 흐름:

```text
Nginx Pod
Node A

→ was-service ClusterIP

→ Node A Service Proxy Rule

→ PetClinic Pod
Node A

→ Node 내부 Network 경로
```

실제 Interface, Route, veth 구성은 CNI 구현과 Node OS에 따라 다를 수 있다.

---

### 81. 다른 Node의 Pod 통신

```text
Nginx Pod
Node A

→ was-service ClusterIP

→ Endpoint 선택
PetClinic Pod Node B

→ VPC Routing

→ Node B의 Pod IP

→ PetClinic Pod
```

VPC CNI에서 Pod IP가 VPC Routing과 통합되어 있어 Cross-Node 통신이 가능하다.

---

### 82. 같은 AZ와 다른 AZ 통신

##### 같은 AZ

```text
Node A AZ-a
→ Node B AZ-a
```

##### 다른 AZ

```text
Node A AZ-a
→ Node C AZ-c
```

Cross-AZ Traffic은 비용과 Latency를 고려해야 한다.

Service가 자동으로 항상 같은 AZ Endpoint만 선택한다고 가정하면 안 된다.

---

### 83. Service Packet Flow 예시

Nginx가 PetClinic Health Endpoint를 호출한다.

```text
GET http://was-service:8080/actuator/health
```

전체 개념 흐름:

```text
1. Nginx Process가 was-service DNS 질의

2. /etc/resolv.conf의 Cluster DNS로 Query

3. kube-dns ClusterIP:53으로 Packet 전송

4. kube-proxy 규칙이 CoreDNS Pod 선택

5. CoreDNS가 was-service ClusterIP 응답

6. Nginx가 ClusterIP:8080으로 TCP Connection 생성

7. Node의 Service Proxy 규칙이 Endpoint 선택

8. 목적지를 PetClinic Pod IP:8080으로 변환

9. VPC CNI Network 경로로 Pod까지 전달

10. NetworkPolicy 허용 여부 확인

11. PetClinic 응답

12. Connection Tracking에 따라 응답 반환
```

---

### 84. Headless Service Packet Flow

PetClinic이 MySQL에 연결한다.

```text
jdbc:mysql://mysql-service:3306/petclinic
```

Headless Service일 경우 개념:

```text
1. DNS Query

2. CoreDNS가 mysql-0 Endpoint IP 응답

3. Client가 Pod IP:3306으로 직접 TCP 연결

4. NetworkPolicy 확인

5. MySQL 응답
```

일반 ClusterIP Service처럼 Service VIP DNAT가 없을 수 있다.

---

### 85. ALB IP Target과 Service Proxy

ALB `target-type: ip`:

```text
ALB
→ Nginx Pod IP:80
```

이 외부 진입 구간에서는 ALB가 Target Group에 등록된 Pod IP로 직접 전달한다.

하지만 Nginx에서 PetClinic으로 갈 때는:

```text
Nginx
→ was-service ClusterIP
→ kube-proxy 규칙
→ PetClinic Pod
```

즉 한 요청에서도 구간별 네트워크 방식이 다르다.

---

### 86. 전체 프로젝트 Packet Flow

```text
Client
→ Route 53
→ ALB HTTPS Listener
→ TLS Termination
→ Nginx Pod IP:80
→ Nginx Reverse Proxy
→ was-service DNS
→ CoreDNS
→ was-service ClusterIP
→ kube-proxy Rule
→ PetClinic Pod IP:8080
→ mysql-service DNS
→ CoreDNS
→ mysql-0 Pod IP:3306
→ EBS Volume
```

---

### 87. 패킷 캡처 시 주의

Node 또는 Pod에서 `tcpdump`를 사용하면 흐름을 확인할 수 있다.

하지만 다음이 필요할 수 있다.

- Privileged 권한
- Debug Container
- Node SSH
- 적절한 Interface 선택
- 보안 정책 승인

학습 환경이라도 운영 Cluster에서 무분별한 Privileged Pod 실행은 피한다.

---

### 88. Ephemeral Debug Container

지원 환경에서:

```bash
kubectl debug \
  -n petclinic \
  -it <POD_NAME> \
  --image=nicolaka/netshoot
```

주의:

- Kubernetes Version과 Runtime 지원 확인
- Production 사용 정책 확인
- Debug Container도 NetworkPolicy 영향을 받을 수 있음
- Image 신뢰성 검토

---

### 89. DNS Query 관찰

Debug Image에서:

```bash
dig was-service.petclinic.svc.cluster.local
```

```bash
nslookup was-service
```

```bash
getent hosts was-service
```

도구마다 Resolver 동작이 다를 수 있다.

---

### 90. Connection 확인

```bash
nc -vz was-service 8080
```

HTTP:

```bash
curl -v \
  http://was-service:8080/actuator/health
```

TLS가 아닌 내부 HTTP Service이므로 Scheme을 정확히 사용한다.

---

### 91. Node Route 확인

Worker Node에서:

```bash
ip addr
ip route
ip rule
```

VPC CNI와 Node Network 설정을 분석할 수 있다.

운영 환경에서는 설정을 변경하지 않고 읽기 전용으로 확인한다.

---

### 92. conntrack 확인

Worker Node에서 도구가 설치되어 있다면:

```bash
sudo conntrack -L
```

Connection 수가 매우 많으면 conntrack Table 사용량과 한계를 모니터링해야 한다.

단순 실습에서 임의로 Table을 Flush하면 안 된다.

---

### 93. kube-proxy Log 확인

```bash
kubectl logs \
  -n kube-system \
  "$KUBE_PROXY_POD" \
  --tail=200
```

확인할 내용:

- Proxy Mode
- Configuration 오류
- API Watch 오류
- Rule Sync 오류
- Node 정보

---

### 94. aws-node Log 확인

Container 이름을 확인한 뒤:

```bash
kubectl logs \
  -n kube-system \
  <AWS_NODE_POD> \
  -c aws-node \
  --tail=200
```

NetworkPolicy Agent:

```bash
kubectl logs \
  -n kube-system \
  <AWS_NODE_POD> \
  -c aws-eks-nodeagent \
  --tail=200
```

Version에 따라 Container 이름과 Log 형태가 달라질 수 있다.

---

### 95. VPC CNI 상태 확인

DaemonSet:

```bash
kubectl get daemonset aws-node \
  -n kube-system
```

Pod:

```bash
kubectl get pods \
  -n kube-system \
  -l k8s-app=aws-node \
  -o wide
```

Add-on:

```bash
aws eks describe-addon \
  --cluster-name petclinic-cluster \
  --addon-name vpc-cni \
  --region ap-northeast-2
```

---

### 96. EndpointSlice와 실제 Pod IP 비교

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic \
  -o custom-columns='NAME:.metadata.name,IP:.status.podIP,READY:.status.containerStatuses[*].ready,NODE:.spec.nodeName'
```

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service \
  -o jsonpath='{range .items[*].endpoints[*]}{.addresses[0]}{" ready="}{.conditions.ready}{" node="}{.nodeName}{" zone="}{.zone}{"\n"}{end}'
```

두 결과가 일치하는지 확인한다.

---

### 97. ClusterIP와 Endpoint 연결 확인

```bash
kubectl get service was-service \
  -n petclinic \
  -o custom-columns='NAME:.metadata.name,CLUSTER-IP:.spec.clusterIP,PORT:.spec.ports[*].port,TARGET-PORT:.spec.ports[*].targetPort'
```

EndpointSlice:

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service \
  -o wide
```

---

### 98. DNS Service IP 확인

```bash
kubectl get service kube-dns \
  -n kube-system \
  -o wide
```

Pod `/etc/resolv.conf`의 Nameserver와 비교한다.

```bash
kubectl exec \
  -n petclinic \
  <POD_NAME> \
  -- cat /etc/resolv.conf
```

---

### 99. DNS Service Endpoint 확인

```bash
kubectl get endpointslice \
  -n kube-system \
  -l kubernetes.io/service-name=kube-dns \
  -o wide
```

CoreDNS Pod IP와 비교:

```bash
kubectl get pods \
  -n kube-system \
  -l k8s-app=kube-dns \
  -o wide
```

---

### 100. 자주 발생하는 문제: Service DNS만 실패

증상:

```text
Pod IP 직접 접근 성공
ClusterIP 직접 접근 성공
Service 이름 접근 실패
```

가능한 원인:

- CoreDNS 장애
- `/etc/resolv.conf` 오류
- DNS NetworkPolicy 차단
- Search Domain 문제
- 잘못된 Namespace
- 잘못된 Service 이름

---

### 101. ClusterIP도 실패

```text
Pod IP 직접 접근 성공
ClusterIP 접근 실패
```

가능한 원인:

- kube-proxy 규칙 문제
- Service Port/TargetPort 오류
- Service Proxy Mode 문제
- NetworkPolicy 차이
- EndpointSlice 연결 문제

---

### 102. Pod IP도 실패

가능한 원인:

- Application Listen Port 오류
- Pod Ready가 아님
- NetworkPolicy 차단
- VPC CNI 문제
- Cross-Node Routing 문제
- Security Group/NACL 문제
- Application Process 장애

---

### 103. 특정 Node에서만 실패

가능한 원인:

- 해당 Node의 kube-proxy 문제
- 해당 Node의 aws-node 문제
- Node Route 또는 ENI 문제
- Node Security 설정
- Endpoint가 특정 Zone/Node에만 존재
- conntrack 문제

비교:

```text
동일 테스트를 여러 Node의 Pod에서 실행
```

---

### 104. HPA Scale-out 후 일부 Pod만 실패

가능한 원인:

- 새 Pod Readiness Probe가 부정확
- Application 초기화 지연
- NetworkPolicy Label 누락
- ConfigMap/Secret Mount 오류
- 특정 Node의 CNI 문제
- DB Connection Pool 고갈

EndpointSlice의 Ready 상태와 Pod Log를 함께 확인한다.

---

### 105. DNS Cache와 변경 반영

DNS Cache TTL 때문에 Service나 Headless Endpoint 변경이 즉시 Application에 반영되지 않을 수 있다.

특히 Application 내부 DNS Cache도 고려해야 한다.

Java/JVM DNS Cache 설정이 장시간 유지되면 Stateful Endpoint 변경에 영향을 줄 수 있다.

이번 프로젝트는 Stable Service 이름을 사용해 이 영향을 줄였다.

---

### 106. Nginx DNS Resolution 주의

Nginx Open Source는 Upstream Hostname을 언제 해석하는지 설정에 따라 주의가 필요하다.

Config Load 시 DNS를 해석하고 장시간 유지하는 구성이라면 Backend 변경 반영 방식에 영향을 줄 수 있다.

Kubernetes ClusterIP Service 이름을 사용하면 Service IP 자체가 안정적이므로 Pod Endpoint 변화는 kube-proxy가 처리한다.

```text
Nginx가 기억하는 대상
→ was-service ClusterIP

Backend Pod 변화
→ EndpointSlice와 kube-proxy가 처리
```

이것이 ClusterIP Service 사용의 장점이다.

---

### 107. Headless Service DNS Cache 주의

Headless Service는 DNS가 Pod IP를 반환한다.

Client가 Pod IP를 오래 Cache하면 Pod 교체 시 재조회가 필요할 수 있다.

Stateful Client와 Driver의 DNS 재해석 동작을 확인해야 한다.

---

### 108. Service Mesh와 kube-proxy

Service Mesh를 사용하면 Sidecar 또는 eBPF Data Plane이 Traffic 처리에 추가된다.

예:

```text
Application
→ Sidecar Proxy
→ Service
→ Endpoint
```

일부 eBPF CNI는 kube-proxy를 대체할 수 있다.

이번 프로젝트는 Service Mesh를 사용하지 않았고, `kube-proxy` DaemonSet이 실행 중이었다.

---

### 109. eBPF Service Proxy

Cilium 같은 구현은 eBPF로 Kubernetes Service Load Balancing을 구현하고 kube-proxy를 대체할 수 있다.

장점 예:

- Kernel 내 효율적인 Data Plane
- Observability
- NetworkPolicy 통합
- kube-proxy Replacement

그러나 이번 EKS 프로젝트의 실제 구성은 Amazon VPC CNI와 kube-proxy다.

다른 구현의 장점을 현재 프로젝트에 적용했다고 기록하면 안 된다.

---

### 110. kube-proxy가 없어도 Kubernetes가 동작하는가

Service Data Plane을 대체하는 구현이 있다면 가능하다.

예:

```text
eBPF kube-proxy Replacement
```

하지만 대체 구현 없이 kube-proxy가 사라지면 ClusterIP Service 통신이 실패할 수 있다.

---

### 111. CoreDNS가 없어도 Pod IP 통신은 가능한가

Pod IP를 직접 알고 있고 Network가 정상이라면 가능할 수 있다.

하지만 Service Discovery와 외부 DNS 해석이 크게 제한된다.

실무 Application은 DNS에 의존하므로 CoreDNS 장애는 중요한 Cluster 장애다.

---

### 112. EndpointSlice가 없어도 Service가 동작하는가

현대 Kubernetes Service Proxy와 Controller는 EndpointSlice를 중심으로 Backend 정보를 사용한다.

Selector Service에서 EndpointSlice 생성이 실패하면 Backend 연결이 정상 동작하지 않을 수 있다.

과거 Endpoints API와의 호환 동작은 버전에 따라 다르므로 최신 EndpointSlice를 기준으로 점검한다.

---

### 113. Service Control Plane과 Data Plane

##### Control Plane

```text
API Server
Service Resource
EndpointSlice Controller
CoreDNS Watch
kube-proxy Watch
```

##### Data Plane

```text
Linux Kernel Rule
VPC Routing
CNI Interface
NetworkPolicy Enforcement
실제 Packet
```

장애 분석 시 Control Plane과 Data Plane을 구분한다.

---

### 114. Control Plane 정상, Data Plane 장애

예:

```text
Service YAML 정상
EndpointSlice 정상
DNS 정상

하지만 Packet 전달 실패
```

가능한 원인:

- kube-proxy Rule Sync 실패
- Node Networking 문제
- CNI 문제
- NetworkPolicy
- Security Group
- NACL

---

### 115. Data Plane 정상, DNS Control 문제

```text
Pod IP 성공
ClusterIP 성공
DNS 이름 실패
```

CoreDNS와 Resolver 계층을 확인한다.

---

### 116. 이번 프로젝트의 역할 분리

```text
Amazon VPC CNI
→ Pod에 10.0.x.x VPC IP 할당

CoreDNS
→ was-service 이름을 ClusterIP로 해석

EndpointSlice
→ Ready PetClinic Pod IP 목록

kube-proxy
→ ClusterIP 요청을 Endpoint로 전달

NetworkPolicy Agent
→ Nginx → PetClinic 8080 허용

ALB
→ Nginx Pod IP로 외부 요청 전달
```

---

### 117. 캡처 권장 명령

##### kube-proxy 상태

```bash
kubectl get daemonset kube-proxy \
  -n kube-system
```

권장 파일명:

```text
architecture-05-part1-2-kube-proxy-daemonset.png
```

##### VPC CNI 상태

```bash
kubectl get daemonset aws-node \
  -n kube-system
```

권장 파일명:

```text
architecture-05-part1-2-vpc-cni-daemonset.png
```

##### Service와 EndpointSlice

```bash
kubectl get service,endpointslice \
  -n petclinic
```

권장 파일명:

```text
architecture-05-part1-2-service-endpointslice.png
```

##### CoreDNS

```bash
kubectl get deployment,pods,service \
  -n kube-system \
  -l k8s-app=kube-dns
```

Label로 Deployment가 검색되지 않을 수 있으므로 필요하면 각각 실행한다.

---

### 118. 실습용 통합 확인 명령

```bash
echo '=== Services ==='
kubectl get service -n petclinic -o wide

echo
echo '=== EndpointSlices ==='
kubectl get endpointslice -n petclinic -o wide

echo
echo '=== CoreDNS ==='
kubectl get pods -n kube-system -l k8s-app=kube-dns -o wide

echo
echo '=== kube-proxy ==='
kubectl get daemonset kube-proxy -n kube-system

echo
echo '=== VPC CNI ==='
kubectl get daemonset aws-node -n kube-system
```

---

### 119. 운영 모니터링 항목

##### kube-proxy

- Pod Ready 상태
- Rule Sync 오류
- Sync Latency
- Node별 비정상 여부

##### CoreDNS

- Query Rate
- Error Rate
- SERVFAIL
- Request Latency
- Cache Hit
- Pod CPU/Memory
- Replica 수

##### VPC CNI

- Available IP
- ENI 할당 실패
- IPAM 오류
- Node별 최대 Pod
- Subnet IP 고갈

##### Endpoint

- Ready Endpoint 0
- Endpoint 변화 빈도
- Zone 불균형
- Terminating Endpoint 장기 유지

---

### 120. 운영 Best Practice

##### 120.1 실제 Proxy Mode 기록

Cluster 생성 후 kube-proxy Mode를 확인하고 문서에 기록한다.

##### 120.2 CoreDNS Replica와 분산

CoreDNS Pod를 여러 Node와 AZ에 분산한다.

##### 120.3 DNS Resource Request

CoreDNS에 적절한 CPU/Memory Request와 Limit을 설정한다.

##### 120.4 Subnet IP 모니터링

HPA와 Node 확장 전에 가용 Pod IP를 확인한다.

##### 120.5 Endpoint 0 Alert

핵심 Service의 Ready Endpoint가 0이면 즉시 Alert한다.

##### 120.6 Readiness 정확성

Application이 실제 요청을 처리할 준비가 된 후 Ready가 되도록 한다.

##### 120.7 NetworkPolicy DNS 허용

Default Deny 환경에서 CoreDNS TCP/UDP 53을 명시적으로 허용한다.

##### 120.8 Version Upgrade 검토

Kubernetes Upgrade 시 kube-proxy Mode, EndpointSlice, VPC CNI 호환성을 확인한다.

---

### 121. 자주 하는 오해

#### 오해 1

```text
kube-proxy Process가 모든 패킷을 직접 받아 Proxy한다.
```

정정:

```text
일반 Linux Mode에서는
kube-proxy가 Kernel 규칙을 관리하고
실제 Packet은 Kernel이 처리한다.
```

#### 오해 2

```text
Amazon VPC CNI가 ClusterIP Service Load Balancing도 전부 처리한다.
```

정정:

```text
VPC CNI는 Pod Networking,
kube-proxy는 Service Proxy가 핵심 역할이다.
```

#### 오해 3

```text
CoreDNS가 Pod로 직접 Load Balancing한다.
```

정정:

```text
일반 ClusterIP Service DNS는 ClusterIP를 반환하고,
Service Proxy가 Backend Endpoint를 선택한다.
```

#### 오해 4

```text
Pod가 Running이면 Endpoint에 즉시 포함된다.
```

정정:

```text
Readiness 상태가 중요하다.
```

#### 오해 5

```text
IPVS가 언제나 최신 권장 Mode다.
```

정정:

```text
최신 Kubernetes에서는 IPVS가 Deprecated 흐름이며,
nftables Mode와 배포판 지원 상태를 확인해야 한다.
```

---

### 122. 장애 분석 요약표

| 증상 | 우선 확인 |
|---|---|
| DNS 이름만 실패 | CoreDNS, resolv.conf, DNS Policy |
| ClusterIP 실패 | kube-proxy, Service Port, EndpointSlice |
| Pod IP 실패 | CNI, NetworkPolicy, Application |
| 특정 Node만 실패 | 해당 Node kube-proxy/aws-node |
| HPA 후 일부 실패 | Readiness, EndpointSlice, CNI IP |
| Cross-AZ만 문제 | Route, SG, NACL, CNI |
| DNS 지연 | CoreDNS 부하, Cache, ndots |
| Endpoint 0 | Selector, Label, Readiness |

---

### 123. Part 1-2 핵심 정리

```text
kube-proxy
=
Service와 EndpointSlice를 감시해
Node의 Service 전달 규칙을 관리

iptables/IPVS/nftables
=
Service VIP를 Endpoint로 전달하는 구현 방식

EndpointSlice
=
Backend Pod IP, Port, 상태, Zone 정보

CoreDNS
=
Service와 Pod 이름 해석

Amazon VPC CNI
=
Pod에 VPC IP를 할당하고 네트워크 구성

NetworkPolicy Agent
=
Pod 간 통신 허용·차단 시행
```

이번 프로젝트의 실제 흐름:

```text
Nginx
→ was-service DNS
→ CoreDNS
→ Service ClusterIP
→ kube-proxy 규칙
→ EndpointSlice의 PetClinic Pod
→ VPC CNI 네트워크
→ NetworkPolicy 허용
→ PetClinic
```

가장 중요한 구분:

```text
DNS는 이름을 주소로 바꾼다.

Service Proxy는 Virtual IP를 Endpoint로 바꾼다.

CNI는 Pod가 실제 네트워크에서 통신하게 한다.

NetworkPolicy는 그 통신을 허용하거나 차단한다.
```

---

---

## Part 3. Ingress와 AWS Load Balancer Controller

이 문서는 Part 1-1(Service, DNS, Endpoint)와 Part 1-2(kube-proxy, CoreDNS, VPC CNI)를 이해했다는 전제에서 이어집니다.

### 1. 왜 Service만으로는 부족할까?

Service는 Pod를 안정적으로 접근하기 위한 L4 계층입니다. 하지만 Host 기반 라우팅, Path 기반 라우팅, HTTPS 종료와 같은 L7 기능은 제공하지 않습니다.

예를 들어:

- www.godgpt.cloud → PetClinic
- api.godgpt.cloud → API
- /admin → Admin

이러한 기능을 위해 Ingress를 사용합니다.

### 2. Ingress란?

Ingress는 Kubernetes API Object입니다.

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress
```

Ingress는 실제 트래픽을 처리하지 않습니다. '이런 형태의 진입점을 만들고 싶다'는 Desired State를 선언합니다.

### 3. 누가 ALB를 생성하는가?

정답은 AWS Load Balancer Controller입니다.

흐름:

kubectl apply → API Server → etcd → AWS Load Balancer Controller → AWS API → ALB 생성

### 4. IngressClass

IngressClass는 어떤 Controller가 Ingress를 처리할지 지정합니다.

```yaml
spec:
  ingressClassName: alb
```

이번 프로젝트에서는 `alb`를 사용했습니다.

### 5. Controller Pattern

모든 Kubernetes Controller는 다음 구조를 따릅니다.

Desired State → Current State 비교 → 차이 수정 → 반복(Reconciliation)

Deployment Controller, StatefulSet Controller, HPA Controller, AWS Load Balancer Controller 모두 동일한 패턴을 사용합니다.

### 6. Watch와 Informer

Controller는 API Server를 계속 조회하지 않고 Watch 이벤트를 수신합니다. Informer는 내부 캐시를 유지하여 API Server 부하를 줄입니다.

### 7. Work Queue

변경 이벤트는 Work Queue에 적재된 후 Worker가 순차적으로 처리합니다.

Ingress 생성 → Queue → Reconcile → AWS API 호출

### 8. 이번 프로젝트 흐름

kubectl apply ingress.yaml
↓
API Server
↓
AWS Load Balancer Controller
↓
ELBv2 API
↓
ALB 생성
↓
Listener 생성
↓
Target Group 생성
↓
Ingress ADDRESS 업데이트

### 핵심 정리

- Ingress는 L7 라우팅 규칙이다.
- Ingress 자체는 ALB를 만들지 않는다.
- AWS Load Balancer Controller가 AWS API를 호출하여 ALB를 생성한다.
- IngressClass는 사용할 Controller를 지정한다.
- 모든 Controller는 Reconciliation Loop 기반으로 동작한다.

---

> 이 문서는 기존 `05_ALB_AND_INGRESS_PART1-3.md`에 이어지는 내용이다.

---

### 11. 왜 Kubernetes는 Controller 기반으로 설계되었을까?

Kubernetes는 명령을 즉시 실행하고 끝나는 시스템이 아니라 **항상 원하는 상태(Desired State)를 유지하는 시스템**이다.

예를 들어 Deployment에서 replicas를 3으로 선언하면, Kubernetes는 "지금도 3개인지", "10분 뒤에도 3개인지", "노드 장애 후에도 3개인지"를 계속 확인한다.

```text
Desired State
Replica = 3

↓

현재 Replica = 2

↓

Controller

↓

Pod 1개 생성

↓

Desired State 만족
```

Ingress도 동일한 원리다.

```text
Desired State
ALB 존재

↓

Current State
ALB 없음

↓

AWS Load Balancer Controller

↓

AWS API 호출

↓

ALB 생성
```

Controller는 사용자의 명령을 대신 실행하는 것이 아니라 **선언된 상태를 지속적으로 유지**한다.

---

### 12. Declarative와 Imperative

Kubernetes는 Declarative(선언형) 방식을 기본 철학으로 사용한다.

##### Imperative

사용자가 "무엇을 할지"를 직접 명령한다.

```bash
kubectl scale deployment petclinic --replicas=4
```

##### Declarative

사용자는 원하는 최종 상태만 선언한다.

```yaml
spec:
  replicas: 4
```

적용:

```bash
kubectl apply -f deployment.yaml
```

Controller는 현재 상태와 비교하여 필요한 작업을 스스로 수행한다.

이 철학은 Terraform과도 매우 유사하다.

---

### 13. Watch 메커니즘

Controller는 API Server를 계속 조회(Polling)하지 않는다.

대신 Watch Stream을 유지한다.

```text
API Server
      │
      ▼
 Watch Stream
      │
      ├── ADD
      ├── UPDATE
      └── DELETE
```

Ingress가 생성되면 Watch 이벤트가 발생하고 Controller는 이를 즉시 감지한다.

---

### 14. Informer

Informer는 Controller가 사용하는 캐시 계층이다.

```text
API Server
      │
      ▼
 Reflector
      │
      ▼
 Local Cache
      │
      ▼
 Informer
      │
      ▼
 Controller
```

장점

- API Server 부하 감소
- 빠른 조회
- 여러 Controller가 캐시 공유(Shared Informer)

---

### 15. Work Queue

Informer는 이벤트를 Work Queue에 넣는다.

```text
Ingress 생성

↓

Queue

↓

Worker

↓

Reconcile
```

Queue를 사용하는 이유는 다음과 같다.

- 순차 처리
- 재시도(Retry)
- Rate Limiting
- 동시에 많은 이벤트 발생 시 안정성 확보

---

### 16. Reconciliation Loop

Reconciliation은 Kubernetes의 핵심 동작이다.

```text
Desired State

↓

Current State 조회

↓

차이 발견

↓

필요한 작업 수행

↓

다시 비교

↓

반복
```

이 과정을 Control Loop라고도 부른다.

즉 Kubernetes는 이벤트 기반처럼 보이지만 실제로는 **지속적인 상태 동기화 시스템**이다.

---

### 17. 이번 프로젝트에서의 Controller 흐름

실제 프로젝트에서는 다음 순서로 동작했다.

```text
kubectl apply ingress.yaml

↓

Ingress 생성

↓

API Server 저장

↓

Informer 이벤트 수신

↓

Work Queue 등록

↓

AWS Load Balancer Controller Reconcile

↓

AWS SDK

↓

ELBv2 API

↓

ALB 생성

↓

Listener 생성

↓

Target Group 생성

↓

Target 등록

↓

Ingress Status(Address) 업데이트
```

우리가 실행한 명령은 단 하나였지만, 내부에서는 수많은 Controller 동작이 자동으로 수행되었다.

---

### 18. Kubernetes의 주요 Controller

| Controller | 역할 |
|------------|------|
| Deployment Controller | Replica 유지 |
| ReplicaSet Controller | Pod 개수 유지 |
| StatefulSet Controller | Stateful Pod 관리 |
| EndpointSlice Controller | Backend Endpoint 생성 |
| HPA Controller | Replica 자동 조절 |
| AWS Load Balancer Controller | ALB 생성 및 관리 |

모든 Controller는 동일한 Reconciliation 패턴을 따른다.

---

---

> 이 문서는 기존 `05_ALB_AND_INGRESS_PART1-3.md` 뒤에 이어 붙이는 추가 내용이다.

---

### 19. AWS Load Balancer Controller란?

AWS Load Balancer Controller(ALBC)는 Kubernetes Ingress와 Service를 AWS의 실제 Load Balancer 리소스로 변환하는 Controller이다.

즉, Ingress YAML을 해석하여 다음 AWS 리소스를 자동으로 생성하고 관리한다.

```text
Ingress
    │
    ▼
AWS Load Balancer Controller
    │
    ├── ALB
    ├── Listener
    ├── Listener Rule
    ├── Target Group
    ├── Target 등록
    └── Security Group 수정
```

Controller는 Kubernetes API를 지속적으로 감시(Watch)하며 Desired State와 Current State를 비교한다.

---

### 20. 이번 프로젝트에서의 동작 순서

실제 프로젝트에서는 다음과 같은 흐름이 발생했다.

```text
kubectl apply ingress.yaml

↓

API Server

↓

etcd 저장

↓

Informer 이벤트 수신

↓

Work Queue 등록

↓

Reconcile

↓

AWS SDK

↓

Elastic Load Balancing v2 API

↓

ALB 생성

↓

Listener 생성

↓

Target Group 생성

↓

Pod Target 등록

↓

Ingress ADDRESS 업데이트
```

사용자는 YAML만 적용했지만 나머지 작업은 모두 Controller가 자동 수행했다.

---

### 21. Leader Election

Controller Pod가 여러 개 실행되면 동일한 ALB를 동시에 생성하는 문제가 발생할 수 있다.

이를 방지하기 위해 Leader Election을 사용한다.

```text
Controller A
Leader

Controller B
Standby

Controller C
Standby
```

Leader만 AWS API를 호출하고 나머지는 대기한다.

Leader 장애 시 다른 Controller가 승계한다.

---

### 22. Pod Identity가 필요한 이유

Controller는 AWS API를 호출해야 한다.

하지만 Access Key를 Pod 안에 저장하는 것은 보안상 권장되지 않는다.

이번 프로젝트에서는 **EKS Pod Identity**를 사용하였다.

```text
Controller Pod

↓

ServiceAccount

↓

Pod Identity Association

↓

IAM Role

↓

STS

↓

Temporary Credential

↓

AWS API
```

장점

- Access Key 저장 불필요
- 임시 자격 증명 사용
- IAM Role 최소 권한 적용 가능

---

### 23. Target Group

ALB는 Pod에 직접 요청을 보내지 않는다.

중간에 Target Group을 사용한다.

```text
ALB

↓

Target Group

↓

Nginx Pod
```

이번 프로젝트의 핵심 설정

```yaml
alb.ingress.kubernetes.io/target-type: ip
```

즉 Target Group에는 EC2가 아니라 **Pod IP**가 등록된다.

이는 Amazon VPC CNI가 Pod에 VPC IP를 할당하기 때문에 가능하다.

---

### 24. Instance Target과 IP Target 비교

| 항목 | Instance | IP |
|------|----------|----|
| 등록 대상 | EC2 | Pod |
| NodePort 필요 | O | X |
| Pod 직접 전달 | X | O |
| 이번 프로젝트 | 사용 안 함 | 사용 |

EKS에서는 일반적으로 `target-type: ip` 구성이 더 자연스럽다.

---

### 25. Health Check

ALB는 Target Group의 상태를 지속적으로 확인한다.

```text
ALB

↓

Health Check

↓

Nginx

↓

HTTP 200

↓

Healthy
```

Health Check가 반복 실패하면 Target은 자동으로 제외된다.

대표 설정

- Path
- Interval
- Timeout
- Healthy Threshold
- Unhealthy Threshold

---

### 26. Annotation의 의미

Ingress에는 다양한 Annotation이 존재한다.

예를 들어

```yaml
alb.ingress.kubernetes.io/target-type: ip
```

은 Controller가 AWS API 호출 시 Target Group을 IP 방식으로 생성하도록 지시한다.

즉 Annotation은 단순 메모가 아니라 Controller 동작을 결정하는 설정이다.

---

### 27. 이번 프로젝트 적용 예

우리 프로젝트에서는 다음과 같은 구성으로 외부 요청이 전달되었다.

```text
Client

↓

Route53

↓

ALB

↓

Listener :443

↓

Target Group

↓

Nginx Pod

↓

was-service

↓

PetClinic Pod

↓

mysql-service

↓

MySQL
```

---

### 28. 자주 발생하는 문제

#### ADDRESS가 Pending

원인 후보

- Controller 미설치
- IngressClass 오류
- IAM 권한 부족
- Pod Identity 문제

#### Target Unhealthy

원인 후보

- Health Check Path 오류
- Service Port 오류
- Pod Ready 실패
- NetworkPolicy 차단

#### ALB 생성 실패

확인 순서

1. Controller Pod
2. Controller Log
3. Pod Identity
4. IAM Policy
5. Subnet Tag
6. Security Group

---

### 29. 운영 Best Practice

- IngressClass를 명확히 지정한다.
- Pod Identity를 사용하고 Access Key를 저장하지 않는다.
- Health Check Path는 실제 서비스 상태를 반영하도록 구성한다.
- Annotation은 공식 문서 기준으로 관리한다.
- Controller 로그를 함께 확인하는 습관을 가진다.

---

### 30. 핵심 요약

```text
Ingress
=
원하는 L7 진입 규칙

AWS Load Balancer Controller
=
Ingress를 AWS 리소스로 변환

Pod Identity
=
AWS API를 안전하게 호출하기 위한 인증 방식

Target Group
=
ALB와 Pod 사이의 중간 계층

Health Check
=
정상 Pod만 트래픽 수신

Annotation
=
Controller 동작을 결정하는 설정
```

이번 프로젝트의 핵심은 단순히 ALB를 생성한 것이 아니라,

**Kubernetes Controller Pattern과 AWS API가 어떻게 연결되는지 직접 경험했다는 점**이다.

---

이번 프로젝트에서 Ingress의 대부분의 동작은 Annotation으로 제어하였다.
AWS Load Balancer Controller는 Ingress 객체를 감시하면서 Annotation 값을 해석하고,
이를 AWS ELBv2 API 호출 옵션으로 변환한다.

대표 Annotation 예시

```yaml
alb.ingress.kubernetes.io/scheme: internet-facing
alb.ingress.kubernetes.io/target-type: ip
alb.ingress.kubernetes.io/listen-ports: '[{"HTTP":80},{"HTTPS":443}]'
alb.ingress.kubernetes.io/certificate-arn: arn:aws:acm:...
alb.ingress.kubernetes.io/ssl-redirect: "443"
alb.ingress.kubernetes.io/healthcheck-path: /actuator/health
```

각 Annotation은 단순 메모가 아니라 Controller의 동작을 바꾸는 입력값이다.

---


개념적인 흐름은 다음과 같다.

```text
Ingress YAML
        │
        ▼
AWS Load Balancer Controller
        │
        ▼
Annotation 해석
        │
        ├─ scheme → CreateLoadBalancer
        ├─ target-type → CreateTargetGroup
        ├─ certificate-arn → CreateListener(HTTPS)
        ├─ listen-ports → Listener 생성
        └─ healthcheck-path → Target Group Health Check
```

즉 YAML 한 줄이 실제 AWS 리소스의 속성으로 이어진다.

---


AWS Load Balancer Controller는 내부적으로 TargetGroupBinding 사용자 정의 리소스(CRD)를 활용한다.

역할

```text
AWS Target Group
        │
        ▼
TargetGroupBinding
        │
        ▼
Service
        │
        ▼
Pod
```

일반적인 Ingress 사용자는 직접 생성할 일이 거의 없지만,
문제 분석 시 존재 여부를 확인하면 도움이 된다.

확인 예시

```bash
kubectl get targetgroupbinding -A
```

---

### 34. Security Group 자동 관리

Controller는 필요한 경우 ALB Security Group과 Node Security Group 규칙을 자동으로 조정한다.

개념

```text
ALB
   │ 443
   ▼
Node / Pod
```

권한이 부족하면 ALB 생성은 되었더라도 Target 등록이나 통신이 실패할 수 있다.

---

### 35. Controller 로그 분석

장애 발생 시 가장 먼저 확인해야 하는 로그는 AWS Load Balancer Controller이다.

```bash
kubectl logs   -n kube-system   deployment/aws-load-balancer-controller
```

확인 포인트

- Reconcile 실패
- IAM 권한 오류
- AWS API 호출 실패
- Subnet 검색 실패
- Target Group 생성 실패

---

### 36. 실제 프로젝트 확인 명령

Ingress

```bash
kubectl describe ingress -n petclinic
```

IngressClass

```bash
kubectl get ingressclass
```

TargetGroupBinding

```bash
kubectl get targetgroupbinding -A
```

Controller

```bash
kubectl get deployment aws-load-balancer-controller -n kube-system
```

로그

```bash
kubectl logs deployment/aws-load-balancer-controller   -n kube-system
```

---

### 37. 발표에서 설명할 흐름

이번 프로젝트는 아래 흐름을 이해하는 것이 핵심이다.

```text
사용자

↓

Route53

↓

ALB

↓

Listener(443)

↓

Target Group(IP)

↓

Nginx Pod

↓

was-service

↓

PetClinic Pod

↓

mysql-service

↓

MySQL StatefulSet

↓

Amazon EBS
```

그리고 ALB 자체는 다음 흐름으로 생성된다.

```text
kubectl apply

↓

Ingress 생성

↓

API Server

↓

AWS Load Balancer Controller

↓

AWS SDK

↓

ELBv2 API

↓

ALB 생성

↓

Target Group 생성

↓

Listener 생성

↓

Target 등록

↓

Ingress ADDRESS 갱신
```

---

### 38. 실무 체크리스트

ALB가 생성되지 않는다면 다음 순서로 확인한다.

1. IngressClass가 올바른가?
2. aws-load-balancer-controller Pod가 Running인가?
3. Pod Identity/IAM Role 권한은 충분한가?
4. Public Subnet 태그가 올바른가?
5. ACM 인증서 ARN이 유효한가?
6. Controller 로그에 AWS API 오류가 없는가?
7. `kubectl describe ingress`에 Event가 기록되는가?

---

### 39. 이번 프로젝트 핵심 정리

이 프로젝트에서 중요한 것은 단순히 ALB를 생성한 것이 아니다.

- Ingress는 Desired State를 선언한다.
- AWS Load Balancer Controller는 이를 감시한다.
- Controller는 AWS SDK를 통해 ELBv2 API를 호출한다.
- ALB, Listener, Target Group이 자동으로 생성된다.
- Target Group은 `target-type: ip`로 Pod를 직접 등록한다.
- Pod Identity를 사용하여 안전하게 AWS API를 호출한다.
- 최종적으로 Route53 → ALB → Nginx → PetClinic → MySQL 구조가 완성된다.

이 흐름을 설명할 수 있다면 AWS EKS Ingress의 전체 동작 원리를 이해한 것으로 볼 수 있다.

---

## Part 4. PetClinic 프로젝트 실제 적용

이 절은 앞선 개념을 PetClinic EKS 3-Tier 프로젝트의 실제 요청 흐름과 연결한다.

### 4.1 최종 요청 경로

```text
사용자
  │ HTTPS 443
  ▼
Route 53
  │ Alias
  ▼
Application Load Balancer
  │ TLS Termination
  │ HTTP 80
  ▼
Nginx Pod
  │ HTTP 8080
  ▼
was-service
  ▼
PetClinic Pod
  │ TCP 3306
  ▼
mysql-service
  ▼
mysql-0
  ▼
PVC → PV → EBS gp3
```

외부에서는 HTTPS를 사용하지만 ALB에서 TLS를 종료한 뒤 Nginx로는 HTTP 요청을 전달한다. 이 구분은 이후 `X-Forwarded-*` 헤더 문제와 직접 연결된다.

### 4.2 프로젝트 Ingress 예시

아래 YAML은 프로젝트에서 사용한 설정을 공개 문서용으로 정리한 형태다. 계정 ID, 인증서 ID, Subnet ID와 같은 값은 Placeholder로 표시한다.

```yaml
apiVersion: networking.k8s.io/v1
kind: Ingress

metadata:
  name: petclinic-ingress
  namespace: petclinic

  annotations:
    alb.ingress.kubernetes.io/scheme: internet-facing
    alb.ingress.kubernetes.io/target-type: ip

    alb.ingress.kubernetes.io/listen-ports: >-
      [{"HTTP":80},{"HTTPS":443}]

    alb.ingress.kubernetes.io/certificate-arn: >-
      arn:aws:acm:ap-northeast-2:<ACCOUNT_ID>:certificate/<CERTIFICATE_ID>

    alb.ingress.kubernetes.io/ssl-redirect: "443"
    alb.ingress.kubernetes.io/healthcheck-path: /nginx-health
    alb.ingress.kubernetes.io/success-codes: "200"

spec:
  ingressClassName: alb

  rules:
    - host: www.godgpt.cloud

      http:
        paths:
          - path: /
            pathType: Prefix

            backend:
              service:
                name: nginx-service

                port:
                  number: 80
```

실제 저장소에서는 `manifests/ingress/ingress.yaml`을 최종 기준으로 삼는다.

### 4.3 Annotation과 AWS 리소스 연결

| Annotation | 프로젝트 의미 | AWS 결과 |
|---|---|---|
| `scheme: internet-facing` | 인터넷 공개 ALB | Public Subnet에 ALB 배치 |
| `target-type: ip` | Pod IP 직접 Target 등록 | Nginx Pod IP가 Target Group에 등록 |
| `listen-ports` | HTTP 80, HTTPS 443 Listener | Listener 2개 구성 |
| `certificate-arn` | ACM 인증서 사용 | HTTPS Listener에 인증서 연결 |
| `ssl-redirect: "443"` | HTTP 요청을 HTTPS로 전환 | HTTP Listener Redirect Action |
| `healthcheck-path` | Nginx 상태 확인 | Target Group Health Check 경로 |
| `success-codes` | 정상 응답 코드 | HTTP 200을 Healthy로 판단 |

Annotation 값은 모두 문자열이다. JSON 형태 설정도 YAML 안에서는 문자열로 전달된다.

### 4.4 `target-type: ip`의 의미

```text
Instance Target

ALB
→ Worker Node:NodePort
→ Service
→ Pod
```

```text
IP Target

ALB
→ Nginx Pod IP:80
```

이번 프로젝트는 Amazon VPC CNI를 사용하므로 Pod가 VPC에서 라우팅 가능한 Private IP를 가진다. Controller는 `nginx-service`가 선택한 Ready Pod를 확인하고 해당 Pod IP를 Target Group에 등록한다.

### 4.5 HTTPS와 TLS Termination

```text
Client
→ 암호화된 HTTPS
→ ALB 443 Listener
→ ACM 인증서 검증 및 TLS 종료
→ 평문 HTTP
→ Nginx
```

장점:

- 인증서 Private Key를 Pod에 배포하지 않음
- 인증서 갱신을 ACM과 ALB에서 관리
- Nginx Image와 TLS 설정 분리
- HTTP 요청 처리 부담을 ALB와 분담

주의:

- Backend가 원래 요청 Scheme을 알 수 있도록 Forwarded Header 필요
- VPC 내부 평문 구간을 허용할지 보안 요구사항에 따라 판단
- End-to-End TLS가 필요하면 Backend HTTPS 구성을 별도로 설계

### 4.6 Route 53 Alias

```text
www.godgpt.cloud
→ Route 53 Alias A Record
→ ALB DNS Name
```

ALB의 IP는 고정된 단일 주소가 아니므로 ALB DNS 이름을 직접 관리하지 않고 Route 53 Alias Record를 사용한다.

### 4.7 AWS Load Balancer Controller 권한 흐름

이번 프로젝트는 EKS Pod Identity를 사용했다.

```text
aws-load-balancer-controller Pod
  │
  ▼
Kubernetes ServiceAccount
  │
  ▼
Pod Identity Association
  │
  ▼
IAM Role
  │ 임시 자격 증명
  ▼
AWS API
  │
  ├── ELBv2
  ├── EC2
  ├── ACM 조회
  └── Security Group 관리
```

Access Key와 Secret Key를 Pod 환경변수나 Secret에 직접 저장하지 않는다.

### 4.8 ALB 생성과 동기화 과정

아래 순서는 개념적 흐름이다. 실제 AWS API 호출의 세부 순서와 재시도는 Controller 버전과 현재 상태에 따라 달라질 수 있다.

```text
kubectl apply

↓

Ingress가 API Server에 저장됨

↓

AWS Load Balancer Controller가 변경 감지

↓

Ingress, Service, Endpoint, IngressClass와 Annotation 분석

↓

필요한 AWS 리소스 모델 계산

↓

ALB / Listener / Rule / Target Group / Security Group 생성 또는 수정

↓

Ready Nginx Pod IP를 Target으로 등록

↓

Health Check

↓

Ingress Status의 ADDRESS 갱신
```

### 4.9 TargetGroupBinding

AWS Load Balancer Controller는 Target Group과 Kubernetes Backend를 연결하기 위해 `TargetGroupBinding` CRD를 제공한다.

확인:

```bash
kubectl get targetgroupbinding \
  -A
```

상세:

```bash
kubectl describe targetgroupbinding \
  -n petclinic \
  <TARGET_GROUP_BINDING_NAME>
```

직접 생성하는 고급 사용 사례도 있지만, 일반 Ingress 사용자는 Controller가 만든 관계를 확인하고 문제를 진단하는 용도로 먼저 이해하면 된다.

### 4.10 Security Group 관리

기본 자동 구성에서는 Controller가 ALB Frontend Security Group과 Backend 통신 규칙을 관리할 수 있다.

```text
Internet
→ ALB Frontend Security Group
→ Controller가 관리하는 Backend 허용 규칙
→ Nginx Pod 또는 Node ENI
```

사용자 지정 Frontend Security Group을 Annotation으로 지정하면 Backend Security Group 규칙을 직접 관리해야 할 수 있다. Controller의 자동 관리 옵션과 현재 버전을 반드시 확인한다.

### 4.11 NetworkPolicy와 함께 보는 요청 경로

AWS Security Group이 통과해도 Kubernetes NetworkPolicy가 차단하면 요청은 실패한다.

```text
ALB
→ AWS Security Group 허용
→ VPC Network
→ NetworkPolicy 허용
→ Nginx Pod
```

프로젝트의 허용 경로:

```text
ALB → Nginx TCP 80
Nginx → PetClinic TCP 8080
PetClinic → MySQL TCP 3306
Pod → CoreDNS TCP/UDP 53
```

### 4.12 `X-Forwarded-*` 헤더 장애

HTTPS 적용 후 Owner 추가 기능에서 다음 오류가 발생했다.

```text
400 Bad Request
The plain HTTP request was sent to HTTPS port
```

원래 구성:

```nginx
proxy_set_header X-Forwarded-Proto $scheme;
```

ALB에서 TLS를 종료한 뒤 Nginx로는 HTTP가 전달되므로 Nginx의 `$scheme`은 `http`였다.

```text
외부 요청
https

ALB → Nginx
http

Nginx $scheme
http
```

이 값을 Spring Boot에 전달하자 애플리케이션이 원래 요청을 HTTP로 오해하고 잘못된 Redirect URL을 생성했다.

수정:

```nginx
proxy_set_header Host              $host;
proxy_set_header X-Real-IP         $remote_addr;
proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
proxy_set_header X-Forwarded-Port  $http_x_forwarded_port;
proxy_set_header X-Forwarded-Host  $http_x_forwarded_host;
```

핵심은 Nginx가 새 값을 만들어 덮어쓰는 것이 아니라 ALB가 전달한 원래 Client 요청 정보를 PetClinic까지 이어주는 것이다.

### 4.13 Nginx ConfigMap 분리

초기에는 `nginx.conf`가 Docker Image 안에 있었다.

```text
설정 수정
→ Image 재빌드
→ ECR Push
→ Deployment Image 변경
→ Rolling Update
```

이후 ConfigMap으로 분리했다.

```text
ConfigMap
→ nginx.conf
→ volumeMount
→ /etc/nginx/nginx.conf
```

예:

```yaml
volumeMounts:
  - name: nginx-config
    mountPath: /etc/nginx/nginx.conf
    subPath: nginx.conf
    readOnly: true

volumes:
  - name: nginx-config
    configMap:
      name: petclinic-nginx-config
```

이 구조로 Proxy Header, Timeout, Health Endpoint를 Image와 독립적으로 관리할 수 있게 됐다.

### 4.14 ConfigMap Mount 트러블슈팅

커스텀 Nginx Image의 메인 설정이 `/etc/nginx/conf.d/*.conf`를 Include하지 않는데 `default.conf`만 Mount하면 설정이 적용되지 않을 수 있다.

증상:

```text
/nginx-health
→ 404

Readiness Probe
→ 실패

새 Nginx Pod
→ 재시작 또는 Ready 실패
```

해결 방향:

- 실제 실행 중인 `/etc/nginx/nginx.conf` 확인
- `nginx -T`로 최종 설정 출력
- 메인 설정 파일을 정확한 경로에 Mount
- `subPath`와 ConfigMap Key 일치 확인
- Rollout 후 새 Pod에서 `/nginx-health` 직접 검증

확인:

```bash
kubectl exec \
  -n petclinic \
  <NGINX_POD> \
  -- nginx -T
```

```bash
kubectl exec \
  -n petclinic \
  <NGINX_POD> \
  -- wget -S -O- \
  http://127.0.0.1/nginx-health
```

### 4.15 최종 검증

외부 HTTPS:

```bash
curl -I \
  https://www.godgpt.cloud
```

기대:

```text
HTTP/2 200
```

Nginx에서 PetClinic:

```bash
NGINX_POD=$(kubectl get pod \
  -n petclinic \
  -l app.kubernetes.io/name=nginx \
  -o jsonpath='{.items[0].metadata.name}')

kubectl exec \
  -n petclinic \
  "$NGINX_POD" \
  -- wget -qO- \
  http://was-service:8080/actuator/health
```

기대:

```json
{"status":"UP"}
```

애플리케이션 쓰기 경로:

```text
Add Owner
→ Redirect 정상
→ MySQL 저장
→ Owner 조회
```

---

## Part 5. 트러블슈팅 가이드

### 5.1 Ingress `ADDRESS`가 비어 있음

```bash
kubectl get ingress \
  -n petclinic
```

점검 순서:

1. `ingressClassName: alb`
2. AWS Load Balancer Controller Deployment와 Pod
3. Controller 로그
4. Pod Identity Association
5. IAM Policy
6. Public Subnet Tag
7. Annotation 문법
8. AWS Service Quota

```bash
kubectl describe ingress \
  -n petclinic \
  petclinic-ingress
```

```bash
kubectl logs \
  -n kube-system \
  deployment/aws-load-balancer-controller \
  --tail=200
```

### 5.2 `AccessDenied` 또는 `UnauthorizedOperation`

가능한 원인:

- Controller ServiceAccount와 Pod Identity Association 불일치
- IAM Role Trust Policy 오류
- IAM Policy에 필요한 ELBv2/EC2 권한 부족
- 잘못된 Cluster 또는 Namespace에 Association 생성

확인:

```bash
kubectl get deployment \
  -n kube-system \
  aws-load-balancer-controller \
  -o jsonpath='{.spec.template.spec.serviceAccountName}{"\n"}'
```

```bash
aws eks list-pod-identity-associations \
  --cluster-name petclinic-cluster \
  --region ap-northeast-2
```

### 5.3 Subnet을 찾지 못함

점검:

```text
Public Subnet A/C
kubernetes.io/role/elb=1
kubernetes.io/cluster/petclinic-cluster=shared
```

Internet-facing ALB는 Internet Gateway Route가 있는 Public Subnet을 사용해야 한다.

### 5.4 Target Group에 Target이 없음

확인:

```bash
kubectl get service nginx-service \
  -n petclinic \
  -o yaml
```

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=nginx \
  --show-labels \
  -o wide
```

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=nginx-service \
  -o wide
```

주요 원인:

- Service Selector와 Pod Label 불일치
- Nginx Pod가 Ready가 아님
- Service Port 오류
- Controller가 Backend Endpoint를 읽지 못함

### 5.5 Target이 `unhealthy`

주요 원인:

- 잘못된 Health Check Path
- Nginx가 404 또는 5xx 반환
- Health Check Port 불일치
- Security Group 차단
- NetworkPolicy 차단
- Pod Ready 실패
- Nginx 설정 미적용

Pod 내부 확인:

```bash
kubectl exec \
  -n petclinic \
  <NGINX_POD> \
  -- wget -S -O- \
  http://127.0.0.1/nginx-health
```

AWS Target Health:

```bash
aws elbv2 describe-target-health \
  --target-group-arn <TARGET_GROUP_ARN> \
  --region ap-northeast-2
```

### 5.6 HTTP 502

```text
ALB → Nginx는 성공
Nginx → PetClinic 실패 가능성
```

확인:

```bash
kubectl exec \
  -n petclinic \
  <NGINX_POD> \
  -- wget -S -O- \
  http://was-service:8080/actuator/health
```

주요 원인:

- `was-service` DNS 실패
- PetClinic Ready Endpoint 없음
- NetworkPolicy 차단
- Nginx Upstream Port 오류
- PetClinic 기동 실패

### 5.7 HTTP 503

주요 원인:

- Healthy Target 0개
- Target 등록 직후 `initial`
- Rolling Update 중 Ready Pod 부족
- Target Group Listener Rule 연결 오류

### 5.8 Redirect Loop 또는 잘못된 Scheme

점검:

```text
ALB가 전달한 X-Forwarded-Proto
Nginx가 PetClinic으로 넘기는 Header
Spring Boot Forwarded Header 처리
Redirect URL의 Scheme과 Port
```

원래 요청의 Scheme을 중간 Proxy가 덮어쓰지 않는 것이 핵심이다.

### 5.9 ACM 오류

확인:

- 인증서 Region이 ALB와 동일한 `ap-northeast-2`
- 인증서 Status가 `ISSUED`
- Domain 또는 Wildcard가 `www.godgpt.cloud`와 일치
- ARN 오탈자 없음
- Controller IAM Role에 인증서 조회 권한이 필요한 구성인지 확인

### 5.10 Route 53 연결 오류

확인:

```bash
dig www.godgpt.cloud
```

```bash
nslookup www.godgpt.cloud
```

점검:

- Public Hosted Zone
- Alias A Record
- 대상 ALB
- Record Name
- 브라우저 또는 Local DNS Cache

### 5.11 NetworkPolicy 적용 후 외부 접속 실패

확인:

- Nginx Pod에 적용되는 Ingress Policy
- TCP 80 허용
- ALB 또는 VPC Source 범위
- DNS Egress
- Nginx → PetClinic Egress와 PetClinic Ingress
- PetClinic → MySQL Egress와 MySQL Ingress

### 5.12 빠른 진단 흐름

```text
DNS가 ALB를 가리키는가?

↓

Ingress ADDRESS가 존재하는가?

↓

ALB Listener가 80/443에 존재하는가?

↓

Listener Rule이 Target Group을 가리키는가?

↓

Target이 Healthy인가?

↓

Nginx Pod가 Ready인가?

↓

nginx-service Endpoint가 존재하는가?

↓

Nginx → was-service 통신이 가능한가?

↓

PetClinic → MySQL 통신이 가능한가?

↓

Redirect Header가 올바른가?
```

---

## Part 6. 운영 설계와 개선안

### 6.1 ALB Access Log

S3로 Access Log를 저장하면 다음을 분석할 수 있다.

- Client IP
- 요청 경로
- 응답 코드
- Target 처리 시간
- 선택된 Target
- User-Agent
- TLS 정보

로그 저장 비용, S3 Lifecycle, 개인정보와 보존 정책을 함께 설계한다.

### 6.2 CloudWatch Metric과 Alert

주요 Metric:

- `RequestCount`
- `TargetResponseTime`
- `HTTPCode_ELB_4XX_Count`
- `HTTPCode_ELB_5XX_Count`
- `HTTPCode_Target_4XX_Count`
- `HTTPCode_Target_5XX_Count`
- `HealthyHostCount`
- `UnHealthyHostCount`

권장 Alert:

```text
HealthyHostCount = 0
UnHealthyHostCount > 0
Target 5xx 급증
TargetResponseTime 급증
Controller Reconcile Error
```

### 6.3 AWS WAF

Internet-facing ALB에는 AWS WAF를 검토할 수 있다.

- SQL Injection
- XSS
- 악성 Bot
- Rate-based Rule
- 관리형 Rule Group

WAF는 Application 수정 없이 ALB 앞에서 일부 Web 공격을 필터링할 수 있지만, Application 보안을 대체하지 않는다.

### 6.4 Shield와 DDoS

ALB는 AWS Shield Standard의 기본 보호를 받을 수 있다. 더 높은 수준의 보호와 지원이 필요한 조직은 Shield Advanced를 검토한다.

### 6.5 TLS Policy

HTTPS Listener에는 적절한 Security Policy를 선택한다.

고려 항목:

- 지원할 TLS Version
- Legacy Client 호환성
- Cipher Suite
- 조직 보안 기준
- 정기적 Policy 검토

### 6.6 End-to-End TLS

현재 구성:

```text
Client → HTTPS → ALB → HTTP → Nginx
```

더 높은 내부 보안 요구가 있다면:

```text
Client → HTTPS → ALB → HTTPS → Nginx
```

를 검토한다.

대신 인증서 관리, Backend Protocol, Health Check, 운영 복잡성이 증가한다.

### 6.7 Deregistration Delay

Rolling Update 중 기존 Target은 즉시 끊기지 않고 `draining` 상태를 거칠 수 있다.

요청 특성에 맞게 Target Group Deregistration Delay를 조정한다.

너무 짧으면 처리 중 요청이 끊길 수 있고, 너무 길면 Rollout과 Scale-in이 느려진다.

### 6.8 Idle Timeout

긴 요청, Streaming, WebSocket을 사용한다면 ALB Idle Timeout과 Nginx Proxy Timeout을 함께 조정한다.

```text
ALB Idle Timeout
Nginx proxy_read_timeout
Application Request Timeout
Client Timeout
```

한 계층만 변경하면 예상치 못한 중단이 남을 수 있다.

### 6.9 Multi-AZ와 Pod 분산

ALB는 Public Subnet A/C에 배치했지만 Backend Pod가 한 AZ에 몰리면 전체 경로의 가용성이 낮아진다.

검토:

- Topology Spread Constraints
- Pod Anti-Affinity
- 여러 AZ Worker Node
- PodDisruptionBudget
- HPA 최소 Replica
- Node Drain 시 가용성

### 6.10 Controller Upgrade

AWS Load Balancer Controller Upgrade 전 확인:

- Release Note
- 지원 Kubernetes Version
- Helm Chart Version
- CRD 변경
- IAM Policy 변경
- Annotation Deprecated 여부
- `helm upgrade` 시 CRD 별도 적용 필요 여부
- Rollback 절차

### 6.11 Ingress와 Gateway API

Kubernetes에서는 Gateway API가 Ingress보다 확장된 Traffic Routing API를 제공한다.

현재 프로젝트는 Ingress를 사용했지만 다음 요구가 커지면 Gateway API를 검토할 수 있다.

- 역할 분리
- 복잡한 Route
- 여러 Protocol
- 더 명시적인 정책 연결
- 조직 단위 Gateway 공유

기존 Ingress를 무조건 교체해야 한다는 뜻은 아니다. Controller와 조직 표준, 기능 요구에 따라 선택한다.

### 6.12 Secret과 인증서

ACM을 사용하면 ALB 인증서 Private Key를 Kubernetes Secret에 저장할 필요가 없다.

Application 내부 mTLS 또는 Backend TLS를 구성하면 Kubernetes Secret, ACM Private CA 또는 외부 Secret 관리 방식을 별도로 설계해야 한다.

### 6.13 Tag와 비용 관리

Controller가 생성하는 AWS 리소스에 Project, Environment, Owner Tag를 부여한다.

```text
Project=petclinic
Environment=lab
ManagedBy=aws-load-balancer-controller
```

ALB, LCU, 데이터 처리량, Public IPv4와 로그 저장 비용을 확인한다.

### 6.14 삭제 순서

Ingress를 삭제하면 Controller가 관리하던 ALB 리소스를 정리한다.

프로젝트 종료 전:

```text
DNS Record 확인
Ingress 삭제
ALB 삭제 확인
Target Group 삭제 확인
Security Group 정리 확인
ACM 유지 여부 결정
Route 53 유지 여부 결정
```

Controller 또는 IAM 권한을 먼저 제거하면 ALB 정리가 실패할 수 있으므로 관리 리소스의 삭제 순서를 고려한다.

---

## 부록 A. 확인 명령어 모음

### Kubernetes 상태

```bash
kubectl get ingress \
  -n petclinic \
  -o wide
```

```bash
kubectl describe ingress \
  -n petclinic \
  petclinic-ingress
```

```bash
kubectl get ingressclass
```

```bash
kubectl get service,endpointslice \
  -n petclinic
```

```bash
kubectl get targetgroupbinding \
  -A
```

### Controller

```bash
kubectl get deployment,pods \
  -n kube-system \
  -l app.kubernetes.io/name=aws-load-balancer-controller
```

```bash
kubectl logs \
  -n kube-system \
  deployment/aws-load-balancer-controller \
  --tail=200
```

```bash
kubectl get deployment \
  -n kube-system \
  aws-load-balancer-controller \
  -o jsonpath='{.spec.template.spec.serviceAccountName}{"\n"}'
```

### Pod Identity

```bash
aws eks list-pod-identity-associations \
  --cluster-name petclinic-cluster \
  --region ap-northeast-2
```

### ALB와 Target Group

```bash
aws elbv2 describe-load-balancers \
  --region ap-northeast-2
```

```bash
aws elbv2 describe-listeners \
  --load-balancer-arn <ALB_ARN> \
  --region ap-northeast-2
```

```bash
aws elbv2 describe-rules \
  --listener-arn <LISTENER_ARN> \
  --region ap-northeast-2
```

```bash
aws elbv2 describe-target-groups \
  --load-balancer-arn <ALB_ARN> \
  --region ap-northeast-2
```

```bash
aws elbv2 describe-target-health \
  --target-group-arn <TARGET_GROUP_ARN> \
  --region ap-northeast-2
```

### ACM과 DNS

```bash
aws acm list-certificates \
  --region ap-northeast-2
```

```bash
dig www.godgpt.cloud
```

```bash
nslookup www.godgpt.cloud
```

```bash
openssl s_client \
  -connect www.godgpt.cloud:443 \
  -servername www.godgpt.cloud
```

### HTTP 검증

```bash
curl -I \
  http://www.godgpt.cloud
```

```bash
curl -I \
  https://www.godgpt.cloud
```

```bash
curl -v \
  https://www.godgpt.cloud
```

---

## 부록 B. 면접 질문과 답변 포인트

### 1. Service와 Ingress의 차이는 무엇인가?

Service는 Pod 집합에 안정적인 네트워크 Endpoint를 제공한다. Ingress는 HTTP/HTTPS 요청을 Host와 Path 기준으로 Service에 연결하는 L7 Routing 규칙이다.

### 2. Ingress만 생성하면 실제 Load Balancer가 만들어지는가?

Ingress는 Desired State를 선언할 뿐이다. 실제 구현은 Ingress Controller가 담당한다. 이번 프로젝트에서는 AWS Load Balancer Controller가 ALB를 생성했다.

### 3. IngressClass는 왜 필요한가?

Cluster에 여러 Ingress Controller가 공존할 수 있으므로 특정 Ingress를 어느 Controller가 처리할지 지정한다. 프로젝트에서는 `ingressClassName: alb`를 사용했다.

### 4. Kubernetes Controller Pattern을 설명해 달라.

Controller는 API Server의 현재 상태를 감시하고 선언된 Desired State와 비교해 차이를 줄이는 Control Loop다. Watch, Cache/Informer, Work Queue, Reconcile 구조로 구현된다.

### 5. AWS Load Balancer Controller는 어떤 리소스를 관리하는가?

Ingress 또는 LoadBalancer Service를 바탕으로 ALB/NLB, Listener, Rule, Target Group, Target 등록과 Security Group 관련 구성을 관리한다.

### 6. 이번 프로젝트에서 Controller가 AWS API를 호출할 권한은 어떻게 부여했는가?

EKS Pod Identity를 사용했다. Controller ServiceAccount와 IAM Role을 Pod Identity Association으로 연결하고 임시 자격 증명으로 AWS API를 호출하게 했다.

### 7. IRSA와 Pod Identity의 차이는 무엇인가?

IRSA는 IAM OIDC Provider와 ServiceAccount Annotation을 사용한다. Pod Identity는 Agent와 Association을 사용하며 OIDC Provider 및 Role Annotation을 직접 구성하지 않아도 된다.

### 8. `target-type: ip`를 사용한 이유는 무엇인가?

Amazon VPC CNI가 Pod에 VPC IP를 부여하므로 ALB가 Nginx Pod IP를 Target Group에 직접 등록할 수 있다. NodePort를 경유하는 Instance Mode보다 경로가 단순하다.

### 9. Listener, Rule, Target Group 관계를 설명해 달라.

Listener가 Protocol과 Port에서 요청을 받고, Listener Rule이 Host/Path 조건을 평가한 뒤, 선택된 Target Group의 Healthy Target으로 요청을 Forward한다.

### 10. ALB Health Check와 Kubernetes Readiness Probe 차이는 무엇인가?

Readiness Probe는 kubelet이 Pod를 Service Endpoint로 사용할 준비가 됐는지 판단한다. ALB Health Check는 ALB가 Target Group Target으로 요청을 보낼 수 있는지 판단한다.

### 11. TLS Termination은 어디에서 이루어지는가?

프로젝트에서는 ALB HTTPS Listener에서 ACM 인증서로 TLS를 종료한다. 이후 Nginx로는 HTTP 요청을 전달한다.

### 12. Backend가 HTTP인데 Spring Boot는 원래 요청이 HTTPS였다는 것을 어떻게 아는가?

ALB가 `X-Forwarded-Proto`, `X-Forwarded-Port`, `X-Forwarded-Host` 등을 전달하고 Nginx가 이를 PetClinic까지 보존한다.

### 13. 실제로 발생한 Redirect 오류의 원인은 무엇이었는가?

Nginx가 `X-Forwarded-Proto`에 `$scheme`을 설정해 내부 HTTP Scheme을 전달했다. Spring Boot가 원래 요청을 HTTP로 오해해 HTTPS Port에 평문 HTTP Redirect를 만들었다.

### 14. 왜 Nginx 설정을 ConfigMap으로 분리했는가?

Header와 Timeout 같은 설정을 수정할 때마다 Image를 재빌드하지 않고 Kubernetes 설정 변경과 Rollout만으로 반영하기 위해서다.

### 15. Ingress ADDRESS가 비어 있으면 무엇부터 확인하는가?

IngressClass, Controller Pod, Ingress Event, Controller Log, Pod Identity/IAM, Subnet Tag, Annotation을 순서대로 확인한다.

### 16. Target Group이 Unhealthy라면 무엇을 확인하는가?

Health Check Path와 Port, Nginx 응답, Pod Readiness, Security Group, NetworkPolicy, Endpoint 등록 상태를 확인한다.

### 17. ALB에서 502가 발생하면 어느 구간을 의심하는가?

ALB가 Nginx Target에 도달한 뒤 Nginx가 PetClinic Upstream에 연결하지 못하는 경우를 우선 확인한다. `was-service`, Endpoint, NetworkPolicy, Nginx Upstream 설정을 점검한다.

### 18. HPA로 PetClinic Pod가 늘어나면 ALB Target도 늘어나는가?

현재 ALB Target은 Nginx Pod이므로 PetClinic HPA 변화가 ALB Target Group에 직접 반영되지는 않는다. 대신 `was-service` Endpoint가 PetClinic Pod 수에 맞춰 갱신된다.

### 19. Security Group과 NetworkPolicy 차이는 무엇인가?

Security Group은 AWS ENI/Load Balancer 계층의 Stateful Firewall이고, NetworkPolicy는 Kubernetes Pod 통신을 Label과 Port 기준으로 제어한다. 둘 다 통과해야 한다.

### 20. 운영 환경에서 추가할 개선점은 무엇인가?

WAF, Access Log, CloudWatch Alert, Topology Spread, PodDisruptionBudget, TLS Policy, Deregistration Delay, Controller Upgrade 절차, 비용 Tag와 삭제 절차를 추가한다.

---

## 공식 참고 자료

- Kubernetes Ingress  
  https://kubernetes.io/docs/concepts/services-networking/ingress/

- Kubernetes Ingress Controllers  
  https://kubernetes.io/docs/concepts/services-networking/ingress-controllers/

- Kubernetes Controllers  
  https://kubernetes.io/docs/concepts/architecture/controller/

- Kubernetes Service  
  https://kubernetes.io/docs/concepts/services-networking/service/

- Kubernetes EndpointSlices  
  https://kubernetes.io/docs/concepts/services-networking/endpoint-slices/

- Kubernetes Virtual IPs and Service Proxies  
  https://kubernetes.io/docs/reference/networking/virtual-ips/

- AWS Load Balancer Controller: Ingress Annotations  
  https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/guide/ingress/annotations/

- AWS Load Balancer Controller: IngressClass  
  https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/guide/ingress/ingress_class/

- AWS Load Balancer Controller: Security Group Management  
  https://kubernetes-sigs.github.io/aws-load-balancer-controller/latest/deploy/security_groups/

- Amazon EKS: AWS Load Balancer Controller  
  https://docs.aws.amazon.com/eks/latest/userguide/aws-load-balancer-controller.html

- Amazon EKS: ALB Ingress  
  https://docs.aws.amazon.com/eks/latest/userguide/alb-ingress.html

- Amazon EKS Pod Identity  
  https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html
