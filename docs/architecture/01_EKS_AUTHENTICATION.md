# 01. EKS 인증 구조

## EKS Pod Identity와 IRSA(OIDC) 비교

이 문서는 PetClinic EKS 3-Tier 프로젝트에서 AWS 권한을 Kubernetes Pod에 부여한 방식과, 기존 방식인 IRSA를 비교해 정리한 문서다.

이번 프로젝트에서는 다음 구성 요소가 AWS API를 호출해야 했다.

```text
AWS Load Balancer Controller
→ ALB, Target Group, Listener 생성 및 관리

Amazon EBS CSI Driver
→ EBS Volume 생성, 연결, 분리 및 삭제
```

이러한 Pod에 AWS 권한을 부여하기 위해 **EKS Pod Identity**를 사용했다.

---

## 1. Kubernetes Pod에 AWS 권한이 필요한 이유

Kubernetes Pod는 기본적으로 AWS API를 호출할 권한이 없다.

예를 들어 다음과 같은 작업은 모두 AWS IAM 권한이 필요하다.

```text
EBS CSI Driver
→ ec2:CreateVolume
→ ec2:AttachVolume
→ ec2:DeleteVolume

AWS Load Balancer Controller
→ elasticloadbalancing:CreateLoadBalancer
→ elasticloadbalancing:CreateTargetGroup
→ ec2:DescribeSubnets

애플리케이션 Pod
→ s3:GetObject
→ sqs:SendMessage
→ secretsmanager:GetSecretValue
```

Pod 안에 Access Key와 Secret Key를 직접 저장하는 방식은 다음 문제가 있다.

- Secret 유출 위험
- Key Rotation 관리 필요
- 이미지나 환경변수에 자격 증명이 남을 수 있음
- Pod마다 최소 권한을 적용하기 어려움

따라서 EKS에서는 Pod에 고정 Access Key를 넣는 대신 **IAM Role의 임시 자격 증명**을 전달하는 방식을 사용한다.

---

## 2. 가장 단순하지만 위험한 방식: Worker Node IAM Role 공유

초기 Kubernetes 환경에서는 Pod가 Worker Node의 IAM Role을 간접적으로 사용하는 방식이 자주 사용됐다.

```text
Worker Node EC2
├── Nginx Pod
├── PetClinic Pod
├── AWS Load Balancer Controller
└── EBS CSI Driver

        ↓

Worker Node IAM Role

        ↓

AWS API
```

이 방식에서는 Worker Node IAM Role에 다음 권한을 모두 넣게 될 수 있다.

```text
ALB 관리 권한
EBS 관리 권한
ECR Pull 권한
CloudWatch 접근 권한
S3 접근 권한
```

### 문제점

#### 2.1 최소 권한 원칙을 지키기 어렵다

EBS CSI Driver에는 EBS 관련 권한만 필요하다.

AWS Load Balancer Controller에는 ALB 관련 권한만 필요하다.

그러나 Node Role을 공유하면 여러 Pod가 하나의 큰 권한 집합을 공유하게 된다.

#### 2.2 권한 경계가 Worker Node 단위가 된다

Pod 단위가 아니라 EC2 단위로 권한이 묶인다.

```text
원하는 구조

EBS CSI Driver
→ EBS 권한만 사용

AWS Load Balancer Controller
→ ALB 권한만 사용
```

```text
Node Role 공유 구조

같은 Worker Node의 여러 Pod
→ 같은 IAM Role 사용 가능
```

#### 2.3 장애와 보안 사고의 영향 범위가 커진다

하나의 Pod가 침해되면 Worker Node IAM Role이 가진 넓은 권한까지 악용될 위험이 있다.

따라서 EKS에서는 Pod별 ServiceAccount와 IAM Role을 연결하는 방식을 사용하는 것이 적절하다.

---

## 3. Kubernetes ServiceAccount의 역할

Kubernetes ServiceAccount는 Pod의 Kubernetes 내부 신원을 나타낸다.

예:

```text
kube-system/aws-load-balancer-controller
kube-system/ebs-csi-controller-sa
```

Pod는 다음과 같이 ServiceAccount를 지정한다.

```yaml
spec:
  serviceAccountName: aws-load-balancer-controller
```

ServiceAccount 자체가 AWS IAM 권한을 가지는 것은 아니다.

ServiceAccount와 AWS IAM Role을 연결하는 별도의 인증 구조가 필요하다.

대표적인 방식은 다음 두 가지다.

```text
IRSA
EKS Pod Identity
```

---

## 4. IRSA란 무엇인가

IRSA는 다음 약자다.

```text
IAM Roles for Service Accounts
```

IRSA는 Kubernetes ServiceAccount가 발급받은 OIDC 토큰을 AWS IAM이 검증하고, 특정 IAM Role을 사용할 수 있도록 하는 방식이다.

### 4.1 IRSA 구조

```text
Pod
  │
  ▼
Kubernetes ServiceAccount
  │
  ▼
Projected ServiceAccount Token
  │
  ▼
EKS OIDC Issuer
  │
  ▼
AWS IAM OIDC Provider
  │
  ▼
AWS STS AssumeRoleWithWebIdentity
  │
  ▼
IAM Role 임시 자격 증명
  │
  ▼
AWS API
```

### 4.2 OIDC란 무엇인가

OIDC는 OpenID Connect의 약자다.

EKS Cluster에는 Cluster별 OIDC Issuer URL이 존재한다.

확인 예시:

```bash
aws eks describe-cluster \
  --name petclinic-cluster \
  --region ap-northeast-2 \
  --query 'cluster.identity.oidc.issuer' \
  --output text
```

예상 형태:

```text
https://oidc.eks.ap-northeast-2.amazonaws.com/id/EXAMPLE
```

IRSA를 사용하려면 이 OIDC Issuer를 AWS IAM의 OIDC Provider로 등록해야 한다.

### 4.3 IRSA 구성 요소

```text
EKS OIDC Issuer
AWS IAM OIDC Provider
IAM Policy
IAM Role
IAM Role Trust Policy
Kubernetes ServiceAccount
ServiceAccount Annotation
Pod
```

### 4.4 IRSA ServiceAccount 예시

```yaml
apiVersion: v1
kind: ServiceAccount

metadata:
  name: aws-load-balancer-controller
  namespace: kube-system

  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::<ACCOUNT_ID>:role/AmazonEKSLoadBalancerControllerRole
```

Annotation이 IAM Role 연결 정보를 가진다.

### 4.5 IRSA Trust Policy 개념

IRSA의 IAM Role은 특정 OIDC Provider를 신뢰해야 한다.

또한 보통 다음 조건으로 사용 대상을 제한한다.

```text
Cluster의 OIDC Provider
Namespace
ServiceAccount 이름
```

개념적 구조:

```json
{
  "Principal": {
    "Federated": "EKS_CLUSTER_OIDC_PROVIDER_ARN"
  },
  "Action": "sts:AssumeRoleWithWebIdentity",
  "Condition": {
    "StringEquals": {
      "OIDC_PROVIDER:sub": "system:serviceaccount:kube-system:aws-load-balancer-controller"
    }
  }
}
```

### 4.6 IRSA 자격 증명 흐름

1. Pod가 ServiceAccount를 사용한다.
2. Kubernetes가 OIDC ServiceAccount Token을 Pod에 주입한다.
3. AWS SDK가 Web Identity Token을 발견한다.
4. AWS STS의 `AssumeRoleWithWebIdentity`를 호출한다.
5. AWS IAM이 OIDC Token과 Trust Policy를 검증한다.
6. AWS STS가 임시 자격 증명을 발급한다.
7. Pod가 해당 IAM Role 권한으로 AWS API를 호출한다.

### 4.7 IRSA의 장점

- 오랫동안 사용되어 검증 사례가 많음
- Pod별 IAM Role 분리 가능
- Node IAM Role보다 최소 권한 적용이 쉬움
- ServiceAccount와 Role 관계가 명시적으로 보임
- 기존 EKS 환경에서 널리 사용됨

### 4.8 IRSA의 단점

- Cluster별 OIDC Provider 등록 필요
- Trust Policy가 비교적 복잡함
- ServiceAccount Annotation 관리 필요
- Namespace나 ServiceAccount 이름 변경 시 Trust Policy도 수정할 수 있음
- 많은 Cluster에서 같은 Add-on을 운영할 경우 IAM 설정이 반복될 수 있음

---

## 5. EKS Pod Identity란 무엇인가

EKS Pod Identity는 Amazon EKS가 제공하는 Pod용 AWS 권한 연결 방식이다.

목적은 IRSA와 동일하다.

```text
Kubernetes ServiceAccount
→ IAM Role 연결
→ Pod에 임시 AWS 자격 증명 제공
```

하지만 구성 방식은 다르다.

### 5.1 EKS Pod Identity 구조

```text
Pod
  │
  ▼
Kubernetes ServiceAccount
  │
  ▼
Pod Identity Association
  │
  ▼
EKS Pod Identity Agent
  │
  ▼
EKS Auth API
  │
  ▼
AWS STS
  │
  ▼
IAM Role 임시 자격 증명
  │
  ▼
AWS API
```

### 5.2 주요 구성 요소

```text
IAM Policy
IAM Role
Kubernetes ServiceAccount
EKS Pod Identity Association
EKS Pod Identity Agent
```

IRSA와 달리 다음 항목이 필요하지 않다.

```text
IAM OIDC Provider 등록
ServiceAccount role-arn Annotation
IRSA용 Federated Trust Policy
```

### 5.3 Pod Identity Association

Pod Identity Association은 다음 정보를 연결한다.

```text
EKS Cluster
Namespace
ServiceAccount
IAM Role
```

개념적으로는 다음과 같다.

```text
Cluster: petclinic-cluster
Namespace: kube-system
ServiceAccount: aws-load-balancer-controller
IAM Role: AmazonEKSLoadBalancerControllerRole
```

확인 명령 예시:

```bash
aws eks list-pod-identity-associations \
  --cluster-name petclinic-cluster \
  --region ap-northeast-2
```

### 5.4 Pod Identity Agent

EKS Pod Identity는 Worker Node마다 실행되는 Agent를 사용한다.

확인 명령:

```bash
kubectl get pods \
  -n kube-system \
  -l app.kubernetes.io/name=eks-pod-identity-agent
```

또는 Add-on 확인:

```bash
aws eks list-addons \
  --cluster-name petclinic-cluster \
  --region ap-northeast-2
```

프로젝트에서는 `eks-pod-identity-agent`가 Worker Node 3대에 각각 실행되는 것을 확인했다.

```text
Worker Node A
└── eks-pod-identity-agent

Worker Node B
└── eks-pod-identity-agent

Worker Node C
└── eks-pod-identity-agent
```

### 5.5 Pod Identity의 동작 흐름

1. Pod가 특정 ServiceAccount를 사용한다.
2. EKS가 해당 ServiceAccount에 Pod Identity Association이 있는지 확인한다.
3. Pod에 Pod Identity용 Token과 자격 증명 Endpoint 정보가 주입된다.
4. Worker Node의 Pod Identity Agent가 EKS Auth API를 통해 임시 자격 증명을 요청한다.
5. Agent가 Pod에 임시 자격 증명을 제공한다.
6. AWS SDK가 Container Credential Provider를 통해 자격 증명을 사용한다.
7. Pod가 IAM Role 권한으로 AWS API를 호출한다.

### 5.6 Pod Identity IAM Role Trust Policy

Pod Identity용 Role은 EKS Pod Identity Service를 신뢰한다.

개념적 형태:

```json
{
  "Principal": {
    "Service": "pods.eks.amazonaws.com"
  },
  "Action": [
    "sts:AssumeRole",
    "sts:TagSession"
  ]
}
```

IRSA처럼 Cluster별 OIDC Provider ARN을 Principal에 넣지 않는다.

Cluster, Namespace, ServiceAccount 제한은 Pod Identity Association과 Session Tag 조건을 통해 관리할 수 있다.

### 5.7 Pod Identity의 장점

- OIDC Provider 등록 불필요
- ServiceAccount Annotation 불필요
- Role Trust Policy가 단순함
- EKS API에서 Association을 중앙 관리 가능
- Cluster와 IAM 설정의 결합이 IRSA보다 낮음
- EKS Add-on 권한 관리가 단순해짐

### 5.8 Pod Identity의 주의점

- Amazon EKS 전용 기능
- Pod Identity Agent가 필요함
- 사용 중인 애플리케이션 또는 Add-on의 AWS SDK가 Pod Identity Credential Provider를 지원해야 함
- Agent 또는 Association이 잘못되면 Pod가 AWS 자격 증명을 얻지 못함
- IAM Policy 자체의 최소 권한 설계는 여전히 관리자가 해야 함

---

## 6. IRSA와 EKS Pod Identity 비교

| 항목 | IRSA | EKS Pod Identity |
|---|---|---|
| 목적 | Pod에 IAM Role 권한 부여 | Pod에 IAM Role 권한 부여 |
| 지원 환경 | Amazon EKS | Amazon EKS |
| 주요 인증 경로 | OIDC Web Identity | EKS Auth API + Agent |
| OIDC Provider 등록 | 필요 | 불필요 |
| ServiceAccount Annotation | 필요 | 불필요 |
| Pod Identity Agent | 불필요 | 필요 |
| IAM Role Trust Principal | IAM OIDC Provider | `pods.eks.amazonaws.com` |
| STS 방식 | `AssumeRoleWithWebIdentity` | Agent가 Pod Identity용 Role Assume |
| 연결 정보 관리 | Annotation + Trust Policy | EKS Pod Identity Association |
| Cluster별 IAM 설정 반복 | 상대적으로 많음 | 상대적으로 적음 |
| 설정 난이도 | 비교적 높음 | 비교적 낮음 |
| 기존 구축 사례 | 매우 많음 | 비교적 최근 방식 |
| 신규 EKS 구성 | 특정 요구가 없다면 Pod Identity 우선 검토 | AWS 권장 우선 선택지 |

AWS 공식 Best Practices에서는 두 방식 모두 EKS Pod에 임시 AWS 자격 증명을 제공하는 권장 방식으로 설명한다. 특별히 IRSA가 필요한 사용 사례가 없다면 EKS Pod Identity 사용을 권장한다.

---

## 7. 둘 다 안전한가

둘 다 Node IAM Role을 모든 Pod가 공유하는 것보다 안전한 구조를 만들 수 있다.

공통 장점:

```text
Pod별 IAM Role 분리
ServiceAccount 단위 권한 분리
임시 자격 증명 사용
고정 Access Key 제거
최소 권한 정책 적용 가능
```

다만 보안 수준은 기술 이름만으로 자동 결정되지 않는다.

다음 항목이 더 중요하다.

- IAM Policy가 최소 권한인지
- Namespace와 ServiceAccount가 정확히 제한됐는지
- 불필요한 Role Association이 없는지
- Pod가 올바른 ServiceAccount를 사용하는지
- Node IMDS 접근이 적절히 제한됐는지
- CloudTrail로 Role 사용을 추적하는지

---

## 8. 이번 프로젝트에서 사용한 방식

이번 프로젝트에서는 **EKS Pod Identity**를 사용했다.

### 8.1 Amazon EBS CSI Driver

역할:

```text
PVC 요청 감지
→ EBS Volume 생성
→ Worker Node에 EBS 연결
→ Pod에 Volume Mount
```

권한 흐름:

```text
ebs-csi-controller Pod
  │
  ▼
EBS CSI Controller ServiceAccount
  │
  ▼
Pod Identity Association
  │
  ▼
EBS CSI용 IAM Role
  │
  ▼
Amazon EC2 API
  │
  ▼
EBS gp3 Volume 생성
```

### 8.2 AWS Load Balancer Controller

역할:

```text
Ingress 감지
→ ALB 생성
→ Listener 생성
→ Target Group 생성
→ Pod IP Target 등록
```

권한 흐름:

```text
AWS Load Balancer Controller Pod
  │
  ▼
aws-load-balancer-controller ServiceAccount
  │
  ▼
Pod Identity Association
  │
  ▼
AmazonEKSLoadBalancerControllerRole
  │
  ▼
ELBv2 / EC2 API
  │
  ▼
ALB 및 Target Group 생성
```

### 8.3 프로젝트에서 확인한 Agent

```bash
kubectl get daemonset \
  -n kube-system
```

확인 대상:

```text
eks-pod-identity-agent
```

또한 Worker Node마다 Agent Pod가 정상 실행 중인지 확인했다.

---

## 9. 왜 이번 프로젝트에서 Pod Identity를 선택했는가

### 9.1 신규 EKS 프로젝트였다

기존 IRSA 구성을 유지해야 하는 제약이 없었다.

따라서 신규 EKS 환경에 적합한 Pod Identity를 선택할 수 있었다.

### 9.2 EKS Add-on 권한 구성이 단순해졌다

EBS CSI Driver와 같은 EKS Add-on은 Pod Identity Association으로 IAM Role을 연결할 수 있다.

### 9.3 OIDC Provider를 직접 관리할 필요가 없었다

IRSA에서는 OIDC Provider 등록과 Trust Policy 조건 관리가 필요하다.

Pod Identity에서는 EKS Association을 통해 ServiceAccount와 Role을 연결했다.

### 9.4 ServiceAccount Annotation 의존성을 줄였다

IAM Role ARN을 ServiceAccount YAML Annotation에 직접 넣지 않고 EKS Association으로 분리했다.

```text
Kubernetes 리소스
→ ServiceAccount

AWS 권한 연결
→ Pod Identity Association
```

### 9.5 프로젝트의 학습 목표에 적합했다

이번 프로젝트는 AWS EKS 환경의 최신 권한 연결 구조를 경험하는 것이 목적이었다.

---

## 10. Pod Identity를 사용했다고 해서 OIDC가 전혀 없는가

EKS Cluster에는 OIDC Issuer URL이 존재할 수 있다.

그러나 이번 프로젝트의 Pod 권한 연결에는 IRSA용 IAM OIDC Provider를 직접 구성해 사용하지 않았다.

정확한 표현:

```text
EKS Cluster의 OIDC Issuer 존재 여부
≠
IRSA를 사용했다는 의미
```

```text
이번 프로젝트

IRSA용 OIDC Provider와 ServiceAccount Annotation
→ 사용하지 않음

EKS Pod Identity Agent와 Pod Identity Association
→ 사용
```

따라서 면접이나 문서에서는 다음과 같이 설명하는 것이 정확하다.

> 이번 프로젝트에서는 IRSA가 아니라 EKS Pod Identity를 사용했다. ServiceAccount와 IAM Role의 연결은 OIDC Provider 및 Role Annotation이 아니라 Pod Identity Association과 Pod Identity Agent를 통해 구성했다.

---

## 11. 선택 기준

### EKS Pod Identity가 적합한 경우

- 신규 Amazon EKS Cluster
- AWS 서비스와 연동하는 일반적인 Workload
- EKS Add-on 권한을 단순하게 관리하고 싶은 경우
- Cluster별 OIDC Provider 관리 부담을 줄이고 싶은 경우

### IRSA를 검토할 수 있는 경우

- 기존 환경이 이미 IRSA로 표준화된 경우
- 현재 사용하는 Add-on 또는 SDK가 Pod Identity를 지원하지 않는 경우
- 기존 IAM Trust Policy와 ServiceAccount Annotation 기반 자동화가 구축된 경우
- 조직 정책상 IRSA 사용이 요구되는 경우

### Worker Node IAM Role 공유를 피해야 하는 경우

- Pod별 권한 분리가 필요한 경우
- 여러 애플리케이션이 같은 Worker Node를 공유하는 경우
- 보안과 감사 요구사항이 높은 경우

---

## 12. 문제 발생 시 확인 순서

### 12.1 Pod가 어떤 ServiceAccount를 사용하는지 확인

```bash
kubectl get pod <POD_NAME> \
  -n <NAMESPACE> \
  -o jsonpath='{.spec.serviceAccountName}{"\n"}'
```

### 12.2 Pod Identity Agent 상태 확인

```bash
kubectl get pods \
  -n kube-system \
  -l app.kubernetes.io/name=eks-pod-identity-agent
```

### 12.3 Pod Identity Association 확인

```bash
aws eks list-pod-identity-associations \
  --cluster-name petclinic-cluster \
  --region ap-northeast-2
```

### 12.4 IAM Role Trust Policy 확인

Pod Identity Role이 다음 Service Principal을 신뢰하는지 확인한다.

```text
pods.eks.amazonaws.com
```

### 12.5 IAM Policy 권한 확인

인증이 성공해도 IAM Policy에 필요한 AWS API 권한이 없으면 `AccessDenied`가 발생한다.

```text
인증 성공
+
권한 부족
=
AccessDenied
```

### 12.6 Controller 로그 확인

AWS Load Balancer Controller:

```bash
kubectl logs \
  -n kube-system \
  deployment/aws-load-balancer-controller \
  --tail=100
```

EBS CSI Controller:

```bash
kubectl logs \
  -n kube-system \
  -l app=ebs-csi-controller \
  --tail=100
```

---

## 13. 자주 발생하는 오류 구분

### 자격 증명을 찾지 못함

예:

```text
Unable to locate credentials
NoCredentialProviders
```

가능한 원인:

- Pod Identity Agent 미설치
- Association 누락
- 잘못된 ServiceAccount 사용
- SDK 호환 문제

### AWS API 권한 거부

예:

```text
AccessDenied
UnauthorizedOperation
```

가능한 원인:

- IAM Policy 권한 부족
- Resource ARN 조건 불일치
- 잘못된 IAM Role 연결

### IRSA 환경의 Web Identity 오류

예:

```text
InvalidIdentityToken
AssumeRoleWithWebIdentity 실패
```

가능한 원인:

- OIDC Provider 누락
- Trust Policy의 OIDC URL 불일치
- Namespace 또는 ServiceAccount 조건 불일치
- ServiceAccount Annotation 오류

---

## 14. 면접 예상 질문

### Q1. IRSA란 무엇인가

IRSA는 IAM Roles for Service Accounts의 약자다.

EKS의 OIDC ServiceAccount Token을 AWS IAM이 검증해 특정 Kubernetes ServiceAccount가 IAM Role을 사용할 수 있도록 하는 방식이다.

---

### Q2. EKS Pod Identity란 무엇인가

EKS Pod Identity는 ServiceAccount와 IAM Role을 EKS Pod Identity Association으로 연결하고, 각 Worker Node의 Pod Identity Agent가 EKS Auth API를 통해 임시 자격 증명을 제공하는 방식이다.

---

### Q3. 두 방식의 가장 큰 차이는 무엇인가

IRSA는 IAM OIDC Provider와 ServiceAccount Annotation을 사용한다.

EKS Pod Identity는 OIDC Provider를 직접 등록하지 않고 Pod Identity Association과 Agent를 사용한다.

---

### Q4. 둘 중 어느 것이 더 안전한가

둘 다 Pod별 IAM Role과 임시 자격 증명을 사용할 수 있어 Node Role 공유보다 안전하다.

실제 보안 수준은 IAM Policy 최소 권한, ServiceAccount 관리, Association 조건, 감사 설정에 따라 달라진다.

---

### Q5. 이번 프로젝트에서는 어떤 방식을 사용했는가

EKS Pod Identity를 사용했다.

EBS CSI Driver와 AWS Load Balancer Controller가 각각 필요한 IAM Role을 Pod Identity Association을 통해 사용하도록 구성했다.

---

### Q6. 왜 IRSA가 아니라 Pod Identity를 선택했는가

신규 EKS 프로젝트였고, Pod Identity를 사용하면 OIDC Provider와 ServiceAccount Annotation을 직접 관리하지 않아도 되어 구성이 단순했기 때문이다.

---

### Q7. Pod Identity Agent가 중단되면 어떻게 되는가

새로운 AWS 임시 자격 증명을 획득하거나 갱신하는 과정에 문제가 발생할 수 있다.

따라서 Agent가 모든 대상 Worker Node에서 정상 실행되는지 모니터링해야 한다.

---

## 15. 핵심 요약

```text
Worker Node IAM Role 공유
├── 설정은 단순
├── Pod별 권한 분리 어려움
└── 최소 권한 적용에 불리

IRSA
├── ServiceAccount
├── OIDC Provider
├── Web Identity Token
├── ServiceAccount Annotation
└── IAM Role

EKS Pod Identity
├── ServiceAccount
├── Pod Identity Association
├── Pod Identity Agent
├── EKS Auth API
└── IAM Role
```

이번 프로젝트의 최종 선택:

```text
EKS Pod Identity
```

적용 대상:

```text
Amazon EBS CSI Driver
AWS Load Balancer Controller
```

선택 이유:

```text
신규 EKS 프로젝트
구성 단순화
OIDC Provider 직접 관리 불필요
ServiceAccount Annotation 불필요
AWS Add-on 권한 관리 용이
```

---

## 16. 공식 참고 문서

- Amazon EKS Pod Identity
- EKS Pod Identity 동작 방식
- IAM Roles for Service Accounts
- EKS Pod Identity와 IRSA 비교
- EKS Add-on IAM Role 구성

문서 내용은 AWS 공식 EKS 문서를 기준으로 작성했다.
