# 프로젝트 작업 일지 - Day 4

## 1. 날짜

2026-08-05

---

## 2. 오늘의 목표

- Metrics Server를 설치하고 `kubectl top` 명령으로 Node와 Pod 자원 사용량 확인
- Spring PetClinic Deployment에 CPU 기반 HPA 적용
- 부하 테스트를 통해 PetClinic Pod 자동 확장 검증
- PetClinic 이미지 태그를 `v2.0`에서 `v3.0`으로 변경해 Rolling Update 검증
- Deployment Rollback 수행
- Pod 삭제를 통한 Kubernetes Self Healing 검증
- MySQL StatefulSet Pod 재생성과 PVC 데이터 영속성 검증
- Amazon VPC CNI NetworkPolicy 기능 확인
- Default Deny 기반 3-Tier NetworkPolicy 구성
- 정상 통신과 차단 통신을 실제 명령으로 검증
- Day 4 운영·보안 실습 결과와 캡처 자료 정리

---

## 3. 수행한 작업

### 3.1 Day 4 시작 전 Worker Node 상태 확인

현재 Worker Node의 상태와 Availability Zone 배치를 확인했다.

캡처 시 긴 Node 이름 때문에 출력이 줄바꿈되는 문제를 줄이기 위해 필요한 열만 선택했다.

```bash
kubectl get nodes \
  -o custom-columns='IP:.status.addresses[?(@.type=="InternalIP")].address,STATUS:.status.conditions[-1].type,AZ:.metadata.labels.topology\.kubernetes\.io/zone'
```

확인된 Worker Node:

```text
10.0.10.183
10.0.10.71
10.0.11.139
```

Worker Node 3대가 모두 Ready 상태이며, Private Subnet A와 C에 분산되어 있음을 확인했다.

---

### 3.2 Pod 배치 상태 확인

PetClinic Namespace의 Pod와 Worker Node 배치 상태를 확인했다.

```bash
kubectl get pods -n petclinic \
  -o custom-columns='NAME:.metadata.name,READY:.status.containerStatuses[*].ready,STATUS:.status.phase,IP:.status.podIP,NODE:.spec.nodeName'
```

확인된 기본 구성:

```text
Nginx Pod ×2
PetClinic Pod ×2
MySQL Pod ×1
```

Nginx와 PetClinic Pod가 여러 Worker Node에 분산되어 있었고, MySQL은 StatefulSet의 `mysql-0` Pod로 실행 중이었다.

---

### 3.3 Service, Ingress, PVC 상태 확인

Service, Ingress, PVC 상태를 확인했다.

```bash
kubectl get svc,ingress,pvc \
  -n petclinic
```

확인 항목:

```text
nginx-service
was-service
mysql-service
petclinic-ingress
mysql-data-mysql-0
```

Ingress에는 ALB 주소가 존재했고, MySQL PVC는 Bound 상태였다.

---

### 3.4 Metrics Server 미설치 확인

처음 `kubectl top`을 실행했을 때 정상적으로 동작하지 않았다.

Metrics Server Deployment를 확인했다.

```bash
kubectl get deployment metrics-server \
  -n kube-system
```

결과:

```text
Error from server (NotFound):
deployments.apps "metrics-server" not found
```

EKS Cluster에는 Metrics Server가 기본 설치되지 않은 상태임을 확인했다.

---

### 3.5 Metrics Server 설치

HPA와 자원 사용량 조회를 위해 Metrics Server를 설치했다.

설치 후 다음 명령으로 Node 자원 사용량을 확인했다.

```bash
kubectl top nodes
```

확인 결과:

```text
NAME                                             CPU(cores)   CPU(%)   MEMORY(bytes)   MEMORY(%)
ip-10-0-10-183.ap-northeast-2.compute.internal   37m          1%       610Mi           18%
ip-10-0-10-71.ap-northeast-2.compute.internal    31m          1%       961Mi           29%
ip-10-0-11-139.ap-northeast-2.compute.internal   77m          3%       1721Mi          52%
```

Pod 자원 사용량도 확인했다.

```bash
kubectl top pods -n petclinic
```

결과:

```text
mysql-0                      13m   396Mi
nginx Pod ×2                 1m    2Mi
petclinic Pod ×2             2~3m  약 280Mi
```

Metrics API가 정상 동작하며 HPA 적용 전 기준 자원 사용량을 확보했다.

---

### 3.6 PetClinic CPU Request 확인

CPU 사용률 기반 HPA는 Container의 `resources.requests.cpu`를 기준으로 사용률을 계산한다.

PetClinic Deployment의 CPU Request와 Limit를 확인했다.

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{" requests.cpu="}{.resources.requests.cpu}{" limits.cpu="}{.resources.limits.cpu}{"\n"}{end}'
```

PetClinic Container에 CPU Request가 설정되어 있어 CPU Utilization 기반 HPA를 적용할 수 있음을 확인했다.

---

### 3.7 HPA 매니페스트 작성

다음 파일을 작성했다.

```text
manifests/petclinic/hpa.yaml
```

주요 설정:

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler

metadata:
  name: petclinic
  namespace: petclinic

spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: petclinic

  minReplicas: 2
  maxReplicas: 6

  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 60
```

실습에서는 HPA의 반응을 직관적으로 관찰하기 위해 CPU 기준만 활성화했다.

메모리 기준은 다음과 같이 주석으로 남겼다.

```yaml
# 실제 운영 환경에서는 메모리 기준도 함께 사용할 수 있다.
#
# - type: Resource
#   resource:
#     name: memory
#     target:
#       type: Utilization
#       averageUtilization: 75
```

Java 애플리케이션은 JVM Heap 특성상 부하가 끝나도 메모리 사용량이 즉시 감소하지 않을 수 있으므로, Scale-in 실습을 명확하게 보기 위해 CPU 단일 지표를 사용했다.

---

### 3.8 HPA Scale 동작 정책 구성

Scale-out과 Scale-in 정책을 다음과 같이 구성했다.

```yaml
behavior:
  scaleUp:
    stabilizationWindowSeconds: 30
    policies:
      - type: Percent
        value: 100
        periodSeconds: 30

  scaleDown:
    stabilizationWindowSeconds: 60
    policies:
      - type: Pods
        value: 1
        periodSeconds: 60
```

실습에서는 Scale-in을 빠르게 관찰하기 위해 안정화 시간을 60초로 설정했다.

운영 환경 권장값 예시인 300초는 주석으로 남겼다.

```yaml
# 운영 권장값 예시:
# stabilizationWindowSeconds: 300
```

---

### 3.9 HPA 적용

MacBook에서 작성한 HPA 파일을 EKS Admin EC2로 전송했다.

```bash
scp manifests/petclinic/hpa.yaml \
  eks-admin:/home/ec2-user/petclinic-eks-3tier/manifests/petclinic/
```

EKS Admin EC2에서 적용했다.

```bash
cd ~/petclinic-eks-3tier

kubectl apply \
  -f manifests/petclinic/hpa.yaml
```

HPA 상태 확인:

```bash
kubectl get hpa -n petclinic
```

상세 확인:

```bash
kubectl describe hpa petclinic \
  -n petclinic
```

확인된 설정:

```text
Target: Deployment/petclinic
Minimum Replicas: 2
Maximum Replicas: 6
CPU Target: 60%
```

---

### 3.10 HPA 부하 테스트 전 기준 상태 확인

부하 발생 전 HPA와 PetClinic Pod 상태를 확인했다.

```bash
kubectl get hpa,pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic
```

기준 상태:

```text
PetClinic Pod: 2개
CPU 사용률: 목표치 60% 이하
```

실시간 관찰을 위해 다음 명령을 실행했다.

```bash
watch -n 3 \
  'kubectl get hpa -n petclinic; echo; kubectl get pods -n petclinic -l app.kubernetes.io/name=petclinic'
```

---

### 3.11 HPA 부하 생성

처음에는 BusyBox에서 반복 HTTP 요청을 발생시켰다.

```bash
kubectl run load-gen \
  -n petclinic \
  --rm -it \
  --restart=Never \
  --image=busybox:1.36 \
  -- sh -c \
  'while true; do wget -qO- http://nginx-service/ >/dev/null; done'
```

부하가 분산되면서 PetClinic Pod가 3개까지 증가했으나, 3개 이후에는 CPU 평균 사용률이 목표치 아래로 내려가 더 이상 확장되지 않았다.

이는 HPA가 무조건 `maxReplicas`까지 확장하는 것이 아니라, 평균 CPU 사용률이 목표치에 가까워질 때 필요한 Replica 수에서 멈추기 때문이다.

---

### 3.12 부하 강화 및 HPA 최대 Scale-out 확인

더 강한 부하를 발생시켜 HPA 최대 확장을 관찰했다.

관찰 결과:

```text
PetClinic Pod 2개
→ PetClinic Pod 3개
→ PetClinic Pod 6개
```

HPA 상태에서 다음 값을 확인했다.

```text
TARGETS: CPU 70% 이상 / 60%
MINPODS: 2
MAXPODS: 6
REPLICAS: 6
```

최대 Replica 수인 6개까지 자동 확장되는 것을 확인했다.

---

### 3.13 HPA Scale-in 확인

부하 생성 프로세스를 중단했다.

```text
Ctrl + C
```

다음 명령으로 HPA와 Pod 수를 관찰했다.

```bash
watch -n 5 \
  'kubectl get hpa -n petclinic; echo; kubectl get pods -n petclinic -l app.kubernetes.io/name=petclinic'
```

CPU 사용률이 감소한 뒤 Scale-down 정책에 따라 Pod 수가 최소 Replica인 2개로 복귀하는 흐름을 확인했다.

```text
6
→ 5
→ 4
→ 3
→ 2
```

---

### 3.14 Rolling Update용 v3.0 이미지 태그 준비

실제 기능 변경 대신 Rolling Update 메커니즘을 검증하기 위해 기존 `v2.0` 이미지에 `v3.0` 태그를 추가했다.

Docker Host 2에서 다음 명령을 실행했다.

```bash
docker tag \
  800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0 \
  800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0
```

이미지 확인:

```bash
docker images | grep petclinic
```

`v2.0`과 `v3.0`이 같은 Image ID를 가리키는 것을 확인했다.

---

### 3.15 Docker Host 시간 오차 해결

ECR 로그인 중 다음 오류가 발생했다.

```text
InvalidSignatureException
Signature expired
password is empty
```

오류 메시지에서 Docker Host 2의 시스템 시간이 AWS 기준 시간보다 하루 가까이 뒤처져 있음을 확인했다.

시간 상태 확인:

```bash
date
timedatectl
```

시간 동기화:

```bash
sudo timedatectl set-ntp true
sudo systemctl enable --now chronyd
sudo systemctl restart chronyd
sudo chronyc makestep
```

동기화 확인:

```bash
timedatectl
chronyc tracking
date
```

시간 교정 후 ECR 로그인이 정상 동작했다.

---

### 3.16 v3.0 이미지 ECR Push

ECR 로그인:

```bash
aws ecr get-login-password \
  --region ap-northeast-2 \
  | docker login \
    --username AWS \
    --password-stdin \
    800677790191.dkr.ecr.ap-northeast-2.amazonaws.com
```

`v3.0` 태그를 ECR에 Push했다.

```bash
docker push \
  800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0
```

기존 `v2.0`과 동일한 이미지 내용이지만, 새로운 태그를 사용해 Kubernetes Deployment의 Pod Template 변경을 유도했다.

---

### 3.17 PetClinic Rolling Update 수행

EKS Admin EC2에서 PetClinic Deployment 이미지를 변경했다.

```bash
kubectl set image deployment/petclinic \
  petclinic=800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0 \
  -n petclinic
```

Rolling Update 과정을 관찰했다.

```bash
watch -n 2 \
  'kubectl get rs,pods -n petclinic -l app.kubernetes.io/name=petclinic'
```

관찰된 흐름:

```text
기존 ReplicaSet 유지
→ 신규 ReplicaSet 생성
→ 신규 Pod 생성
→ 신규 Pod Ready
→ 기존 Pod 순차 종료
```

새 Pod가 준비될 때까지 기존 Pod를 유지하는 RollingUpdate 전략이 정상 동작했다.

---

### 3.18 Rolling Update 완료 확인

다음 명령으로 롤아웃 완료를 확인했다.

```bash
kubectl rollout status deployment/petclinic \
  -n petclinic \
  --timeout=5m
```

결과:

```text
deployment "petclinic" successfully rolled out
```

실제 이미지 확인:

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

결과:

```text
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0
```

---

### 3.19 Rollback 수행

Deployment를 이전 Revision으로 되돌렸다.

```bash
kubectl rollout undo deployment/petclinic \
  -n petclinic
```

롤백 상태 확인:

```bash
kubectl rollout status deployment/petclinic \
  -n petclinic \
  --timeout=5m
```

이미지 확인:

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

PetClinic Deployment가 이전 이미지인 `v2.0`으로 복귀하는 것을 확인했다.

이번 실습은 기능 변경이 없는 동일 이미지에 태그만 변경했으므로, 기능 롤백이 아니라 Kubernetes Deployment의 Rolling Update와 Rollback 메커니즘 검증이었다.

---

### 3.20 Deployment Self Healing 검증

Deployment가 관리하는 Pod를 삭제한 뒤 자동 복구 과정을 확인했다.

현재 Pod 확인:

```bash
kubectl get pods -n petclinic -o wide
```

PetClinic Pod 하나 삭제:

```bash
kubectl delete pod <petclinic-pod-name> \
  -n petclinic
```

실시간 관찰:

```bash
watch -n 2 \
  'kubectl get pods -n petclinic -o wide'
```

관찰된 흐름:

```text
Running
→ Terminating
→ 새 Pod 생성
→ ContainerCreating
→ Running
```

Deployment Controller가 원하는 Replica 수를 유지하기 위해 삭제된 Pod를 자동으로 재생성하는 것을 확인했다.

---

### 3.21 MySQL StatefulSet Pod 삭제

MySQL StatefulSet의 Self Healing과 데이터 영속성을 확인하기 위해 `mysql-0` Pod를 삭제했다.

```bash
kubectl delete pod mysql-0 \
  -n petclinic
```

Pod 상태를 관찰했다.

```bash
watch -n 2 \
  'kubectl get pods -n petclinic -o wide'
```

관찰된 흐름:

```text
mysql-0 Terminating
→ mysql-0 ContainerCreating
→ mysql-0 Running
```

StatefulSet이 동일한 이름의 `mysql-0` Pod를 다시 생성했다.

---

### 3.22 PVC 데이터 영속성 확인

MySQL Pod 재생성 후 브라우저에서 기존 Owner 데이터가 유지되는지 확인했다.

```text
https://www.godgpt.cloud
```

확인 결과:

- 기존 Owner 데이터 유지
- MySQL Pod 이름 `mysql-0` 유지
- 기존 PVC 재연결
- 애플리케이션 정상 동작

구조:

```text
mysql-0 삭제
→ StatefulSet이 mysql-0 재생성
→ 기존 PVC 재연결
→ 기존 EBS 데이터 유지
```

Pod는 삭제·재생성되었지만 실제 데이터는 PVC, PV, EBS에 남아 있음을 검증했다.

---

### 3.23 NetworkPolicy 미적용 상태 확인

NetworkPolicy 적용 전 상태를 확인했다.

```bash
kubectl get networkpolicy \
  -n petclinic
```

결과:

```text
No resources found in petclinic namespace.
```

기본 상태에서는 Namespace 내부 Pod 간 통신이 별도 정책 없이 허용되는 상태였다.

---

### 3.24 Amazon VPC CNI NetworkPolicy Agent 확인

Amazon VPC CNI가 실행 중인지 확인했다.

```bash
kubectl get daemonset \
  -n kube-system
```

확인 결과:

```text
aws-node 3/3 Ready
```

각 `aws-node` Pod의 Container를 확인했다.

```bash
kubectl -n kube-system get pods \
  -l k8s-app=aws-node \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.spec.containers[*].name}{"\n"}{end}'
```

결과:

```text
aws-node-gxcct  aws-node aws-eks-nodeagent
aws-node-h5dvv  aws-node aws-eks-nodeagent
aws-node-td6sl  aws-node aws-eks-nodeagent
```

각 Worker Node에서 `aws-node`와 `aws-eks-nodeagent`가 함께 실행되고 있어 VPC CNI NetworkPolicy 기능이 활성화된 상태임을 확인했다.

---

### 3.25 NetworkPolicy용 Pod Label 확인

NetworkPolicy의 `podSelector`가 실제 Pod Label과 일치하는지 확인했다.

```bash
kubectl get pods -n petclinic \
  --show-labels
```

확인된 주요 Label:

```text
Nginx:
app.kubernetes.io/name=nginx

PetClinic:
app.kubernetes.io/name=petclinic

MySQL:
app.kubernetes.io/name=mysql
```

NetworkPolicy Selector를 위 Label 기준으로 작성했다.

---

### 3.26 Default Deny 정책 작성

파일:

```text
manifests/networkpolicy/01-default-deny.yaml
```

주요 설정:

```yaml
spec:
  podSelector: {}

  policyTypes:
    - Ingress
    - Egress
```

`petclinic` Namespace의 모든 Pod를 대상으로, 별도 허용 정책이 없는 Ingress와 Egress 트래픽을 기본 차단하도록 구성했다.

Default Deny 정책만 단독 적용하면 DNS와 정상 계층 통신도 차단되므로, 모든 허용 정책을 작성한 뒤 한 번에 적용했다.

---

### 3.27 DNS Egress 허용 정책 작성

파일:

```text
manifests/networkpolicy/02-allow-dns.yaml
```

주요 설정:

```yaml
spec:
  podSelector: {}

  policyTypes:
    - Egress
```

허용 대상:

```text
kube-system Namespace
UDP 53
TCP 53
```

Nginx, PetClinic, MySQL이 다음 Kubernetes Service DNS 이름을 해석할 수 있도록 CoreDNS 통신을 허용했다.

```text
nginx-service
was-service
mysql-service
*.svc.cluster.local
```

---

### 3.28 Nginx에서 PetClinic으로의 통신 허용

파일:

```text
manifests/networkpolicy/03-allow-nginx-to-petclinic.yaml
```

한 파일 안에 두 개의 NetworkPolicy를 작성했다.

```text
Nginx Egress → PetClinic TCP 8080
PetClinic Ingress ← Nginx TCP 8080
```

Nginx Pod의 Egress:

```yaml
podSelector:
  matchLabels:
    app.kubernetes.io/name: nginx
```

PetClinic Pod의 Ingress:

```yaml
podSelector:
  matchLabels:
    app.kubernetes.io/name: petclinic
```

허용 포트:

```text
TCP 8080
```

---

### 3.29 PetClinic에서 MySQL로의 통신 허용

파일:

```text
manifests/networkpolicy/04-allow-petclinic-to-mysql.yaml
```

한 파일 안에 두 개의 NetworkPolicy를 작성했다.

```text
PetClinic Egress → MySQL TCP 3306
MySQL Ingress ← PetClinic TCP 3306
```

허용 포트:

```text
TCP 3306
```

Nginx Pod와 Label이 없는 임시 Pod는 MySQL에 직접 접근할 수 없도록 구성했다.

---

### 3.30 ALB에서 Nginx로의 통신 허용

파일:

```text
manifests/networkpolicy/05-allow-alb-to-nginx.yaml
```

ALB는 Kubernetes Pod가 아니므로 `podSelector` 대신 VPC CIDR 기반 `ipBlock`을 사용했다.

```yaml
ingress:
  - from:
      - ipBlock:
          cidr: 10.0.0.0/16

    ports:
      - protocol: TCP
        port: 80
```

최종 허용 흐름:

```text
ALB
→ Nginx TCP 80
→ PetClinic TCP 8080
→ MySQL TCP 3306
```

---

### 3.31 NetworkPolicy 파일 전송 및 적용

MacBook에서 NetworkPolicy 파일을 EKS Admin EC2로 전송했다.

```bash
scp manifests/networkpolicy/*.yaml \
  eks-admin:/home/ec2-user/petclinic-eks-3tier/manifests/networkpolicy/
```

EKS Admin EC2에서 적용했다.

```bash
cd ~/petclinic-eks-3tier

kubectl apply \
  -f manifests/networkpolicy/
```

적용 결과 확인:

```bash
kubectl get networkpolicy \
  -n petclinic
```

생성된 정책:

```text
allow-alb-ingress-to-nginx
allow-dns
allow-mysql-ingress-from-petclinic
allow-nginx-egress-to-petclinic
allow-petclinic-egress-to-mysql
allow-petclinic-ingress-from-nginx
default-deny
```

총 7개의 NetworkPolicy가 생성되었다.

---

### 3.32 외부 정상 경로 검증

NetworkPolicy 적용 후 외부 서비스가 정상 동작하는지 확인했다.

```bash
curl -I \
  https://www.godgpt.cloud
```

결과:

```text
HTTP/2 200
content-type: text/html;charset=UTF-8
server: nginx/1.29.8
```

최종 정상 경로가 유지됨을 확인했다.

```text
Client
→ ALB
→ Nginx
→ PetClinic
→ MySQL
```

---

### 3.33 Nginx에서 PetClinic으로의 허용 경로 검증

Nginx Pod 이름을 변수에 저장했다.

```bash
NGINX_POD=$(kubectl get pod -n petclinic \
  -l app.kubernetes.io/name=nginx \
  -o jsonpath='{.items[0].metadata.name}')
```

Nginx Pod에서 PetClinic Actuator Health Endpoint를 호출했다.

```bash
kubectl exec -n petclinic "$NGINX_POD" -- \
  wget -qO- \
  http://was-service:8080/actuator/health
```

결과:

```json
{"groups":["liveness","readiness"],"status":"UP"}
```

Nginx에서 PetClinic으로의 TCP 8080 통신이 정상 허용됨을 확인했다.

---

### 3.34 Nginx에서 MySQL로의 직접 접근 차단 검증

Nginx Pod에서 MySQL Service의 3306 포트에 직접 접근했다.

```bash
kubectl exec -n petclinic "$NGINX_POD" -- \
  sh -c \
  'nc -z -w 5 mysql-service 3306 && echo "CONNECTED - 문제" || echo "BLOCKED - 정상"'
```

결과:

```text
BLOCKED - 정상
```

Web Tier가 Data Tier에 직접 접근할 수 없도록 차단됨을 확인했다.

---

### 3.35 Label 없는 임시 Pod의 MySQL 접근 차단 검증

Label 없는 BusyBox Pod를 생성해 MySQL 접근을 시도했다.

```bash
kubectl run intruder \
  -n petclinic \
  --rm -it \
  --restart=Never \
  --image=busybox:1.36 \
  -- sh -c \
  'nc -z -w 5 mysql-service 3306 && echo "CONNECTED - 문제" || echo "BLOCKED - 정상"'
```

결과:

```text
BLOCKED - 정상
```

테스트 종료 후 `intruder` Pod는 자동 삭제되었다.

Default Deny 정책과 MySQL Ingress 정책이 의도대로 동작함을 확인했다.

---

## 4. 트러블슈팅

### 4.1 kubectl top 명령 실패

#### 문제

다음 명령이 정상 동작하지 않았다.

```bash
kubectl top nodes
kubectl top pods -n petclinic
```

#### 원인

`kube-system` Namespace에 Metrics Server가 설치되어 있지 않았다.

확인 명령:

```bash
kubectl get deployment metrics-server \
  -n kube-system
```

결과:

```text
NotFound
```

#### 해결

Metrics Server를 설치했다.

#### 검증

```bash
kubectl top nodes
kubectl top pods -n petclinic
```

Node와 Pod의 CPU 및 Memory 사용량이 정상적으로 출력되었다.

---

### 4.2 HPA가 3개 이후 확장되지 않음

#### 문제

부하 테스트 중 PetClinic Pod가 2개에서 3개로 증가했지만 더 이상 늘어나지 않았다.

#### 원인

새 Pod가 추가되면서 요청이 3개 Pod로 분산되었고, 평균 CPU 사용률이 목표치인 60% 이하로 내려갔다.

HPA는 `maxReplicas`까지 무조건 확장하지 않고 목표 사용률을 만족하는 Replica 수를 계산한다.

#### 해결

부하 발생량을 늘렸다.

#### 검증

HPA가 PetClinic Pod를 최대 6개까지 확장했다.

```text
2 → 3 → 6
```

---

### 4.3 메모리 기반 HPA 실습의 불확실성

#### 문제

CPU와 Memory 기준을 함께 사용하면 Scale-in 관찰이 느리거나 결과가 직관적이지 않을 수 있었다.

#### 원인

Spring PetClinic은 JVM 기반 애플리케이션이며, JVM이 확보한 Heap Memory는 부하 종료 후에도 운영체제에 즉시 반환되지 않을 수 있다.

HPA는 여러 Metric 중 가장 많은 Replica를 요구하는 Metric을 따른다.

#### 해결

실습에서는 Memory Metric을 주석 처리하고 CPU 60% 기준만 사용했다.

#### 검증

CPU 부하 증가와 감소에 따라 HPA Scale-out과 Scale-in 흐름을 관찰할 수 있었다.

---

### 4.4 ECR 로그인 Signature Expired

#### 문제

Docker Host 2에서 ECR 로그인 중 다음 오류가 발생했다.

```text
InvalidSignatureException
Signature expired
password is empty
```

#### 원인

Docker Host 2의 시스템 시간이 실제 AWS 기준 시간보다 하루 가까이 뒤처져 있었다.

#### 해결

`chronyd`를 활성화하고 시스템 시간을 즉시 교정했다.

```bash
sudo timedatectl set-ntp true
sudo systemctl enable --now chronyd
sudo systemctl restart chronyd
sudo chronyc makestep
```

#### 검증

시간 동기화 후 ECR 로그인과 `v3.0` 이미지 Push가 정상 완료되었다.

---

### 4.5 동일 이미지에 새 태그만 사용한 Rolling Update

#### 문제

Rolling Update 실습을 위해 실제 기능이 변경된 새 이미지를 다시 빌드할지 결정해야 했다.

#### 판단

이번 실습 목표는 애플리케이션 기능 변경이 아니라 Kubernetes Deployment의 Rolling Update와 Rollback 메커니즘을 관찰하는 것이었다.

#### 해결

기존 `v2.0` 이미지에 `v3.0` 태그를 추가하고 ECR에 Push했다.

```text
v2.0과 v3.0
→ 동일 Image ID
→ 다른 Image Tag
```

Deployment의 Pod Template 이미지 문자열이 변경되면서 새 ReplicaSet과 Rolling Update가 생성되었다.

#### 검증

```text
v2.0 → v3.0 Rolling Update
v3.0 → v2.0 Rollback
```

을 확인했다.

---

### 4.6 NetworkPolicy를 Ingress만 작성할 뻔함

#### 문제

초기 정책은 목적지 Pod의 Ingress만 허용하는 형태로 작성했다.

예:

```text
Nginx → PetClinic
PetClinic Ingress만 허용
```

#### 원인

Default Deny 정책이 Ingress와 Egress를 모두 차단한다는 점을 경로 전체에 반영하지 못했다.

#### 해결

각 통신 경로에서 출발지 Egress와 목적지 Ingress를 모두 작성했다.

```text
Nginx Egress + PetClinic Ingress
PetClinic Egress + MySQL Ingress
```

허용된 TCP 연결의 응답 패킷을 위해 반대 방향의 별도 업무 요청 정책을 추가하지는 않았다.

#### 검증

정상 경로는 통신에 성공하고 계층 건너뛰기 경로는 차단되었다.

---

### 4.7 Default Deny 적용 시 DNS 차단 위험

#### 문제

Default Deny 정책만 먼저 적용하면 `was-service`, `mysql-service` 같은 Kubernetes Service 이름 해석이 실패할 수 있었다.

#### 원인

DNS 질의 역시 Pod의 Egress 트래픽이므로 Default Deny의 영향을 받는다.

#### 해결

모든 Pod에서 `kube-system` Namespace의 UDP/TCP 53 포트로 나가는 DNS 질의를 허용했다.

#### 검증

NetworkPolicy 적용 후에도 Nginx에서 `was-service` DNS를 사용해 PetClinic Health Endpoint에 정상 접근했다.

---

### 4.8 ALB는 Pod Selector로 선택할 수 없음

#### 문제

ALB에서 Nginx로 들어오는 통신을 `podSelector`로 표현할 수 없었다.

#### 원인

ALB는 Kubernetes Pod가 아니라 AWS VPC 내부의 Load Balancer ENI를 통해 트래픽을 전달한다.

#### 해결

프로젝트 VPC CIDR을 `ipBlock`으로 허용했다.

```yaml
ipBlock:
  cidr: 10.0.0.0/16
```

#### 검증

NetworkPolicy 적용 후에도 다음 명령에서 HTTP 200을 확인했다.

```bash
curl -I https://www.godgpt.cloud
```

---

## 5. 오늘 이해한 핵심 개념

### 5.1 Metrics Server

Metrics Server는 Kubernetes Node와 Pod의 CPU 및 Memory 사용량을 수집해 Resource Metrics API로 제공한다.

```text
kubelet
→ Metrics Server
→ Metrics API
→ kubectl top / HPA
```

`kubectl top`과 Resource Metric 기반 HPA가 동작하려면 Metrics Server가 필요하다.

---

### 5.2 HPA

HorizontalPodAutoscaler는 Deployment 또는 StatefulSet의 Replica 수를 Metric에 따라 조절한다.

```text
CPU 상승
→ Desired Replicas 계산
→ Deployment Replica 증가
```

HPA는 Pod 수를 조절하며 Worker Node 수를 직접 늘리지는 않는다.

---

### 5.3 CPU Utilization 기준

CPU 기반 HPA의 사용률은 Container의 CPU Request를 기준으로 계산한다.

```text
현재 CPU 사용량
÷ CPU Request
× 100
```

따라서 `resources.requests.cpu`가 없으면 CPU Utilization 기준 HPA 계산이 정상적으로 이루어지지 않을 수 있다.

---

### 5.4 HPA는 최대 Replica까지 무조건 확장하지 않음

HPA는 `maxReplicas`까지 무조건 늘리지 않는다.

현재 평균 사용률과 목표 사용률을 비교해 필요한 Replica 수를 계산한다.

```text
현재 평균 CPU가 목표 이하
→ 추가 Scale-out 없음
```

---

### 5.5 Scale-out과 Scale-in 안정화

`behavior` 설정으로 HPA의 확장과 축소 속도를 조절할 수 있다.

```yaml
scaleUp:
  stabilizationWindowSeconds: 30

scaleDown:
  stabilizationWindowSeconds: 60
```

Scale-in을 너무 빠르게 하면 부하 변동에 따라 Pod 수가 반복적으로 늘고 줄어드는 Flapping이 발생할 수 있다.

---

### 5.6 Rolling Update

Deployment의 Pod Template이 변경되면 새 ReplicaSet이 생성된다.

```text
기존 ReplicaSet
→ 새 ReplicaSet 생성
→ 새 Pod Ready
→ 기존 Pod 종료
```

Readiness Probe가 정상이어야 새 Pod가 트래픽을 받을 준비가 된 뒤 기존 Pod를 안전하게 종료할 수 있다.

---

### 5.7 Rollback

Deployment는 Revision History를 사용해 이전 Pod Template으로 되돌릴 수 있다.

```bash
kubectl rollout undo deployment/petclinic \
  -n petclinic
```

Rollback은 새 배포에 문제가 있을 때 빠르게 이전 버전으로 복구하는 수단이다.

---

### 5.8 Self Healing

Deployment와 StatefulSet Controller는 원하는 상태와 실제 상태를 지속적으로 비교한다.

```text
Desired Replicas
≠
Current Replicas

→ 새 Pod 생성
```

Pod를 직접 삭제해도 Controller가 새 Pod를 생성해 원하는 상태를 복구한다.

---

### 5.9 StatefulSet과 PVC 영속성

StatefulSet Pod는 고정된 이름과 전용 PVC를 사용한다.

```text
mysql-0
→ mysql-data-mysql-0
→ PV
→ EBS
```

Pod가 삭제돼도 기존 PVC와 EBS가 유지되므로 데이터가 보존된다.

---

### 5.10 NetworkPolicy

NetworkPolicy는 Pod Label과 Port를 기준으로 Pod 간 통신을 제어한다.

AWS Security Group이 인스턴스 또는 ENI 수준의 방화벽 역할을 한다면, NetworkPolicy는 Kubernetes Pod 수준에서 통신을 제어한다.

```text
Security Group
→ AWS 인프라 계층

NetworkPolicy
→ Kubernetes Pod 계층
```

두 기능은 상호 대체가 아니라 Defense in Depth를 구성한다.

---

### 5.11 Ingress와 Egress

NetworkPolicy에서 Ingress와 Egress는 정책이 적용되는 Pod를 기준으로 판단한다.

```text
Ingress
→ Pod로 들어오는 트래픽

Egress
→ Pod에서 나가는 트래픽
```

예:

```text
Nginx → PetClinic

Nginx 입장: Egress
PetClinic 입장: Ingress
```

Default Deny가 Ingress와 Egress를 모두 차단할 경우 정상 경로의 양쪽 정책을 모두 고려해야 한다.

---

### 5.12 Default Deny와 Allow List

Default Deny는 기본적으로 모든 통신을 차단하고 필요한 통신만 명시적으로 허용하는 방식이다.

```text
기본 차단
+
필요 경로만 허용
=
최소 권한 네트워크
```

이번 프로젝트에서는 다음 경로만 허용했다.

```text
ALB → Nginx TCP 80
Nginx → PetClinic TCP 8080
PetClinic → MySQL TCP 3306
Pod → CoreDNS TCP/UDP 53
```

---

### 5.13 NetworkPolicy와 연결 응답

통신 경로를 허용할 때 출발지 Egress와 목적지 Ingress를 고려한다.

다만 허용된 TCP 연결의 응답 트래픽은 연결 상태에 따라 처리되므로, 애플리케이션 요청과 반대 방향의 별도 신규 연결 정책을 응답 패킷만을 위해 작성하지 않는다.

---

### 5.14 Amazon VPC CNI NetworkPolicy Agent

Amazon VPC CNI에서는 각 `aws-node` Pod의 `aws-eks-nodeagent` Container가 NetworkPolicy 시행에 관여한다.

```text
aws-node
aws-eks-nodeagent
```

각 Worker Node에서 두 Container가 함께 Running 상태여야 NetworkPolicy 기능을 사용할 준비가 된 것으로 볼 수 있다.

---

## 6. 산출물

### Kubernetes Add-on

```text
Metrics Server
Amazon VPC CNI NetworkPolicy Agent
```

### HPA

```text
HorizontalPodAutoscaler:
petclinic

Minimum Replicas:
2

Maximum Replicas:
6

Metric:
CPU 60%
```

### 컨테이너 이미지

```text
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0
```

### NetworkPolicy

```text
default-deny
allow-dns
allow-alb-ingress-to-nginx
allow-nginx-egress-to-petclinic
allow-petclinic-ingress-from-nginx
allow-petclinic-egress-to-mysql
allow-mysql-ingress-from-petclinic
```

### 프로젝트 파일

```text
manifests/petclinic/hpa.yaml

manifests/networkpolicy/
├── 01-default-deny.yaml
├── 02-allow-dns.yaml
├── 03-allow-nginx-to-petclinic.yaml
├── 04-allow-petclinic-to-mysql.yaml
└── 05-allow-alb-to-nginx.yaml

diary/day04.md
```

### 캡처 대상

```text
day4-01-worker-nodes-status.png
day4-02-pods-node-placement.png
day4-03-service-ingress-pvc-status.png
day4-05-node-resource-usage.png
day4-06-pod-resource-usage.png
day4-07-petclinic-cpu-requests-check.png
day4-08-hpa-created.png
day4-09-hpa-detail.png
day4-10-hpa-before-load-2pods.png
day4-11-hpa-scale-out-3pods.png
day4-12-hpa-scale-out-6pods.png
day4-13-hpa-scale-in-2pods.png
day4-14-petclinic-v3-tag-push.png
day4-15-rolling-update-in-progress.png
day4-16-rolling-update-complete.png
day4-17-rolling-update-status.png
day4-18-rolling-rollback-progress.png
day4-19-rolling-rollback-complete.png
day4-20-mysql-delete.png
day4-21-mysql-containercreating.png
day4-22-mysql-recovered.png
day4-23-mysql-data-persistence.png
day4-24-networkpolicy-applied.png
day4-25-networkpolicy-external-access.png
day4-26-nginx-to-petclinic-allowed.png
day4-27-nginx-to-mysql-blocked.png
day4-28-intruder-to-mysql-blocked.png
```

---

## 7. 진행 상태

### 완료

- Worker Node 상태 확인
- Pod와 Node 배치 상태 확인
- Service, Ingress, PVC 상태 확인
- Metrics Server 설치
- `kubectl top nodes` 검증
- `kubectl top pods` 검증
- PetClinic CPU Request 확인
- CPU 기반 HPA 작성
- 최소 Replica 2 설정
- 최대 Replica 6 설정
- HPA Scale-out 검증
- HPA 최대 6개 확장 검증
- HPA Scale-in 검증
- PetClinic `v3.0` 이미지 태그 생성
- ECR `v3.0` Push
- Rolling Update 검증
- Rollback 검증
- Deployment Self Healing 검증
- MySQL StatefulSet Pod 재생성 검증
- PVC와 EBS 데이터 영속성 검증
- Amazon VPC CNI NetworkPolicy Agent 확인
- Pod Label 확인
- Default Deny 정책 적용
- DNS Egress 허용
- ALB → Nginx 허용
- Nginx → PetClinic 허용
- PetClinic → MySQL 허용
- 외부 HTTPS 200 검증
- Nginx → PetClinic 허용 경로 검증
- Nginx → MySQL 차단 검증
- Label 없는 Pod → MySQL 차단 검증
- Day 4 캡처 자료 정리

### 미완료

- Day 4 Git Commit 및 Push
- Day 4 Pull Request 생성 및 Merge
- 모니터링 구성
- 알림 구성
- 로그 수집 구성
- 프로젝트 최종 문서 정리
- 비용 최적화와 리소스 정리 계획 수립

### 다음 작업

- Day 4 변경 사항 Git Commit 및 Push
- Pull Request 생성 및 Merge
- Prometheus 또는 CloudWatch 기반 Metric 수집 구성
- Grafana Dashboard 구성
- 로그 수집 구조 검토
- Alert Rule 구성
- 최종 아키텍처와 운영 검증 결과 문서화
- 프로젝트 종료 후 AWS 비용 발생 리소스 정리

---

## 8. 회고

오늘은 Day 3에서 완성한 EKS 기반 Spring PetClinic 3-Tier 환경을 대상으로 운영, 자동 복구, 배포, 보안 기능을 검증했다.

Metrics Server를 설치해 Node와 Pod의 CPU 및 Memory 사용량을 확인했고, PetClinic Deployment에 CPU 60% 기준 HPA를 적용했다.

초기 부하에서는 PetClinic Pod가 3개에서 더 이상 증가하지 않았다. 이는 HPA가 최대 Replica까지 무조건 확장하는 것이 아니라, 새 Pod가 추가된 뒤 평균 CPU 사용률이 목표치에 도달하면 확장을 멈추기 때문이었다.

부하를 강화한 뒤 PetClinic Pod가 2개에서 3개, 최종적으로 6개까지 자동 확장되는 것을 확인했다. 부하를 종료한 뒤에는 Scale-down 정책에 따라 최소 Replica인 2개로 돌아오는 흐름을 관찰했다.

Rolling Update 실습에서는 기존 `v2.0` 이미지에 `v3.0` 태그를 추가했다. 실제 이미지 내용은 동일했지만 Deployment의 Pod Template 이미지 문자열이 변경되면서 새 ReplicaSet이 생성되고 신규 Pod가 Ready 상태가 된 뒤 기존 Pod가 순차 종료되는 과정을 확인했다.

이후 `kubectl rollout undo`로 이전 Revision으로 복귀하면서 Kubernetes Deployment의 Rollback 동작도 검증했다.

Deployment Pod를 직접 삭제했을 때 Controller가 원하는 Replica 수를 유지하기 위해 새 Pod를 자동 생성하는 Self Healing을 확인했다.

MySQL `mysql-0` Pod를 삭제했을 때도 StatefulSet이 동일한 이름으로 Pod를 재생성했다. 새 Pod가 기존 PVC와 EBS를 다시 사용하면서 기존 Owner 데이터가 유지되는 것을 확인해 Pod 수명과 데이터 수명이 분리되어 있음을 이해했다.

NetworkPolicy에서는 먼저 Namespace 전체에 Default Deny를 적용하고, DNS와 3-Tier 정상 경로만 Allow List 방식으로 허용했다.

```text
ALB → Nginx → PetClinic → MySQL
```

정상 경로는 그대로 작동했고, 다음 비정상 경로는 차단되었다.

```text
Nginx → MySQL
Label 없는 임시 Pod → MySQL
```

또한 NetworkPolicy를 작성할 때 목적지 Pod의 Ingress만 고려해서는 부족하고, Default Deny가 Egress도 차단하는 경우 출발지 Egress와 목적지 Ingress를 함께 설계해야 함을 이해했다.

Day 4를 통해 단순히 Kubernetes 리소스를 배포하는 수준을 넘어, Metric 기반 자동 확장, Rolling Update, Rollback, Self Healing, Stateful Storage Recovery, Pod 간 최소 권한 네트워크 정책을 실제로 검증했다.

Day 3이 EKS 3-Tier 환경을 구축하는 날이었다면, Day 4는 그 환경이 부하와 장애, 배포 변경, 네트워크 제한 상황에서도 의도대로 동작하는지 확인한 운영 검증의 날이었다.
