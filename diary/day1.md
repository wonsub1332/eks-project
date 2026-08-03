# 프로젝트 작업 일지 - Day 1

## 1. 날짜

2026-08-03

---

## 2. 오늘의 목표

- AWS EKS 기반 Spring PetClinic 3-Tier 아키텍처 확정
- 프로젝트 전용 VPC와 Public/Private Subnet 구성
- Internet Gateway, NAT Gateway, Route Table 구성
- EKS 및 AWS Load Balancer Controller용 Subnet 태그 설정
- EKS 클러스터 설정 파일인 `cluster.yaml` 작성
- GitHub 원격 저장소 연결
- 프로젝트 디렉터리와 README 구성

---

## 3. 수행한 작업

### 3.1 프로젝트 아키텍처 확정

Spring PetClinic을 다음과 같은 3-Tier 구조로 배포하도록 설계했다.

```text
User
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

각 계층의 역할은 다음과 같다.

| 계층 | 구성 요소 | 역할 |
|---|---|---|
| Web Tier | Nginx Deployment | 외부 요청 수신 및 Reverse Proxy |
| Application Tier | Spring PetClinic Deployment | 애플리케이션 처리 |
| Data Tier | MySQL StatefulSet | 애플리케이션 데이터 저장 |
| Storage | EBS PVC | MySQL 데이터 영속성 보장 |
| External Access | ALB Ingress | 외부 사용자 요청 전달 |

---

### 3.2 AWS Region 및 Availability Zone 확정

| 항목 | 값 |
|---|---|
| AWS Region | `ap-northeast-2` |
| Availability Zone A | `ap-northeast-2a` |
| Availability Zone C | `ap-northeast-2c` |

두 개의 Availability Zone을 사용해 Public Subnet과 Private Subnet을 분산 배치했다.

---

### 3.3 VPC 생성

프로젝트 전용 VPC를 생성했다.

| 항목 | 값 |
|---|---|
| VPC 이름 | `petclinic-eks-vpc` |
| VPC ID | `vpc-04d084c63ee029497` |
| IPv4 CIDR | `10.0.0.0/16` |
| Region | `ap-northeast-2` |

VPC 내부에서 사용할 수 있는 주소 범위를 충분히 확보하기 위해 `/16` CIDR을 사용했다.

---

### 3.4 Subnet 생성

Public Subnet 2개와 Private Subnet 2개를 생성했다.

| Subnet 이름 | Subnet ID | CIDR | Availability Zone | 용도 |
|---|---|---|---|---|
| `petclinic-public-subnet-a` | `subnet-09214eec07bd1a719` | `10.0.0.0/24` | `ap-northeast-2a` | Bastion, NAT Gateway, Public ALB |
| `petclinic-public-subnet-c` | `subnet-001284d8db59c6b6a` | `10.0.1.0/24` | `ap-northeast-2c` | Public ALB |
| `petclinic-private-subnet-a` | `subnet-037ae24f843943e58` | `10.0.10.0/24` | `ap-northeast-2a` | EKS Admin, Worker Node |
| `petclinic-private-subnet-c` | `subnet-0adc729a64d6833ad` | `10.0.11.0/24` | `ap-northeast-2c` | Worker Node |

Public Subnet에는 Public IPv4 주소 자동 할당을 활성화했다.

Private Subnet에는 Public IPv4 주소를 자동으로 할당하지 않도록 유지했다.

---

### 3.5 Internet Gateway 구성

VPC가 인터넷과 통신할 수 있도록 Internet Gateway를 생성하고 VPC에 연결했다.

| 항목 | 값 |
|---|---|
| 이름 | `petclinic-igw` |
| Internet Gateway ID | `igw-0d5a7e4d90b75c91c` |
| 연결 VPC | `vpc-04d084c63ee029497` |

Public Subnet의 기본 경로는 Internet Gateway를 사용하도록 구성했다.

```text
0.0.0.0/0
→ igw-0d5a7e4d90b75c91c
```

---

### 3.6 NAT Gateway 구성

Private Subnet의 Worker Node와 EKS Admin EC2가 외부 패키지 저장소, ECR 및 AWS API에 접근할 수 있도록 NAT Gateway를 생성했다.

| 항목 | 값 |
|---|---|
| 이름 | `petclinic-nat-gw-a` |
| NAT Gateway ID | `nat-046e6b6cc22a69162` |
| 배치 Subnet | `subnet-09214eec07bd1a719` |
| 배치 Availability Zone | `ap-northeast-2a` |
| Private IP | `10.0.0.204` |
| Elastic Public IP | `43.202.205.180` |
| 상태 | `available` |

NAT Gateway 상태 확인 결과:

```text
Name: petclinic-nat-gw-a
PrivateIp: 10.0.0.204
PublicIp: 43.202.205.180
State: available
SubnetId: subnet-09214eec07bd1a719
```

학습 프로젝트의 비용을 줄이기 위해 NAT Gateway는 1개만 사용했다.

Private Subnet C의 외부 통신도 Availability Zone A에 위치한 NAT Gateway를 통과한다.

운영 환경에서는 Availability Zone별로 NAT Gateway와 Private Route Table을 각각 구성하는 방식이 더 적절하다.

---

### 3.7 Public Route Table 구성

Public Subnet용 Route Table을 생성했다.

| 항목 | 값 |
|---|---|
| 이름 | `petclinic-public-rt` |
| Route Table ID | `rtb-03a9555aaa7bfd463` |

라우팅 규칙:

```text
10.0.0.0/16 → local
0.0.0.0/0   → igw-0d5a7e4d90b75c91c
```

연결된 Subnet:

```text
subnet-09214eec07bd1a719
subnet-001284d8db59c6b6a
```

해당 Subnet 이름:

```text
petclinic-public-subnet-a
petclinic-public-subnet-c
```

---

### 3.8 Private Route Table 구성

Private Subnet용 Route Table을 생성했다.

| 항목 | 값 |
|---|---|
| 이름 | `petclinic-private-rt` |
| Route Table ID | `rtb-00d67fa7417519d49` |

라우팅 규칙:

```text
10.0.0.0/16 → local
0.0.0.0/0   → nat-046e6b6cc22a69162
```

연결된 Subnet:

```text
subnet-037ae24f843943e58
subnet-0adc729a64d6833ad
```

해당 Subnet 이름:

```text
petclinic-private-subnet-a
petclinic-private-subnet-c
```

---

### 3.9 Route Table 검증

AWS CLI를 사용해 VPC 내부 Route Table과 Subnet 연결 상태를 확인했다.

실행 명령:

```bash
aws ec2 describe-route-tables \
  --region ap-northeast-2 \
  --filters "Name=vpc-id,Values=vpc-04d084c63ee029497" \
  --query 'RouteTables[].{
    Name:Tags[?Key==`Name`]|[0].Value,
    RouteTableId:RouteTableId,
    Routes:Routes[].{
      Destination:DestinationCidrBlock,
      Gateway:GatewayId,
      NatGateway:NatGatewayId
    },
    Subnets:Associations[].SubnetId
  }' \
  --output json
```

검증 결과:

- Public Route Table의 기본 경로가 Internet Gateway를 향하고 있다.
- Public Subnet A와 C가 Public Route Table에 연결되어 있다.
- Private Route Table의 기본 경로가 NAT Gateway를 향하고 있다.
- Private Subnet A와 C가 Private Route Table에 연결되어 있다.
- VPC 내부 통신을 위한 `10.0.0.0/16 → local` 경로가 정상적으로 존재한다.

---

### 3.10 Subnet 태그 설정

AWS Load Balancer Controller와 EKS가 Subnet 용도를 구분할 수 있도록 태그를 설정했다.

Public Subnet 태그:

```text
kubernetes.io/role/elb = 1
kubernetes.io/cluster/petclinic-cluster = shared
```

적용 대상:

```text
petclinic-public-subnet-a
petclinic-public-subnet-c
```

Private Subnet 태그:

```text
kubernetes.io/role/internal-elb = 1
kubernetes.io/cluster/petclinic-cluster = shared
```

적용 대상:

```text
petclinic-private-subnet-a
petclinic-private-subnet-c
```

Public Subnet은 Internet-facing ALB 배치에 사용한다.

Private Subnet은 Internal Load Balancer 또는 EKS 내부 리소스 배치에 사용할 수 있다.

---

### 3.11 EKS 관리 구조 확정

EKS Control Plane은 별도의 EC2가 아니라 AWS가 관리하는 서비스다.

클러스터 관리용으로 Private Subnet에 EKS Admin EC2를 생성할 예정이다.

외부에서 EKS Admin EC2로 직접 접근하지 않고, Public Subnet의 Bastion EC2를 경유하도록 설계했다.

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

EKS API Endpoint는 다음과 같이 설정한다.

```yaml
clusterEndpoints:
  publicAccess: false
  privateAccess: true
```

이 구조에서는 `kubectl`, `eksctl`, AWS CLI를 EKS Admin EC2에서 실행한다.

Bastion EC2와 EKS Admin EC2는 Day 1에는 생성하지 않았으며, EKS 클러스터 생성 전에 구성할 예정이다.

---

### 3.12 cluster.yaml 작성

다음 위치에 EKS 클러스터 설정 파일을 작성했다.

```text
cluster/cluster.yaml
```

주요 설정:

| 항목 | 설정 |
|---|---|
| Cluster 이름 | `petclinic-cluster` |
| Region | `ap-northeast-2` |
| VPC | 기존 VPC 사용 |
| EKS Public Endpoint | 비활성화 |
| EKS Private Endpoint | 활성화 |
| Managed Node Group | `petclinic-nodegroup` |
| Worker Node 유형 | `t3.large` |
| Desired Capacity | 3 |
| Minimum Capacity | 3 |
| Maximum Capacity | 3 |
| Worker Node 배치 | Private Subnet A/C |
| Root Volume | gp3 30GiB |
| Volume 암호화 | 활성화 |
| VPC CNI | NetworkPolicy 활성화 |
| EBS CSI Driver | 활성화 |
| Control Plane Logging | 활성화 |

Worker Node는 Public Subnet에 배치하지 않는다.

HPA는 Application Pod 수를 조절하지만 Worker Node 수는 변경하지 않는다.

이번 프로젝트에서는 Worker Node 수를 3대로 고정한다.

---

### 3.13 프로젝트 디렉터리 구성

프로젝트 디렉터리를 다음과 같이 구성했다.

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

빈 디렉터리도 Git에서 추적할 수 있도록 필요한 위치에 `.gitkeep` 파일을 생성했다.

---

### 3.14 README 작성

프로젝트 루트에 `README.md`를 작성했다.

README에 포함한 내용:

- 프로젝트 목표
- 전체 3-Tier 아키텍처
- AWS 네트워크 구조
- EKS 관리 구조
- Kubernetes 리소스 구성
- NetworkPolicy 설계
- HPA 설계
- 프로젝트 디렉터리 구조
- 5일 일정
- 현재 진행 상태
- 주요 주의사항
- GitHub Repository 주소

---

### 3.15 GitHub 원격 저장소 연결

로컬 프로젝트와 GitHub 원격 저장소를 연결했다.

GitHub Repository:

```text
git@github.com:wonsub1332/eks-project.git
```

원격 저장소 등록 명령:

```bash
git remote add origin git@github.com:wonsub1332/eks-project.git
```

원격 저장소 확인:

```bash
git remote -v
```

확인 결과:

```text
origin  git@github.com:wonsub1332/eks-project.git (fetch)
origin  git@github.com:wonsub1332/eks-project.git (push)
```

GitHub SSH 인증 확인:

```bash
ssh -T git@github.com
```

확인 결과:

```text
Hi wonsub1332! You've successfully authenticated,
but GitHub does not provide shell access.
```

원격 브랜치 확인:

```bash
git ls-remote --heads origin
```

출력 결과가 없었으며, GitHub 원격 저장소는 아직 커밋과 브랜치가 없는 빈 저장소임을 확인했다.

로컬 기본 브랜치는 `master`에서 `main`으로 변경했다.

```bash
git branch -M main
```

---

## 4. 트러블슈팅

### 4.1 GitHub 원격 저장소가 연결되지 않음

#### 문제

다음 명령을 실행했지만 아무것도 출력되지 않았다.

```bash
git remote -v
```

#### 원인

로컬 Git 저장소에 GitHub 원격 저장소가 등록되어 있지 않았다.

#### 해결

다음 명령으로 GitHub 저장소를 `origin`으로 등록했다.

```bash
git remote add origin git@github.com:wonsub1332/eks-project.git
```

#### 검증

```bash
git remote -v
ssh -T git@github.com
git ls-remote --heads origin
```

GitHub SSH 인증과 원격 저장소 접근이 정상적으로 동작했다.

---

### 4.2 기본 Git 브랜치가 master로 생성됨

#### 문제

로컬 Git 저장소의 기본 브랜치가 `master`로 생성되었다.

#### 원인

로컬 Git 기본 설정에 따라 초기 브랜치 이름이 `master`로 지정되었다.

#### 해결

다음 명령으로 기본 브랜치를 `main`으로 변경했다.

```bash
git branch -M main
```

#### 검증

```bash
git branch --show-current
```

출력 결과:

```text
main
```

---

### 4.3 EKS 관리 위치 설계 변경

#### 문제

초기 설계에서는 로컬 Mac에서 EKS API에 직접 접근하는 구성을 고려했다.

그러나 EKS API를 인터넷에 공개하지 않는 관리 구조가 필요했다.

#### 원인

`publicAccess: true`를 사용하면 EKS API Endpoint가 인터넷에서 접근 가능한 구조가 된다.

#### 해결

다음과 같이 관리 구조를 변경했다.

- Bastion EC2는 Public Subnet에 배치
- EKS Admin EC2는 Private Subnet에 배치
- EKS API는 Private Endpoint만 활성화
- 로컬 Mac에서는 SSH ProxyJump를 사용해 EKS Admin EC2에 접속
- `kubectl`, `eksctl`, AWS CLI는 EKS Admin EC2에서 실행

```yaml
clusterEndpoints:
  publicAccess: false
  privateAccess: true
```

#### 검증 계획

Bastion EC2와 EKS Admin EC2를 생성한 뒤 다음 항목을 검증할 예정이다.

```text
Local Mac → Bastion EC2 SSH 접속
Local Mac → ProxyJump → EKS Admin EC2 접속
EKS Admin EC2 → EKS Private API Endpoint 접근
```

---

### 4.4 NAT Gateway 단일 구성

#### 문제

Private Subnet A와 C가 모두 Availability Zone A의 NAT Gateway를 사용한다.

#### 원인

학습 프로젝트의 비용을 줄이기 위해 NAT Gateway를 1개만 생성했다.

#### 영향

- NAT Gateway 장애 시 두 Private Subnet의 외부 통신이 영향을 받을 수 있다.
- Private Subnet C에서 NAT Gateway A로 통신할 때 Availability Zone 간 데이터 전송이 발생할 수 있다.
- 운영 환경 기준으로는 완전한 고가용성 구성이 아니다.

#### 대응

학습 프로젝트에서는 현재 구성을 유지한다.

운영 환경에서는 다음과 같이 개선한다.

```text
Public Subnet A → NAT Gateway A
Private Subnet A → NAT Gateway A

Public Subnet C → NAT Gateway C
Private Subnet C → NAT Gateway C
```

---

## 5. 오늘 이해한 핵심 개념

### 5.1 Public Subnet

Public Subnet은 기본 경로가 Internet Gateway를 향하는 Subnet이다.

```text
0.0.0.0/0 → Internet Gateway
```

Public Subnet에는 다음 리소스를 배치할 수 있다.

- Internet-facing ALB
- Bastion EC2
- NAT Gateway

---

### 5.2 Private Subnet

Private Subnet은 Internet Gateway로 직접 연결되지 않는다.

Private Subnet의 외부 통신은 NAT Gateway를 경유한다.

```text
Private Subnet
→ NAT Gateway
→ Internet Gateway
→ Internet
```

외부에서는 Private Subnet의 EC2로 직접 접속할 수 없다.

---

### 5.3 NAT Gateway

NAT Gateway는 Private Subnet의 리소스가 외부로 요청을 보낼 수 있도록 한다.

외부에서 시작한 연결을 Private Subnet으로 직접 전달하지는 않는다.

EKS Worker Node는 NAT Gateway를 통해 다음 리소스에 접근할 수 있다.

- Amazon ECR
- 패키지 저장소
- 외부 컨테이너 Registry
- AWS Public API Endpoint

---

### 5.4 EKS Control Plane

EKS Control Plane은 사용자가 EC2로 직접 생성하는 서버가 아니다.

AWS가 관리하며 Kubernetes API Server, Scheduler, Controller Manager 등을 운영한다.

사용자는 EKS Admin EC2에서 `kubectl`과 `eksctl`을 사용해 Control Plane에 접근한다.

---

### 5.5 EKS Admin EC2

EKS Admin EC2는 EKS Control Plane이 아니다.

다음 관리 도구를 실행하기 위한 별도 관리 서버다.

- AWS CLI
- eksctl
- kubectl
- Helm

Private Subnet에 배치하고 Bastion EC2를 통해 접근할 예정이다.

---

### 5.6 Subnet 태그

AWS Load Balancer Controller는 Subnet 태그를 참고해 Load Balancer의 배치 위치를 판단한다.

Public Load Balancer용 태그:

```text
kubernetes.io/role/elb = 1
```

Internal Load Balancer용 태그:

```text
kubernetes.io/role/internal-elb = 1
```

Cluster 공유 태그:

```text
kubernetes.io/cluster/petclinic-cluster = shared
```

---

### 5.7 HPA와 Worker Node

HPA는 Pod 수를 조절한다.

```text
PetClinic Pod
최소 2개
최대 6개
```

HPA는 Worker Node 수를 늘리지 않는다.

Worker Node 자동 확장은 Cluster Autoscaler 또는 Karpenter의 역할이다.

---

### 5.8 EBS Availability Zone 종속성

EBS Volume은 생성된 Availability Zone을 벗어날 수 없다.

예를 들어 EBS Volume이 `ap-northeast-2a`에 생성되면, 해당 Volume을 사용하는 MySQL Pod도 `ap-northeast-2a`의 Worker Node에 배치되어야 한다.

이를 고려해 StorageClass에 다음 설정을 사용할 예정이다.

```yaml
volumeBindingMode: WaitForFirstConsumer
```

---

## 6. 산출물

### AWS 리소스

- VPC
  - `vpc-04d084c63ee029497`
- Public Subnet A
  - `subnet-09214eec07bd1a719`
- Public Subnet C
  - `subnet-001284d8db59c6b6a`
- Private Subnet A
  - `subnet-037ae24f843943e58`
- Private Subnet C
  - `subnet-0adc729a64d6833ad`
- Internet Gateway
  - `igw-0d5a7e4d90b75c91c`
- NAT Gateway
  - `nat-046e6b6cc22a69162`
- Public Route Table
  - `rtb-03a9555aaa7bfd463`
- Private Route Table
  - `rtb-00d67fa7417519d49`

### 프로젝트 파일

- `README.md`
- `cluster/cluster.yaml`
- `diary/day1.md`

### Git

- GitHub Repository 연결
- SSH 인증 검증
- 기본 브랜치 `main` 설정

### 캡처 대상

- VPC Resource Map
- Subnet 목록과 태그
- Public Route Table
- Private Route Table
- NAT Gateway 상태
- GitHub 원격 저장소 연결 결과

---

## 7. 진행 상태

### 완료

- 시나리오 4번 선택
- Spring PetClinic 3-Tier 아키텍처 확정
- AWS Region 및 Availability Zone 확정
- VPC 생성
- Public Subnet 2개 생성
- Private Subnet 2개 생성
- Internet Gateway 생성 및 연결
- NAT Gateway 생성
- Public Route Table 생성 및 연결
- Private Route Table 생성 및 연결
- Route Table 검증
- NAT Gateway 상태 검증
- Public Subnet IPv4 자동 할당 활성화
- EKS 및 Load Balancer용 Subnet 태그 설정
- Private EKS 관리 구조 확정
- 프로젝트 디렉터리 생성
- `cluster.yaml` 작성
- README 작성
- GitHub 원격 저장소 연결
- GitHub SSH 인증 확인
- 기본 브랜치를 `main`으로 변경
- Day 1 작업 일지 작성

### 미완료

- `cluster.yaml` dry-run 검증
- 첫 Git Commit 및 Push
- Bastion EC2 생성
- EKS Admin EC2 생성
- SSH ProxyJump 설정
- EKS 클러스터 생성
- Managed Node Group 생성

### 다음 작업

- Git 첫 Commit 및 Push
- Spring PetClinic Docker 이미지 구성
- Nginx Reverse Proxy 설정 작성
- Amazon ECR Repository 생성
- 컨테이너 이미지 Build 및 Push
- Bastion EC2와 EKS Admin EC2 생성 준비

---

## 8. 회고

오늘은 Spring PetClinic을 EKS에 배포하기 전에 필요한 AWS 네트워크 기반을 설계하고 구축했다.

Public Subnet과 Private Subnet의 역할을 분리하고, Worker Node와 EKS 관리 서버를 Private Subnet에 배치하도록 설계했다.

외부 관리 접속은 Bastion EC2를 경유하도록 구성하고, EKS API Endpoint는 Private Access만 허용하기로 결정했다.

Route Table을 AWS CLI로 조회해 Public Subnet의 기본 경로가 Internet Gateway를 향하고, Private Subnet의 기본 경로가 NAT Gateway를 향하는 것을 검증했다.

NAT Gateway가 `available` 상태이며 Public IP와 Private IP가 정상적으로 할당된 것도 확인했다.

NAT Gateway를 1개만 사용하는 구조는 비용을 줄일 수 있지만, 고가용성과 Availability Zone 간 데이터 전송 측면에서는 한계가 있다. 이번 프로젝트에서는 학습 목적의 비용 절충 구조로 사용하고, 운영 환경에서는 Availability Zone별 NAT Gateway 구성을 고려해야 한다.

Day 1을 통해 EKS 클러스터 생성보다 먼저 VPC, Subnet, Routing, 접근 구조를 명확하게 설계하는 것이 중요하다는 점을 이해했다.
