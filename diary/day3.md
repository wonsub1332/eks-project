# 프로젝트 작업 일지 - Day 3

## 1. 날짜

2026-08-04

---

## 2. 오늘의 목표

- Bastion EC2와 EKS Admin EC2를 통한 Private EKS 관리 구조 완성
- Amazon EKS Private Cluster 생성
- Managed Node Group 3대 구성
- EBS CSI Driver와 Pod Identity 구성
- Namespace와 gp3 StorageClass 생성
- MySQL StatefulSet과 EBS 영구 스토리지 구성
- PetClinic Deployment 2개 배포
- Nginx Deployment 2개 배포
- AWS Load Balancer Controller 설치
- Ingress를 통해 Internet-facing ALB 생성
- 외부 HTTP 200 응답 확인
- Kubernetes 기반 2-2-1 3-Tier 아키텍처 완성

---

## 3. 수행한 작업

### 3.1 EKS Admin EC2 접속 및 IAM Role 확인

Private Subnet의 EKS Admin EC2에 접속했다.

IAM Role 확인:

```bash
aws sts get-caller-identity
```

확인 결과:

```text
arn:aws:sts::800677790191:assumed-role/petclinic-eks-admin-role/...
```

EKS Admin EC2가 `petclinic-eks-admin-role`을 정상적으로 사용하고 있음을 확인했다.

설치 도구 확인:

```bash
aws --version
eksctl version
kubectl version --client
helm version --short
```

확인된 주요 도구:

```text
AWS CLI 2
eksctl
kubectl
Helm
```

---

### 3.2 cluster.yaml 전송 및 dry-run

MacBook에서 작성한 `cluster.yaml`을 EKS Admin EC2로 전송했다.

확인:

```bash
ls ~
```

```text
cluster.yaml
```

Dry-run 수행:

```bash
eksctl create cluster \
  -f ~/cluster.yaml \
  --dry-run
```

주요 설정:

```text
Cluster Name: petclinic-cluster
Region: ap-northeast-2
Kubernetes Version: 1.34
Public API Endpoint: false
Private API Endpoint: true
Worker Node: t3.medium
Desired: 3
Min: 2
Max: 3
Private Subnet A/C
```

---

### 3.3 Worker Node 인스턴스 유형 조정

초기 `t3.large`에서 비용을 줄이기 위해 `t3.medium`으로 변경했다.

최종 설정:

```yaml
instanceType: t3.medium
desiredCapacity: 3
minSize: 2
maxSize: 3
```

HPA는 Pod 수만 조절하며 Worker Node 수는 자동으로 늘리지 않는다는 점을 다시 확인했다.

---

### 3.4 EKS Cluster 생성

다음 명령으로 EKS Cluster를 생성했다.

```bash
eksctl create cluster -f ~/cluster.yaml
```

생성 과정에서 다음 항목이 만들어졌다.

```text
EKS Control Plane
Managed Node Group
VPC CNI
CoreDNS
kube-proxy
CloudWatch Control Plane Logging
```

생성 마지막에 Private API Endpoint 연결 timeout이 발생했다.

```text
API server is unreachable
i/o timeout
```

그러나 CloudFormation 기준 클러스터와 노드 그룹 리소스는 정상 생성된 상태였다.

---

### 3.5 EKS Private API Endpoint 연결 검증

EKS Endpoint의 DNS와 443 연결을 확인했다.

```bash
EKS_HOST=$(aws eks describe-cluster \
  --name petclinic-cluster \
  --region ap-northeast-2 \
  --query 'cluster.endpoint' \
  --output text \
  | sed 's#https://##')

getent hosts "${EKS_HOST}"

timeout 5 bash -c \
  "cat < /dev/null > /dev/tcp/${EKS_HOST}/443"
```

확인 결과:

```text
EKS API 443: CONNECTED
```

kubeconfig를 다시 생성했다.

```bash
aws eks update-kubeconfig \
  --region ap-northeast-2 \
  --name petclinic-cluster
```

---

### 3.6 Worker Node 확인

```bash
kubectl get nodes -o wide
```

확인 결과 Worker Node 3대가 모두 Ready 상태였다.

```text
10.0.10.183
10.0.10.71
10.0.11.139
```

구조:

```text
Private Subnet A: 2대
Private Subnet C: 1대
```

---

### 3.7 Kubernetes 기본 Add-on 확인

```bash
kubectl get pods -n kube-system -o wide
```

확인된 주요 Pod:

```text
aws-node
coredns
kube-proxy
```

모두 Running 상태였다.

---

### 3.8 EBS CSI Driver 누락 확인

EKS Add-on 목록을 확인했다.

```bash
aws eks list-addons \
  --cluster-name petclinic-cluster \
  --region ap-northeast-2
```

확인 결과:

```text
coredns
kube-proxy
vpc-cni
```

`aws-ebs-csi-driver`가 생성되지 않은 것을 확인했다.

---

### 3.9 EKS Pod Identity Agent 설치

Pod Identity를 사용하기 위해 `eks-pod-identity-agent`를 설치했다.

확인:

```bash
kubectl get pods -n kube-system \
  | grep eks-pod-identity-agent
```

Worker Node 3대에 각 1개씩 총 3개 Pod가 Running 상태였다.

---

### 3.10 EBS CSI Driver 설치

EBS CSI Driver를 설치한 뒤 확인했다.

```bash
kubectl get pods -n kube-system | grep ebs-csi
kubectl get csidriver
```

확인 결과:

```text
ebs-csi-controller: 2개
ebs-csi-node: 3개
```

구조:

```text
Controller Pod ×2
Node Pod × Worker Node 3대
```

`ebs.csi.aws.com` CSI Driver가 정상 등록되었다.

---

### 3.11 cluster.yaml 개선

현재 클러스터 구성과 다음 재생성 시의 설계도를 일치시키기 위해 `cluster.yaml`을 수정했다.

추가:

```yaml
addonsConfig:
  autoApplyPodIdentityAssociations: true
```

추가 Add-on:

```yaml
- name: eks-pod-identity-agent
- name: aws-ebs-csi-driver
```

EBS CSI 권한 방식을 Pod Identity 기준으로 정리했다.

---

### 3.12 Namespace 생성

`manifests/namespace.yaml`을 작성하고 적용했다.

```bash
kubectl apply -f manifests/namespace.yaml
```

확인:

```bash
kubectl get namespace petclinic
```

결과:

```text
petclinic Active
```

---

### 3.13 gp3 StorageClass 생성

`manifests/storage/storageclass-gp3.yaml`을 작성했다.

주요 설정:

```yaml
provisioner: ebs.csi.aws.com
reclaimPolicy: Delete
volumeBindingMode: WaitForFirstConsumer
allowVolumeExpansion: true
```

적용:

```bash
kubectl apply \
  -f manifests/storage/storageclass-gp3.yaml
```

확인:

```bash
kubectl get storageclass gp3
```

결과:

```text
gp3
ebs.csi.aws.com
Delete
WaitForFirstConsumer
true
```

---

### 3.14 MySQL Secret 작성

예시 파일과 실제 파일을 분리했다.

```text
secret.example.yaml
secret.yaml
```

Secret에 포함된 키:

```text
MYSQL_ROOT_PASSWORD
MYSQL_USER
MYSQL_PASSWORD
MYSQL_PASS
```

실습 기준 값:

```text
MYSQL_ROOT_PASSWORD=petclinic-root
MYSQL_USER=petclinic
MYSQL_PASSWORD=petclinic
MYSQL_PASS=petclinic
```

실제 `secret.yaml`은 `.gitignore`로 제외했다.

---

### 3.15 MySQL ConfigMap 작성

`mysql-config`에는 MySQL 컨테이너가 사용하는 값만 남겼다.

```yaml
MYSQL_DATABASE: petclinic
```

PetClinic용 설정은 별도의 ConfigMap으로 분리했다.

---

### 3.16 MySQL Headless Service 작성

MySQL StatefulSet용 Headless Service를 작성했다.

```yaml
clusterIP: None
```

Service 이름:

```text
mysql-service
```

StatefulSet Pod DNS 예시:

```text
mysql-0.mysql-service.petclinic.svc.cluster.local
```

---

### 3.17 MySQL StatefulSet 작성

MySQL StatefulSet 주요 설정:

```text
Image: mysql:8.0
Replica: 1
Mount Path: /var/lib/mysql
StorageClass: gp3
Storage Request: 10Gi
Access Mode: ReadWriteOnce
```

Secret과 ConfigMap에서 환경변수를 주입했다.

---

### 3.18 MySQL 배포

다음 순서로 적용했다.

```bash
kubectl apply -f manifests/mysql/secret.yaml
kubectl apply -f manifests/mysql/configmap.yaml
kubectl apply -f manifests/mysql/service.yaml
kubectl apply -f manifests/mysql/statefulset.yaml
```

확인:

```bash
kubectl get \
  secret,configmap,service,statefulset,pod,pvc \
  -n petclinic

kubectl get pv
```

확인 결과:

```text
mysql-0 Running
PVC Bound
PV Bound
StorageClass gp3
```

---

### 3.19 MySQL 프로세스 검증

```bash
kubectl exec -n petclinic mysql-0 -- \
  mysqladmin ping \
  -h 127.0.0.1 \
  -uroot \
  -ppetclinic-root
```

결과:

```text
mysqld is alive
```

---

### 3.20 PetClinic ConfigMap 분리

초기에는 `mysql-config`에 다음 값이 함께 포함되어 있었다.

```text
SPRING_PROFILES_ACTIVE
MYSQL_URL
```

역할 분리를 위해 별도의 `petclinic-config`로 분리했다.

최종 구조:

```text
mysql-config
└── MYSQL_DATABASE

petclinic-config
├── SPRING_PROFILES_ACTIVE
└── MYSQL_URL
```

---

### 3.21 PetClinic Deployment 작성

주요 설정:

```text
Image:
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0

Replica:
2

Container Port:
8080

ConfigMap:
petclinic-config

Secret:
mysql-secret
```

Readiness Probe와 Liveness Probe를 추가했다.

---

### 3.22 PetClinic Service 작성

기존 Nginx 이미지의 upstream과 호환되도록 Service 이름을 다음과 같이 설정했다.

```text
was-service
```

Port:

```text
8080
```

Service Selector와 Deployment Pod Label을 동일하게 맞췄다.

---

### 3.23 PetClinic 배포

```bash
kubectl apply \
  -f manifests/petclinic/deployment.yaml

kubectl apply \
  -f manifests/petclinic/service.yaml
```

롤아웃 확인:

```bash
kubectl rollout status \
  deployment/petclinic \
  -n petclinic \
  --timeout=5m
```

결과:

```text
deployment "petclinic" successfully rolled out
```

---

### 3.24 PetClinic Pod와 Service 확인

```bash
kubectl get pods,service,endpoints \
  -n petclinic
```

확인 결과:

```text
PetClinic Pod 2개 Running
was-service Endpoint 2개 등록
mysql-service Endpoint 1개 등록
```

---

### 3.25 PetClinic과 MySQL 연결 확인

PetClinic 로그 확인:

```bash
kubectl logs \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic \
  --prefix \
  | grep -E \
    'Database JDBC URL|Database driver|Database version|Started PetClinicApplication'
```

두 Pod 모두 정상 기동했다.

MySQL 테이블 확인:

```bash
kubectl exec -n petclinic mysql-0 -- \
  mysql -upetclinic -ppetclinic \
  -e 'USE petclinic; SHOW TABLES;'
```

확인된 테이블:

```text
owners
pets
specialties
types
vet_specialties
vets
visits
```

PetClinic과 MySQL 연결이 정상임을 확인했다.

---

### 3.26 Nginx Deployment 작성

주요 설정:

```text
Image:
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/nginx-proxy:v1.0

Replica:
2

Container Port:
80

Upstream:
was-service:8080
```

---

### 3.27 Nginx Service 작성

Service 이름:

```text
nginx-service
```

Service Type:

```text
ClusterIP
```

Port:

```text
80
```

---

### 3.28 Nginx 배포

```bash
kubectl apply \
  -f manifests/nginx/deployment.yaml

kubectl apply \
  -f manifests/nginx/service.yaml
```

롤아웃 확인:

```bash
kubectl rollout status \
  deployment/nginx \
  -n petclinic \
  --timeout=5m
```

결과:

```text
deployment "nginx" successfully rolled out
```

---

### 3.29 내부 3-Tier 연결 확인

전체 Pod 상태:

```bash
kubectl get deployment,pod,service \
  -n petclinic
```

확인 결과:

```text
Nginx Pod 2개
PetClinic Pod 2개
MySQL Pod 1개
```

Nginx EndpointSlice 확인:

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=nginx-service
```

내부 HTTP 테스트:

```bash
kubectl run curl-test \
  -n petclinic \
  --rm -it \
  --restart=Never \
  --image=curlimages/curl:latest \
  -- curl -s -o /dev/null \
  -w 'Nginx HTTP Status: %{http_code}\n' \
  http://nginx-service/
```

결과:

```text
Nginx HTTP Status: 200
```

`--rm` 옵션에 의해 테스트 완료 후 `curl-test` Pod는 자동 삭제되었다.

---

### 3.30 AWS Load Balancer Controller IAM 구성

기존 IAM Policy를 재사용했다.

```text
AWSLoadBalancerControllerIAMPolicy
```

Pod Identity용 IAM Role:

```text
AmazonEKSLoadBalancerControllerRole
```

Kubernetes ServiceAccount:

```text
kube-system/aws-load-balancer-controller
```

EKS Pod Identity Association으로 Role과 ServiceAccount를 연결했다.

---

### 3.31 AWS Load Balancer Controller 설치

Helm 저장소 추가:

```bash
helm repo add eks \
  https://aws.github.io/eks-charts

helm repo update eks
```

Controller 설치:

```bash
helm install aws-load-balancer-controller \
  eks/aws-load-balancer-controller \
  -n kube-system \
  --set clusterName=petclinic-cluster \
  --set serviceAccount.create=false \
  --set serviceAccount.name=aws-load-balancer-controller \
  --set region=ap-northeast-2 \
  --set vpcId=vpc-04d084c63ee029497
```

설치 결과:

```text
STATUS: deployed
AWS Load Balancer controller installed
```

---

### 3.32 Controller 상태 확인

```bash
kubectl rollout status \
  deployment/aws-load-balancer-controller \
  -n kube-system \
  --timeout=5m
```

확인 결과:

```text
Deployment 2/2 Ready
Pod 2개 Running
Restart 0
```

Controller 이미지:

```text
public.ecr.aws/eks/aws-load-balancer-controller:v3.5.0
```

---

### 3.33 Ingress 작성

Ingress 주요 설정:

```yaml
ingressClassName: alb
alb.ingress.kubernetes.io/scheme: internet-facing
alb.ingress.kubernetes.io/target-type: ip
alb.ingress.kubernetes.io/listen-ports: '[{"HTTP":80}]'
alb.ingress.kubernetes.io/healthcheck-path: /
```

Public Subnet을 명시했다.

```text
subnet-09214eec07bd1a719
subnet-001284d8db59c6b6a
```

Backend Service:

```text
nginx-service:80
```

---

### 3.34 ALB 생성 확인

```bash
kubectl get ingress -n petclinic
```

확인 결과:

```text
petclinic-alb-1075284674.ap-northeast-2.elb.amazonaws.com
```

AWS 콘솔에서는 초기 Provisioning 상태를 거쳐 Active 상태로 전환되었다.

---

### 3.35 외부 HTTP 200 확인

```bash
curl -s -o /dev/null \
  -w 'ALB HTTP Status: %{http_code}\n' \
  http://petclinic-alb-1075284674.ap-northeast-2.elb.amazonaws.com/
```

결과:

```text
ALB HTTP Status: 200
```

최종 외부 요청 흐름이 정상임을 확인했다.

```text
Internet
→ ALB
→ Ingress
→ nginx-service
→ Nginx Pod ×2
→ was-service
→ PetClinic Pod ×2
→ mysql-service
→ MySQL Pod ×1
→ PVC / PV / EBS
```

---

### 3.36 Route 53, ACM 및 HTTPS 적용

기존 Route 53 Hosted Zone인 `godgpt.cloud`를 사용해 PetClinic 서비스에 사용자 도메인을 연결했다.

도메인:

```text
www.godgpt.cloud
```

Route 53에서 `www.godgpt.cloud` A 레코드를 현재 PetClinic ALB로 Alias 연결했다.

요청 흐름:

```text
Client
→ Route 53
→ Application Load Balancer
→ Ingress
→ nginx-service
→ Nginx
→ PetClinic
```

ACM 인증서는 ALB와 같은 리전인 `ap-northeast-2`에 존재하는 인증서를 사용했다.

Ingress에 다음 Annotation을 추가했다.

```yaml
alb.ingress.kubernetes.io/listen-ports: '[{"HTTP":80},{"HTTPS":443}]'
alb.ingress.kubernetes.io/certificate-arn: arn:aws:acm:ap-northeast-2:800677790191:certificate/f7c562ef-ccd5-47f1-8b63-e37823d8d71d
alb.ingress.kubernetes.io/ssl-redirect: "443"
```

Ingress Host도 다음과 같이 지정했다.

```yaml
rules:
  - host: www.godgpt.cloud
```

최종 동작:

```text
HTTP 80
→ HTTPS 443 Redirect

HTTPS 443
→ ACM 인증서로 TLS 종료
→ Nginx
→ PetClinic
```

브라우저에서 다음 주소로 접속해 PetClinic 화면이 정상적으로 출력되는 것을 확인했다.

```text
https://www.godgpt.cloud
```

---

### 3.37 HTTPS 적용 후 Add Owner 기능 오류 발견

HTTPS 적용 후 PetClinic의 `Add Owner` 기능을 테스트했다.

Owner 정보를 입력한 뒤 저장 과정에서 다음 오류가 발생했다.

```text
400 Bad Request
The plain HTTP request was sent to HTTPS port
```

브라우저가 이동한 주소는 다음과 같은 형태였다.

```text
http://www.godgpt.cloud:443/owners/...
```

HTTPS 포트인 443으로 평문 HTTP 요청이 전송되면서 오류가 발생한 상태였다.

---

### 3.38 Nginx Forwarded Header 원인 분석

기존 Nginx 설정에는 다음 구문이 있었다.

```nginx
proxy_set_header X-Forwarded-Proto $scheme;
```

ALB는 HTTPS를 종료한 뒤 Nginx로는 HTTP 요청을 전달한다.

따라서 Nginx 관점의 `$scheme` 값은 다음과 같았다.

```text
http
```

이 값이 PetClinic까지 전달되면서 Spring Boot가 원래 요청을 HTTP로 인식하고 잘못된 Redirect URL을 생성한 것으로 분석했다.

정상적으로는 ALB가 전달한 원래 요청 정보를 그대로 전달해야 한다.

```nginx
proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
proxy_set_header X-Forwarded-Port  $http_x_forwarded_port;
proxy_set_header X-Forwarded-Host  $http_x_forwarded_host;
```

---

### 3.39 Nginx 설정을 ConfigMap으로 분리

초기 Nginx 이미지는 `nginx.conf`를 Docker 이미지 내부에 포함하고 있었다.

```text
Docker Image
└── /etc/nginx/nginx.conf
```

이 구조에서는 프록시 헤더나 Timeout 같은 설정을 수정할 때마다 다음 과정이 필요했다.

```text
nginx.conf 수정
→ Docker Image 재빌드
→ ECR Push
→ Deployment Image 변경
→ Rolling Update
```

이를 개선하기 위해 Nginx 설정을 ConfigMap으로 분리했다.

```text
ConfigMap
└── nginx.conf
    ↓ volumeMount
/etc/nginx/nginx.conf
```

생성한 ConfigMap:

```text
petclinic-nginx-config
```

주요 설정:

```nginx
events {
    worker_connections 1024;
}

http {
    upstream petclinic_backend {
        server was-service:8080;
        keepalive 32;
    }

    server {
        listen 80;
        server_name _;

        location = /nginx-health {
            access_log off;
            default_type text/plain;
            return 200 "ok\n";
        }

        location / {
            proxy_pass http://petclinic_backend;

            proxy_http_version 1.1;
            proxy_set_header Connection "";

            proxy_set_header Host $host;
            proxy_set_header X-Real-IP $remote_addr;
            proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
            proxy_set_header X-Forwarded-Port $http_x_forwarded_port;
            proxy_set_header X-Forwarded-Host $http_x_forwarded_host;

            proxy_connect_timeout 5s;
            proxy_send_timeout 60s;
            proxy_read_timeout 60s;
        }
    }
}
```

---

### 3.40 ConfigMap 파일 마운트 방식 적용

Nginx Deployment에 다음 `volumeMounts`를 추가했다.

```yaml
volumeMounts:
  - name: nginx-config
    mountPath: /etc/nginx/nginx.conf
    subPath: nginx.conf
    readOnly: true
```

Pod Spec에는 다음 Volume을 추가했다.

```yaml
volumes:
  - name: nginx-config
    configMap:
      name: petclinic-nginx-config
```

이를 통해 ConfigMap의 `nginx.conf`가 Nginx 컨테이너의 메인 설정 파일로 직접 마운트되도록 구성했다.

Mac에서 수정한 파일을 EKS Admin EC2로 전송했다.

```bash
scp manifests/nginx/configmap.yaml \
    manifests/nginx/deployment.yaml \
    eks-admin:/home/ec2-user/petclinic-eks-3tier/manifests/nginx/
```

EKS Admin EC2에서 적용했다.

```bash
kubectl apply -f manifests/nginx/configmap.yaml
kubectl apply -f manifests/nginx/deployment.yaml
```

---

### 3.41 default.conf 마운트 실패 및 롤아웃 장애

처음에는 ConfigMap의 키를 `default.conf`로 만들고 다음 경로에 마운트했다.

```text
/etc/nginx/conf.d/default.conf
```

그러나 새 Nginx Pod가 Ready 상태가 되지 못해 롤아웃이 중단됐다.

```text
Waiting for deployment "nginx" rollout to finish:
1 out of 2 new replicas have been updated...

error: timed out waiting for the condition
```

새 Pod 상태:

```text
CrashLoopBackOff
```

이전 컨테이너 로그:

```text
GET /nginx-health HTTP/1.1" 404
```

원인은 기존 커스텀 Nginx 이미지의 `/etc/nginx/nginx.conf`가 다음 경로를 Include하지 않는 구조였기 때문이다.

```nginx
include /etc/nginx/conf.d/*.conf;
```

즉 `default.conf` 파일 자체는 정상적으로 마운트됐지만 Nginx가 해당 파일을 읽지 않았다.

---

### 3.42 nginx.conf 전체 마운트로 수정

`default.conf` 부분 마운트 방식 대신 메인 설정 파일 전체를 교체하도록 변경했다.

ConfigMap:

```yaml
data:
  nginx.conf: |
```

Deployment:

```yaml
volumeMounts:
  - name: nginx-config
    mountPath: /etc/nginx/nginx.conf
    subPath: nginx.conf
    readOnly: true
```

수정 후 다시 적용했다.

```bash
kubectl apply -f manifests/nginx/configmap.yaml
kubectl apply -f manifests/nginx/deployment.yaml
```

롤아웃 상태를 다시 확인했다.

```bash
kubectl rollout status deployment/nginx \
  -n petclinic \
  --timeout=5m
```

새 Nginx Pod가 정상적으로 기동했고 `/nginx-health`가 HTTP 200을 반환했다.

---

### 3.43 Add Owner 최종 재검증

ConfigMap 마운트와 Forwarded Header 설정을 수정한 뒤 `Add Owner` 기능을 다시 테스트했다.

정상 Redirect 주소:

```text
https://www.godgpt.cloud/owners/...
```

확인 결과:

- Owner 저장 성공
- HTTPS 주소 유지
- HTTP 400 오류 재발 없음
- Nginx Pod 정상
- PetClinic과 MySQL 연결 정상

최종적으로 HTTPS 환경의 쓰기 기능까지 정상 동작함을 확인했다.

---

## 4. 트러블슈팅

### 4.1 EKS 생성 후 API Server timeout

#### 문제

클러스터 생성 마지막에 다음 오류가 발생했다.

```text
API server is unreachable
i/o timeout
```

#### 원인

Private EKS Endpoint가 반환한 여러 Private IP 중 일부 연결이 일시적으로 실패했다.

#### 해결

EKS Endpoint DNS 확인과 443 연결 테스트를 수행하고 kubeconfig를 다시 생성했다.

#### 검증

```text
EKS API 443: CONNECTED
kubectl get nodes 정상
```

---

### 4.2 kubectl이 GKE Context를 사용

#### 문제

MacBook에서 `kubectl`이 기존 GKE Cluster를 바라보고 있었다.

#### 원인

현재 kubeconfig Context가 GKE로 설정되어 있었다.

#### 해결

실제 적용은 EKS Admin EC2에서 수행하고, EKS kubeconfig를 다시 생성했다.

---

### 4.3 EBS CSI Driver 누락

#### 문제

`cluster.yaml`에는 EBS CSI Driver가 있었지만 실제 Add-on 목록에는 없었다.

#### 원인

OIDC와 권한 구성 문제로 생성 과정에서 Add-on이 누락되었다.

#### 해결

Pod Identity Agent와 EBS CSI Driver를 별도로 설치하고 `cluster.yaml`도 Pod Identity 방식으로 수정했다.

---

### 4.4 MySQL ConfigMap 역할 혼합

#### 문제

`mysql-config`에 PetClinic용 설정이 함께 들어 있었다.

#### 원인

MySQL과 PetClinic이 같은 DB 관련 값을 사용한다는 이유로 한 ConfigMap에 묶었다.

#### 해결

사용 주체에 따라 ConfigMap을 분리했다.

```text
mysql-config
petclinic-config
```

---

### 4.5 EKS Admin Role의 ECR 조회 권한 부족

#### 문제

```text
AccessDeniedException
ecr:DescribeRepositories
```

#### 원인

EKS Admin IAM Role에 ECR 조회 권한이 없었다.

#### 해결

이미 알고 있는 ECR Repository URI를 Deployment에 직접 사용했다.

이미지 Pull은 Worker Node IAM Role이 수행하므로 Deployment 실행에는 문제가 없었다.

---

### 4.6 Secret 보안성 오해

#### 문제

Kubernetes Secret을 사용하면 값이 자동으로 안전하게 암호화된다고 오해할 수 있었다.

#### 원인

Secret의 Base64 저장 방식과 암호화를 혼동했다.

#### 해결

Secret은 ConfigMap과 분리하고 Git에서 제외하는 관리 수단이며, Base64는 암호화가 아님을 확인했다.

운영 환경에서는 AWS Secrets Manager와 External Secrets Operator 사용을 고려해야 한다.

---

### 4.7 ALB 외부 접속 실패

#### 문제

브라우저에서 ALB 접속이 되지 않았다.

#### 원인

Ingress는 HTTP 80만 구성했는데 브라우저에서 HTTPS로 접속했다.

#### 해결

`http://` 주소로 접속했다.

#### 검증

```text
ALB HTTP Status: 200
```

---

### 4.8 HTTPS 적용 후 잘못된 Redirect URL 생성

#### 문제

HTTPS 적용 후 `Add Owner` 수행 시 다음 오류가 발생했다.

```text
400 Bad Request
The plain HTTP request was sent to HTTPS port
```

Redirect 주소:

```text
http://www.godgpt.cloud:443/owners/...
```

#### 원인

Nginx 설정이 다음과 같이 되어 있었다.

```nginx
proxy_set_header X-Forwarded-Proto $scheme;
```

ALB에서 TLS가 종료된 뒤 Nginx로는 HTTP 요청이 전달되므로 `$scheme`은 `http`가 된다.

Spring Boot가 이 값을 기준으로 Redirect URL을 생성하면서 HTTP Scheme과 HTTPS Port 443이 혼합됐다.

#### 해결

ALB가 전달한 Forwarded Header를 그대로 PetClinic까지 전달하도록 수정했다.

```nginx
proxy_set_header X-Forwarded-Proto $http_x_forwarded_proto;
proxy_set_header X-Forwarded-Port  $http_x_forwarded_port;
proxy_set_header X-Forwarded-Host  $http_x_forwarded_host;
```

#### 검증

```text
https://www.godgpt.cloud/owners/...
```

형태의 정상 Redirect와 Owner 저장 성공을 확인했다.

---

### 4.9 Nginx 설정 변경을 위한 이미지 재빌드 의존성

#### 문제

기존 Nginx 설정은 Docker 이미지 내부의 `/etc/nginx/nginx.conf`에 포함되어 있었다.

설정 한 줄을 수정해도 Docker Image를 다시 빌드하고 ECR에 Push해야 했다.

#### 원인

Nginx 실행 이미지와 환경별 Reverse Proxy 설정이 강하게 결합되어 있었다.

#### 해결

Nginx 설정을 ConfigMap으로 분리하고 Deployment에서 Volume으로 마운트했다.

```text
petclinic-nginx-config
→ nginx.conf
→ /etc/nginx/nginx.conf
```

#### 효과

- 이미지 재빌드 없이 설정 변경 가능
- 실행 이미지와 환경 설정 분리
- Git에서 설정 변경 이력 관리 가능
- 개발·스테이징·운영 환경별 ConfigMap 분리 가능

---

### 4.10 default.conf를 마운트했지만 설정이 적용되지 않음

#### 문제

ConfigMap의 `default.conf`를 다음 위치에 마운트했다.

```text
/etc/nginx/conf.d/default.conf
```

그러나 새 Nginx Pod의 `/nginx-health` 요청이 404를 반환했다.

```text
GET /nginx-health HTTP/1.1" 404
```

Pod는 Probe 실패로 반복 재시작했고 Deployment 롤아웃이 Timeout됐다.

#### 원인

기존 커스텀 Nginx 이미지의 메인 설정 파일에 다음 Include 구문이 없었다.

```nginx
include /etc/nginx/conf.d/*.conf;
```

ConfigMap 파일은 마운트됐지만 Nginx 프로세스가 읽지 않았다.

#### 해결

`default.conf` 대신 전체 `nginx.conf`를 ConfigMap으로 관리했다.

```yaml
data:
  nginx.conf: |
```

메인 설정 경로에 직접 마운트했다.

```yaml
volumeMounts:
  - name: nginx-config
    mountPath: /etc/nginx/nginx.conf
    subPath: nginx.conf
    readOnly: true
```

#### 검증

```bash
kubectl rollout status deployment/nginx \
  -n petclinic \
  --timeout=5m
```

새 Pod가 정상적으로 Ready 상태가 됐으며 `/nginx-health`가 HTTP 200을 반환했다.

---

### 4.11 ConfigMap 변경과 Pod 재시작 관계

#### 문제

ConfigMap을 수정하면 실행 중인 Nginx가 즉시 새 설정을 사용할 것으로 생각할 수 있었다.

#### 원인

`subPath`를 사용해 ConfigMap의 단일 파일을 마운트하면 실행 중인 Pod에 변경 사항이 자동 반영되지 않는다.

또한 Nginx 프로세스도 설정 파일 변경만으로 자동 Reload되지 않는다.

#### 해결

ConfigMap만 변경한 경우 다음 명령으로 Nginx Deployment를 재시작한다.

```bash
kubectl apply -f manifests/nginx/configmap.yaml

kubectl rollout restart deployment/nginx \
  -n petclinic
```

Deployment의 VolumeMount 구조까지 변경한 경우에는 `kubectl apply` 자체가 새 ReplicaSet을 생성해 Rolling Update를 수행한다.

---

## 5. 오늘 이해한 핵심 개념

### 5.1 Namespace

Namespace는 Kubernetes 리소스를 논리적으로 분리한다.

```text
petclinic
```

프로젝트의 Pod, Service, Secret, ConfigMap을 별도 범위로 관리할 수 있다.

---

### 5.2 StorageClass

StorageClass는 동적 볼륨 생성 규칙이다.

```yaml
provisioner: ebs.csi.aws.com
volumeBindingMode: WaitForFirstConsumer
```

Pod가 배치될 Availability Zone이 정해진 뒤 동일 Zone에 EBS를 생성한다.

---

### 5.3 PVC와 PV

PVC는 애플리케이션이 요청하는 저장 공간이다.

PV는 Kubernetes가 실제 스토리지를 표현하는 리소스다.

```text
StatefulSet
→ PVC
→ PV
→ EBS
```

---

### 5.4 StatefulSet

StatefulSet은 고정된 Pod 이름과 영구 스토리지가 필요한 애플리케이션에 적합하다.

```text
mysql-0
```

MySQL은 StatefulSet으로 배포했다.

---

### 5.5 Headless Service

```yaml
clusterIP: None
```

Headless Service는 가상 ClusterIP 대신 Pod 개별 DNS를 제공한다.

---

### 5.6 ConfigMap 분리

설정은 사용 주체별로 분리하는 것이 좋다.

```text
mysql-config
petclinic-config
```

변경 영향 범위와 장애 분석이 명확해진다.

---

### 5.7 Service와 Selector

Service는 이름으로 Pod를 찾는 것이 아니라 Selector와 Pod Label을 비교해 연결한다.

```text
Service selector
=
Pod label
```

---

### 5.8 Deployment와 ReplicaSet

Deployment는 ReplicaSet을 통해 원하는 Pod 수를 유지한다.

```text
Nginx Replica 2
PetClinic Replica 2
```

---

### 5.9 Pod Identity

Pod Identity는 Kubernetes ServiceAccount와 IAM Role을 연결한다.

Controller Pod가 AWS API를 호출할 수 있도록 권한을 제공한다.

---

### 5.10 AWS Load Balancer Controller

Ingress 자체는 ALB를 만들지 않는다.

```text
Ingress
→ 라우팅 선언

AWS Load Balancer Controller
→ 실제 ALB / Target Group / Listener 생성
```

---

### 5.11 Target Type ip

```yaml
alb.ingress.kubernetes.io/target-type: ip
```

ALB Target Group에 Worker Node가 아니라 Pod IP를 직접 등록한다.

---

### 5.12 2-2-1 구조

최종 Pod 구성:

```text
Nginx ×2
PetClinic ×2
MySQL ×1
```

Web과 Application 계층은 복제본 2개를 사용하고, MySQL은 StatefulSet 단일 Pod로 운영했다.


### 5.13 TLS Termination과 Forwarded Header

ALB에서 HTTPS를 종료하면 ALB와 Nginx 사이의 통신은 HTTP일 수 있다.

```text
Client
→ HTTPS
→ ALB
→ HTTP
→ Nginx
```

따라서 Nginx의 `$scheme`만 사용하면 원래 요청이 HTTPS였다는 정보가 사라진다.

원래 요청의 Protocol, Port, Host를 애플리케이션까지 전달하려면 `X-Forwarded-*` 헤더를 유지해야 한다.

---

### 5.14 이미지와 설정의 분리

변경 빈도가 낮은 실행 환경은 이미지에 포함하고, 환경별로 달라질 수 있는 설정은 ConfigMap으로 분리하는 것이 적절하다.

```text
Container Image
→ Nginx Binary / Module / Runtime

ConfigMap
→ upstream / Header / Timeout / Health Check
```

이를 통해 같은 이미지를 여러 환경에서 재사용할 수 있다.

---

### 5.15 ConfigMap Volume과 volumeMount

ConfigMap을 생성하는 것만으로 컨테이너가 해당 설정을 읽는 것은 아니다.

```text
ConfigMap
→ volumes
→ volumeMounts
→ Container File Path
```

`volumes`는 사용할 ConfigMap을 선언하고, `volumeMounts`는 컨테이너 내부에 마운트할 경로를 지정한다.

---

### 5.16 subPath의 특성

`subPath`를 사용하면 ConfigMap 전체 디렉터리가 아니라 특정 파일 하나만 원하는 경로에 마운트할 수 있다.

다만 `subPath`로 마운트된 파일은 ConfigMap 변경이 실행 중인 Pod에 자동 갱신되지 않으므로 Pod 재시작 또는 롤아웃이 필요하다.

---

## 6. 산출물

### AWS 리소스

- EKS Cluster
  - `petclinic-cluster`
- Managed Node Group
  - `petclinic-nodegroup`
- Worker Node
  - t3.medium ×3
- EBS gp3 Volume
  - MySQL PVC용 10GiB
- Application Load Balancer
  - `petclinic-alb`
- Route 53
  - `www.godgpt.cloud` Alias Record
- ACM Certificate
  - `www.godgpt.cloud`
- IAM Role
  - `AmazonEKSLoadBalancerControllerRole`

### Kubernetes 리소스

```text
Namespace: petclinic
StorageClass: gp3

MySQL:
- Secret
- ConfigMap
- Headless Service
- StatefulSet
- PVC / PV

PetClinic:
- ConfigMap
- Deployment ×2
- Service

Nginx:
- Deployment ×2
- Service

Ingress:
- petclinic-ingress
```

### 프로젝트 파일

```text
cluster/cluster.yaml
manifests/namespace.yaml
manifests/storage/storageclass-gp3.yaml
manifests/mysql/*
manifests/petclinic/*
manifests/nginx/configmap.yaml
manifests/nginx/deployment.yaml
manifests/nginx/service.yaml
manifests/ingress/ingress.yaml
diary/day3.md
```

### 캡처 대상

```text
EKS Cluster 생성
Worker Node 3대 Ready
EBS CSI Driver Pod
MySQL PVC/PV Bound
MySQL Pod Running
PetClinic Deployment 2/2
Nginx Deployment 2/2
AWS Load Balancer Controller 2/2
Ingress ADDRESS 생성
ALB HTTP 200
전체 2-2-1 구조
```

---

## 7. 진행 상태

### 완료

- EKS Private Cluster 생성
- Worker Node 3대 Ready
- VPC CNI / CoreDNS / kube-proxy 확인
- Pod Identity Agent 설치
- EBS CSI Driver 설치
- Namespace 생성
- gp3 StorageClass 생성
- MySQL StatefulSet 배포
- PVC / PV / EBS 연결
- MySQL 프로세스 검증
- PetClinic Deployment 2개 배포
- PetClinic과 MySQL 연결 검증
- Nginx Deployment 2개 배포
- 내부 HTTP 200 검증
- AWS Load Balancer Controller 설치
- Ingress 생성
- Internet-facing ALB 생성
- 외부 HTTP 200 검증
- Route 53 도메인 연결
- ACM 인증서 연결
- HTTPS 443 Listener 구성
- HTTP → HTTPS Redirect 구성
- Nginx 설정 ConfigMap 분리
- Nginx `nginx.conf` VolumeMount 적용
- Forwarded Header 수정
- HTTPS 환경 Add Owner 저장 검증
- Kubernetes 3-Tier 구조 완성

### 미완료

- HPA 적용
- NetworkPolicy 적용
- 모니터링 구성
- 장애 테스트
- Day 3 Git Commit 및 Push

### 다음 작업

- Day 2 / Day 3 작업 일지 정리
- Git 상태 확인
- Secret 파일 Git 제외 검증
- Commit 및 Push
- HPA와 NetworkPolicy 구성
- CloudWatch 또는 Prometheus/Grafana 모니터링 검토
- HTTPS 및 Route 53 연동 검토

---

## 8. 회고

오늘은 EKS Private Cluster 생성부터 애플리케이션 외부 공개까지 전체 흐름을 완성했다.

EKS Admin EC2를 통해 Private API Endpoint에 접근하고, Worker Node 3대와 Kubernetes 기본 Add-on이 정상 동작하는 것을 확인했다.

초기에는 EBS CSI Driver가 누락되어 있었지만 Pod Identity Agent와 EBS CSI Driver를 별도로 설치해 해결했다.

MySQL은 StatefulSet과 Headless Service, PVC, PV, EBS gp3를 연결해 데이터를 영구 저장하도록 구성했다.

PetClinic과 Nginx는 각각 2개의 Replica로 배포했고, Service와 Label/Selector를 통해 연결했다.

AWS Load Balancer Controller는 Pod Identity를 통해 AWS 권한을 부여했으며, Ingress를 기반으로 Internet-facing ALB를 자동 생성했다.

최종적으로 다음 흐름에서 HTTP 200 응답을 확인했다.

```text
Internet
→ ALB
→ Ingress
→ Nginx
→ PetClinic
→ MySQL
→ EBS
```

Day 3을 통해 Kubernetes 리소스가 단독으로 존재하는 것이 아니라 Service, DNS, IAM, CSI, Ingress Controller 같은 여러 구성 요소가 서로 연결되어 하나의 서비스를 만든다는 점을 이해했다.

특히 2-2-1 구조와 EBS 영구 스토리지, ALB 외부 접근까지 직접 검증하면서 EKS 기반 3-Tier 아키텍처의 전체 동작 흐름을 확인할 수 있었다.

추가로 Route 53과 ACM을 사용해 `https://www.godgpt.cloud` 도메인을 연결하고 HTTP 요청을 HTTPS로 Redirect하도록 구성했다.

HTTPS 적용 후 `Add Owner` 기능에서 `http://www.godgpt.cloud:443` 형태의 잘못된 Redirect가 생성되는 문제가 발생했다. 원인은 ALB에서 TLS가 종료된 뒤 Nginx가 `$scheme` 값을 사용해 내부 HTTP Protocol을 Spring Boot에 전달한 것이었다.

이를 해결하기 위해 `X-Forwarded-Proto`, `X-Forwarded-Port`, `X-Forwarded-Host`를 ALB Header 기준으로 전달하도록 수정했다.

또한 Nginx 설정을 Docker 이미지 내부에서 ConfigMap으로 분리했다. 처음에는 `default.conf`를 `/etc/nginx/conf.d/default.conf`에 마운트했지만, 커스텀 이미지의 메인 `nginx.conf`가 해당 디렉터리를 Include하지 않아 설정이 적용되지 않았다. 그 결과 `/nginx-health`가 404를 반환하고 새 Pod가 Probe 실패로 재시작했다.

최종적으로 ConfigMap의 전체 `nginx.conf`를 `/etc/nginx/nginx.conf`에 직접 마운트해 문제를 해결했다. 이를 통해 이미지와 환경 설정을 분리하고, 설정 변경 시 이미지 재빌드 없이 ConfigMap과 Deployment 롤아웃만으로 반영할 수 있게 됐다.

이 과정은 ALB TLS Termination, Forwarded Header, Nginx Reverse Proxy, ConfigMap VolumeMount, Kubernetes Probe와 Rolling Update가 서로 연결되어 있음을 보여주는 실전 트러블슈팅 사례였다.
