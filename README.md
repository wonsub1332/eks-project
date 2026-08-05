# PetClinic EKS 3-Tier Project

AWS EKS 환경에서 Spring PetClinic을 Web, Application, Data 계층으로 분리해 배포하고, 운영·보안·자동 복구 기능까지 검증하는 학습 프로젝트입니다.

MySQL은 Amazon RDS가 아니라 Kubernetes StatefulSet으로 운영하며, Amazon EBS 기반 PVC를 이용해 데이터를 영속화합니다.

외부 요청은 Route 53과 ACM 인증서를 적용한 Application Load Balancer를 통해 HTTPS로 수신하고, Nginx Reverse Proxy를 거쳐 PetClinic과 MySQL로 전달합니다.

---

## 1. 프로젝트 목표

- Kubernetes Deployment와 StatefulSet의 차이 이해
- PV, PVC, StorageClass 관계 이해
- Amazon EBS CSI Driver를 이용한 동적 프로비저닝
- EBS 볼륨의 Availability Zone 종속성 이해
- Headless Service와 StatefulSet Pod DNS 구성
- AWS Load Balancer Controller와 ALB Ingress 구성
- Route 53, ACM, HTTPS 및 TLS Termination 구성
- Nginx ConfigMap과 VolumeMount를 이용한 설정 분리
- NetworkPolicy를 이용한 3-Tier 최소 권한 네트워크 구성
- Metrics Server와 HPA를 이용한 Application Pod 자동 확장
- Rolling Update와 Rollback 검증
- Deployment 및 StatefulSet Self Healing 검증
- Pod 재생성 후 MySQL 데이터 영속성 검증
- Kubernetes에서 데이터베이스를 직접 운영할 때의 한계 확인
- 모니터링과 알림을 통한 Kubernetes Observability 구성

---

## 2. 전체 서비스 아키텍처

```text
사용자
  │
  │ HTTPS 443
  ▼
Route 53
  │
  ▼
Application Load Balancer
  │ TLS Termination
  │ HTTP 80
  ▼
Ingress
  │
  ▼
Nginx Service
  │
  ▼
Nginx Pod ×2
  │ TCP 8080
  ▼
PetClinic Service
  │
  ▼
PetClinic Pod ×2~6
  │ TCP 3306
  ▼
MySQL Headless Service
  │
  ▼
mysql-0 StatefulSet Pod
  │
  ▼
PVC
  │
  ▼
PV
  │
  ▼
EBS gp3 Volume 10Gi
```

### 계층별 역할

| 계층 | 구성 요소 | 역할 |
|---|---|---|
| External Access | Route 53, ACM, ALB | 도메인 연결, TLS 종료, 외부 요청 수신 |
| Web Tier | Nginx Deployment | Reverse Proxy 및 요청 전달 |
| Application Tier | Spring PetClinic Deployment | 애플리케이션 로직 처리 |
| Data Tier | MySQL StatefulSet | 애플리케이션 데이터 저장 |
| Storage | PVC, PV, EBS gp3 | MySQL 데이터 영속성 보장 |
| Operations | Metrics Server, HPA | 자원 수집 및 Pod 자동 확장 |
| Security | Security Group, NetworkPolicy | AWS 및 Pod 네트워크 접근 제어 |

---

## 3. AWS 네트워크 아키텍처

### Region 및 Availability Zone

| 항목 | 설정 |
|---|---|
| Region | `ap-northeast-2` |
| Availability Zone A | `ap-northeast-2a` |
| Availability Zone C | `ap-northeast-2c` |

### VPC 및 Subnet

| 리소스 | CIDR | 용도 |
|---|---|---|
| VPC | `10.0.0.0/16` | 프로젝트 전용 네트워크 |
| Public Subnet A | `10.0.0.0/24` | Bastion, NAT Gateway, Public ALB |
| Public Subnet C | `10.0.1.0/24` | Public ALB |
| Private Subnet A | `10.0.10.0/24` | EKS Admin, Worker Node |
| Private Subnet C | `10.0.11.0/24` | Worker Node |

### 네트워크 구조

```text
Internet
   │
   ▼
Internet Gateway
   │
   ├─ Public Subnet A
   │  ├─ Bastion EC2
   │  └─ NAT Gateway
   │
   ├─ Public Subnet C
   │
   └─ Internet-facing ALB
          │
          ▼
      Private Subnet A/C
      ├─ EKS Admin EC2
      ├─ EKS Worker Node ×3
      └─ Kubernetes Pods
```

학습 프로젝트의 비용을 줄이기 위해 NAT Gateway는 1개만 사용합니다.

운영 환경에서는 가용성과 Availability Zone 간 데이터 전송 비용을 고려해 AZ별 NAT Gateway 구성을 권장합니다.

---

## 4. EKS 관리 구조

EKS Control Plane은 AWS가 관리합니다.

Private Subnet의 별도 EC2를 EKS 관리 서버로 사용하며, `kubectl`, `eksctl`, AWS CLI, Helm 명령은 해당 서버에서 실행합니다.

```text
Local Mac
   │
   │ SSH
   ▼
Bastion EC2
Public Subnet
   │
   │ SSH ProxyJump
   ▼
EKS Admin EC2
Private Subnet
   │
   │ HTTPS 443
   ▼
EKS Private API Endpoint
```

EKS API Endpoint 설정:

```yaml
clusterEndpoints:
  publicAccess: false
  privateAccess: true
```

Worker Node와 EKS Admin EC2에는 Public IP를 할당하지 않습니다.

---

## 5. Kubernetes 구성

### Namespace

```text
petclinic
```

### Web Tier

| 항목 | 설정 |
|---|---|
| Workload | Nginx Deployment |
| Service | `nginx-service` |
| Replicas | 2 |
| Container Port | 80 |
| 설정 관리 | ConfigMap + VolumeMount |
| Health Check | `/nginx-health` |

### Application Tier

| 항목 | 설정 |
|---|---|
| Workload | Spring PetClinic Deployment |
| Service | `was-service` |
| 기본 Replicas | 2 |
| HPA | 최소 2, 최대 6 |
| Container Port | 8080 |
| Profile | `mysql` |
| Health Check | Spring Boot Actuator |

### Data Tier

| 항목 | 설정 |
|---|---|
| Workload | MySQL StatefulSet |
| Pod | `mysql-0` |
| Service | `mysql-service` |
| Service 유형 | Headless Service |
| Replicas | 1 |
| Container Port | 3306 |
| StorageClass | `gp3` |
| PVC | `mysql-data-mysql-0` |
| Storage | EBS gp3 10Gi |
| Access Mode | ReadWriteOnce |

### 주요 Add-on 및 Controller

- Amazon VPC CNI
- CoreDNS
- kube-proxy
- Amazon EBS CSI Driver
- EKS Pod Identity Agent
- Metrics Server
- AWS Load Balancer Controller
- Amazon VPC CNI NetworkPolicy Agent

---

## 6. Storage 구성

### 동적 프로비저닝 흐름

```text
MySQL StatefulSet
→ volumeClaimTemplates
→ PVC 생성
→ gp3 StorageClass
→ EBS CSI Driver
→ PV 생성
→ EBS gp3 10Gi 생성
```

### StorageClass 주요 설정

```yaml
provisioner: ebs.csi.aws.com
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
```

`WaitForFirstConsumer`를 사용해 MySQL Pod가 배치될 Availability Zone이 결정된 뒤 같은 AZ에 EBS 볼륨을 생성합니다.

### 데이터 영속성 검증

```text
mysql-0 삭제
→ StatefulSet이 mysql-0 재생성
→ 기존 PVC 재연결
→ 기존 EBS 데이터 유지
→ Owner 데이터 유지
```

---

## 7. HTTPS 및 Reverse Proxy

사용 도메인:

```text
https://www.godgpt.cloud
```

요청 흐름:

```text
Client
→ HTTPS 443
→ ALB에서 TLS Termination
→ HTTP 80
→ Nginx
→ PetClinic
```

ALB가 전달한 원래 요청 정보를 PetClinic까지 유지하기 위해 Nginx에서 다음 헤더를 전달합니다.

```nginx
proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
proxy_set_header X-Forwarded-Port  $http_x_forwarded_port;
proxy_set_header X-Forwarded-Host  $http_x_forwarded_host;
```

Nginx 설정은 Docker 이미지와 분리해 ConfigMap으로 관리합니다.

```text
petclinic-nginx-config
→ nginx.conf
→ /etc/nginx/nginx.conf
```

---

## 8. NetworkPolicy 설계

### 기본 정책

```text
Default Deny
- 모든 Pod Ingress 차단
- 모든 Pod Egress 차단
```

### 허용 경로

```text
ALB → Nginx TCP 80
Nginx → PetClinic TCP 8080
PetClinic → MySQL TCP 3306
Pod → CoreDNS TCP/UDP 53
```

### 차단 경로

```text
Internet → PetClinic 직접 접근
Internet → MySQL 직접 접근
Nginx → MySQL 직접 접근
라벨 없는 Pod → PetClinic
라벨 없는 Pod → MySQL
```

### 적용된 정책

```text
default-deny
allow-dns
allow-alb-ingress-to-nginx
allow-nginx-egress-to-petclinic
allow-petclinic-ingress-from-nginx
allow-petclinic-egress-to-mysql
allow-mysql-ingress-from-petclinic
```

NetworkPolicy 적용 후 다음 결과를 확인했습니다.

| 검증 경로 | 결과 |
|---|---|
| 외부 → ALB → Nginx → PetClinic | 허용 |
| Nginx → PetClinic | 허용 |
| PetClinic → MySQL | 허용 |
| Nginx → MySQL | 차단 |
| Label 없는 임시 Pod → MySQL | 차단 |

---

## 9. Auto Scaling

Application Tier에 HPA를 적용합니다.

| 항목 | 설정 |
|---|---|
| 최소 Pod 수 | 2 |
| 최대 Pod 수 | 6 |
| 활성 Metric | CPU |
| CPU 목표 사용률 | 60% |
| Memory 목표 사용률 | 운영 확장안으로 주석 보관 |
| Scale-out 안정화 시간 | 30초 |
| Scale-in 안정화 시간 | 실습 60초 |
| 운영 Scale-in 권장값 예시 | 300초 |

현재 실습 환경에서는 Scale-out과 Scale-in 흐름을 직관적으로 확인하기 위해 CPU 기준만 활성화했습니다.

Memory 75% 기준은 JVM Memory 특성으로 인해 Scale-in 결과가 즉시 나타나지 않을 수 있어 매니페스트에 운영 확장안으로 주석 처리했습니다.

HPA 검증 결과:

```text
PetClinic Pod 2개
→ 부하 증가
→ 3개
→ 6개
→ 부하 종료
→ 2개
```

HPA는 Pod 수만 조절하며 Worker Node 수는 변경하지 않습니다.

이번 프로젝트에서는 Managed Node Group Worker Node를 3대로 유지합니다.

---

## 10. 운영 검증 결과

| 검증 항목 | 결과 |
|---|---|
| Metrics Server | 정상 |
| `kubectl top nodes` | 정상 |
| `kubectl top pods` | 정상 |
| HPA Scale-out | 2 → 6 성공 |
| HPA Scale-in | 6 → 2 성공 |
| Rolling Update | `v2.0 → v3.0` 성공 |
| Rollback | `v3.0 → v2.0` 성공 |
| Deployment Self Healing | 성공 |
| MySQL StatefulSet 재생성 | 성공 |
| PVC 데이터 영속성 | 기존 Owner 데이터 유지 |
| HTTPS 접근 | HTTP/2 200 |
| Nginx → PetClinic | 허용 |
| Nginx → MySQL | 차단 |
| Label 없는 Pod → MySQL | 차단 |

Rolling Update 실습의 `v3.0` 이미지는 `v2.0`과 동일한 이미지 내용에 새 태그를 적용한 것입니다.

따라서 해당 테스트는 애플리케이션 기능 변경이 아니라 Kubernetes Deployment의 ReplicaSet, Rolling Update, Rollback 메커니즘 검증을 목적으로 수행했습니다.

---

## 11. 프로젝트 디렉터리

```text
petclinic-eks-3tier/
├── README.md
├── cluster/
│   └── cluster.yaml
├── docker/
│   ├── petclinic/
│   └── nginx/
├── manifests/
│   ├── ingress/
│   │   └── ingress.yaml
│   ├── mysql/
│   ├── networkpolicy/
│   │   ├── 01-default-deny.yaml
│   │   ├── 02-allow-dns.yaml
│   │   ├── 03-allow-nginx-to-petclinic.yaml
│   │   ├── 04-allow-petclinic-to-mysql.yaml
│   │   └── 05-allow-alb-to-nginx.yaml
│   ├── nginx/
│   ├── petclinic/
│   │   └── hpa.yaml
│   ├── storage/
│   └── namespace.yaml
├── docs/
│   ├── architecture/
│   ├── troubleshooting/
│   └── presentation/
├── screenshots/
│   ├── day1/
│   ├── day2/
│   ├── day3/
│   └── day4/
├── diary/
│   ├── day1.md
│   ├── day2.md
│   ├── day3.md
│   └── day04.md
└── scripts/
```

실제 Secret 파일은 Git에서 제외합니다.

```text
manifests/mysql/secret.yaml
```

저장소에는 Secret 구조를 보여주는 예시 파일만 포함합니다.

---

## 12. 프로젝트 일정

### Day 1: AWS 네트워크 및 프로젝트 설계

- 최종 3-Tier 아키텍처 확정
- VPC와 Public/Private Subnet 생성
- Internet Gateway와 NAT Gateway 구성
- Public/Private Route Table 구성
- EKS 및 ALB용 Subnet 태그 설정
- Private EKS 관리 구조 설계
- `cluster.yaml` 작성
- Git 저장소 및 디렉터리 구성
- Day 1 작업 일지 작성

### Day 2: 컨테이너 이미지 구성

- Spring PetClinic MySQL 설정 확인
- Maven 빌드
- 단일 스테이지와 Multi-stage 이미지 비교
- MySQL 연동 테스트
- Nginx Reverse Proxy 연동 테스트
- Docker Hub와 Amazon ECR Push
- ECR Digest 및 이미지 용량 검증
- Day 2 작업 일지 작성

### Day 3: EKS 3-Tier 구축 및 외부 공개

- Bastion EC2 및 EKS Admin EC2 구성
- SSH ProxyJump 접속 검증
- EKS Private Cluster 생성
- Managed Node Group 3대 구성
- EBS CSI Driver 및 Pod Identity 구성
- MySQL StatefulSet 배포
- PetClinic 및 Nginx Deployment 배포
- AWS Load Balancer Controller 설치
- ALB Ingress 구성
- Route 53과 ACM HTTPS 연결
- Nginx ConfigMap 및 Forwarded Header 트러블슈팅
- 외부 HTTPS 및 Add Owner 기능 검증
- Day 3 작업 일지 작성

### Day 4: Kubernetes 운영 및 보안 검증

- Metrics Server 설치
- Node와 Pod 자원 사용량 확인
- CPU 기반 HPA 구성
- HPA Scale-out 및 Scale-in 검증
- Rolling Update와 Rollback 검증
- Deployment Self Healing 검증
- MySQL StatefulSet 재생성
- PVC와 EBS 데이터 영속성 검증
- Amazon VPC CNI NetworkPolicy 기능 확인
- Default Deny 기반 NetworkPolicy 구성
- 정상 경로와 차단 경로 검증
- Day 4 작업 일지 작성

### Day 5: 모니터링 및 최종 정리

- Prometheus/Grafana 또는 CloudWatch 기반 모니터링 구성
- Node, Pod, Deployment, HPA Metric 시각화
- 부하 및 장애 상황 Dashboard 검증
- Alert Rule 구성
- 최종 아키텍처 문서 작성
- 발표 자료와 프로젝트 회고 정리
- README 최종 검토
- AWS 비용 발생 리소스 점검
- 프로젝트 종료 후 리소스 삭제 및 과금 확인

---

## 13. 현재 진행 상태

### 완료

- 프로젝트 시나리오와 3-Tier 아키텍처 확정
- VPC 및 Public/Private Subnet 구성
- Internet Gateway, NAT Gateway, Route Table 구성
- EKS 및 ALB용 Subnet 태그 설정
- Bastion EC2 및 EKS Admin EC2 구성
- EKS Private Cluster 생성
- Managed Node Group 3대 구성
- Amazon VPC CNI, CoreDNS, kube-proxy 확인
- EBS CSI Driver 및 Pod Identity 구성
- PetClinic 및 Nginx 이미지 Build와 ECR Push
- MySQL StatefulSet 배포
- PVC, PV, EBS gp3 동적 프로비저닝
- PetClinic Deployment 및 Service 배포
- Nginx Deployment 및 Service 배포
- AWS Load Balancer Controller 설치
- ALB Ingress 구성
- Route 53 및 ACM HTTPS 구성
- HTTP → HTTPS Redirect 구성
- Nginx ConfigMap 기반 설정 분리
- Forwarded Header 오류 해결
- Metrics Server 설치
- HPA 2 → 6 → 2 검증
- Rolling Update 및 Rollback 검증
- Deployment Self Healing 검증
- MySQL Pod 재생성과 데이터 영속성 검증
- Default Deny 기반 NetworkPolicy 적용
- 허용 경로 및 차단 경로 검증
- Day 1~4 작업 일지 작성
- Day 4 Git Commit, Push, Pull Request Merge

### 예정

- Prometheus/Grafana 또는 CloudWatch 기반 모니터링 구성
- Alert Rule 구성
- 최종 아키텍처 문서 작성
- 발표 자료 작성
- README 최종 검토
- 비용 발생 리소스 점검
- 프로젝트 종료 후 AWS 리소스 삭제
- Day 5 작업 일지 작성

---

## 14. 주요 주의사항

- Worker Node는 Public Subnet에 배치하지 않습니다.
- EKS API는 Private Endpoint만 사용합니다.
- EKS Control Plane은 별도의 VM이 아니라 AWS 관리 서비스입니다.
- MySQL StatefulSet Replica는 1개로 유지합니다.
- StatefulSet Replica 증가만으로 MySQL 복제가 구성되지는 않습니다.
- EBS 볼륨은 생성된 Availability Zone에 종속됩니다.
- HPA를 사용하려면 Container의 CPU 또는 Memory Request가 필요합니다.
- Metrics Server가 없으면 Resource Metric 기반 HPA와 `kubectl top`이 동작하지 않습니다.
- HPA는 Pod를 확장하지만 Worker Node를 자동으로 확장하지 않습니다.
- Worker Node 자동 확장은 Cluster Autoscaler 또는 Karpenter 영역입니다.
- Kubernetes Secret의 Base64는 암호화가 아닙니다.
- 실제 Secret 파일은 Git에 Commit하지 않습니다.
- 운영 환경에서는 AWS Secrets Manager와 External Secrets Operator 사용을 고려해야 합니다.
- 현재 StorageClass의 `reclaimPolicy`는 `Delete`이므로 PVC 삭제 시 실제 EBS가 삭제될 수 있습니다.
- 현재 NAT Gateway는 단일 구성으로 완전한 고가용성 구조가 아닙니다.
- ALB, NAT Gateway, EKS Control Plane, Worker Node, EBS 및 로그는 비용이 발생할 수 있습니다.

---

## 15. 현재 구성의 한계와 운영 개선안

### MySQL 단일 구성

현재 MySQL은 StatefulSet Replica 1개로 운영합니다.

```text
mysql-0
```

Pod 재생성과 데이터 영속성은 검증했지만, DB 자체의 고가용성이나 복제는 구성하지 않았습니다.

운영 환경에서는 다음 대안을 고려할 수 있습니다.

- Amazon RDS Multi-AZ
- Amazon Aurora
- MySQL Operator 기반 복제 구성
- 정기 Backup 및 Restore 절차

### Worker Node 자동 확장 미구성

현재 HPA는 Pod만 확장합니다.

Worker Node가 부족할 경우 추가 Pod가 Pending 상태가 될 수 있습니다.

운영 환경에서는 다음을 고려할 수 있습니다.

- Cluster Autoscaler
- Karpenter

### 단일 NAT Gateway

학습 비용 절감을 위해 NAT Gateway를 1개만 사용합니다.

운영 환경에서는 AZ별 NAT Gateway와 Route Table 분리를 권장합니다.

### Secret 관리

현재 Kubernetes Secret과 Git 제외 방식을 사용합니다.

운영 환경에서는 외부 Secret 관리 시스템을 권장합니다.

```text
AWS Secrets Manager
+
External Secrets Operator
```

---

## 16. Git Repository

```text
git@github.com:wonsub1332/eks-project.git
```
