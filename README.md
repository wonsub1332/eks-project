# PetClinic EKS 3-Tier Project

AWS EKS 환경에서 Spring PetClinic을 Web, Application, Data 계층으로 분리하여 배포하는 학습 프로젝트입니다.

MySQL은 Amazon RDS가 아니라 Kubernetes StatefulSet으로 운영하며, Amazon EBS 기반 PVC를 이용해 데이터를 영속화합니다.

---

## 1. 프로젝트 목표

- Kubernetes Deployment와 StatefulSet의 차이 이해
- PV, PVC, StorageClass 관계 이해
- Amazon EBS CSI Driver를 이용한 동적 프로비저닝
- EBS 볼륨의 Availability Zone 종속성 확인
- Headless Service와 StatefulSet Pod DNS 구성
- NetworkPolicy를 이용한 3-Tier 네트워크 격리
- HPA를 이용한 Application Pod 자동 확장
- AWS Load Balancer Controller와 ALB Ingress 구성
- Pod 재생성 후 MySQL 데이터 영속성 검증
- Kubernetes에서 데이터베이스를 직접 운영할 때의 한계 확인

---

## 2. 전체 서비스 아키텍처

```text
사용자
  │
  ▼
Route 53
  │
  ▼
Application Load Balancer
  │
  ▼
Ingress
  │
  ▼
Nginx Service
  │
  ▼
Nginx Pod ×2
  │
  ▼
PetClinic Service
  │
  ▼
PetClinic Pod ×2~6
  │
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
EBS gp3 Volume
```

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

운영 환경에서는 Availability Zone별 NAT Gateway 구성을 권장합니다.

---

## 4. EKS 관리 구조

EKS Control Plane은 AWS가 관리합니다.

별도의 Private EC2를 EKS 관리 서버로 사용하며, `kubectl`, `eksctl`, AWS CLI 명령은 해당 서버에서 실행합니다.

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

- `petclinic`

### Web Tier

- Nginx Deployment
- Nginx Service
- replicas: 2

### Application Tier

- Spring PetClinic Deployment
- PetClinic Service
- replicas: 2
- HPA: 최소 2개, 최대 6개

### Data Tier

- MySQL StatefulSet
- MySQL Headless Service
- replicas: 1
- EBS gp3 PVC: 20Gi

### 주요 Add-on 및 Controller

- Amazon VPC CNI
- CoreDNS
- kube-proxy
- Amazon EBS CSI Driver
- Metrics Server
- AWS Load Balancer Controller

---

## 6. NetworkPolicy 설계

허용 경로:

```text
ALB → Nginx :8080
Nginx → PetClinic :8080
PetClinic → MySQL :3306
```

차단 경로:

```text
Internet → PetClinic 직접 접근
Internet → MySQL 직접 접근
Nginx → MySQL 직접 접근
라벨 없는 Pod → PetClinic
라벨 없는 Pod → MySQL
```

모든 Pod에는 Kubernetes DNS 통신을 허용합니다.

---

## 7. Auto Scaling

Application Tier에만 HPA를 적용합니다.

| 항목 | 설정 |
|---|---|
| 최소 Pod 수 | 2 |
| 최대 Pod 수 | 6 |
| CPU 목표 사용률 | 60% |
| Memory 목표 사용률 | 75% |

HPA는 Pod 수만 조절하며 Worker Node 수를 변경하지 않습니다.

이번 프로젝트에서는 Managed Node Group을 3대로 고정합니다.

---

## 8. 프로젝트 디렉터리

```text
petclinic-eks-3tier/
├── README.md
├── cluster/
│   └── cluster.yaml
├── docker/
│   ├── petclinic/
│   └── nginx/
├── manifests/
├── docs/
│   ├── architecture/
│   ├── troubleshooting/
│   └── presentation/
├── screenshots/
├── diary/
│   └── day1.md
└── scripts/
```

---

## 9. 프로젝트 일정

### Day 1

- 최종 아키텍처 확정
- VPC와 Subnet 생성
- Internet Gateway와 NAT Gateway 구성
- Public/Private Route Table 구성
- EKS 및 ALB용 Subnet 태그 설정
- `cluster.yaml` 작성
- Git 저장소 및 디렉터리 구성
- Day 1 작업 일지 작성

### Day 2

- Spring PetClinic Docker 이미지 빌드
- Nginx 설정 작성
- Amazon ECR 생성
- 이미지 Push 및 검증

### Day 3

- Bastion EC2 및 EKS Admin EC2 구성
- SSH ProxyJump 접속 검증
- EKS 클러스터 생성
- EBS CSI Driver 확인
- MySQL StatefulSet 배포
- PetClinic 및 Nginx 배포

### Day 4

- AWS Load Balancer Controller 설치
- ALB Ingress 구성
- NetworkPolicy 적용
- HPA 구성
- 전체 통신 검증

### Day 5

- 데이터 영속성 테스트
- Availability Zone 종속성 테스트
- NetworkPolicy 차단 테스트
- HPA 부하 테스트
- 장애 주입 및 복구
- 발표 자료와 작업 일지 정리
- AWS 리소스 삭제 및 과금 확인

---

## 10. 현재 진행 상태

### 완료

- 프로젝트 시나리오 확정
- 최종 3-Tier 아키텍처 확정
- VPC 및 Subnet 생성
- Internet Gateway 구성
- NAT Gateway 구성
- Public/Private Route Table 구성
- EKS 및 ALB용 Subnet 태그 설정
- Private EKS 관리 구조 확정
- GitHub 원격 저장소 연결
- 프로젝트 폴더 구조 생성
- `cluster.yaml` 작성

### 예정

- `cluster.yaml` dry-run 검증
- Day 1 작업 일지 작성
- 첫 Git Commit 및 Push
- Bastion EC2 생성
- EKS Admin EC2 생성
- SSH ProxyJump 구성
- EKS Cluster 생성
- 컨테이너 이미지 빌드 및 ECR Push
- Kubernetes Manifest 작성 및 배포

---

## 11. 주요 주의사항

- Worker Node는 Public Subnet에 배치하지 않습니다.
- EKS API는 Private Endpoint만 사용합니다.
- EKS Control Plane은 별도의 VM이 아니라 AWS 관리 서비스입니다.
- MySQL StatefulSet replicas는 1개로 유지합니다.
- StatefulSet replicas 증가만으로 MySQL 복제가 구성되지 않습니다.
- EBS 볼륨은 생성된 Availability Zone에 종속됩니다.
- HPA를 사용하려면 Pod의 CPU와 Memory requests 설정이 필요합니다.
- Metrics Server가 없으면 HPA 지표를 수집할 수 없습니다.
- NAT Gateway와 EKS Control Plane 로그는 비용이 발생할 수 있습니다.

---

## 12. Git Repository

```text
git@github.com:wonsub1332/eks-project.git
```
