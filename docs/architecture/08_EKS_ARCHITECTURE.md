# 08. PetClinic EKS 3-Tier 최종 아키텍처

## AWS 네트워크, EKS 관리 계층, Kubernetes 워크로드, 보안, 스토리지, 확장 및 운영 구조 통합 문서

이 문서는 PetClinic EKS 3-Tier 프로젝트에서 구축하고 검증한 전체 구조를 하나의 관점으로 연결한 최종 아키텍처 문서다.

앞선 문서가 각 기술 요소를 깊게 설명했다면, 이 문서는 다음 질문에 답한다.

```text
사용자 요청은 어디에서 시작해
어떤 AWS 리소스와 Kubernetes 리소스를 지나며
어디에 저장되는가?

각 계층은 왜 존재하는가?

장애가 발생하면 어느 Controller가 복구하는가?

권한, 네트워크, 스토리지와 운영 기능은
전체 구조 안에서 어떻게 연결되는가?
```

---

# 0. 문서 작성 기준

## 0.1 기준 자료

이 문서는 프로젝트에 기록된 다음 자료를 우선 기준으로 작성했다.

```text
README.md
day1.md
day2.md
day3.md
day04.md
DAY5_HANDOFF.md
01_EKS_AUTHENTICATION.md
02_STORAGE.md
03_NETWORK_POLICY.md
04_HPA.md
05_ALB_AND_INGRESS.md
06_ROLLING_UPDATE.md
07_STATEFULSET.md
```

## 0.2 실제 구성과 참고 설계를 구분한다

프로젝트에는 실제 실습 기록과 운영 확장용 참고 매니페스트가 함께 존재한다.

예를 들어 MySQL 관련 값에는 다음 차이가 있다.

| 구분 | 실제 실습 기록 | 참고 설계 예시 |
|---|---|---|
| Service | `mysql-service` | `mysql` |
| PVC | `mysql-data-mysql-0` | `data-mysql-0` |
| StorageClass | `gp3` | `ebs-gp3` |
| Storage | 10Gi | 20Gi |
| Image | MySQL 8.0 | MySQL 8.4 예시 |

이 문서는 실제 작업 일지와 README의 값을 현재 프로젝트 아키텍처로 사용한다.

참고 설계는 별도로 표시한다.

## 0.3 공개 문서 처리 원칙

다음 값은 구조 이해에 필요하지 않으므로 Placeholder 또는 이름 중심으로 기록한다.

```text
AWS Account ID
IAM Role ARN 전체
ACM Certificate ARN
EKS API Endpoint Host
ALB DNS 상세 식별자
EC2 Instance ID
Subnet ID
Security Group ID
EBS Volume ID
실제 Secret
```

다음 값은 아키텍처 설명을 위해 유지한다.

```text
Region
Availability Zone
VPC CIDR
Subnet CIDR
리소스 이름
서비스 이름
Port
Replica
Storage 크기
```

---

# Part 1. 프로젝트 개요

# 1. 프로젝트 목표

이 프로젝트의 목표는 Spring PetClinic을 단순히 EKS에 실행하는 것이 아니다.

다음 요소를 실제로 연결하고 검증하는 것이 목표였다.

- AWS VPC와 다중 Availability Zone
- Public Subnet과 Private Subnet 분리
- Private EKS API Endpoint
- Bastion과 EKS Admin 관리 구조
- Managed Node Group
- Nginx, Spring PetClinic, MySQL 3-Tier
- ALB Ingress와 HTTPS
- EKS Pod Identity
- EBS CSI와 Stateful Storage
- HPA
- Rolling Update와 Rollback
- Self Healing
- NetworkPolicy
- Monitoring 기반 운영 확장

---

# 2. 프로젝트 기술 범위

| 영역 | 사용 기술 |
|---|---|
| Cloud | AWS |
| Region | `ap-northeast-2` |
| Container Orchestration | Amazon EKS |
| Cluster Provisioning | `eksctl` |
| Compute | EC2 Managed Node Group |
| Web Tier | Nginx |
| Application Tier | Spring PetClinic |
| Data Tier | MySQL StatefulSet |
| Registry | Amazon ECR |
| Ingress | AWS Load Balancer Controller |
| External Load Balancer | Application Load Balancer |
| DNS | Route 53 |
| TLS | ACM |
| Pod Network | Amazon VPC CNI |
| Cluster DNS | CoreDNS |
| Service Routing | kube-proxy |
| Storage | Amazon EBS gp3 |
| Storage Integration | Amazon EBS CSI Driver |
| AWS Pod Authorization | EKS Pod Identity |
| Autoscaling | HPA |
| Resource Metrics | Metrics Server |
| Pod Network Security | Kubernetes NetworkPolicy |
| Monitoring Extension | Prometheus, Grafana, Alertmanager 계열 Stack |

---

# 3. 핵심 3-Tier 구조

```text
Web Tier
Nginx

↓

Application Tier
Spring PetClinic

↓

Data Tier
MySQL
```

각 계층의 역할은 다음과 같다.

| 계층 | 구성 | 역할 |
|---|---|---|
| Web | Nginx Deployment | Reverse Proxy, Forwarded Header 전달 |
| Application | PetClinic Deployment | Business Logic와 Web Application |
| Data | MySQL StatefulSet | 영속 데이터 저장 |

---

# 4. 전체 사용자 요청 흐름

```text
User Browser

↓

Route 53

↓

Application Load Balancer

↓

HTTPS Listener :443

↓

TLS Termination

↓

HTTP Target Group

↓

Nginx Pod :80

↓

was-service

↓

PetClinic Pod :8080

↓

mysql-service

↓

mysql-0 :3306

↓

PVC

↓

PV

↓

Amazon EBS gp3 10Gi
```

---

# 5. 전체 관리 흐름

```text
Local Mac

↓

SSH

↓

Bastion EC2
Public Subnet

↓

SSH ProxyJump

↓

EKS Admin EC2
Private Subnet

↓

HTTPS :443

↓

EKS Private API Endpoint

↓

Kubernetes API Server
```

---

# 6. 전체 이미지 공급 흐름

```text
Spring PetClinic Source

↓

Maven Build

↓

Multi-stage Docker Build

↓

Container Image

↓

Amazon ECR

↓

Worker Node Image Pull

↓

PetClinic Pod
```

---

# 7. 전체 제어 흐름

```text
YAML Desired State

↓

kubectl apply

↓

EKS API Server

↓

Controller Reconciliation

├── Deployment Controller
├── ReplicaSet Controller
├── StatefulSet Controller
├── EndpointSlice Controller
├── HPA Controller
├── AWS Load Balancer Controller
└── CSI Controller

↓

AWS 및 Kubernetes 실제 리소스 생성
```

---

# Part 2. AWS 네트워크 아키텍처

# 8. Region과 Availability Zone

| 항목 | 설정 |
|---|---|
| Region | `ap-northeast-2` |
| AZ A | `ap-northeast-2a` |
| AZ C | `ap-northeast-2c` |

두 Availability Zone에 Public Subnet과 Private Subnet을 분산했다.

---

# 9. VPC 구성

| 항목 | 값 |
|---|---|
| VPC 이름 | `petclinic-eks-vpc` |
| CIDR | `10.0.0.0/16` |
| 용도 | 프로젝트 전용 네트워크 |

VPC 내부에는 다음 주소 영역이 존재한다.

```text
10.0.0.0/16
```

---

# 10. Subnet 구성

| Subnet | CIDR | AZ | 주요 용도 |
|---|---|---|---|
| Public Subnet A | `10.0.0.0/24` | `ap-northeast-2a` | Bastion, NAT Gateway, ALB |
| Public Subnet C | `10.0.1.0/24` | `ap-northeast-2c` | ALB |
| Private Subnet A | `10.0.10.0/24` | `ap-northeast-2a` | EKS Admin, Worker Node |
| Private Subnet C | `10.0.11.0/24` | `ap-northeast-2c` | Worker Node |

---

# 11. Public Subnet의 역할

Public Subnet은 Internet Gateway로 향하는 기본 경로를 가진다.

```text
0.0.0.0/0
→ Internet Gateway
```

배치 리소스:

- Bastion EC2
- NAT Gateway
- Internet-facing ALB
- Public IPv4를 필요로 하는 경계 리소스

Worker Node와 EKS Admin은 배치하지 않는다.

---

# 12. Private Subnet의 역할

Private Subnet은 Internet Gateway에 직접 연결하지 않는다.

배치 리소스:

- EKS Admin EC2
- Managed Node Group
- Kubernetes Pod
- EBS를 사용하는 MySQL Pod

외부로 나가는 통신은 NAT Gateway를 사용한다.

---

# 13. Internet Gateway

Internet Gateway는 VPC와 Internet 사이의 통신 경계다.

```text
Internet

↓

Internet Gateway

↓

Public Route Table

↓

Public Subnet Resource
```

ALB와 Bastion은 Public Subnet을 통해 외부와 연결된다.

---

# 14. NAT Gateway

학습 프로젝트에서는 NAT Gateway를 1개 사용했다.

배치:

```text
Public Subnet A
ap-northeast-2a
```

Private Subnet의 주요 Outbound 용도:

- Package Repository 접근
- Amazon ECR Image Pull 경로
- AWS Public API 접근
- Helm Repository 접근
- 외부 Container Registry 접근
- 운영 도구 설치

---

# 15. 단일 NAT Gateway의 트레이드오프

장점:

- 학습 비용 절감
- 구조 단순화
- Route Table 관리 감소

한계:

- NAT Gateway가 위치한 AZ 장애 영향
- Private Subnet C의 Cross-AZ 통신 가능
- Cross-AZ 데이터 전송 비용 가능
- 완전한 Multi-AZ Outbound 구조가 아님

운영 개선안:

```text
Public Subnet A
→ NAT Gateway A

Public Subnet C
→ NAT Gateway C

Private Route Table A
→ NAT Gateway A

Private Route Table C
→ NAT Gateway C
```

이 구조는 프로젝트의 현재 구성에 적용된 것이 아니라 운영 확장 방향이다.

---

# 16. Route Table

## Public Route Table

```text
10.0.0.0/16
→ local

0.0.0.0/0
→ Internet Gateway
```

연결 대상:

- Public Subnet A
- Public Subnet C

## Private Route Table

```text
10.0.0.0/16
→ local

0.0.0.0/0
→ NAT Gateway
```

연결 대상:

- Private Subnet A
- Private Subnet C

---

# 17. EKS와 ALB Subnet Tag

Subnet에는 EKS와 AWS Load Balancer Controller가 용도를 식별할 수 있도록 Tag를 구성했다.

개념:

```text
Public Subnet
→ Internet-facing Load Balancer 후보

Private Subnet
→ Internal Load Balancer 및 Worker Node 후보
```

프로젝트 Ingress에서는 Public Subnet을 명시적으로 지정하는 방식도 사용했다.

---

# 18. AWS 네트워크 아키텍처 다이어그램

```text
AWS Region: ap-northeast-2
└── VPC: 10.0.0.0/16
    │
    ├── AZ A: ap-northeast-2a
    │   │
    │   ├── Public Subnet A: 10.0.0.0/24
    │   │   ├── Bastion EC2
    │   │   ├── NAT Gateway
    │   │   └── ALB Node
    │   │
    │   └── Private Subnet A: 10.0.10.0/24
    │       ├── EKS Admin EC2
    │       ├── Worker Node
    │       ├── Kubernetes Pod
    │       └── EBS Attachment
    │
    └── AZ C: ap-northeast-2c
        │
        ├── Public Subnet C: 10.0.1.0/24
        │   └── ALB Node
        │
        └── Private Subnet C: 10.0.11.0/24
            ├── Worker Node
            └── Kubernetes Pod
```

---

# Part 3. EKS 관리 및 제어 계층

# 19. EKS Control Plane

EKS Control Plane은 AWS가 관리한다.

프로젝트가 직접 운영하지 않는 대표 구성:

- Kubernetes API Server
- etcd
- Scheduler
- Controller Manager
- Control Plane Availability

프로젝트가 직접 관리하는 것은 다음이다.

- Cluster 설정
- API Endpoint 접근 정책
- Node Group
- Kubernetes Resource
- Add-on
- IAM Role
- Logging 설정
- Workload 운영

---

# 20. EKS Cluster 설정

프로젝트 기록 기준:

| 항목 | 값 |
|---|---|
| Cluster 이름 | `petclinic-cluster` |
| Region | `ap-northeast-2` |
| Kubernetes Version | 프로젝트 생성 기록상 1.34 |
| Public API Endpoint | 비활성화 |
| Private API Endpoint | 활성화 |
| Control Plane Logging | 활성화 |
| 기존 VPC 사용 | 예 |

이 Version 값은 프로젝트를 생성한 당시 설정을 기록한 것이다.

---

# 21. Private API Endpoint

설정:

```yaml
clusterEndpoints:
  publicAccess: false
  privateAccess: true
```

의미:

```text
Internet에서 EKS API 직접 접근
차단

VPC 내부에서 EKS API 접근
허용
```

장점:

- API Server 공개 노출 최소화
- 관리 경로 통제
- Private Network 기반 운영

한계:

- 관리 서버 장애 시 접근 경로 확보 필요
- VPN, Direct Connect, SSM 또는 Bastion 같은 별도 경로 필요
- 외부 CI/CD에서 직접 접근하기 어려움

---

# 22. Bastion EC2

Bastion은 Public Subnet의 관리 진입점이다.

```text
Local Mac

↓

Bastion EC2

↓

EKS Admin EC2
```

주요 역할:

- Private Subnet 관리 서버로 SSH 중계
- Public Internet에 Private EC2를 직접 노출하지 않음
- 관리 경로 집중

Bastion 자체가 EKS Control Plane은 아니다.

---

# 23. EKS Admin EC2

EKS Admin EC2는 Private Subnet에 위치한다.

설치 도구:

- AWS CLI v2
- `eksctl`
- `kubectl`
- Helm

주요 역할:

- EKS Cluster 생성
- kubeconfig 관리
- Kubernetes 매니페스트 적용
- Helm Chart 설치
- Cluster 상태 점검
- AWS API와 EKS API 접근

---

# 24. 관리 경로

```text
MacBook

↓

SSH Config 또는 ProxyJump

↓

Bastion Public IP

↓

EKS Admin Private IP

↓

EKS Private API Endpoint
```

이 구조에서 Worker Node와 EKS Admin에는 Public IP를 할당하지 않는다.

---

# 25. kubeconfig Context 문제

실제 프로젝트에서는 MacBook의 `kubectl`이 기존 GKE Context를 바라보는 문제가 있었다.

해결 방향:

```text
실제 적용 위치
EKS Admin EC2

↓

aws eks update-kubeconfig

↓

현재 Context 확인

↓

kubectl get nodes
```

확인 명령:

```bash
kubectl config current-context
```

---

# 26. EKS API 연결 문제

Cluster 생성 마지막 단계에서 Private API Endpoint 연결 Timeout이 발생했다.

검증 흐름:

```text
EKS Endpoint DNS 확인

↓

Private IP 확인

↓

TCP 443 연결 확인

↓

kubeconfig 재생성

↓

kubectl get nodes
```

이 사례는 Control Plane 리소스 생성 실패와 관리 Client 연결 실패를 구분해야 함을 보여준다.

---

# Part 4. Worker Node와 Data Plane

# 27. Managed Node Group

최종 프로젝트 설정:

| 항목 | 값 |
|---|---|
| Node Group | `petclinic-nodegroup` |
| Instance Type | `t3.medium` |
| Desired Capacity | 3 |
| Minimum Size | 2 |
| Maximum Size | 3 |
| Placement | Private Subnet A/C |
| Root Volume | gp3 30GiB |
| Encryption | 활성화 |

---

# 28. 초기 Instance Type 변경

초기 계획:

```text
t3.large
```

최종 변경:

```text
t3.medium
```

이유:

- 학습 비용 절감
- 기본 3-Tier 실습 범위에 맞춘 규모
- Worker Node 3대로 Pod 분산 관찰 가능

---

# 29. Node Group의 Min과 Max

설정:

```text
Desired
3

Min
2

Max
3
```

그러나 Cluster Autoscaler나 Karpenter를 구성하지 않았으므로 Node 수가 HPA에 따라 자동 변경되는 구조는 아니다.

현재 프로젝트에서는 Worker Node 3대를 유지했다.

---

# 30. Worker Node에 배치되는 구성

```text
Worker Node

├── kubelet
├── Container Runtime
├── kube-proxy
├── aws-node
│   ├── Amazon VPC CNI
│   └── NetworkPolicy Agent
├── ebs-csi-node
├── node-exporter 확장 가능
└── Application Pod
```

---

# 31. Node와 Pod의 관계

Pod는 특정 Node에 Scheduling된다.

```text
Scheduler

↓

Pod의 Resource Request 확인

↓

Node Capacity 확인

↓

Affinity와 Topology 확인

↓

Pod IP와 Volume 조건 확인

↓

Node 선택
```

---

# 32. Pod IP

Amazon VPC CNI를 사용하므로 Pod는 VPC에서 통신 가능한 IP를 할당받는다.

```text
Pod

↓

VPC CNI

↓

VPC Address
```

이 구조는 ALB Target Type `ip`로 Pod를 직접 Target에 등록하는 기반이 된다.

---

# 33. Pod IP와 Service IP

| 항목 | Pod IP | Service ClusterIP |
|---|---|---|
| 대상 | 개별 Pod | 논리적 Service |
| 변경 가능성 | Pod 재생성 시 변경 가능 | Service 수명 동안 안정적 |
| 실제 Network Interface | VPC CNI 구조와 연결 | 일반적으로 가상 Service IP |
| 사용 목적 | 실제 Backend | 안정적인 접근점 |

---

# Part 5. Container Image 아키텍처

# 34. Spring PetClinic Build

Day 2에서 다음 과정을 검증했다.

```text
Source 확인

↓

Java와 Maven 설정 확인

↓

Maven Build

↓

JAR 생성

↓

Docker Image Build
```

---

# 35. Multi-stage Build

개념:

```text
Build Stage
Maven과 JDK

↓

JAR Artifact

↓

Runtime Stage
더 작은 실행 환경
```

장점:

- Build Tool을 Runtime Image에서 제거
- Image 크기 감소
- 공격 표면 감소
- Build와 Runtime 역할 분리

---

# 36. MySQL 연결 검증

EKS 배포 전 Docker 환경에서 다음을 먼저 검증했다.

```text
MySQL Container

↓

PetClinic Container

↓

Database Table 생성 확인
```

이 과정으로 애플리케이션 이미지의 MySQL Profile과 연결 설정을 확인했다.

---

# 37. Nginx Reverse Proxy 검증

EKS 배포 전 Docker 환경에서 다음을 확인했다.

```text
Nginx Container

↓

PetClinic Upstream

↓

HTTP 요청 정상
```

Nginx가 단독으로 실행될 때 Upstream DNS를 찾지 못하는 오류도 경험했다.

이는 Nginx 설정이 기대하는 Backend DNS가 같은 Container Network 또는 Kubernetes DNS에 존재해야 함을 보여준다.

---

# 38. Amazon ECR

PetClinic 이미지는 Amazon ECR에 Push했다.

개념:

```text
Docker Host

↓

aws ecr get-login-password

↓

docker login

↓

docker push

↓

ECR Repository

↓

Worker Node Pull
```

---

# 39. AWS Signature와 System Time

실제 ECR 로그인 중 다음 오류가 발생했다.

```text
InvalidSignatureException
Signature expired
```

원인:

```text
Docker Host 시간 오차
```

해결:

- NTP 활성화
- Chrony 활성화
- `chronyc makestep`
- AWS CLI 요청 재시도

아키텍처 관점에서 시간 동기화는 인증, TLS, 로그 상관관계에 중요한 기반이다.

---

# 40. Image Pull 권한

EKS Admin Role의 ECR 조회 권한과 Worker Node의 Image Pull 권한은 역할이 다르다.

```text
EKS Admin IAM Role
→ 관리자가 ECR API 조회

Worker Node IAM Role
→ Pod Image Pull
```

관리자에게 `ecr:DescribeRepositories` 권한이 없더라도 Worker Node Role에 Pull 권한이 있으면 Pod 실행은 가능할 수 있다.

---

# Part 6. Kubernetes 리소스 계층

# 41. Namespace

프로젝트 전용 Namespace:

```text
petclinic
```

역할:

- 리소스 논리 분리
- NetworkPolicy 범위 정의
- Name 충돌 방지
- 운영 명령 범위 제한

---

# 42. Web Tier

| 항목 | 설정 |
|---|---|
| Workload | Nginx Deployment |
| Replica | 2 |
| Service | `nginx-service` |
| Container Port | 80 |
| Configuration | ConfigMap + VolumeMount |
| Health Check | `/nginx-health` |

---

# 43. Application Tier

| 항목 | 설정 |
|---|---|
| Workload | Spring PetClinic Deployment |
| 기본 Replica | 2 |
| HPA | 2에서 6 |
| Service | `was-service` |
| Container Port | 8080 |
| Profile | `mysql` |
| Health Check | Spring Boot Actuator |
| Image Registry | Amazon ECR |

---

# 44. Data Tier

| 항목 | 설정 |
|---|---|
| Workload | MySQL StatefulSet |
| Replica | 1 |
| Pod | `mysql-0` |
| Service | `mysql-service` |
| Service Type | Headless |
| Container Port | 3306 |
| Data Path | `/var/lib/mysql` |
| PVC | `mysql-data-mysql-0` |
| StorageClass | `gp3` |
| Capacity | 10Gi |

---

# 45. Kubernetes Add-on과 Controller

프로젝트에서 확인하거나 설치한 구성:

- Amazon VPC CNI
- CoreDNS
- kube-proxy
- EKS Pod Identity Agent
- Amazon EBS CSI Driver
- AWS Load Balancer Controller
- Metrics Server
- Amazon VPC CNI NetworkPolicy Agent

Day 5 확장 영역:

- Prometheus
- Grafana
- Alertmanager
- kube-state-metrics
- node-exporter
- Prometheus Operator

---

# 46. Kubernetes 리소스 관계

```text
Namespace/petclinic

├── Deployment/nginx
│   ├── ReplicaSet
│   ├── Pod ×2
│   ├── ConfigMap
│   └── Service/nginx-service
│
├── Deployment/petclinic
│   ├── ReplicaSet
│   ├── Pod ×2~6
│   ├── ConfigMap
│   ├── Service/was-service
│   └── HPA
│
├── StatefulSet/mysql
│   ├── Pod/mysql-0
│   ├── Service/mysql-service
│   ├── Secret
│   ├── ConfigMap
│   └── PVC/mysql-data-mysql-0
│
├── Ingress
└── NetworkPolicy ×7
```

---

# Part 7. External Access와 HTTPS

# 47. Route 53

사용 도메인:

```text
www.godgpt.cloud
```

Route 53은 도메인을 ALB 주소로 연결한다.

```text
www.godgpt.cloud

↓

Alias Record

↓

Application Load Balancer
```

---

# 48. ACM Certificate

ACM Certificate는 ALB HTTPS Listener에 연결된다.

```text
Client

↓

TLS Handshake

↓

ACM Certificate

↓

ALB
```

Certificate Private Key는 Application Pod에 배포하지 않는다.

---

# 49. TLS Termination

프로젝트 흐름:

```text
Client
HTTPS :443

↓

ALB
TLS Termination

↓

Nginx Target
HTTP :80
```

ALB가 외부 HTTPS를 종료하고 내부 Target에는 HTTP로 전달한다.

---

# 50. HTTP에서 HTTPS Redirect

ALB Listener 설정으로 HTTP 요청을 HTTPS로 Redirect하는 구조를 사용했다.

```text
HTTP :80

↓

Redirect

↓

HTTPS :443
```

---

# 51. Ingress

Ingress는 다음 Desired State를 선언한다.

- Ingress Class
- ALB Scheme
- Target Type
- Listener
- Certificate
- Health Check
- Backend Service
- Path Rule

AWS Load Balancer Controller가 이 선언을 AWS 리소스로 변환한다.

---

# 52. AWS Load Balancer Controller 흐름

```text
Ingress 적용

↓

API Server 저장

↓

AWS Load Balancer Controller 감지

↓

Reconcile

↓

AWS ELBv2 API

├── ALB 생성
├── Listener 생성
├── Rule 생성
├── Target Group 생성
├── Security Group 조정
└── Target 등록

↓

Ingress Status Address 갱신
```

---

# 53. Ingress 주요 설정

프로젝트 기록의 핵심 설정:

```yaml
ingressClassName: alb

metadata:
  annotations:
    alb.ingress.kubernetes.io/scheme: internet-facing
    alb.ingress.kubernetes.io/target-type: ip
```

Backend:

```text
nginx-service:80
```

HTTPS 구성 단계에서는 다음 종류의 Annotation을 사용한다.

```text
listen-ports
certificate-arn
ssl-redirect
healthcheck-path
```

실제 ARN은 공개 문서에서 제외한다.

---

# 54. Target Type `ip`

```text
ALB Target Group

↓

Nginx Pod IP
```

Instance Target 방식과 달리 NodePort를 중간 Target으로 사용하지 않고 Pod IP를 직접 등록한다.

기반 요소:

- Amazon VPC CNI
- EndpointSlice
- AWS Load Balancer Controller
- TargetGroupBinding 계층

---

# 55. ALB Health Check

Web Tier Health Check:

```text
/nginx-health
```

동작:

```text
ALB

↓

Target Group Health Check

↓

Nginx Pod

↓

HTTP 200

↓

Healthy
```

Target이 Unhealthy이면 외부 트래픽을 받지 않는다.

---

# 56. Forwarded Header 문제

HTTPS 적용 후 Owner 추가 과정에서 다음 오류가 발생했다.

```text
400 Bad Request:
The plain HTTP request was sent to HTTPS port
```

원인:

```text
Client는 HTTPS

↓

ALB에서 TLS 종료

↓

ALB → Nginx는 HTTP

↓

Nginx의 $scheme은 http

↓

X-Forwarded-Proto가 http로 덮어쓰기됨

↓

PetClinic이 원래 요청을 HTTP로 잘못 인식
```

---

# 57. Forwarded Header 해결

Nginx가 ALB에서 받은 Forwarded Header를 유지하도록 수정했다.

```nginx
proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
proxy_set_header X-Forwarded-Port  $http_x_forwarded_port;
proxy_set_header X-Forwarded-Host  $http_x_forwarded_host;
```

이 설정은 Nginx ConfigMap에 분리했다.

```text
petclinic-nginx-config

↓

nginx.conf

↓

/etc/nginx/nginx.conf
```

---

# 58. 외부 요청 상세 흐름

```text
1.
Browser가 https://www.godgpt.cloud 요청

2.
Route 53이 ALB로 DNS 응답

3.
Browser와 ALB가 TLS Handshake

4.
ALB가 HTTPS 요청 복호화

5.
Listener Rule이 nginx-service Backend 선택

6.
Target Group이 Healthy Nginx Pod IP 선택

7.
Nginx가 Forwarded Header 유지

8.
Nginx가 was-service로 Reverse Proxy

9.
was-service가 Ready PetClinic Pod 선택

10.
PetClinic이 mysql-service로 Query

11.
MySQL이 EBS에 Data 저장

12.
응답이 반대 방향으로 반환
```

---

# Part 8. Service와 Cluster 내부 통신

# 59. Nginx Service

```text
nginx-service

↓

Nginx Pod ×2
```

Ingress의 Backend Service다.

---

# 60. PetClinic Service

```text
was-service

↓

PetClinic Pod ×2~6
```

Nginx는 Pod IP를 직접 저장하지 않고 Service DNS를 사용한다.

---

# 61. MySQL Headless Service

```text
mysql-service
clusterIP: None

↓

mysql-0
```

StatefulSet의 안정적인 DNS 정체성을 제공한다.

---

# 62. CoreDNS

Service 이름을 Cluster 내부 주소로 변환한다.

예:

```text
was-service.petclinic.svc.cluster.local
```

```text
mysql-0.mysql-service.petclinic.svc.cluster.local
```

---

# 63. EndpointSlice

EndpointSlice는 Service가 사용할 Pod IP와 상태를 제공한다.

```text
Service Selector

↓

EndpointSlice Controller

↓

Ready Pod IP 목록
```

HPA와 Rolling Update 중 EndpointSlice도 함께 변경된다.

---

# 64. kube-proxy

각 Node의 kube-proxy는 Service와 EndpointSlice 정보를 기반으로 Service Traffic Rule을 구성한다.

```text
Service ClusterIP

↓

Node Network Rule

↓

Ready Pod IP
```

---

# 65. Readiness와 Service Routing

```text
Pod Running
하지만 Readiness 실패

↓

Ready = False

↓

Service Backend에서 제외
```

Rolling Update에서 새 Pod가 Ready가 된 뒤 기존 Pod를 줄일 수 있는 이유와 연결된다.

---

# Part 9. Application Tier 운영

# 66. PetClinic Deployment

기본 Replica:

```text
2
```

역할:

- HTTP 요청 처리
- Owner, Pet, Visit 기능
- MySQL Query
- Actuator Health Endpoint 제공

---

# 67. Resource Request

CPU 기반 HPA를 위해 Container CPU Request가 필요하다.

개념:

```text
현재 CPU 사용량

÷

CPU Request

=

CPU Utilization
```

---

# 68. Metrics Server

Metrics Server는 Node와 Pod의 CPU, Memory 사용량을 Resource Metrics API로 제공한다.

사용 기능:

```text
kubectl top
HPA Resource Metric
```

---

# 69. HPA 설정

| 항목 | 값 |
|---|---|
| 대상 | PetClinic Deployment |
| Minimum Replica | 2 |
| Maximum Replica | 6 |
| 활성 Metric | CPU |
| Target | 60% |

---

# 70. HPA 검증 결과

```text
부하 전
2개

↓

부하 증가
3개

↓

부하 강화
6개

↓

부하 종료

↓

Scale-in
2개
```

HPA는 무조건 최대 Replica까지 확장하지 않는다.

목표 CPU를 만족하는 Replica 수를 계산한다.

---

# 71. HPA와 Node Auto Scaling

```text
HPA
→ Pod 수 조절

Cluster Autoscaler 또는 Karpenter
→ Node 수 조절
```

이번 프로젝트에는 Node Auto Scaling을 구성하지 않았다.

따라서 Worker Node 자원이 부족하면 HPA가 요청한 Pod가 Pending될 수 있다.

---

# 72. Rolling Update

실습:

```text
petclinic:v2.0

↓

petclinic:v3.0

↓

새 ReplicaSet

↓

새 Pod Ready

↓

기존 Pod 종료
```

실제 이미지 내용은 동일하고 Tag 문자열만 달랐다.

목적은 Deployment 교체 메커니즘 검증이었다.

---

# 73. Rollback

```bash
kubectl rollout undo deployment/petclinic \
  -n petclinic
```

결과:

```text
v3.0

↓

이전 Revision

↓

v2.0
```

Deployment Rollback은 DB Schema, ConfigMap 현재 값과 외부 AWS 변경 전체를 자동 복원하지 않는다.

---

# 74. Deployment Self Healing

실습:

```text
PetClinic Pod 삭제

↓

ReplicaSet Controller가 Replica 부족 감지

↓

새 Pod 생성

↓

Ready 상태 복구
```

이 동작은 Version Update가 아니라 현재 Desired State 복구다.

---

# Part 10. Data Tier와 Storage

# 75. MySQL StatefulSet

실제 구성:

```text
StatefulSet/mysql

↓

Pod/mysql-0

↓

PVC/mysql-data-mysql-0

↓

EBS gp3 10Gi
```

---

# 76. Stable Identity

StatefulSet이 유지하는 핵심:

- `mysql-0` 이름
- Ordinal 0
- 안정적인 DNS
- PVC 연결 규칙

Pod UID와 Pod IP는 재생성 시 바뀔 수 있다.

---

# 77. Headless Service DNS

```text
mysql-0.mysql-service.petclinic.svc.cluster.local
```

Pod IP가 바뀌어도 동일한 이름으로 접근할 수 있다.

---

# 78. StorageClass

실제 프로젝트:

```yaml
provisioner: ebs.csi.aws.com
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
```

StorageClass 이름:

```text
gp3
```

---

# 79. Dynamic Provisioning

```text
StatefulSet

↓

PVC 생성

↓

StorageClass

↓

EBS CSI Controller

↓

AWS EBS API

↓

EBS Volume 생성

↓

PV 생성

↓

PVC Bound
```

---

# 80. EBS CSI Driver

구성:

```text
Controller Component
→ EBS 생성, 삭제, Attach 요청

Node Component
→ Node에서 Mount와 Unmount
```

AWS API 호출 권한에는 EKS Pod Identity를 사용했다.

---

# 81. EBS Availability Zone

```text
EBS Volume
특정 AZ

↓

Mount 가능한 Worker Node
같은 AZ
```

MySQL Pod가 다른 Node로 이동하더라도 같은 AZ의 Node가 필요하다.

---

# 82. Data Persistence 검증

```text
Owner 데이터 생성

↓

mysql-0 삭제

↓

mysql-0 재생성

↓

기존 PVC 연결

↓

기존 EBS Mount

↓

Owner 데이터 유지
```

---

# 83. StatefulSet Self Healing과 HA의 차이

검증한 것:

- Pod 재생성
- 같은 이름 복구
- 기존 PVC 재연결
- 데이터 유지

검증하지 않은 것:

- MySQL Replication
- 자동 Primary Failover
- Multi-AZ Database
- Zero Downtime Database Recovery
- Point-in-Time Recovery

---

# 84. MySQL Replica 1의 한계

MySQL이 단일 Replica이므로 다음 상황에서 중단이 발생할 수 있다.

- MySQL Process 재시작
- Pod 재생성
- EBS Detach와 Attach
- Node 장애
- AZ 장애
- Volume 장애

StatefulSet은 데이터 연결과 Pod 복구를 자동화하지만 Database HA를 만들지는 않는다.

---

# Part 11. IAM과 AWS 권한 구조

# 85. 권한 계층

```text
Human / Admin
→ EKS Admin IAM Role

Worker Node
→ Node IAM Role

AWS Controller Pod
→ ServiceAccount + Pod Identity + IAM Role
```

각 권한 주체를 분리한다.

---

# 86. EKS Admin IAM Role

EKS Admin EC2는 프로젝트 관리용 IAM Role을 사용했다.

역할:

- EKS 조회 및 관리
- Cluster 생성
- kubeconfig 생성
- 필요한 AWS API 호출
- Helm과 Kubernetes 운영

실제 Role ARN은 공개 문서에서 제외한다.

---

# 87. Worker Node IAM Role

역할:

- EKS Node 등록
- Amazon ECR Image Pull
- VPC CNI 관련 기능
- Node 운영에 필요한 AWS 접근

Application Pod에 AWS 서비스 권한을 주기 위해 Worker Node Role을 광범위하게 공유하지 않는다.

---

# 88. EKS Pod Identity

프로젝트에서 Pod Identity를 사용한 구성:

- Amazon EBS CSI Driver
- AWS Load Balancer Controller

흐름:

```text
Pod

↓

ServiceAccount

↓

Pod Identity Association

↓

IAM Role

↓

Temporary Credential

↓

AWS API
```

---

# 89. EBS CSI 권한

```text
EBS CSI Controller Pod

↓

ServiceAccount

↓

Pod Identity

↓

EBS 관련 IAM Role

↓

EC2 EBS API
```

가능한 작업:

- Volume 생성
- Volume 삭제
- Attach
- Detach
- Tag 관리

IAM Policy 범위에 따라 달라진다.

---

# 90. AWS Load Balancer Controller 권한

```text
aws-load-balancer-controller Pod

↓

ServiceAccount

↓

Pod Identity

↓

AmazonEKSLoadBalancerControllerRole

↓

ELBv2, EC2, Security Group API
```

실제 설치에서 사용한 ServiceAccount:

```text
kube-system/aws-load-balancer-controller
```

---

# 91. Static Access Key를 사용하지 않은 이유

- Secret에 장기 Credential 저장 방지
- Credential Rotation 부담 감소
- ServiceAccount 단위 권한 분리
- Temporary Credential 사용
- 최소 권한 설계 용이

---

# Part 12. 보안 아키텍처

# 92. 보안 계층

```text
Internet Boundary
→ Route 53, ALB, Security Group

AWS Network Boundary
→ VPC, Subnet, Route Table, NACL 선택 가능

Cluster API Boundary
→ Private EKS Endpoint

Node Boundary
→ EC2 Security Group와 IAM

Pod Boundary
→ NetworkPolicy

Application Boundary
→ Nginx, Spring Security 설정

Secret Boundary
→ Kubernetes Secret와 Git 제외
```

---

# 93. Security Group과 NetworkPolicy

| 항목 | Security Group | NetworkPolicy |
|---|---|---|
| 계층 | AWS ENI/Instance | Kubernetes Pod |
| 기준 | IP, Port, SG | Pod Label, Namespace, CIDR, Port |
| 적용 위치 | AWS Network | CNI Data Plane |
| 목적 | AWS 리소스 경계 | Pod 간 최소 권한 |

두 기능은 대체 관계가 아니라 서로 다른 계층의 방어다.

---

# 94. Default Deny

`petclinic` Namespace에 Ingress와 Egress를 기본 차단했다.

```text
정책이 없는 통신
차단

명시적으로 허용한 통신
허용
```

---

# 95. 허용한 정상 경로

```text
ALB
→ Nginx TCP 80

Nginx
→ PetClinic TCP 8080

PetClinic
→ MySQL TCP 3306

Pod
→ CoreDNS UDP/TCP 53
```

---

# 96. 차단한 경로

```text
Nginx
X
MySQL 직접 접근

Label 없는 임시 Pod
X
MySQL 접근

불필요한 Pod 간 통신
X
차단
```

---

# 97. ALB 허용 방식

ALB는 Kubernetes Pod가 아니다.

따라서 `podSelector`로 선택할 수 없다.

프로젝트에서는 VPC CIDR 기반 `ipBlock`을 사용했다.

```yaml
ipBlock:
  cidr: 10.0.0.0/16
```

이는 학습 프로젝트의 단순화된 허용 범위다.

운영 환경에서는 더 좁은 소스 범위나 Security Group 기반 통제와 함께 검토할 수 있다.

---

# 98. DNS Egress

Default Deny Egress를 적용하면 DNS Query도 차단될 수 있다.

따라서 CoreDNS로 나가는 다음 Port를 허용했다.

```text
UDP 53
TCP 53
```

DNS가 차단되면 다음 이름 기반 통신이 실패한다.

```text
was-service
mysql-service
Kubernetes Service DNS
```

---

# 99. Secret 관리

MySQL Credential은 Kubernetes Secret으로 분리했다.

공개 저장소 관리:

```text
secret.example.yaml
→ Git 포함 가능

secret.yaml
→ .gitignore
```

주의:

```text
Kubernetes Secret
기본적으로 Base64 Encoding

Base64
≠
Encryption
```

운영 개선 방향:

- AWS Secrets Manager
- External Secrets
- KMS 기반 Encryption at Rest
- Secret Rotation
- RBAC 최소 권한

---

# Part 13. 가용성과 복구 구조

# 100. 계층별 Replica

| 계층 | Replica |
|---|---|
| ALB | AWS 관리 Multi-AZ 구조 |
| Nginx | 2 |
| PetClinic | 기본 2, HPA 최대 6 |
| MySQL | 1 |
| Worker Node | 3 |
| AWS Load Balancer Controller | 설치 기록상 2 |
| EBS CSI | Controller와 Node 구성 |

---

# 101. Nginx 가용성

Nginx Pod 2개를 배치했다.

하나의 Pod가 삭제되어도 Deployment가 새 Pod를 생성한다.

ALB Target Group은 Healthy Pod로 요청을 전달한다.

---

# 102. PetClinic 가용성

기본 Replica 2개다.

지원 기능:

- Deployment Self Healing
- Readiness 기반 Service Routing
- Rolling Update
- HPA Scale-out
- Multi-Node Scheduling

---

# 103. MySQL 가용성

현재 Replica 1개다.

지원 기능:

- Pod 재생성
- PVC 재연결
- 데이터 영속성

지원하지 않는 기능:

- Multi-Primary
- Replica Failover
- Multi-AZ Data Replication

---

# 104. Worker Node 가용성

Worker Node 3대를 Private Subnet A/C에 배치했다.

Pod Scheduling이 여러 Node에 분산될 수 있다.

그러나 Node Auto Scaling은 구성하지 않았다.

---

# 105. ALB 가용성

Public Subnet A와 C를 사용해 ALB가 두 Availability Zone에 걸쳐 동작하도록 구성했다.

AWS가 ALB Infrastructure를 관리한다.

Target Health Check를 통해 Healthy Nginx Target으로 요청을 전달한다.

---

# 106. EBS의 가용성 한계

EBS는 특정 Availability Zone에 속한다.

따라서 MySQL Data Tier는 Application Tier보다 강한 AZ 제약을 가진다.

```text
Application Pod
→ 다른 AZ에서 재생성 가능

MySQL EBS
→ 원래 AZ와 결합
```

---

# 107. 단일 장애 지점

현재 구조의 주요 단일 장애 지점 또는 한계:

- NAT Gateway 1개
- MySQL Replica 1개
- EBS 단일 AZ
- EKS Admin EC2 1개
- Bastion EC2 1개
- Node Auto Scaling 미구성
- 외부 Secret Manager 미구성

---

# 108. Self Healing 범위

| 장애 | 자동 복구 |
|---|---|
| Nginx Pod 삭제 | Deployment가 재생성 |
| PetClinic Pod 삭제 | Deployment가 재생성 |
| MySQL Pod 삭제 | StatefulSet이 재생성 |
| PetClinic 부하 증가 | HPA가 Replica 조정 |
| Worker Node 부족 | 자동 Node 증설 없음 |
| MySQL AZ 장애 | 자동 Multi-AZ Failover 없음 |
| PVC 삭제 | 데이터 손실 가능 |
| 잘못된 DB Query | 자동 복구 없음 |

---

# Part 14. Observability 아키텍처

# 109. Metrics Server와 Monitoring Stack의 차이

## Metrics Server

목적:

- `kubectl top`
- HPA Resource Metric

특성:

- 짧은 시점의 Resource Metric
- 장기 보관과 풍부한 Dashboard가 목적이 아님

## Prometheus 계열 Stack

목적:

- Time Series 수집
- 장기 추세 관찰
- Query
- Dashboard
- Alert

---

# 110. Day 5 Monitoring 확장

Day 5 작업 방향은 Helm 기반 `kube-prometheus-stack`이다.

포함 구성:

- Prometheus
- Grafana
- Alertmanager
- kube-state-metrics
- node-exporter
- Prometheus Operator

Namespace:

```text
monitoring
```

---

# 111. Monitoring 데이터 흐름

```text
Node / Pod / Kubernetes API

↓

Exporter와 ServiceMonitor

↓

Prometheus

↓

PromQL

↓

Grafana Dashboard

↓

Alert Rule

↓

Alertmanager
```

---

# 112. 관찰 대상

- Worker Node CPU
- Worker Node Memory
- Pod CPU
- Pod Memory
- Pod Restart
- Deployment Replica
- HPA Replica 변화
- MySQL Pod 상태
- PVC 사용량
- Network Traffic
- Alert 상태

---

# 113. Day 5 상태 구분

현재 대화에서 Monitoring Stack의 UI 접근과 구성 요소 확인은 진행되었다.

다만 첨부된 `DAY5_HANDOFF.md`는 작업 계획 문서이며, 프로젝트 전용 Alert Rule이 실제로 생성되었다는 근거는 포함하지 않는다.

따라서 최종 아키텍처에서는 다음처럼 구분한다.

| 항목 | 상태 |
|---|---|
| Monitoring 설계 | 정의됨 |
| Prometheus 계열 Stack 설치 | 현재 작업 흐름에서 확인 |
| Grafana 접근 | 현재 작업 흐름에서 확인 |
| Alertmanager 접근 | 현재 작업 흐름에서 확인 |
| 프로젝트 전용 Alert Rule | 별도 결과 문서로 검증 필요 |
| 외부 Email/Slack 알림 | 적용 근거 없음 |

---

# 114. Alert 후보

프로젝트 설계에서 정의한 후보:

- Pod Not Ready
- Container Restart 증가
- Node CPU 과다
- Node Memory 과다
- HPA Maximum Replica 장시간 유지
- MySQL Pod Down
- PVC 사용량 임계치 초과
- External Target 비정상

이 항목은 설계 후보이며 실제 Rule 적용 여부와 구분한다.

---

# Part 15. 장애와 트러블슈팅 지도

# 115. 장애 분석의 기본 원칙

아키텍처 계층을 따라 위에서 아래로 확인한다.

```text
DNS

↓

ALB

↓

Ingress와 Controller

↓

Nginx

↓

Service와 EndpointSlice

↓

PetClinic

↓

MySQL Service

↓

MySQL Pod

↓

PVC, PV, EBS
```

---

# 116. 외부 접속 실패

확인 순서:

1. Route 53 Record
2. ACM Certificate
3. ALB 상태
4. Listener
5. Target Group Health
6. Ingress Event
7. AWS Load Balancer Controller Log
8. Nginx Pod와 Service
9. NetworkPolicy
10. Application Health

---

# 117. ALB Address가 생성되지 않음

확인:

```bash
kubectl describe ingress \
  -n petclinic
```

```bash
kubectl logs \
  -n kube-system \
  deployment/aws-load-balancer-controller
```

원인 후보:

- IngressClass
- Annotation
- Public Subnet
- Pod Identity
- IAM Policy
- Security Group
- Controller 상태

---

# 118. Target Unhealthy

확인:

- Health Check Path
- Nginx Port 80
- `nginx-service` TargetPort
- Nginx Readiness
- EndpointSlice
- NetworkPolicy
- Security Group

---

# 119. HTTPS Redirect 또는 Owner 추가 오류

확인:

- ALB TLS Termination
- `X-Forwarded-Proto`
- `X-Forwarded-Port`
- `X-Forwarded-Host`
- Nginx ConfigMap
- ConfigMap VolumeMount
- Nginx Reload 또는 Rollout

---

# 120. Nginx에서 PetClinic 연결 실패

```bash
kubectl get service was-service \
  -n petclinic
```

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service
```

확인:

- Service Selector
- PetClinic Ready
- Port 8080
- NetworkPolicy
- CoreDNS

---

# 121. PetClinic에서 MySQL 연결 실패

확인:

- `mysql-service`
- Headless Service Selector
- `mysql-0` Ready
- TCP 3306
- Secret Key
- `MYSQL_PASS`
- ConfigMap
- NetworkPolicy
- Database 존재

---

# 122. PVC Pending

확인:

- StorageClass `gp3`
- EBS CSI Driver
- Pod Identity
- IAM Role
- `WaitForFirstConsumer`
- Pod Scheduling
- Availability Zone
- PVC Event

---

# 123. EBS Attach 실패

확인:

- 기존 Node에서 Detach 여부
- 새 Node AZ
- VolumeAttachment
- EBS CSI Node Pod
- Node 상태
- Multi-Attach Error

---

# 124. HPA가 동작하지 않음

확인:

- Metrics Server
- Metrics API
- CPU Request
- HPA Target
- Current Metric
- Load Generator
- NetworkPolicy
- `kubectl describe hpa`

---

# 125. HPA가 3개에서 멈춤

실제 프로젝트 사례:

```text
새 Pod 추가

↓

부하 분산

↓

평균 CPU가 60% 이하로 감소

↓

추가 Scale-out 불필요
```

부하를 강화한 뒤 최대 6개까지 확장했다.

---

# 126. ECR Login 실패

증상:

```text
Signature expired
```

확인:

```bash
date
timedatectl
chronyc tracking
```

원인:

```text
System Time Drift
```

---

# 127. EKS API Timeout

구분:

```text
Cluster 생성 실패

vs

관리 Client 연결 실패
```

검증:

- Cluster Status
- Endpoint DNS
- TCP 443
- Security Group
- Route
- kubeconfig
- Current Context

---

# 128. NetworkPolicy 적용 후 DNS 실패

원인:

```text
Default Deny Egress

↓

CoreDNS 53 Port 차단
```

해결:

- kube-system Namespace 대상
- UDP 53 허용
- TCP 53 허용

---

# Part 16. 아키텍처 결정과 근거

# 129. 왜 Private EKS Endpoint인가

선택 이유:

- API Server Public 노출 최소화
- 관리 경로를 Bastion과 EKS Admin으로 제한
- 실제 Private Cluster 운영 구조 학습

트레이드오프:

- 관리 접근 복잡성 증가
- CI/CD 접근 경로 별도 필요
- Bastion과 Admin 운영 필요

---

# 130. 왜 Worker Node를 Private Subnet에 배치했는가

- Public IP 직접 노출 방지
- Application Pod 외부 노출 방지
- ALB를 외부 진입점으로 집중
- Outbound는 NAT로 통제

---

# 131. 왜 Web Tier에 Nginx를 두었는가

- Reverse Proxy 계층 분리
- Forwarded Header 처리
- Web Tier Scaling
- Application 직접 노출 방지
- 3-Tier 구조 학습

단순 PetClinic 서비스만 필요하다면 ALB가 PetClinic Service에 직접 연결되는 구조도 가능하지만 이 프로젝트의 목표와 다르다.

---

# 132. 왜 MySQL에 StatefulSet을 사용했는가

- 안정적인 Pod 이름
- Headless Service DNS
- Pod별 PVC
- 기존 EBS 재연결
- Pod와 데이터 수명 분리 학습

---

# 133. 왜 EBS gp3를 사용했는가

- EKS와 CSI 통합 학습
- Block Storage 기반 Database
- Dynamic Provisioning
- PVC와 PV Lifecycle 검증
- 10Gi 학습 환경에 적합

---

# 134. 왜 EKS Pod Identity를 사용했는가

- 신규 EKS 프로젝트
- ServiceAccount 단위 권한
- Access Key 제거
- EBS CSI와 ALB Controller 권한 분리
- OIDC Annotation 관리 부담 감소

---

# 135. 왜 HPA는 PetClinic에만 적용했는가

PetClinic은 Stateless Application Replica로 확장하기 적합하다.

MySQL Replica 증가:

```text
≠
MySQL Replication
```

Nginx는 기본 2개로 충분한 학습 범위를 유지했다.

---

# 136. 왜 CPU Metric만 사용했는가

Java Application의 Memory는 부하 종료 후 즉시 감소하지 않을 수 있다.

Scale-in 흐름을 명확히 관찰하기 위해 CPU 60% 단일 기준을 사용했다.

---

# 137. 왜 NetworkPolicy는 Default Deny부터 시작했는가

허용되지 않은 통신을 기본 차단하고 필요한 경로만 Allow List로 열기 위해서다.

```text
기본 허용

보다

기본 차단 + 명시 허용
```

구조가 더 명확하다.

---

# Part 17. 검증 결과

# 138. Infrastructure 검증

| 항목 | 결과 |
|---|---|
| VPC와 4개 Subnet | 구성 |
| Internet Gateway | 구성 |
| NAT Gateway | 단일 구성 |
| Private EKS API | 연결 확인 |
| Worker Node | 3대 Ready |
| EKS Admin | 관리 명령 확인 |
| Control Plane Logging | Cluster 생성 설정에 포함 |

---

# 139. Kubernetes 검증

| 항목 | 결과 |
|---|---|
| Namespace | `petclinic` |
| Nginx | 2개 |
| PetClinic | 기본 2개 |
| MySQL | `mysql-0` |
| Service | 3-Tier 내부 연결 |
| EndpointSlice | Backend 확인 |
| Ingress | ALB Address 생성 |
| HTTPS | 정상 응답 |
| Owner 기능 | HTTPS Header 수정 후 정상 |

---

# 140. Storage 검증

| 항목 | 결과 |
|---|---|
| StorageClass | `gp3` |
| PVC | Bound |
| PV | 동적 생성 |
| EBS | gp3 10Gi |
| MySQL Pod 삭제 | 재생성 |
| 기존 PVC | 재연결 |
| Owner 데이터 | 유지 |

---

# 141. Operations 검증

| 항목 | 결과 |
|---|---|
| Metrics Server | 설치 |
| `kubectl top` | 정상 |
| HPA | 2 → 6 → 2 |
| Rolling Update | v2.0 → v3.0 |
| Rollback | v3.0 → v2.0 |
| Deployment Self Healing | 확인 |
| StatefulSet Self Healing | 확인 |

---

# 142. Security 검증

| 경로 | 결과 |
|---|---|
| 외부 → ALB → Nginx → PetClinic | 허용 |
| Nginx → PetClinic | 허용 |
| PetClinic → MySQL | 허용 |
| Nginx → MySQL 직접 | 차단 |
| Label 없는 Pod → MySQL | 차단 |
| DNS | 허용 |

---

# Part 18. 현재 한계와 개선 방향

# 143. MySQL 단일 Replica

현재:

```text
mysql-0
1개
```

개선 선택지:

- Amazon RDS
- Amazon Aurora
- MySQL Operator
- Group Replication
- Primary/Replica
- Backup과 Restore 자동화

---

# 144. Node Auto Scaling 미구성

현재:

```text
Worker Node
3대

HPA
Pod만 확장
```

개선:

- Cluster Autoscaler
- Karpenter
- Node Provisioning Policy
- Spot와 On-Demand 혼합 검토

---

# 145. 단일 NAT Gateway

현재:

```text
NAT Gateway A
1개
```

개선:

- AZ별 NAT Gateway
- Private Route Table 분리
- ECR, S3, STS 등의 VPC Endpoint 검토
- Cross-AZ 비용 감소

---

# 146. Secret 관리

현재:

```text
Kubernetes Secret
실제 파일 Git 제외
```

개선:

- AWS Secrets Manager
- External Secrets Operator
- KMS Encryption
- Rotation
- Audit

---

# 147. 관리 서버 고가용성

현재:

- Bastion 1개
- EKS Admin 1개

개선:

- AWS Systems Manager Session Manager
- VPN
- Private CI Runner
- 관리 서버 재생성 자동화
- Infrastructure as Code

---

# 148. Infrastructure as Code

현재 VPC 일부는 수동 구성 기록과 `eksctl` Cluster 설정을 사용했다.

개선:

- Terraform
- AWS CDK
- CloudFormation
- GitOps
- 환경별 Variable
- Reproducible Infrastructure

---

# 149. Backup과 Disaster Recovery

현재 검증:

```text
Pod 삭제 후 PVC 데이터 유지
```

미검증:

- EBS Snapshot Restore
- MySQL Logical Backup Restore
- Region 장애
- AZ 장애
- PVC 오삭제 복구
- Point-in-Time Recovery

개선:

- 정기 `mysqldump`
- EBS Snapshot
- Restore Drill
- RPO와 RTO 정의
- Backup 보존 정책

---

# 150. Monitoring과 Alerting

현재 Monitoring Stack 구성 흐름은 진행되었다.

최종 완료 문서에서 추가로 명확히 기록할 항목:

- Helm Release와 Values
- Prometheus Target
- Grafana Dashboard
- Alert Rule
- Alertmanager Route
- Notification Channel
- 부하 Graph
- 장애 복구 Graph

---

# Part 19. 운영 Runbook 요약

# 151. Cluster 기본 점검

```bash
kubectl get nodes
```

```bash
kubectl get pods -A
```

```bash
kubectl get deployment,statefulset,service,ingress \
  -n petclinic
```

---

# 152. Resource 점검

```bash
kubectl top nodes
```

```bash
kubectl top pods \
  -n petclinic
```

```bash
kubectl get hpa \
  -n petclinic
```

---

# 153. External Access 점검

```bash
curl -I https://www.godgpt.cloud
```

```bash
kubectl get ingress \
  -n petclinic
```

```bash
kubectl describe ingress \
  -n petclinic
```

---

# 154. Service와 Endpoint 점검

```bash
kubectl get service \
  -n petclinic
```

```bash
kubectl get endpointslice \
  -n petclinic \
  -o wide
```

---

# 155. Storage 점검

```bash
kubectl get pvc,pv \
  -n petclinic
```

```bash
kubectl describe pvc mysql-data-mysql-0 \
  -n petclinic
```

```bash
kubectl get volumeattachment
```

---

# 156. Controller 점검

```bash
kubectl get pods \
  -n kube-system
```

```bash
kubectl rollout status \
  deployment/aws-load-balancer-controller \
  -n kube-system
```

```bash
kubectl get pods \
  -n kube-system \
  | grep ebs-csi
```

---

# 157. Security 점검

```bash
kubectl get networkpolicy \
  -n petclinic
```

```bash
kubectl describe networkpolicy \
  -n petclinic
```

---

# 158. Rollout 점검

```bash
kubectl rollout status deployment/petclinic \
  -n petclinic
```

```bash
kubectl rollout history deployment/petclinic \
  -n petclinic
```

---

# 159. Monitoring 접속 구조

Port Forward 예시:

```bash
kubectl port-forward \
  -n monitoring \
  service/<grafana-service> \
  3000:80
```

```bash
kubectl port-forward \
  -n monitoring \
  service/<prometheus-service> \
  9090:9090
```

```bash
kubectl port-forward \
  -n monitoring \
  service/<alertmanager-service> \
  9093:9093
```

실제 Service 이름은 설치된 Helm Release를 기준으로 확인한다.

---

# Part 20. 아키텍처 다이어그램

# 160. 논리 아키텍처

```mermaid
flowchart TD
    User[User Browser]
    DNS[Route 53]
    ACM[ACM Certificate]
    ALB[Application Load Balancer]
    NginxSvc[nginx-service]
    Nginx[Nginx Pods x2]
    WasSvc[was-service]
    App[PetClinic Pods x2 to x6]
    MySQLSvc[mysql-service Headless]
    DB[mysql-0 StatefulSet]
    PVC[PVC mysql-data-mysql-0]
    EBS[Amazon EBS gp3 10Gi]

    User --> DNS
    DNS --> ALB
    ACM --> ALB
    ALB --> NginxSvc
    NginxSvc --> Nginx
    Nginx --> WasSvc
    WasSvc --> App
    App --> MySQLSvc
    MySQLSvc --> DB
    DB --> PVC
    PVC --> EBS
```

---

# 161. AWS 네트워크 다이어그램

```mermaid
flowchart TB
    Internet[Internet]
    IGW[Internet Gateway]

    subgraph VPC[VPC 10.0.0.0/16]
        subgraph AZA[ap-northeast-2a]
            PubA[Public A 10.0.0.0/24]
            PriA[Private A 10.0.10.0/24]
            Bastion[Bastion]
            NAT[NAT Gateway]
            Admin[EKS Admin]
            NodeA[Worker Node]
        end

        subgraph AZC[ap-northeast-2c]
            PubC[Public C 10.0.1.0/24]
            PriC[Private C 10.0.11.0/24]
            NodeC[Worker Node]
        end

        ALB2[Internet-facing ALB]
        EKSAPI[EKS Private API Endpoint]
    end

    Internet --> IGW
    IGW --> PubA
    IGW --> PubC
    PubA --> Bastion
    PubA --> NAT
    PubA --> ALB2
    PubC --> ALB2
    Bastion --> Admin
    Admin --> EKSAPI
    PriA --> NAT
    PriC --> NAT
    PriA --> NodeA
    PriC --> NodeC
```

---

# 162. IAM 다이어그램

```mermaid
flowchart TD
    Human[Operator]
    AdminEC2[EKS Admin EC2]
    AdminRole[EKS Admin IAM Role]
    K8sAPI[Kubernetes API]

    ALBCPod[AWS Load Balancer Controller Pod]
    ALBCSA[ServiceAccount]
    ALBCPI[Pod Identity Association]
    ALBCRole[ALB Controller IAM Role]
    ELBAPI[AWS ELBv2 API]

    CSIPod[EBS CSI Controller Pod]
    CSISA[ServiceAccount]
    CSIPI[Pod Identity Association]
    CSIRole[EBS CSI IAM Role]
    EBSAPI[EC2 EBS API]

    Human --> AdminEC2
    AdminEC2 --> AdminRole
    AdminRole --> K8sAPI

    ALBCPod --> ALBCSA
    ALBCSA --> ALBCPI
    ALBCPI --> ALBCRole
    ALBCRole --> ELBAPI

    CSIPod --> CSISA
    CSISA --> CSIPI
    CSIPI --> CSIRole
    CSIRole --> EBSAPI
```

---

# 163. NetworkPolicy 다이어그램

```mermaid
flowchart LR
    ALB[ALB]
    Nginx[Nginx]
    App[PetClinic]
    DB[MySQL]
    Debug[Unlabeled Pod]
    DNS[CoreDNS]

    ALB -->|TCP 80 Allow| Nginx
    Nginx -->|TCP 8080 Allow| App
    App -->|TCP 3306 Allow| DB

    Nginx -. Block .-> DB
    Debug -. Block .-> DB

    Nginx -->|UDP/TCP 53| DNS
    App -->|UDP/TCP 53| DNS
    DB -->|UDP/TCP 53| DNS
```

---

# Part 21. 프로젝트 디렉터리 권장 구조

# 164. 저장소 구조

```text
petclinic-eks-3tier/
├── README.md
├── cluster/
│   └── cluster.yaml
├── docker/
│   ├── petclinic/
│   └── nginx/
├── manifests/
│   ├── namespace/
│   ├── mysql/
│   ├── petclinic/
│   ├── nginx/
│   ├── ingress/
│   ├── networkpolicy/
│   └── monitoring/
├── docs/
│   ├── architecture/
│   │   ├── 01_EKS_AUTHENTICATION.md
│   │   ├── 02_STORAGE.md
│   │   ├── 03_NETWORK_POLICY.md
│   │   ├── 04_HPA.md
│   │   ├── 05_ALB_AND_INGRESS.md
│   │   ├── 06_ROLLING_UPDATE.md
│   │   ├── 07_STATEFULSET.md
│   │   └── 08_EKS_ARCHITECTURE.md
│   ├── troubleshooting/
│   └── presentation/
├── screenshots/
├── diary/
├── scripts/
└── .gitignore
```

---

# 165. Architecture 문서 역할

| 문서 | 역할 |
|---|---|
| 01 | AWS 권한과 Pod Identity |
| 02 | PV, PVC, StorageClass, EBS CSI |
| 03 | NetworkPolicy |
| 04 | Metrics Server와 HPA |
| 05 | Service, Ingress, ALB, HTTPS |
| 06 | Rolling Update와 Rollback |
| 07 | StatefulSet와 MySQL |
| 08 | 전체 요소 통합 |

---

# Part 22. 포트폴리오용 요약

# 166. 한 문단 설명

> AWS 서울 리전의 2개 Availability Zone에 Public/Private Subnet을 구성하고, Private API Endpoint만 사용하는 Amazon EKS Cluster를 구축했습니다. 외부 요청은 Route 53과 ACM이 연결된 Internet-facing ALB에서 HTTPS로 수신한 뒤 Nginx Web Tier, Spring PetClinic Application Tier, MySQL StatefulSet Data Tier로 전달됩니다. Worker Node는 Private Subnet에만 배치했으며 AWS Load Balancer Controller와 EBS CSI Driver에는 EKS Pod Identity를 적용했습니다. MySQL 데이터는 `gp3` StorageClass를 통해 동적으로 생성된 EBS 10Gi에 저장하고, `mysql-0` Pod 삭제 후 기존 PVC 재연결과 데이터 유지를 검증했습니다. PetClinic에는 CPU 60% 기준 HPA를 적용해 Replica가 2개에서 6개로 확장되고 다시 2개로 축소되는 흐름을 확인했으며, Rolling Update와 Rollback, Deployment와 StatefulSet Self Healing, Default Deny 기반 NetworkPolicy를 통해 운영과 보안 동작을 검증했습니다.

---

# 167. 핵심 기술 성과

- Private EKS Cluster 관리 경로 구축
- Multi-AZ VPC와 Subnet 분리
- ECR 기반 Container Image 공급
- 2-2-1 Kubernetes 3-Tier 구성
- ALB Ingress와 ACM HTTPS
- Nginx Forwarded Header 장애 해결
- EKS Pod Identity
- EBS CSI Dynamic Provisioning
- StatefulSet Data Persistence
- Metrics Server와 HPA
- Rolling Update와 Rollback
- Pod Self Healing
- Default Deny NetworkPolicy
- Monitoring 확장 기반 구성

---

# 168. 이력서 한 줄

```text
AWS EKS Private Cluster에 Nginx, Spring PetClinic, MySQL 3-Tier를 구축하고 ALB HTTPS, Pod Identity, EBS CSI, HPA, Rolling Update, Self Healing 및 NetworkPolicy를 검증
```

---

# Part 23. 면접 예상 질문

# 169. Q1. 전체 요청 흐름을 설명해 주세요

사용자가 Route 53 도메인으로 접속하면 ALB가 ACM Certificate로 HTTPS를 종료한다.

ALB는 Nginx Pod IP가 등록된 Target Group으로 HTTP 요청을 전달하고, Nginx는 `was-service`를 통해 Ready 상태의 PetClinic Pod로 Reverse Proxy한다.

PetClinic은 Headless Service인 `mysql-service`를 통해 `mysql-0`에 접근하고, MySQL 데이터는 PVC와 PV를 거쳐 EBS gp3에 저장된다.

---

# 170. Q2. 왜 EKS API Endpoint를 Private으로 구성했나요

Kubernetes API Server를 Internet에 직접 노출하지 않고 VPC 내부의 EKS Admin EC2를 통해서만 관리하기 위해서다.

로컬에서는 Bastion을 경유해 EKS Admin에 접속한다.

---

# 171. Q3. Bastion과 EKS Admin의 차이는 무엇인가요

Bastion은 Public Subnet에서 Private Network로 들어가기 위한 SSH 중계점이다.

EKS Admin은 Private Subnet에서 `kubectl`, `eksctl`, AWS CLI와 Helm을 실행하는 Cluster 관리 서버다.

둘 다 EKS Control Plane은 아니다.

---

# 172. Q4. Worker Node를 Private Subnet에 둔 이유는 무엇인가요

Worker Node와 Pod를 Internet에 직접 노출하지 않고 외부 진입점을 ALB로 제한하기 위해서다.

Outbound가 필요하면 NAT Gateway를 사용한다.

---

# 173. Q5. ALB가 Nginx Pod로 어떻게 요청을 전달하나요

AWS Load Balancer Controller가 Ingress를 감시하고 ALB, Listener, Rule과 Target Group을 생성한다.

`target-type: ip` 설정에 따라 Nginx Pod IP를 Target으로 등록한다.

---

# 174. Q6. HTTPS인데 ALB에서 Nginx로 HTTP를 사용하는 이유는 무엇인가요

ALB에서 TLS Termination을 수행하기 때문이다.

외부 연결은 HTTPS지만 내부 Target 연결은 HTTP다.

이때 원래 요청의 Scheme과 Port를 Nginx가 `X-Forwarded-*` Header로 PetClinic에 유지해서 전달해야 한다.

---

# 175. Q7. Forwarded Header 장애의 원인은 무엇이었나요

Nginx가 `$scheme`을 사용하면서 ALB 내부 HTTP 연결 기준인 `http`를 PetClinic에 전달했다.

그 결과 Application이 원래 요청을 HTTP로 잘못 인식했다.

ALB가 전달한 `$http_x_forwarded_proto`, `$http_x_forwarded_port`, `$http_x_forwarded_host`를 유지하도록 수정했다.

---

# 176. Q8. EKS Pod Identity를 어디에 사용했나요

Amazon EBS CSI Driver와 AWS Load Balancer Controller에 사용했다.

각 Controller Pod의 ServiceAccount와 IAM Role을 연결해 장기 Access Key 없이 AWS API를 호출하도록 구성했다.

---

# 177. Q9. HPA와 Node Auto Scaling 차이는 무엇인가요

HPA는 Deployment의 Pod Replica를 조절한다.

Cluster Autoscaler 또는 Karpenter는 Scheduling할 Node Capacity를 조절한다.

이번 프로젝트는 HPA만 구성했으며 Worker Node 수는 자동 증가하지 않는다.

---

# 178. Q10. HPA가 3개에서 멈춘 이유는 무엇인가요

새 Pod가 생성되면서 요청이 분산되고 평균 CPU 사용률이 목표인 60% 이하로 내려갔기 때문이다.

HPA는 최대 Replica까지 무조건 확장하지 않고 Metric을 기준으로 필요한 수를 계산한다.

---

# 179. Q11. Deployment와 StatefulSet Self Healing의 차이는 무엇인가요

Deployment는 교체 가능한 Pod Replica 수를 복구한다.

StatefulSet은 `mysql-0` 같은 안정적인 이름과 기존 PVC 연결 규칙을 유지하며 Pod를 재생성한다.

---

# 180. Q12. StatefulSet Replica를 늘리면 MySQL HA가 되나요

아니다.

Pod와 PVC만 늘어나며 MySQL Replication, Primary Election과 Failover는 별도 구성이 필요하다.

---

# 181. Q13. EBS의 중요한 제약은 무엇인가요

EBS Volume은 특정 Availability Zone에 속한다.

MySQL Pod가 재배치될 때 같은 AZ의 Worker Node가 필요하다.

---

# 182. Q14. Pod를 삭제했는데 데이터가 유지된 이유는 무엇인가요

MySQL 데이터가 Pod의 임시 File System이 아니라 PVC와 PV를 통해 EBS에 저장되기 때문이다.

새 `mysql-0` Pod가 기존 `mysql-data-mysql-0` PVC를 다시 사용했다.

---

# 183. Q15. NetworkPolicy에서 DNS를 왜 따로 허용했나요

Default Deny Egress를 적용하면 CoreDNS로 나가는 UDP/TCP 53 통신도 차단될 수 있기 때문이다.

DNS가 차단되면 `was-service`와 `mysql-service` 같은 Service 이름을 해석할 수 없다.

---

# 184. Q16. ALB는 왜 Pod Selector로 허용할 수 없나요

ALB는 Kubernetes Pod가 아니라 AWS VPC의 Load Balancer ENI를 통해 요청을 전달하는 외부 리소스이기 때문이다.

프로젝트에서는 VPC CIDR 기반 `ipBlock`으로 Nginx Ingress를 허용했다.

---

# 185. Q17. Rolling Update 중 서비스가 유지되는 이유는 무엇인가요

`maxSurge: 1`, `maxUnavailable: 0` 전략과 Readiness Probe를 사용해 새 Pod가 준비된 뒤 기존 Pod를 줄이기 때문이다.

Service는 Ready Endpoint만 사용한다.

---

# 186. Q18. 현재 아키텍처의 가장 큰 한계는 무엇인가요

MySQL Replica 1개와 단일 AZ EBS, NAT Gateway 1개, Node Auto Scaling 미구성이다.

학습 목적에는 적합하지만 Production HA와 DR 요구를 만족하려면 추가 설계가 필요하다.

---

# 187. Q19. Production으로 확장한다면 무엇을 먼저 바꾸겠나요

우선순위 예:

1. MySQL을 RDS Multi-AZ 또는 운영 가능한 HA 구조로 이전
2. Backup과 Restore 자동화
3. AZ별 NAT 또는 VPC Endpoint
4. Cluster Autoscaler 또는 Karpenter
5. Secrets Manager와 External Secrets
6. Monitoring과 Alert Rule 정식 구성
7. Terraform과 GitOps
8. PDB와 엄격한 Topology 분산

---

# 188. Q20. 이 프로젝트에서 가장 중요한 트러블슈팅은 무엇이었나요

HTTPS 적용 후 Owner 추가 시 발생한 Forwarded Header 오류다.

ALB가 TLS를 종료한 뒤 내부 HTTP로 Nginx에 전달하는 구조에서 Nginx가 `$scheme`을 사용해 `X-Forwarded-Proto: http`를 덮어썼다.

ALB가 전달한 원본 Header를 유지하도록 Nginx ConfigMap을 수정해 해결했다.

---

# 189. 핵심 요약

```text
AWS Network
→ 2개 AZ, Public/Private Subnet

Management
→ Bastion → EKS Admin → Private EKS API

Compute
→ Managed Node Group 3대

External
→ Route 53 → ACM → ALB

Web
→ Nginx Deployment 2개

Application
→ PetClinic Deployment 2~6개

Data
→ MySQL StatefulSet mysql-0

Storage
→ PVC → PV → EBS gp3 10Gi

AWS Authorization
→ EKS Pod Identity

Scaling
→ Metrics Server + HPA

Deployment
→ Rolling Update + Rollback

Recovery
→ Deployment와 StatefulSet Self Healing

Security
→ Security Group + Default Deny NetworkPolicy

Observability
→ Metrics Server + Prometheus 계열 Monitoring 확장
```

가장 중요한 결론:

> 이 프로젝트는 EKS에 세 개의 Container를 올린 실습이 아니다. AWS 네트워크 경계, Private Cluster 관리, Kubernetes Controller, Service Discovery, AWS Controller 권한, L7 Ingress, Stateful Storage, Autoscaling, 배포 복구와 최소 권한 네트워크가 하나의 요청 흐름 안에서 어떻게 결합되는지를 검증한 통합 아키텍처 프로젝트다.

---

# 190. 공식 참고 자료

## Kubernetes

- Kubernetes Concepts  
  `https://kubernetes.io/docs/concepts/`

- Deployments  
  `https://kubernetes.io/docs/concepts/workloads/controllers/deployment/`

- StatefulSets  
  `https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/`

- Services, Load Balancing and Networking  
  `https://kubernetes.io/docs/concepts/services-networking/`

- Network Policies  
  `https://kubernetes.io/docs/concepts/services-networking/network-policies/`

- Horizontal Pod Autoscaling  
  `https://kubernetes.io/docs/tasks/run-application/horizontal-pod-autoscale/`

## AWS

- Amazon EKS User Guide  
  `https://docs.aws.amazon.com/eks/latest/userguide/what-is-eks.html`

- EKS Pod Identity  
  `https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html`

- Amazon EBS CSI Driver  
  `https://docs.aws.amazon.com/eks/latest/userguide/ebs-csi.html`

- AWS Load Balancer Controller  
  `https://kubernetes-sigs.github.io/aws-load-balancer-controller/`

- Application Load Balancer  
  `https://docs.aws.amazon.com/elasticloadbalancing/latest/application/introduction.html`

- Amazon ECR  
  `https://docs.aws.amazon.com/AmazonECR/latest/userguide/what-is-ecr.html`

---

# 191. 문서 완료 상태

권장 저장 위치:

```text
docs/architecture/08_EKS_ARCHITECTURE.md
```

Architecture 문서 시리즈:

```text
01_EKS_AUTHENTICATION.md
02_STORAGE.md
03_NETWORK_POLICY.md
04_HPA.md
05_ALB_AND_INGRESS.md
06_ROLLING_UPDATE.md
07_STATEFULSET.md
08_EKS_ARCHITECTURE.md
```

이 문서는 현재 프로젝트의 전체 구성과 검증 결과를 통합한 Architecture 최종 문서다.
