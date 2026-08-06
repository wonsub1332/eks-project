# 07. Kubernetes StatefulSet와 MySQL 운영

## 고정된 Pod 정체성, Headless Service, EBS PVC, 데이터 영속성 및 장애 복구

이 문서는 PetClinic EKS 3-Tier 프로젝트의 Data Tier에서 사용한 **MySQL StatefulSet**을 중심으로 Kubernetes Stateful Workload의 구조와 운영 원리를 정리한 문서다.

이번 프로젝트에서 실제로 검증한 핵심 흐름은 다음과 같다.

```text
MySQL StatefulSet
        │
        ├── Pod: mysql-0
        ├── Headless Service: mysql-service
        ├── PVC: mysql-data-mysql-0
        ├── StorageClass: gp3
        └── Amazon EBS gp3 10Gi
```

Pod 삭제 실습에서는 다음 결과를 확인했다.

```text
mysql-0 삭제

↓

StatefulSet Controller가
mysql-0 재생성

↓

기존 PVC
mysql-data-mysql-0 재연결

↓

기존 EBS 데이터 유지

↓

PetClinic Owner 데이터 유지
```

이 실습은 다음 사실을 보여준다.

> Pod의 수명과 데이터의 수명은 서로 다르다.

---

# 0. 문서 작성 기준

## 0.1 실제 프로젝트 기록을 우선한다

이 문서는 다음 실제 작업 기록을 우선 기준으로 사용한다.

```text
day3.md
day04.md
README.md
02_STORAGE.md
```

실제 프로젝트 기준값은 다음과 같다.

| 항목 | 실제 프로젝트 기준 |
|---|---|
| Namespace | `petclinic` |
| Workload | MySQL StatefulSet |
| StatefulSet 이름 | `mysql` |
| Pod 이름 | `mysql-0` |
| Service 이름 | `mysql-service` |
| Service 유형 | Headless Service |
| Container Image | `mysql:8.0` |
| Replica | 1 |
| Container Port | 3306 |
| Mount Path | `/var/lib/mysql` |
| StorageClass | `gp3` |
| PVC | `mysql-data-mysql-0` |
| Storage | EBS gp3 10Gi |
| Access Mode | `ReadWriteOnce` |
| Database | `petclinic` |

## 0.2 참고 매니페스트와 실제 프로젝트 값은 다르다

프로젝트에 포함된 참고 매니페스트에는 다음과 같은 별도 예시가 존재한다.

```text
Service
mysql

PVC
data-mysql-0

StorageClass
ebs-gp3

Storage
20Gi

Image
mysql:8.4
```

이 값은 실제 Day 3, Day 4 실습 기록과 다르다.

따라서 이 문서에서는 다음 원칙을 사용한다.

```text
실제 실습 설명
→ day3.md, day04.md, README.md 기준

참고 설계 설명
→ 별도 예시로 명시

두 값을
하나의 실제 구성처럼 섞지 않음
```

## 0.3 02_STORAGE.md와의 역할 분리

`02_STORAGE.md`는 다음 항목을 중심으로 다룬다.

- PV
- PVC
- StorageClass
- EBS CSI Driver
- 동적 프로비저닝
- EBS Availability Zone
- Reclaim Policy

이번 `07_STATEFULSET.md`는 다음 항목에 집중한다.

- StatefulSet이 필요한 이유
- 안정적인 Pod 이름
- 순번과 생성 순서
- Headless Service와 고정 DNS
- Pod별 Storage Identity
- StatefulSet Update Strategy
- MySQL 운영
- Scaling과 복제의 차이
- Self Healing과 데이터 복구
- Stateful Workload 장애 분석

스토리지 세부 구현은 필요한 범위에서만 다시 연결한다.

---

# Part 1. Stateful Workload 이해

# 1. 상태란 무엇인가

애플리케이션의 상태는 프로세스가 재시작된 뒤에도 유지되어야 하는 정보다.

MySQL의 상태에는 다음이 포함된다.

```text
Database Schema
Table
Row
Index
Transaction Log
InnoDB System File
User Account
Privilege
Metadata
```

PetClinic에서 Owner를 등록하면 데이터는 MySQL에 저장된다.

```text
Owner 추가

↓

PetClinic

↓

MySQL INSERT

↓

/var/lib/mysql

↓

EBS Volume
```

MySQL Pod가 사라져도 이 데이터는 유지되어야 한다.

---

# 2. Stateless Workload란 무엇인가

Stateless Workload는 개별 Pod가 고유한 데이터를 소유하지 않아도 되는 애플리케이션이다.

이번 프로젝트의 예:

```text
Nginx
Spring PetClinic
```

이 Pod들은 교체 가능한 인스턴스로 운영할 수 있다.

```text
petclinic-a 삭제

↓

petclinic-b 생성

↓

Service가 새 Pod로 요청 전달
```

중요한 상태는 외부 MySQL에 저장된다.

---

# 3. Stateful Workload란 무엇인가

Stateful Workload는 각 인스턴스의 정체성이나 저장 데이터가 중요하다.

대표 예:

- Database
- Message Broker
- Distributed Key-Value Store
- Clustered Search Engine
- Stateful Middleware

MySQL은 다음 조건을 요구한다.

```text
고정된 데이터 디렉터리
안정적인 저장소 연결
예측 가능한 정체성
안전한 시작과 종료
```

---

# 4. Deployment만으로 MySQL을 운영하기 어려운 이유

Deployment는 Pod를 대체 가능한 Replica로 관리하는 데 적합하다.

Pod 이름 예:

```text
petclinic-7ddf979b59-xdc8g
petclinic-7ddf979b59-8s52v
```

Deployment Pod에는 다음 특성이 있다.

```text
Pod 이름에 임의 Hash 포함
Replica 간 순번 의미 없음
Pod별 고정 Storage Identity 자동 제공 안 함
생성 및 종료 순서가 핵심 보장 사항이 아님
```

MySQL과 같은 데이터베이스는 인스턴스별 저장소 연결이 중요하므로 StatefulSet이 더 적합하다.

---

# 5. StatefulSet이 제공하는 핵심 보장

StatefulSet은 다음 세 가지 안정성을 제공한다.

```text
Stable Network Identity
Stable Storage Identity
Ordered Lifecycle
```

한국어로 정리하면 다음과 같다.

| 보장 | 의미 |
|---|---|
| 안정적인 이름 | `mysql-0` 같은 이름 유지 |
| 안정적인 DNS | Pod 재생성 후에도 동일한 DNS 사용 |
| 안정적인 Storage | 같은 순번의 Pod가 같은 PVC 재사용 |
| 순서가 있는 생성 | 기본 정책에서 낮은 순번부터 생성 |
| 순서가 있는 종료 | 기본 정책에서 높은 순번부터 종료 |
| 순서가 있는 업데이트 | 기본 RollingUpdate에서 높은 순번부터 교체 |

---

# 6. StatefulSet 구조

이번 프로젝트의 구조는 다음과 같다.

```text
StatefulSet/mysql
        │
        ├── Pod/mysql-0
        │       │
        │       └── /var/lib/mysql
        │
        ├── Service/mysql-service
        │       └── clusterIP: None
        │
        └── PVC/mysql-data-mysql-0
                │
                └── PV
                        │
                        └── EBS gp3 10Gi
```

각 리소스는 서로 다른 역할을 담당한다.

---

# 7. StatefulSet Controller

StatefulSet Controller는 원하는 상태와 실제 상태를 반복적으로 비교한다.

```text
Desired State

mysql-0
Running

↓

Current State

mysql-0
없음

↓

StatefulSet Controller

↓

mysql-0 생성

↓

기존 PVC 연결

↓

Desired State 복구
```

Pod 삭제 실습에서 이 Reconciliation 동작을 직접 확인했다.

---

# Part 2. 안정적인 Pod 정체성

# 8. Ordinal이란 무엇인가

StatefulSet Pod 이름에는 순번이 붙는다.

```text
<StatefulSet 이름>-<Ordinal>
```

예:

```text
mysql-0
mysql-1
mysql-2
```

이번 프로젝트는 Replica가 1개이므로 다음 Pod만 존재한다.

```text
mysql-0
```

---

# 9. Pod 이름이 유지된다는 의미

기존 `mysql-0` Pod 객체가 삭제되면 Kubernetes가 같은 객체를 되살리는 것은 아니다.

실제로는 새로운 Pod 객체가 생성된다.

```text
기존 mysql-0
UID A

↓

삭제

↓

새 mysql-0
UID B
```

이름은 같지만 UID와 Pod IP는 달라질 수 있다.

유지되는 것은 다음 정체성이다.

```text
Pod Name
Ordinal
DNS Name
PVC 연결 규칙
```

---

# 10. Pod IP는 고정되지 않는다

StatefulSet을 사용한다고 Pod IP가 영구적으로 고정되는 것은 아니다.

```text
기존 mysql-0
Pod IP A

↓

Pod 재생성

↓

새 mysql-0
Pod IP B
```

애플리케이션은 Pod IP를 직접 설정 파일에 박아 넣으면 안 된다.

대신 DNS를 사용한다.

---

# 11. 안정적인 DNS가 필요한 이유

MySQL Pod의 IP가 바뀌어도 PetClinic은 동일한 이름으로 접속할 수 있어야 한다.

이번 프로젝트의 Pod FQDN 예:

```text
mysql-0.mysql-service.petclinic.svc.cluster.local
```

구성:

```text
mysql-0
.
mysql-service
.
petclinic
.
svc.cluster.local
```

---

# 12. DNS 구성 요소

| 부분 | 의미 |
|---|---|
| `mysql-0` | StatefulSet Pod 이름 |
| `mysql-service` | Headless Service 이름 |
| `petclinic` | Namespace |
| `svc.cluster.local` | Cluster Service DNS Domain |

Pod가 재생성되어 IP가 달라져도 이 이름은 동일한 Pod 정체성을 가리킨다.

---

# 13. Short Name과 FQDN

같은 Namespace에서 Service에 접근할 때는 다음처럼 Short Name을 사용할 수 있다.

```text
mysql-service
```

Pod 단위의 안정적 DNS가 필요하다면 FQDN을 사용할 수 있다.

```text
mysql-0.mysql-service.petclinic.svc.cluster.local
```

Replica 1개인 단순 프로젝트에서는 Service 이름만으로도 연결할 수 있다.

Stateful Cluster 구성에서는 Pod별 DNS가 더 중요해진다.

---

# Part 3. Headless Service

# 14. Headless Service란 무엇인가

일반 Service는 ClusterIP를 제공한다.

```text
Client

↓

ClusterIP

↓

Backend Pod
```

Headless Service는 다음 설정을 사용한다.

```yaml
spec:
  clusterIP: None
```

Headless Service는 하나의 가상 ClusterIP로 트래픽을 프록시하는 대신 Backend Pod의 DNS 레코드와 직접 연결되는 구조를 제공한다.

---

# 15. 이번 프로젝트 Headless Service

실제 프로젝트 기록 기준 예시:

```yaml
apiVersion: v1
kind: Service

metadata:
  name: mysql-service
  namespace: petclinic

spec:
  clusterIP: None

  selector:
    app: mysql

  ports:
    - name: mysql
      port: 3306
      targetPort: 3306
```

실제 저장소의 Label과 Port Name은 최종 매니페스트를 기준으로 검수해야 한다.

---

# 16. `serviceName`의 역할

StatefulSet에는 Governing Service 이름을 지정한다.

```yaml
spec:
  serviceName: mysql-service
```

Headless Service 이름과 일치해야 안정적인 Pod DNS 구성에 사용할 수 있다.

```text
StatefulSet
serviceName: mysql-service

↓

Pod
mysql-0

↓

DNS
mysql-0.mysql-service.petclinic.svc.cluster.local
```

---

# 17. Headless Service가 Load Balancing을 하지 않는다는 의미

Headless Service는 일반 ClusterIP Service와 다른 방식으로 Endpoint를 노출한다.

그러나 이것이 Network 기능이 전혀 없다는 뜻은 아니다.

CoreDNS는 Service와 Endpoint 정보를 사용해 DNS 응답을 제공한다.

```text
DNS Query

↓

CoreDNS

↓

EndpointSlice

↓

Pod IP 반환
```

StatefulSet의 핵심은 IP가 아니라 이름과 순번을 안정적으로 사용할 수 있다는 점이다.

---

# 18. Service Selector가 틀리면 발생하는 문제

Headless Service Selector가 Pod Label과 맞지 않으면 Endpoint가 생성되지 않는다.

증상:

```text
mysql-0 Running

하지만

mysql-service DNS 조회 실패
또는 Endpoint 없음
```

확인:

```bash
kubectl get service mysql-service \
  -n petclinic \
  -o yaml
```

```bash
kubectl get pod mysql-0 \
  -n petclinic \
  --show-labels
```

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=mysql-service
```

---

# Part 4. Storage Identity

# 19. StatefulSet과 PVC의 관계

StatefulSet은 `volumeClaimTemplates`를 사용해 Pod별 PVC를 자동 생성할 수 있다.

실제 프로젝트의 개념:

```text
volumeClaimTemplate
mysql-data

+

Pod
mysql-0

↓

PVC
mysql-data-mysql-0
```

이 PVC는 Pod 객체보다 오래 살아남을 수 있다.

---

# 20. PVC 이름 생성 규칙

일반적인 형태:

```text
<volumeClaimTemplate 이름>-<Pod 이름>
```

이번 프로젝트:

```text
mysql-data
+
mysql-0
=
mysql-data-mysql-0
```

Replica가 3개라면 다음과 같이 생성될 수 있다.

```text
mysql-data-mysql-0
mysql-data-mysql-1
mysql-data-mysql-2
```

각 Pod는 서로 다른 PVC를 사용한다.

---

# 21. 실제 프로젝트의 Storage 흐름

```text
StatefulSet/mysql

↓

volumeClaimTemplates

↓

PVC/mysql-data-mysql-0

↓

StorageClass/gp3

↓

Amazon EBS CSI Driver

↓

PV 자동 생성

↓

Amazon EBS gp3 10Gi

↓

mysql-0의 /var/lib/mysql에 Mount
```

스토리지 계층의 세부 내용은 `02_STORAGE.md`에서 다룬다.

---

# 22. `/var/lib/mysql`이 중요한 이유

MySQL 공식 Container는 데이터 파일을 일반적으로 다음 경로에 저장한다.

```text
/var/lib/mysql
```

이 경로가 컨테이너의 일시적인 Writable Layer에만 존재하면 Pod 삭제 시 데이터가 사라진다.

따라서 EBS 기반 Volume을 이 경로에 Mount한다.

```yaml
volumeMounts:
  - name: mysql-data
    mountPath: /var/lib/mysql
```

---

# 23. 컨테이너 파일 시스템과 EBS의 차이

```text
Container Writable Layer
→ Pod와 함께 사라질 수 있음

EBS Volume
→ Pod와 분리된 수명
```

MySQL 데이터 저장 경로를 EBS에 연결하면 다음이 가능하다.

```text
Pod 삭제
→ 새 Pod 생성
→ 기존 EBS 재연결
→ 기존 데이터 사용
```

---

# 24. EBS는 Pod 이름을 아는가

EBS 자체는 Kubernetes의 `mysql-0` 이름을 직접 이해하지 않는다.

연결은 Kubernetes 리소스와 CSI Driver가 관리한다.

```text
mysql-0
→ PVC
→ PV
→ EBS Volume ID
```

StatefulSet Controller는 같은 Ordinal Pod가 같은 PVC를 사용하도록 구성한다.

---

# 25. ReadWriteOnce

실제 PVC는 다음 Access Mode를 사용했다.

```yaml
accessModes:
  - ReadWriteOnce
```

의미:

```text
하나의 Node에서
Read/Write 방식으로 Mount
```

다음 표현과 혼동하면 안 된다.

```text
ReadWriteOnce
≠
Cluster 전체에서 Pod 하나만 존재해야 함
```

핵심 제약은 Volume Attachment와 Node 단위다.

---

# 26. EBS와 Availability Zone

Amazon EBS Volume은 특정 Availability Zone에 속한다.

예:

```text
EBS
ap-northeast-2a

↓

Mount 가능한 Worker Node
ap-northeast-2a
```

MySQL Pod가 재생성될 때 Scheduler는 기존 EBS와 호환되는 Node에 배치해야 한다.

---

# 27. `WaitForFirstConsumer`

실제 StorageClass는 다음 설정을 사용했다.

```yaml
volumeBindingMode: WaitForFirstConsumer
```

초기 생성 흐름:

```text
PVC 생성

↓

Pod Scheduling 조건 확인

↓

Worker Node의 AZ 결정

↓

같은 AZ에 EBS 생성

↓

PV와 PVC Binding
```

Pod 배치 전에 잘못된 AZ에 EBS가 먼저 생성되는 문제를 줄인다.

---

# Part 5. 실제 MySQL StatefulSet 구성

# 28. 실제 구성에서 확인된 값

Day 3 기록 기준:

```text
Image
mysql:8.0

Replica
1

Port
3306

Database
petclinic

Mount Path
/var/lib/mysql

StorageClass
gp3

Storage
10Gi

Access Mode
ReadWriteOnce
```

---

# 29. 실제 구성을 재구성한 StatefulSet 예시

아래 YAML은 작업 일지에 기록된 값을 기준으로 재구성한 설명용 예시다.

실제 저장소의 Label, Probe, SecurityContext, Secret Key는 원본 매니페스트와 대조해야 한다.

```yaml
apiVersion: apps/v1
kind: StatefulSet

metadata:
  name: mysql
  namespace: petclinic

spec:
  serviceName: mysql-service
  replicas: 1

  selector:
    matchLabels:
      app: mysql

  template:
    metadata:
      labels:
        app: mysql
        tier: data

    spec:
      containers:
        - name: mysql
          image: mysql:8.0

          ports:
            - name: mysql
              containerPort: 3306

          env:
            - name: MYSQL_ROOT_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: mysql-secret
                  key: MYSQL_ROOT_PASSWORD

            - name: MYSQL_USER
              valueFrom:
                secretKeyRef:
                  name: mysql-secret
                  key: MYSQL_USER

            - name: MYSQL_PASSWORD
              valueFrom:
                secretKeyRef:
                  name: mysql-secret
                  key: MYSQL_PASSWORD

            - name: MYSQL_DATABASE
              valueFrom:
                configMapKeyRef:
                  name: mysql-config
                  key: MYSQL_DATABASE

          volumeMounts:
            - name: mysql-data
              mountPath: /var/lib/mysql

  volumeClaimTemplates:
    - metadata:
        name: mysql-data

      spec:
        accessModes:
          - ReadWriteOnce

        storageClassName: gp3

        resources:
          requests:
            storage: 10Gi
```

---

# 30. Secret과 ConfigMap 분리

실제 프로젝트에서는 MySQL 관련 설정을 다음처럼 분리했다.

```text
Secret
→ 비밀번호와 계정

ConfigMap
→ 일반 설정
```

Secret Key:

```text
MYSQL_ROOT_PASSWORD
MYSQL_USER
MYSQL_PASSWORD
MYSQL_PASS
```

ConfigMap:

```text
MYSQL_DATABASE=petclinic
```

`MYSQL_PASS`는 PetClinic이 읽는 Key이고, `MYSQL_PASSWORD`는 MySQL Container 초기화에 사용하는 Key다.

같은 비밀번호를 사용하더라도 Key 이름의 역할이 다르다.

---

# 31. 실제 Secret은 Git에 넣지 않는다

프로젝트에서는 다음처럼 예시 파일과 실제 파일을 분리했다.

```text
secret.example.yaml
secret.yaml
```

실제 `secret.yaml`은 `.gitignore`에 포함했다.

공개 문서에서는 실제 비밀번호를 기록하지 않는다.

예:

```yaml
stringData:
  MYSQL_ROOT_PASSWORD: CHANGE_ME
  MYSQL_USER: petclinic
  MYSQL_PASSWORD: CHANGE_ME
  MYSQL_PASS: CHANGE_ME
```

---

# 32. MySQL 초기화 환경 변수

MySQL 공식 Container는 데이터 디렉터리가 비어 있는 최초 기동 시 환경 변수에 따라 초기화를 수행한다.

이번 프로젝트에서 사용한 핵심 값:

```text
MYSQL_DATABASE
MYSQL_USER
MYSQL_PASSWORD
MYSQL_ROOT_PASSWORD
```

중요한 점:

```text
이미 초기화된 EBS가 연결된 경우

↓

환경 변수 변경만으로
기존 Database와 User가
자동 재생성되지 않을 수 있음
```

초기화 환경 변수는 주로 최초 데이터 디렉터리 생성 시점에 영향을 준다.

---

# 33. MySQL 프로세스 확인

실제 작업에서 다음 명령으로 MySQL 응답을 확인했다.

```bash
kubectl exec \
  -n petclinic \
  mysql-0 \
  -- mysqladmin ping \
  -h 127.0.0.1 \
  -uroot \
  -p"${MYSQL_ROOT_PASSWORD}"
```

실제 Terminal에서는 Secret 값을 안전하게 주입하거나 별도 Shell Variable을 사용할 수 있다.

확인 결과의 대표 형태:

```text
mysqld is alive
```

---

# 34. 데이터베이스 확인

Database 목록:

```bash
kubectl exec \
  -n petclinic \
  mysql-0 \
  -- mysql \
  -uroot \
  -p \
  -e "SHOW DATABASES;"
```

PetClinic Database 확인:

```sql
SHOW DATABASES;
USE petclinic;
SHOW TABLES;
```

---

# 35. MySQL Pod와 PetClinic 연결

개념적인 연결 정보:

```text
Host
mysql-service

Port
3306

Database
petclinic

User
petclinic
```

Pod별 FQDN을 사용할 경우:

```text
mysql-0.mysql-service.petclinic.svc.cluster.local
```

애플리케이션이 사용하는 실제 JDBC URL은 ConfigMap과 매니페스트를 기준으로 검수해야 한다.

---

# Part 6. Lifecycle와 순서 보장

# 36. 기본 Pod Management Policy

StatefulSet의 기본적인 Pod Management 방식은 순서가 있는 형태다.

```text
OrderedReady
```

Replica를 3개로 만든다고 가정하면 생성 흐름은 다음과 같다.

```text
mysql-0 생성

↓

mysql-0 Running / Ready

↓

mysql-1 생성

↓

mysql-1 Running / Ready

↓

mysql-2 생성
```

---

# 37. 종료 순서

기본 정책에서 Scale Down 또는 삭제 시 높은 Ordinal부터 종료하는 흐름을 사용한다.

```text
mysql-2 종료

↓

mysql-1 종료

↓

mysql-0 종료
```

이 순서는 Clustered Stateful Application에서 중요할 수 있다.

---

# 38. `podManagementPolicy: Parallel`

독립적인 Stateful Pod를 빠르게 생성하거나 종료해야 하는 경우 다음 정책을 사용할 수 있다.

```yaml
spec:
  podManagementPolicy: Parallel
```

이 정책은 Pod 생성과 종료 순서의 제약을 완화한다.

하지만 다음을 자동으로 해결하지 않는다.

- 데이터 복제
- Primary Election
- MySQL Replication
- Split Brain 방지

이번 프로젝트는 Replica 1개이므로 Parallel 정책이 필요하지 않았다.

---

# 39. Ready 상태와 다음 Pod 생성

OrderedReady 정책에서는 앞선 Pod의 준비 상태가 다음 Pod 생성에 영향을 줄 수 있다.

예:

```text
mysql-0
NotReady

↓

mysql-1
생성 대기 가능
```

이 특성은 순서 보장에는 유리하지만 잘못된 Readiness Probe로 전체 Scale 또는 Update가 막힐 수 있다.

---

# 40. Graceful Termination

Database는 종료 중 다음 작업을 수행할 수 있다.

- 진행 중 Transaction 정리
- Buffer Flush
- Log Flush
- Connection 종료
- Lock 정리

따라서 충분한 종료 유예 시간을 고려해야 한다.

예시:

```yaml
spec:
  terminationGracePeriodSeconds: 60
```

이 값은 참고 매니페스트의 운영 강화 예시에 포함되어 있으며 실제 프로젝트 매니페스트에 적용되었는지는 원본 파일로 검수해야 한다.

---

# 41. 강제 삭제의 위험

다음 명령은 운영 Database Pod에 위험할 수 있다.

```bash
kubectl delete pod mysql-0 \
  -n petclinic \
  --grace-period=0 \
  --force
```

강제 삭제는 API 객체를 즉시 제거할 수 있지만 실제 Node의 Process 종료와 Storage 분리 상태가 완전히 확인되기 전에 같은 정체성의 Pod가 생성되는 위험을 만든다.

Database Pod에는 정상 종료를 우선한다.

---

# Part 7. StatefulSet Update Strategy

# 42. StatefulSet RollingUpdate

StatefulSet은 Pod Template이 변경되면 Pod를 순서대로 재생성할 수 있다.

예:

```yaml
spec:
  updateStrategy:
    type: RollingUpdate
```

기본적인 3 Replica 흐름:

```text
mysql-2 교체

↓

mysql-2 Ready

↓

mysql-1 교체

↓

mysql-1 Ready

↓

mysql-0 교체
```

Deployment Rolling Update와 달리 StatefulSet은 Pod 정체성과 순서를 유지한다.

---

# 43. Deployment RollingUpdate와 차이

| 항목 | Deployment | StatefulSet |
|---|---|---|
| Pod 이름 | 새 이름 생성 | 같은 Ordinal 이름 재생성 |
| ReplicaSet | 사용 | 사용하지 않음 |
| Revision 저장 | ReplicaSet 중심 | ControllerRevision 사용 |
| Storage | Pod별 고정 연결이 기본 아님 | volumeClaimTemplates 지원 |
| 업데이트 순서 | Surge와 Unavailable 기준 | Ordinal 순서 중심 |
| 동시 구버전/신버전 | 가능 | Ordinal별 순차 교체 가능 |

---

# 44. StatefulSet에는 `maxSurge`가 같은 방식으로 적용되지 않는다

Deployment에서 사용한 다음 값:

```yaml
rollingUpdate:
  maxSurge: 1
  maxUnavailable: 0
```

이 구조를 StatefulSet에 그대로 복사하면 안 된다.

StatefulSet 업데이트는 Ordinal과 Ready 순서를 중심으로 이해해야 한다.

---

# 45. `partition`

RollingUpdate Partition을 사용하면 특정 Ordinal 이상만 업데이트할 수 있다.

예:

```yaml
spec:
  updateStrategy:
    type: RollingUpdate

    rollingUpdate:
      partition: 2
```

Replica가 3개라면 개념적으로 높은 Ordinal Pod부터 제한적으로 업데이트할 수 있다.

```text
mysql-2
새 버전

mysql-1
기존 버전

mysql-0
기존 버전
```

Stateful Cluster의 단계적 검증에 사용할 수 있다.

---

# 46. `OnDelete`

다음 전략에서는 Pod Template이 변경되어도 Controller가 기존 Pod를 자동 교체하지 않는다.

```yaml
spec:
  updateStrategy:
    type: OnDelete
```

운영자가 Pod를 삭제하면 새 Template으로 재생성된다.

```text
Template 변경

↓

기존 mysql-0 유지

↓

운영자가 mysql-0 삭제

↓

새 Template으로 mysql-0 생성
```

Database 업데이트를 수동 통제할 때 사용할 수 있지만 운영 절차가 필요하다.

---

# 47. ControllerRevision

StatefulSet Controller는 Pod Template Revision을 추적하기 위해 ControllerRevision 리소스를 사용한다.

확인:

```bash
kubectl get controllerrevision \
  -n petclinic
```

Label을 알고 있다면 필터링할 수 있다.

```bash
kubectl get controllerrevision \
  -n petclinic \
  -l app=mysql
```

---

# 48. StatefulSet Rollout 상태

```bash
kubectl rollout status statefulset/mysql \
  -n petclinic \
  --timeout=5m
```

이미지 확인:

```bash
kubectl get statefulset mysql \
  -n petclinic \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

Pod 확인:

```bash
kubectl get pods \
  -n petclinic \
  -l app=mysql \
  -o wide
```

---

# 49. StatefulSet 업데이트가 멈추는 경우

대표 원인:

- 새 MySQL Image 기동 실패
- Startup Probe 실패
- Readiness Probe 실패
- EBS Attach 실패
- Node 또는 AZ 제약
- Secret Key 누락
- File Permission 문제
- MySQL Upgrade 비호환
- 이전 Pod가 정상 종료되지 않음

StatefulSet은 순서 보장을 위해 다음 Pod 업데이트를 기다릴 수 있다.

---

# 50. 업데이트 전 Database Backup

MySQL Image나 설정을 변경하기 전 최소한 다음을 고려한다.

```text
Logical Backup
mysqldump

Volume Snapshot
EBS Snapshot

Application Write 중지 또는 일관성 확보

Rollback 계획
```

Container Image Rollback과 Database 데이터 Rollback은 동일한 문제가 아니다.

---

# Part 8. PVC Retention

# 51. Pod 삭제와 PVC

Pod만 삭제:

```bash
kubectl delete pod mysql-0 \
  -n petclinic
```

결과:

```text
StatefulSet이 Pod 재생성

기존 PVC 유지

기존 EBS 유지

기존 데이터 유지
```

이번 프로젝트에서 직접 검증했다.

---

# 52. StatefulSet 삭제와 PVC

StatefulSet 객체를 삭제해도 `volumeClaimTemplates`로 생성된 PVC가 자동으로 함께 삭제되지 않는 구성이 일반적이다.

그러나 실제 동작은 다음 조건을 확인해야 한다.

- Cluster Kubernetes Version
- `persistentVolumeClaimRetentionPolicy`
- 삭제 방식
- OwnerReference
- StatefulSet Spec
- StorageClass Reclaim Policy

삭제 전에 반드시 실제 YAML과 PVC 상태를 확인한다.

---

# 53. `persistentVolumeClaimRetentionPolicy`

StatefulSet은 PVC 보존 정책을 명시할 수 있다.

개념 예:

```yaml
spec:
  persistentVolumeClaimRetentionPolicy:
    whenDeleted: Retain
    whenScaled: Retain
```

주요 값:

```text
Retain
PVC 유지

Delete
조건에 따라 PVC 삭제
```

이번 실제 프로젝트 기록에는 이 필드의 명시적 설정이 확인되지 않는다.

따라서 적용 여부를 추측하지 않고 다음 명령으로 확인해야 한다.

```bash
kubectl get statefulset mysql \
  -n petclinic \
  -o yaml
```

---

# 54. Scale Down과 PVC

Replica 3개를 1개로 줄인다고 가정한다.

```text
mysql-2 삭제
mysql-1 삭제
mysql-0 유지
```

Pod가 줄어도 PVC를 보존하면 다음 PVC가 남을 수 있다.

```text
mysql-data-mysql-1
mysql-data-mysql-2
```

다시 Scale Up하면 같은 Ordinal Pod가 기존 PVC를 재사용할 수 있다.

PVC Retention Policy에 따라 동작이 달라질 수 있으므로 명시적으로 검증한다.

---

# 55. PVC 삭제의 위험

실제 PVC:

```text
mysql-data-mysql-0
```

위험한 명령:

```bash
kubectl delete pvc mysql-data-mysql-0 \
  -n petclinic
```

StorageClass의 Reclaim Policy가 `Delete`라면 다음으로 이어질 수 있다.

```text
PVC 삭제

↓

PV 삭제

↓

EBS Volume 삭제

↓

데이터 손실
```

운영 데이터에서는 사전 Snapshot과 복구 절차 없이 실행하면 안 된다.

---

# Part 9. MySQL Scaling과 고가용성

# 56. Replica를 늘리면 무엇이 생기는가

다음처럼 변경한다고 가정한다.

```yaml
spec:
  replicas: 3
```

StatefulSet은 다음 Pod와 PVC를 만들 수 있다.

```text
mysql-0
mysql-data-mysql-0

mysql-1
mysql-data-mysql-1

mysql-2
mysql-data-mysql-2
```

각 Pod는 독립된 MySQL 데이터 디렉터리를 가진다.

---

# 57. Replica 증가가 MySQL 복제는 아니다

StatefulSet Replica만 늘리면 다음이 자동으로 구성되지 않는다.

- Primary
- Replica
- Binary Log 전달
- Group Replication
- Leader Election
- Failover
- Read/Write 분리
- 데이터 일관성

즉 다음 상태가 될 수 있다.

```text
독립 MySQL 3개
각자 다른 EBS
각자 다른 데이터
```

---

# 58. 이번 프로젝트가 Replica 1개인 이유

이번 프로젝트는 StatefulSet과 EBS PVC 학습이 목적이었다.

```text
MySQL Replica
1

목적
상태 저장
Pod 재생성
PVC 재연결
데이터 영속성 검증
```

고가용성 MySQL Cluster 구축은 범위에 포함하지 않았다.

---

# 59. 고가용성 구성이 필요하면

다음과 같은 별도 설계가 필요하다.

- MySQL InnoDB Cluster
- Group Replication
- Primary/Replica
- MySQL Operator
- 자동 Failover
- Backup과 Point-in-Time Recovery
- Quorum
- Anti-Affinity
- Multi-AZ Data Design

단순 StatefulSet YAML만으로 해결되지 않는다.

---

# 60. RDS와 비교

| 항목 | EKS StatefulSet MySQL | Amazon RDS |
|---|---|---|
| Kubernetes 학습 | 높음 | 낮음 |
| OS와 Container 관리 | 직접 | AWS 관리 |
| Backup | 직접 구성 | 관리 기능 제공 |
| Failover | 직접 설계 | Multi-AZ 선택 가능 |
| Patch | 직접 | 관리형 기능 |
| Storage 연결 | PVC, PV, EBS | RDS Storage |
| 프로젝트 목적 | Kubernetes 학습 | 운영 Database 간소화 |

이번 프로젝트는 학습 목적 때문에 StatefulSet을 선택했다.

실제 Production에서는 운영 역량과 요구사항을 기준으로 RDS 같은 관리형 서비스를 검토해야 한다.

---

# Part 10. Probe와 MySQL 상태

# 61. Startup Probe

MySQL 최초 초기화는 시간이 걸릴 수 있다.

다음 작업이 포함될 수 있다.

- 데이터 디렉터리 생성
- System Table 생성
- User 생성
- Database 생성
- Redo Log 준비
- Recovery

Startup Probe는 초기화 중 Liveness Probe가 너무 빨리 Container를 재시작하지 않도록 보호한다.

---

# 62. Startup Probe 운영 보강 예시

다음은 참고 매니페스트에 제시된 운영 강화 형태다.

```yaml
startupProbe:
  exec:
    command:
      - sh
      - -c
      - mysqladmin ping -h 127.0.0.1 -u root -p"${MYSQL_ROOT_PASSWORD}"

  failureThreshold: 40
  periodSeconds: 5
```

이 예시는 최대 약 200초 동안 시작을 기다리는 구조다.

실제 적용 전 Secret 노출, Shell Process 목록, Probe 부하를 검토해야 한다.

---

# 63. Readiness Probe

Readiness Probe는 MySQL이 연결과 Query를 받을 준비가 되었는지 판단한다.

개념 예:

```yaml
readinessProbe:
  exec:
    command:
      - sh
      - -c
      - mysql -h 127.0.0.1 -u root -p"${MYSQL_ROOT_PASSWORD}" -e "SELECT 1"

  periodSeconds: 10
  timeoutSeconds: 5
  failureThreshold: 3
```

실패하면 Pod가 Running이어도 Ready가 아닐 수 있다.

---

# 64. Liveness Probe

Liveness Probe는 MySQL Process가 복구 불가능한 상태인지 판단한다.

```yaml
livenessProbe:
  exec:
    command:
      - sh
      - -c
      - mysqladmin ping -h 127.0.0.1 -u root -p"${MYSQL_ROOT_PASSWORD}"

  periodSeconds: 15
  timeoutSeconds: 5
  failureThreshold: 3
```

너무 공격적인 Liveness Probe는 부하나 일시적인 I/O 지연 시 Database를 반복 재시작시킬 수 있다.

---

# 65. Probe에서 Root Password 사용 시 주의

Command Argument나 Process 정보에 Password가 노출될 가능성을 검토해야 한다.

대안:

- 전용 Health Check User
- MySQL Config File
- Socket 기반 확인
- 인증 정보 노출을 줄이는 Script
- Secret Volume Mount

학습 환경 예시와 Production 보안 설계는 구분해야 한다.

---

# Part 11. SecurityContext와 File Permission

# 66. EBS Mount 권한 문제

MySQL Container가 `/var/lib/mysql`에 쓸 수 있어야 한다.

증상:

```text
Permission denied
Can't create file
Data directory unusable
```

확인:

```bash
kubectl logs mysql-0 \
  -n petclinic
```

```bash
kubectl exec \
  -n petclinic \
  mysql-0 \
  -- id
```

---

# 67. `fsGroup`

Volume의 Group Permission을 맞추기 위해 Pod SecurityContext에 `fsGroup`을 사용할 수 있다.

참고 예:

```yaml
spec:
  securityContext:
    runAsUser: 999
    runAsGroup: 999
    fsGroup: 999
```

Image의 실제 MySQL User UID와 Storage 상태를 확인한 뒤 사용해야 한다.

---

# 68. Read-only Root Filesystem

Database Container는 여러 경로에 Runtime File을 쓸 수 있다.

예:

```text
/var/lib/mysql
/var/run/mysqld
/tmp
```

Root Filesystem을 Read-only로 구성한다면 쓰기 경로에 별도 Volume이 필요할 수 있다.

참고 예:

```yaml
volumes:
  - name: run
    emptyDir: {}

  - name: tmp
    emptyDir: {}
```

```yaml
volumeMounts:
  - name: run
    mountPath: /var/run/mysqld

  - name: tmp
    mountPath: /tmp
```

이 구성은 참고 설계이며 실제 Day 3 매니페스트 적용 여부는 확인되지 않는다.

---

# 69. `subPath`와 `lost+found`

새 ext4 File System의 Root에는 `lost+found`가 존재할 수 있다.

MySQL이 완전히 비어 있는 Data Directory를 기대하면 초기화 문제가 발생할 수 있다.

참고 설계에서는 다음처럼 하위 경로를 사용한다.

```yaml
volumeMounts:
  - name: data
    mountPath: /var/lib/mysql
    subPath: mysql
```

실제 프로젝트의 `mysql-data` PVC 구성과 동일하다고 단정하지 않고 원본 매니페스트로 확인해야 한다.

---

# Part 12. Self Healing 실습

# 70. 실습 목적

MySQL Pod를 삭제해 다음 두 가지를 확인했다.

```text
StatefulSet Self Healing

데이터 영속성
```

---

# 71. 실습 전 확인

Pod:

```bash
kubectl get pod mysql-0 \
  -n petclinic \
  -o wide
```

PVC:

```bash
kubectl get pvc mysql-data-mysql-0 \
  -n petclinic
```

StatefulSet:

```bash
kubectl get statefulset mysql \
  -n petclinic
```

Owner 데이터:

```text
PetClinic Web UI에서
기존 Owner 존재 확인
```

---

# 72. Pod 삭제

```bash
kubectl delete pod mysql-0 \
  -n petclinic
```

이 명령은 StatefulSet이나 PVC를 삭제하지 않는다.

---

# 73. 상태 관찰

```bash
watch -n 2 \
  'kubectl get pods -n petclinic -o wide'
```

실제 관찰 흐름:

```text
mysql-0 Terminating

↓

mysql-0 ContainerCreating

↓

mysql-0 Running
```

---

# 74. 같은 이름, 새로운 Pod 객체

재생성 전후 UID 확인:

```bash
kubectl get pod mysql-0 \
  -n petclinic \
  -o jsonpath='{.metadata.uid}{"\n"}'
```

삭제 전에 기록한 UID와 새 UID는 다를 수 있다.

그러나 이름은 다시 `mysql-0`이다.

---

# 75. PVC 재연결 확인

```bash
kubectl get pvc mysql-data-mysql-0 \
  -n petclinic
```

Mount 확인:

```bash
kubectl describe pod mysql-0 \
  -n petclinic
```

확인 포인트:

```text
Volumes
Mounts
PersistentVolumeClaim
Node
Events
```

---

# 76. 데이터 확인

브라우저에서 기존 Owner 데이터가 유지되는지 확인했다.

결과:

```text
기존 Owner 데이터 유지
MySQL Pod 이름 유지
기존 PVC 재연결
PetClinic 정상 동작
```

---

# 77. 이 실습으로 검증한 것

```text
Pod 객체
교체 가능

Pod 이름
안정적

PVC
유지

EBS 데이터
유지

Application Data
유지
```

---

# 78. 이 실습으로 검증하지 않은 것

- Worker Node 완전 장애 복구 시간
- 다른 AZ로 EBS 이동
- MySQL Replication
- 자동 Failover
- EBS Snapshot 복구
- 전체 Cluster 재해 복구
- PVC 삭제 후 복구
- Database Point-in-Time Recovery

문서에서는 Self Healing과 고가용성을 같은 의미로 사용하지 않는다.

---

# Part 13. Node 장애와 EBS

# 79. 같은 Node에서 재생성

Pod가 삭제되었지만 Node가 정상이라면 같은 Node에 다시 배치될 수 있다.

```text
EBS 이미 Attach

↓

새 mysql-0

↓

기존 Volume Mount
```

---

# 80. 다른 Node로 이동

같은 AZ의 다른 Worker Node로 이동한다면 다음 과정이 필요할 수 있다.

```text
기존 Node에서 EBS Detach

↓

새 Node에 EBS Attach

↓

Volume Mount

↓

MySQL 시작
```

이 과정 동안 Pod는 `ContainerCreating` 상태에 머물 수 있다.

---

# 81. 다른 AZ Node만 남은 경우

EBS가 `ap-northeast-2a`에 있고 사용 가능한 Worker Node가 `ap-northeast-2c`에만 있다면 바로 Mount할 수 없다.

```text
EBS
2a

Worker Node
2c

↓

AZ 불일치

↓

Pod Pending 또는 Attach 실패
```

StatefulSet이 있다고 자동으로 EBS가 다른 AZ로 이동하지 않는다.

---

# 82. 단일 Replica의 가용성 한계

이번 프로젝트는 MySQL Replica 1개다.

따라서 다음 중 하나가 발생하면 Database 사용 불가 시간이 생길 수 있다.

- MySQL Process 장애
- Pod 재생성
- Node 장애
- EBS Detach와 Attach 지연
- AZ 장애
- Volume 장애
- 잘못된 설정 배포

StatefulSet은 복구 자동화를 제공하지만 무중단 고가용성을 자동 보장하지 않는다.

---

# Part 14. Backup과 복구

# 83. StatefulSet은 Backup 기능이 아니다

StatefulSet과 PVC는 데이터 영속성을 제공한다.

그러나 다음 사고까지 방어하지는 않는다.

- 사용자의 `DELETE` 실수
- Schema 손상
- Malware
- PVC 삭제
- EBS 삭제
- Application Bug
- 잘못된 Migration
- 계정 탈취

Backup은 별도로 구성해야 한다.

---

# 84. Logical Backup

MySQL Logical Backup 예:

```bash
kubectl exec \
  -n petclinic \
  mysql-0 \
  -- mysqldump \
  -u root \
  -p \
  --single-transaction \
  petclinic \
  > petclinic-backup.sql
```

Password 처리와 Output File 보안을 별도로 고려해야 한다.

---

# 85. Logical Restore

개념 예:

```bash
kubectl exec \
  -i \
  -n petclinic \
  mysql-0 \
  -- mysql \
  -u root \
  -p \
  petclinic \
  < petclinic-backup.sql
```

복구 전 다음을 확인한다.

- 대상 Database
- Character Set
- Application Write 중지
- 기존 데이터
- Backup 생성 버전
- MySQL Version 호환성

---

# 86. EBS Snapshot

EBS Snapshot은 Block Storage 수준의 복구 수단이다.

일관성 있는 Snapshot을 위해 다음을 고려한다.

- Database Flush
- File System Freeze
- Application Write
- Crash Consistency
- Snapshot Controller
- VolumeSnapshotClass
- 복구 테스트

Snapshot이 존재한다는 사실만으로 Application Consistency가 자동 보장되지는 않는다.

---

# 87. 복구 테스트가 필요한 이유

Backup은 생성 성공보다 Restore 성공이 더 중요하다.

정기적으로 다음을 검증해야 한다.

```text
Backup File 존재

↓

새 Database 환경 준비

↓

Restore

↓

Table 확인

↓

Row 확인

↓

Application 연결 확인
```

---

# Part 15. StatefulSet Troubleshooting

# 88. `mysql-0`이 Pending

확인:

```bash
kubectl describe pod mysql-0 \
  -n petclinic
```

대표 원인:

- PVC Pending
- EBS AZ 불일치
- CPU 부족
- Memory 부족
- Pod IP 부족
- Node Affinity
- Taint와 Toleration
- Volume Node Affinity

---

# 89. PVC가 Pending

```bash
kubectl get pvc \
  -n petclinic
```

```bash
kubectl describe pvc mysql-data-mysql-0 \
  -n petclinic
```

확인:

- StorageClass 이름
- EBS CSI Driver
- Pod Identity 또는 IAM
- `WaitForFirstConsumer`
- Pod Scheduling
- Event
- Requested Storage

---

# 90. `FailedAttachVolume`

증상:

```text
FailedAttachVolume
Multi-Attach error
Volume attachment timed out
```

확인:

```bash
kubectl describe pod mysql-0 \
  -n petclinic
```

```bash
kubectl get volumeattachment
```

원인 후보:

- 기존 Node에서 Detach 미완료
- 다른 Node에 Volume이 남아 있음
- Node 장애
- CSI Driver 문제
- AZ 불일치

---

# 91. `FailedMount`

대표 원인:

- File System 오류
- Permission
- Mount Point 문제
- CSI Node Plugin 문제
- Device 준비 지연

확인:

```bash
kubectl describe pod mysql-0 \
  -n petclinic
```

EBS CSI Node 로그:

```bash
kubectl logs \
  -n kube-system \
  daemonset/ebs-csi-node \
  -c ebs-plugin
```

환경의 실제 Container 이름은 Add-on 버전에 따라 확인한다.

---

# 92. `CrashLoopBackOff`

```bash
kubectl logs mysql-0 \
  -n petclinic \
  --previous
```

대표 원인:

- Secret Key 누락
- 잘못된 Password
- Data Directory Permission
- MySQL 설정 오류
- InnoDB 파일 손상
- Version Upgrade 문제
- Memory 부족
- Read-only Filesystem

---

# 93. `Unknown database 'petclinic'`

대표 원인:

```text
MYSQL_DATABASE 누락

또는

기존 EBS가 이미 초기화되어
새 환경 변수가 적용되지 않음
```

확인:

```bash
kubectl exec \
  -n petclinic \
  mysql-0 \
  -- mysql \
  -u root \
  -p \
  -e "SHOW DATABASES;"
```

---

# 94. `Access denied for user`

확인:

- `MYSQL_USER`
- `MYSQL_PASSWORD`
- PetClinic의 `MYSQL_PASS`
- Host 권한
- 기존 데이터 디렉터리의 User 상태
- Secret 업데이트 시점

MySQL 초기화용 Key와 PetClinic 접속용 Key 이름이 다르다는 점을 확인한다.

---

# 95. DNS 연결 실패

PetClinic Pod에서 조회:

```bash
kubectl exec \
  -n petclinic \
  <petclinic-pod> \
  -- nslookup mysql-service
```

Pod FQDN:

```bash
kubectl exec \
  -n petclinic \
  <petclinic-pod> \
  -- nslookup \
  mysql-0.mysql-service.petclinic.svc.cluster.local
```

확인:

- Headless Service 이름
- StatefulSet `serviceName`
- Selector
- Pod Label
- EndpointSlice
- CoreDNS
- NetworkPolicy

---

# 96. Connection Refused

DNS는 정상인데 3306 연결이 실패한다면 다음을 확인한다.

```bash
kubectl exec \
  -n petclinic \
  <petclinic-pod> \
  -- nc -zv mysql-service 3306
```

원인 후보:

- MySQL 미기동
- Readiness 미통과
- Port 불일치
- Service TargetPort 오류
- NetworkPolicy
- MySQL Bind Address
- Pod 재시작 중

---

# 97. Pod 삭제 후 데이터가 사라짐

확인 순서:

1. 실제 `/var/lib/mysql`에 PVC가 Mount되었는가
2. 다른 경로에 데이터가 저장되었는가
3. 새 PVC가 생성되었는가
4. 기존 PVC 이름이 유지되었는가
5. PVC 또는 PV가 삭제되었는가
6. EBS Volume ID가 달라졌는가
7. MySQL이 빈 Directory로 초기화되었는가

명령:

```bash
kubectl describe pod mysql-0 \
  -n petclinic
```

```bash
kubectl get pvc,pv \
  -n petclinic
```

---

# 98. StatefulSet 업데이트가 멈춤

확인:

```bash
kubectl rollout status statefulset/mysql \
  -n petclinic \
  --timeout=5m
```

```bash
kubectl get pod mysql-0 \
  -n petclinic
```

```bash
kubectl describe pod mysql-0 \
  -n petclinic
```

```bash
kubectl logs mysql-0 \
  -n petclinic
```

순서 보장 때문에 하나의 NotReady Pod가 다음 업데이트를 막을 수 있다.

---

# 99. 증상별 빠른 진단표

| 증상 | 우선 확인 |
|---|---|
| `mysql-0` Pending | PVC, AZ, Scheduling Event |
| PVC Pending | StorageClass, CSI Driver, IAM |
| ContainerCreating 장기화 | EBS Attach와 Mount |
| CrashLoopBackOff | MySQL 로그, Secret, Permission |
| Running이지만 0/1 | Readiness Probe |
| DNS 실패 | Headless Service, Selector, CoreDNS |
| 3306 연결 실패 | MySQL Process, Service Port, NetworkPolicy |
| 데이터 없음 | Mount Path, PVC 이름, EBS Volume |
| StatefulSet Update 정체 | 새 Pod Ready 상태 |
| Scale Up 후 데이터 불일치 | MySQL Replication 미구성 |
| PVC 삭제 후 EBS 없음 | Reclaim Policy Delete |
| 다른 AZ에서 Pending | EBS와 Node AZ 불일치 |

---

# Part 16. 운영 명령어 모음

# 100. StatefulSet 확인

```bash
kubectl get statefulset mysql \
  -n petclinic
```

---

# 101. 상세 확인

```bash
kubectl describe statefulset mysql \
  -n petclinic
```

---

# 102. StatefulSet YAML

```bash
kubectl get statefulset mysql \
  -n petclinic \
  -o yaml
```

---

# 103. Pod 확인

```bash
kubectl get pod mysql-0 \
  -n petclinic \
  -o wide
```

---

# 104. Pod UID 확인

```bash
kubectl get pod mysql-0 \
  -n petclinic \
  -o jsonpath='{.metadata.uid}{"\n"}'
```

---

# 105. Headless Service 확인

```bash
kubectl get service mysql-service \
  -n petclinic \
  -o yaml
```

---

# 106. EndpointSlice 확인

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=mysql-service \
  -o wide
```

---

# 107. PVC 확인

```bash
kubectl get pvc mysql-data-mysql-0 \
  -n petclinic
```

---

# 108. PVC 상세

```bash
kubectl describe pvc mysql-data-mysql-0 \
  -n petclinic
```

---

# 109. PV 확인

```bash
kubectl get pv
```

---

# 110. StorageClass 확인

```bash
kubectl get storageclass gp3 \
  -o yaml
```

---

# 111. Mount 확인

```bash
kubectl describe pod mysql-0 \
  -n petclinic
```

---

# 112. MySQL 로그

```bash
kubectl logs mysql-0 \
  -n petclinic
```

---

# 113. 이전 Container 로그

```bash
kubectl logs mysql-0 \
  -n petclinic \
  --previous
```

---

# 114. MySQL Ping

```bash
kubectl exec \
  -n petclinic \
  mysql-0 \
  -- mysqladmin ping \
  -h 127.0.0.1 \
  -u root \
  -p
```

---

# 115. Database 목록

```bash
kubectl exec \
  -n petclinic \
  mysql-0 \
  -- mysql \
  -u root \
  -p \
  -e "SHOW DATABASES;"
```

---

# 116. Table 목록

```bash
kubectl exec \
  -n petclinic \
  mysql-0 \
  -- mysql \
  -u root \
  -p \
  petclinic \
  -e "SHOW TABLES;"
```

---

# 117. Owner 데이터 확인 예시

```bash
kubectl exec \
  -n petclinic \
  mysql-0 \
  -- mysql \
  -u root \
  -p \
  petclinic \
  -e "SELECT id, first_name, last_name FROM owners LIMIT 10;"
```

---

# 118. DNS 확인

```bash
kubectl exec \
  -n petclinic \
  <petclinic-pod-name> \
  -- nslookup mysql-service
```

---

# 119. Port 연결 확인

```bash
kubectl exec \
  -n petclinic \
  <petclinic-pod-name> \
  -- nc -zv mysql-service 3306
```

---

# 120. Rollout 상태

```bash
kubectl rollout status statefulset/mysql \
  -n petclinic \
  --timeout=5m
```

---

# 121. ControllerRevision 확인

```bash
kubectl get controllerrevision \
  -n petclinic
```

---

# 122. Event 확인

```bash
kubectl get events \
  -n petclinic \
  --sort-by='.lastTimestamp'
```

---

# 123. EBS CSI Controller 확인

```bash
kubectl get pods \
  -n kube-system \
  | grep ebs-csi
```

---

# 124. EBS CSI Node 확인

```bash
kubectl get daemonset \
  -n kube-system \
  | grep ebs-csi
```

---

# 125. VolumeAttachment 확인

```bash
kubectl get volumeattachment
```

---

# Part 17. 운영 체크리스트

# 126. 배포 전

- [ ] Headless Service가 먼저 생성되었는가
- [ ] StatefulSet의 `serviceName`이 일치하는가
- [ ] Pod Label과 Service Selector가 일치하는가
- [ ] StorageClass `gp3`가 존재하는가
- [ ] EBS CSI Driver가 정상인가
- [ ] CSI Driver IAM 또는 Pod Identity가 정상인가
- [ ] Secret이 존재하는가
- [ ] ConfigMap이 존재하는가
- [ ] `/var/lib/mysql` Mount가 정의되어 있는가
- [ ] Storage 요청이 10Gi로 의도와 일치하는가
- [ ] Replica가 1개인가
- [ ] 실제 Password가 Git에 포함되지 않았는가

---

# 127. 배포 중

- [ ] `mysql-0`이 생성되는가
- [ ] PVC가 생성되는가
- [ ] PVC가 Bound 되는가
- [ ] PV가 생성되는가
- [ ] EBS Volume이 생성되는가
- [ ] Pod와 EBS AZ가 일치하는가
- [ ] ContainerCreating이 과도하게 길지 않은가
- [ ] MySQL 로그에 초기화 오류가 없는가
- [ ] MySQL Process가 응답하는가
- [ ] Pod가 Ready 상태인가

---

# 128. 배포 후

- [ ] `petclinic` Database가 존재하는가
- [ ] 주요 Table이 존재하는가
- [ ] PetClinic이 MySQL에 연결되는가
- [ ] Owner 생성과 조회가 정상인가
- [ ] PVC 이름이 `mysql-data-mysql-0`인가
- [ ] EBS Volume ID를 기록했는가
- [ ] Backup 방법을 정의했는가
- [ ] PVC 삭제 위험을 문서화했는가
- [ ] 실제 Secret을 공개 저장소에서 제외했는가

---

# 129. 변경 전

- [ ] MySQL Image 변경 내용을 확인했는가
- [ ] Version Upgrade 호환성을 확인했는가
- [ ] Logical Backup 또는 Snapshot이 있는가
- [ ] Rollback 가능성을 검토했는가
- [ ] DB File Format 변경 여부를 확인했는가
- [ ] Maintenance Window를 정했는가
- [ ] Application Write 영향을 확인했는가
- [ ] StatefulSet Update Strategy를 확인했는가

---

# 130. 장애 시

- [ ] Pod Event 저장
- [ ] MySQL 로그 저장
- [ ] PVC와 PV 상태 저장
- [ ] EBS Volume ID 저장
- [ ] Node와 AZ 확인
- [ ] Secret 변경 이력 확인
- [ ] ConfigMap 변경 이력 확인
- [ ] 마지막 정상 Backup 확인
- [ ] 강제 삭제 전에 Storage 상태 확인

---

# Part 18. 프로젝트 해석

# 131. Data Tier 요청 흐름

```text
Client

↓

ALB

↓

Nginx

↓

PetClinic

↓

mysql-service:3306

↓

mysql-0

↓

/var/lib/mysql

↓

PVC/mysql-data-mysql-0

↓

PV

↓

Amazon EBS gp3 10Gi
```

---

# 132. Control Plane 관점

```text
StatefulSet Desired State
mysql-0 1개

↓

StatefulSet Controller

↓

Pod 생성 및 정체성 유지

↓

Scheduler

↓

EBS와 호환되는 Node 선택

↓

EBS CSI Driver

↓

Volume Attach / Mount

↓

kubelet

↓

MySQL Container 실행
```

---

# 133. Pod 삭제 후 복구 흐름

```text
kubectl delete pod mysql-0

↓

API Server에서 Pod 삭제

↓

StatefulSet Controller가
Replica 부족 감지

↓

새 mysql-0 생성

↓

Scheduler가 Node 선택

↓

기존 PVC 확인

↓

기존 PV와 EBS 연결

↓

/var/lib/mysql Mount

↓

MySQL 시작

↓

PetClinic 재연결

↓

기존 Owner 데이터 확인
```

---

# 134. 이번 설계의 장점

- Kubernetes StatefulSet 원리 학습
- Pod와 Data Lifecycle 분리 경험
- Headless Service와 Stable DNS 이해
- EBS CSI 동적 프로비저닝 경험
- PVC 재연결과 Self Healing 검증
- Storage AZ 제약 이해
- Deployment와 StatefulSet 차이 체득

---

# 135. 이번 설계의 한계

- MySQL 단일 Replica
- 자동 Failover 없음
- Multi-AZ Database 아님
- Backup 자동화 미구성
- Point-in-Time Recovery 미구성
- EBS가 특정 AZ에 종속
- 운영 Patch와 Upgrade를 직접 관리
- PVC 삭제 시 Data Loss 위험
- StatefulSet Replica 증가만으로 HA 불가

---

# 136. Production 개선 방향

- Amazon RDS 또는 Aurora 검토
- MySQL Operator 검토
- 정기 Logical Backup
- EBS Snapshot 자동화
- Restore Drill
- PVC Retention Policy 명시
- StorageClass Reclaim Policy 재검토
- PodDisruptionBudget
- Node와 AZ 운영 전략
- MySQL Monitoring
- Slow Query Log
- Alerting
- Secret Manager 또는 External Secrets
- Encryption과 KMS
- NetworkPolicy 최소 허용
- Maintenance Procedure

---

# 137. 포트폴리오 설명 예시

> Spring PetClinic의 Data Tier를 Kubernetes StatefulSet으로 구성하고, Headless Service를 통해 `mysql-0`의 안정적인 네트워크 정체성을 제공했습니다. `volumeClaimTemplates`로 `mysql-data-mysql-0` PVC를 자동 생성하고 Amazon EBS gp3 10Gi를 `/var/lib/mysql`에 연결했습니다. MySQL Pod를 직접 삭제한 뒤 StatefulSet이 같은 이름의 Pod를 재생성하고 기존 PVC와 EBS를 다시 연결하는 과정을 관찰했으며, PetClinic의 기존 Owner 데이터가 유지되는 것을 확인해 Pod 수명과 데이터 수명이 분리되어 있음을 검증했습니다. 또한 StatefulSet Replica 증가만으로 MySQL 복제가 구성되지 않는다는 한계를 명확히 구분했습니다.

---

# 138. 이력서 한 줄 예시

```text
AWS EKS에서 MySQL StatefulSet, Headless Service, EBS gp3 PVC를 구성하고 Pod 재생성 후 데이터 영속성과 Storage Identity를 검증
```

---

# Part 19. 자주 발생하는 오해

# 139. StatefulSet을 사용하면 데이터가 자동 Backup 되는가

아니다.

StatefulSet은 Pod 정체성과 Storage 연결을 관리한다.

Backup과 Restore는 별도 설계가 필요하다.

---

# 140. StatefulSet을 사용하면 Database가 고가용성이 되는가

아니다.

Replica 1개의 StatefulSet은 Pod 복구 자동화는 제공하지만 Database 고가용성이나 무중단 Failover를 보장하지 않는다.

---

# 141. Replica를 3으로 늘리면 MySQL Cluster가 되는가

아니다.

독립된 MySQL Pod와 독립된 PVC가 3개 생길 수 있을 뿐이다.

Replication과 Primary Election은 별도로 구성해야 한다.

---

# 142. StatefulSet Pod IP는 고정되는가

아니다.

Pod 재생성 시 IP는 바뀔 수 있다.

고정되는 것은 Pod 이름, Ordinal, DNS 정체성, PVC 연결 규칙이다.

---

# 143. Pod를 삭제하면 데이터도 삭제되는가

Pod만 삭제하고 PVC와 EBS가 유지되면 데이터는 유지될 수 있다.

이번 프로젝트에서 직접 확인했다.

---

# 144. StatefulSet을 삭제하면 PVC도 무조건 삭제되는가

무조건이라고 단정하면 안 된다.

PVC Retention Policy, Kubernetes Version, OwnerReference와 삭제 방식을 확인해야 한다.

---

# 145. PVC를 삭제해도 EBS가 무조건 남는가

아니다.

Reclaim Policy가 `Delete`이면 PV와 EBS가 삭제될 수 있다.

---

# 146. Headless Service는 아무 기능도 없는 Service인가

아니다.

ClusterIP를 제공하지 않는 방식으로 Endpoint와 DNS 정체성 제공에 사용한다.

---

# 147. `ReadWriteOnce`는 Pod 하나만 접근할 수 있다는 뜻인가

정확히는 하나의 Node에서 Read/Write Mount하는 형태다.

Pod 수만으로 단순 해석하면 안 된다.

---

# 148. StatefulSet Update는 Deployment와 동일한가

아니다.

Deployment는 ReplicaSet과 Surge 전략을 사용하고 StatefulSet은 Ordinal, Ready 상태와 안정적인 정체성을 중심으로 순차 교체한다.

---

# Part 20. 면접 예상 질문

# 149. Q1. StatefulSet이란 무엇인가

StatefulSet은 안정적인 Pod 이름, 네트워크 정체성, Storage Identity와 순서가 있는 Lifecycle을 제공하는 Kubernetes Workload 리소스다.

Database나 Message Broker처럼 인스턴스의 정체성과 데이터가 중요한 Workload에 사용한다.

---

# 150. Q2. Deployment와 StatefulSet의 가장 큰 차이는 무엇인가

Deployment Pod는 교체 가능한 Stateless Replica로 취급된다.

StatefulSet Pod는 `mysql-0`처럼 안정적인 Ordinal 이름을 가지며 Pod별 고정 PVC를 연결할 수 있다.

---

# 151. Q3. `mysql-0`을 삭제하면 왜 다시 같은 이름으로 생성되는가

StatefulSet의 Desired Replica가 1개이고 Ordinal 0 Pod가 필요하기 때문이다.

StatefulSet Controller가 현재 상태와 원하는 상태의 차이를 감지해 새로운 `mysql-0` Pod 객체를 만든다.

---

# 152. Q4. 같은 이름이면 같은 Pod인가

아니다.

재생성된 Pod는 UID와 IP가 다른 새로운 객체일 수 있다.

StatefulSet이 안정적으로 유지하는 것은 이름, Ordinal, DNS와 Storage 연결 정체성이다.

---

# 153. Q5. Headless Service를 사용하는 이유는 무엇인가

하나의 ClusterIP로 감추는 대신 StatefulSet Pod별 안정적인 DNS를 제공하기 위해 사용한다.

예를 들어 `mysql-0.mysql-service.petclinic.svc.cluster.local` 같은 이름을 사용할 수 있다.

---

# 154. Q6. `volumeClaimTemplates`의 역할은 무엇인가

StatefulSet Pod별 PVC를 자동 생성한다.

Template 이름이 `mysql-data`이고 Pod 이름이 `mysql-0`이면 `mysql-data-mysql-0` 같은 PVC가 생성된다.

---

# 155. Q7. Pod 삭제 후 데이터가 유지되는 이유는 무엇인가

MySQL 데이터가 Pod의 임시 파일 시스템이 아니라 PVC와 PV를 통해 Amazon EBS에 저장되기 때문이다.

새 `mysql-0` Pod가 기존 PVC와 EBS를 다시 Mount한다.

---

# 156. Q8. EBS의 중요한 제약은 무엇인가

EBS Volume은 특정 Availability Zone에 속한다.

MySQL Pod는 EBS와 같은 AZ의 Worker Node에 배치되어야 한다.

---

# 157. Q9. `WaitForFirstConsumer`를 사용하는 이유는 무엇인가

Pod가 배치될 Node와 AZ가 결정된 뒤 같은 AZ에 EBS를 생성하도록 해 Pod와 Volume의 AZ 불일치를 줄이기 위해 사용한다.

---

# 158. Q10. StatefulSet Replica를 늘리면 MySQL 복제가 구성되는가

아니다.

Pod와 PVC만 늘어날 뿐 Primary/Replica, 데이터 복제, Failover는 자동으로 구성되지 않는다.

---

# 159. Q11. StatefulSet의 기본적인 생성 순서는 무엇인가

OrderedReady 정책에서는 낮은 Ordinal Pod부터 생성하고 앞선 Pod가 Running과 Ready 상태가 된 뒤 다음 Pod를 생성한다.

---

# 160. Q12. StatefulSet RollingUpdate는 어떤 순서로 진행되는가

일반적으로 높은 Ordinal Pod부터 하나씩 교체하고 업데이트된 Pod가 Ready가 된 뒤 다음 낮은 Ordinal Pod를 교체한다.

---

# 161. Q13. `OnDelete` Update Strategy는 무엇인가

Pod Template이 변경되어도 기존 Pod를 자동 교체하지 않고 운영자가 Pod를 삭제할 때 새 Template으로 재생성하는 방식이다.

---

# 162. Q14. `partition`은 어디에 사용하는가

특정 Ordinal 이상만 새 버전으로 업데이트해 StatefulSet을 단계적으로 검증하는 데 사용할 수 있다.

---

# 163. Q15. StatefulSet Controller는 Revision을 어떻게 추적하는가

ControllerRevision 리소스를 사용해 Pod Template의 변경 이력을 추적한다.

---

# 164. Q16. StatefulSet은 Backup을 제공하는가

아니다.

StatefulSet은 Workload와 Storage Identity를 관리한다.

Logical Backup, EBS Snapshot과 Restore 절차는 별도로 구성해야 한다.

---

# 165. Q17. PVC를 삭제할 때 왜 위험한가

StorageClass 또는 PV의 Reclaim Policy가 `Delete`이면 PVC 삭제가 PV와 실제 EBS 삭제로 이어져 데이터가 사라질 수 있기 때문이다.

---

# 166. Q18. 프로젝트에서 StatefulSet을 어떻게 검증했는가

`mysql-0` Pod를 삭제한 뒤 StatefulSet이 같은 이름으로 Pod를 재생성하는 과정을 관찰했다.

새 Pod가 기존 `mysql-data-mysql-0` PVC와 EBS를 다시 사용했고 PetClinic의 기존 Owner 데이터가 유지되는 것을 확인했다.

---

# 167. Q19. StatefulSet이 고가용성을 보장하지 않는 이유는 무엇인가

StatefulSet은 Pod Lifecycle과 Identity를 관리하지만 Database Replication, Leader Election, Failover, Backup과 Multi-AZ Data 복제를 자동으로 구성하지 않기 때문이다.

---

# 168. Q20. 운영 환경에서는 StatefulSet MySQL과 RDS 중 무엇을 선택하는가

요구사항에 따라 결정한다.

Kubernetes 내부 운영 역량과 직접 제어가 중요하면 StatefulSet을 검토할 수 있지만 Backup, Failover, Patch와 운영 부담을 줄이려면 RDS 같은 관리형 Database가 유리할 수 있다.

---

# 169. 핵심 요약

```text
StatefulSet
→ 상태가 있는 Workload 관리

Ordinal
→ mysql-0 같은 안정적인 순번

Headless Service
→ Pod별 안정적인 DNS

volumeClaimTemplates
→ Pod별 PVC 자동 생성

PVC
→ mysql-data-mysql-0

PV
→ 실제 EBS를 Kubernetes에서 표현

EBS
→ MySQL 데이터 영속 저장

Self Healing
→ 삭제된 mysql-0 재생성

Stable Storage Identity
→ 새 mysql-0이 기존 PVC 재사용

Replica 1
→ 학습용 단일 MySQL

Replica 증가
→ MySQL 복제를 의미하지 않음
```

이번 프로젝트의 검증 흐름:

```text
Owner 데이터 생성

↓

mysql-0 삭제

↓

StatefulSet이 mysql-0 재생성

↓

기존 PVC 재연결

↓

EBS 데이터 유지

↓

Owner 데이터 유지
```

가장 중요한 결론:

> StatefulSet의 핵심은 Pod를 영원히 살려 두는 것이 아니다. Pod는 언제든 교체될 수 있지만, 애플리케이션이 필요로 하는 이름과 순번, 네트워크 정체성, Storage 연결을 안정적으로 다시 구성하는 것이다.

---

# 170. 공식 참고 자료

## Kubernetes

- StatefulSets  
  `https://kubernetes.io/docs/concepts/workloads/controllers/statefulset/`

- Persistent Volumes  
  `https://kubernetes.io/docs/concepts/storage/persistent-volumes/`

- Storage Classes  
  `https://kubernetes.io/docs/concepts/storage/storage-classes/`

- Configure Liveness, Readiness and Startup Probes  
  `https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes/`

- DNS for Services and Pods  
  `https://kubernetes.io/docs/concepts/services-networking/dns-pod-service/`

## AWS

- Use Kubernetes volume storage with Amazon EBS  
  `https://docs.aws.amazon.com/eks/latest/userguide/ebs-csi.html`

- Amazon EKS Data Plane Best Practices  
  `https://docs.aws.amazon.com/eks/latest/best-practices/data-plane.html`

- Amazon EBS User Guide  
  `https://docs.aws.amazon.com/ebs/latest/userguide/what-is-ebs.html`

## 프로젝트 내부 자료

```text
day3.md
day04.md
README.md
02_STORAGE.md
04_[참고]-petclinic-eks-3tier-(Nginx_PetClinic_mysql-container).md
```

---

# 171. 문서 완료 상태

권장 저장 위치:

```text
docs/architecture/07_STATEFULSET.md
```

다음 문서:

```text
08_EKS_ARCHITECTURE.md
```
