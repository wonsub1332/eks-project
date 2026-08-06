# 02. EKS 스토리지 구조

## PV, PVC, StorageClass, EBS CSI Driver, StatefulSet 이해

이 문서는 PetClinic EKS 3-Tier 프로젝트에서 MySQL 데이터를 영속화하기 위해 구성한 Kubernetes 스토리지 구조를 정리한 문서다.

이번 프로젝트에서는 Amazon RDS를 사용하지 않고, MySQL을 Kubernetes StatefulSet으로 직접 운영했다.

MySQL 데이터는 컨테이너 파일 시스템에 저장하지 않고 다음 구조로 영속화했다.

```text
MySQL StatefulSet
→ volumeClaimTemplates
→ PVC
→ StorageClass
→ EBS CSI Driver
→ PV
→ Amazon EBS gp3 Volume
```

최종 저장 경로:

```text
mysql-0 Pod
→ /var/lib/mysql
→ PVC
→ PV
→ EBS gp3 10Gi
```

---

## 1. 왜 영구 스토리지가 필요한가

Kubernetes Pod의 기본 파일 시스템은 Pod 수명과 연결되어 있다.

```text
Pod 생성
→ Container 실행
→ Container 내부 파일 생성
→ Pod 삭제
→ Container 파일 시스템도 함께 사라짐
```

애플리케이션 캐시나 임시 파일에는 문제가 없지만, 데이터베이스에는 적합하지 않다.

MySQL이 다음 데이터를 컨테이너 내부에만 저장한다고 가정한다.

```text
/var/lib/mysql
```

이 상태에서 `mysql-0` Pod를 삭제하면 새 Pod는 새 컨테이너 파일 시스템으로 생성된다.

```text
기존 mysql-0
→ 삭제
→ 새 mysql-0 생성
→ 기존 데이터 없음
```

따라서 데이터베이스는 Pod와 분리된 영구 저장 공간을 사용해야 한다.

이번 프로젝트에서는 Amazon EBS를 Kubernetes Volume으로 연결했다.

```text
Pod 수명
≠
데이터 수명
```

---

## 2. 이번 프로젝트의 스토리지 구조

전체 흐름:

```text
MySQL StatefulSet
  │
  │ volumeClaimTemplates
  ▼
PVC: mysql-data-mysql-0
  │
  │ storageClassName: gp3
  ▼
StorageClass: gp3
  │
  │ provisioner: ebs.csi.aws.com
  ▼
Amazon EBS CSI Driver
  │
  ▼
PV 자동 생성
  │
  ▼
Amazon EBS gp3 Volume 10Gi
```

Pod 내부:

```text
EBS Volume
→ PVC
→ volumeMount
→ /var/lib/mysql
```

MySQL은 `/var/lib/mysql`에 데이터를 저장한다.

Pod가 삭제되더라도 EBS Volume과 PVC가 유지되면 새로 생성된 `mysql-0` Pod가 기존 데이터를 다시 사용할 수 있다.

---

## 3. Kubernetes Volume 관련 핵심 리소스

Kubernetes에서 영구 스토리지를 이해하려면 다음 네 가지를 구분해야 한다.

```text
StorageClass
PVC
PV
CSI Driver
```

그리고 StatefulSet에서는 다음 항목이 추가로 중요하다.

```text
volumeClaimTemplates
volumeMounts
volumes
```

---

## 4. StorageClass란 무엇인가

StorageClass는 Kubernetes가 어떤 방식으로 실제 스토리지를 생성할지 정의하는 규칙이다.

쉽게 말하면 다음과 같다.

```text
StorageClass
=
스토리지 생성 설계도
```

이번 프로젝트에서는 `gp3` StorageClass를 사용했다.

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass

metadata:
  name: gp3

provisioner: ebs.csi.aws.com

volumeBindingMode: WaitForFirstConsumer

allowVolumeExpansion: true

reclaimPolicy: Delete
```

### 주요 설정

| 항목 | 설정 | 의미 |
|---|---|---|
| 이름 | `gp3` | PVC에서 참조할 StorageClass 이름 |
| Provisioner | `ebs.csi.aws.com` | Amazon EBS CSI Driver 사용 |
| Binding Mode | `WaitForFirstConsumer` | Pod 배치 후 같은 AZ에 Volume 생성 |
| Expansion | `true` | PVC 용량 확장 허용 |
| Reclaim Policy | `Delete` | PVC 삭제 시 PV와 EBS 삭제 가능 |

---

## 5. Provisioner란 무엇인가

Provisioner는 실제 스토리지를 생성하는 구성 요소를 지정한다.

이번 프로젝트:

```yaml
provisioner: ebs.csi.aws.com
```

의미:

```text
Kubernetes가 PVC 요청을 받음
→ EBS CSI Driver 호출
→ AWS EC2 API 호출
→ Amazon EBS Volume 생성
```

StorageClass 자체가 EBS를 생성하는 것은 아니다.

실제 작업은 EBS CSI Driver가 수행한다.

---

## 6. PVC란 무엇인가

PVC는 PersistentVolumeClaim의 약자다.

PVC는 애플리케이션이 Kubernetes에 요청하는 저장 공간이다.

```text
애플리케이션 관점

"10Gi 저장 공간이 필요하다"
"gp3 StorageClass를 사용하고 싶다"
"ReadWriteOnce 방식으로 마운트하고 싶다"
```

이를 YAML로 표현하면 다음과 같다.

```yaml
resources:
  requests:
    storage: 10Gi

storageClassName: gp3

accessModes:
  - ReadWriteOnce
```

PVC는 실제 EBS Volume 그 자체가 아니다.

PVC는 저장 공간에 대한 요청서다.

```text
PVC
=
스토리지 요청
```

---

## 7. PV란 무엇인가

PV는 PersistentVolume의 약자다.

PV는 Kubernetes가 실제 스토리지를 추상화해 표현한 리소스다.

이번 프로젝트에서는 다음 관계가 만들어진다.

```text
PVC
→ PV
→ EBS Volume
```

PV에는 실제 EBS Volume 정보가 연결된다.

예:

```text
PV 이름
pvc-xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
```

PV는 Kubernetes가 관리하는 추상 리소스이며, 실제 저장 장치는 Amazon EBS다.

```text
PV
=
Kubernetes가 바라보는 실제 저장 공간
```

---

## 8. PVC와 PV의 차이

| 항목 | PVC | PV |
|---|---|---|
| 의미 | 저장 공간 요청 | 실제 저장 공간 표현 |
| 생성 주체 | 사용자 또는 StatefulSet | Kubernetes와 CSI Driver |
| 주요 내용 | 용량, Access Mode, StorageClass | 실제 Volume 정보 |
| 애플리케이션 연결 | Pod가 PVC를 참조 | PVC가 PV에 Binding |
| 이번 프로젝트 | `mysql-data-mysql-0` | 자동 생성된 EBS 연결 PV |

쉽게 표현하면:

```text
PVC
=
10Gi 방을 요청하는 신청서

PV
=
실제로 배정된 10Gi 방

EBS
=
그 방이 실제로 존재하는 AWS 저장 장치
```

---

## 9. 동적 프로비저닝이란 무엇인가

동적 프로비저닝은 PVC가 생성되면 StorageClass와 CSI Driver가 자동으로 실제 스토리지를 만드는 방식이다.

이번 프로젝트 흐름:

```text
StatefulSet 생성
→ PVC 자동 생성
→ gp3 StorageClass 확인
→ EBS CSI Driver 실행
→ EBS Volume 생성
→ PV 생성
→ PVC와 PV Binding
```

사용자가 PV나 EBS Volume을 미리 만들지 않았다.

이것이 동적 프로비저닝이다.

---

## 10. 정적 프로비저닝과 차이

### 정적 프로비저닝

관리자가 먼저 실제 스토리지를 준비한다.

```text
관리자
→ EBS Volume 생성
→ PV YAML 작성
→ PVC 생성
→ 조건에 맞는 PV Binding
```

### 동적 프로비저닝

애플리케이션이 PVC를 요청하면 자동으로 생성된다.

```text
PVC 생성
→ StorageClass
→ CSI Driver
→ EBS 자동 생성
```

### 비교

| 항목 | 정적 프로비저닝 | 동적 프로비저닝 |
|---|---|---|
| EBS 사전 생성 | 필요 | 불필요 |
| PV 사전 작성 | 필요 | 불필요 |
| 자동화 수준 | 낮음 | 높음 |
| 운영 편의성 | 낮음 | 높음 |
| 기존 Volume 재사용 | 적합 | 일반 신규 요청에 적합 |
| 이번 프로젝트 | 사용하지 않음 | 사용 |

---

## 11. 왜 동적 프로비저닝을 사용했는가

이번 프로젝트에서는 다음 이유로 동적 프로비저닝을 사용했다.

### 11.1 수동 EBS 관리 불필요

EBS Volume ID를 직접 만들고 YAML에 입력할 필요가 없다.

### 11.2 StatefulSet과 잘 맞음

StatefulSet의 `volumeClaimTemplates`가 Pod별 PVC를 자동 생성한다.

### 11.3 Kubernetes 선언형 관리

사용자는 필요한 용량과 StorageClass만 선언한다.

```yaml
storage: 10Gi
storageClassName: gp3
```

실제 Volume 생성은 Kubernetes와 CSI Driver가 처리한다.

### 11.4 환경 재구성이 쉬움

동일한 YAML을 다른 Cluster에 적용할 때도 StorageClass와 CSI Driver가 준비되어 있으면 같은 구조를 재현할 수 있다.

---

## 12. 정적 프로비저닝을 사용하는 경우

동적 프로비저닝이 항상 정답은 아니다.

다음 상황에서는 정적 프로비저닝을 고려할 수 있다.

### 12.1 기존 EBS Volume을 재사용할 때

이미 데이터가 들어 있는 EBS Volume을 Kubernetes에 연결해야 할 수 있다.

```text
기존 EBS
→ PV 수동 작성
→ PVC Binding
```

### 12.2 특정 Volume ID를 명시해야 할 때

재해 복구나 데이터 이전 과정에서 특정 EBS Volume을 반드시 사용해야 하는 경우다.

### 12.3 삭제 정책을 매우 엄격하게 관리할 때

운영 데이터베이스에서는 자동 삭제보다 사전 생성된 Volume과 `Retain` 정책을 선호할 수 있다.

### 12.4 외부에서 생성된 Snapshot 복구

Snapshot으로 생성한 EBS를 특정 PV로 연결할 수 있다.

---

## 13. EBS CSI Driver란 무엇인가

CSI는 Container Storage Interface의 약자다.

Kubernetes가 특정 스토리지 시스템과 연동하기 위한 표준 인터페이스다.

Amazon EBS CSI Driver는 Kubernetes와 Amazon EBS 사이의 번역기 역할을 한다.

```text
Kubernetes PVC 요청
→ CSI 표준 호출
→ Amazon EBS CSI Driver
→ AWS EC2 API
→ EBS Volume
```

### EBS CSI Driver가 수행하는 작업

- EBS Volume 생성
- EBS Volume 삭제
- Worker Node에 Volume 연결
- Worker Node에서 Volume 분리
- File System 생성
- Pod에 Volume Mount
- Volume 확장 처리

---

## 14. EBS CSI Driver 구성 요소

일반적으로 EBS CSI Driver는 Controller와 Node 구성 요소로 나뉜다.

### Controller Pod

Cluster 수준의 AWS API 작업을 수행한다.

```text
CreateVolume
DeleteVolume
AttachVolume
DetachVolume
```

확인 예시:

```bash
kubectl get pods \
  -n kube-system \
  | grep ebs-csi-controller
```

이번 프로젝트에서는 Controller Pod 2개가 실행됐다.

### Node Pod

각 Worker Node에서 DaemonSet으로 실행된다.

```text
Volume Mount
Volume Unmount
Node 상태 처리
```

확인 예시:

```bash
kubectl get pods \
  -n kube-system \
  | grep ebs-csi-node
```

이번 프로젝트에서는 Worker Node 3대에 Node Pod가 각각 실행됐다.

---

## 15. EBS CSI Driver에 IAM 권한이 필요한 이유

EBS CSI Driver는 AWS API를 호출한다.

예:

```text
ec2:CreateVolume
ec2:DeleteVolume
ec2:AttachVolume
ec2:DetachVolume
ec2:DescribeVolumes
```

이번 프로젝트에서는 EBS CSI Driver에 필요한 IAM 권한을 EKS Pod Identity로 연결했다.

```text
ebs-csi-controller ServiceAccount
→ Pod Identity Association
→ IAM Role
→ EC2 API
→ EBS 생성
```

Worker Node IAM Role에 EBS 관리 권한을 몰아넣지 않았다.

---

## 16. volumeBindingMode란 무엇인가

StorageClass에는 Volume Binding 시점을 결정하는 설정이 있다.

이번 프로젝트:

```yaml
volumeBindingMode: WaitForFirstConsumer
```

### Immediate 방식

PVC가 생성되면 즉시 Volume을 생성한다.

```text
PVC 생성
→ EBS 즉시 생성
→ EBS AZ 결정
→ 이후 Pod 배치
```

문제는 EBS가 특정 AZ에 먼저 생성되면 Pod도 반드시 같은 AZ의 Worker Node에 배치되어야 한다는 점이다.

### WaitForFirstConsumer 방식

Pod가 어느 Worker Node에 배치될지 고려한 뒤 Volume을 생성한다.

```text
PVC 생성
→ Pod Scheduling 검토
→ Worker Node AZ 결정
→ 같은 AZ에 EBS 생성
→ Pod 실행
```

### 이번 프로젝트에서 필요한 이유

Worker Node는 다음 두 AZ에 배치되어 있다.

```text
ap-northeast-2a
ap-northeast-2c
```

EBS는 하나의 AZ에 종속된다.

따라서 Pod 배치 전에 EBS를 생성하면 잘못된 AZ 조합이 발생할 수 있다.

`WaitForFirstConsumer`는 이 문제를 줄인다.

---

## 17. EBS의 Availability Zone 종속성

Amazon EBS Volume은 특정 Availability Zone에 속한다.

예:

```text
EBS Volume
AZ: ap-northeast-2a
```

이 Volume은 `ap-northeast-2c`의 EC2 Worker Node에 직접 연결할 수 없다.

따라서 다음 제약이 생긴다.

```text
EBS가 ap-northeast-2a
→ MySQL Pod도 ap-northeast-2a Worker Node 필요
```

### Worker Node 장애 시

MySQL Pod가 다른 Node로 재배치될 수 있지만, 그 Node는 기존 EBS와 같은 AZ에 있어야 한다.

```text
기존 Node 장애
→ 같은 AZ의 다른 Worker Node 존재
→ 기존 EBS 연결 가능
```

```text
기존 Node 장애
→ 같은 AZ에 사용 가능한 Worker Node 없음
→ Pod Pending 가능
```

이것이 EBS 기반 Stateful Workload의 중요한 운영 제약이다.

---

## 18. Access Mode

이번 프로젝트 PVC는 다음 Access Mode를 사용한다.

```yaml
accessModes:
  - ReadWriteOnce
```

ReadWriteOnce 의미:

```text
하나의 Node에서 읽기/쓰기 Mount
```

주의할 점:

```text
ReadWriteOnce
≠
Pod 하나만 접근 가능
```

정확히는 Volume이 한 번에 하나의 Node에 Read/Write로 연결되는 형태다.

EBS는 일반적으로 단일 Node 연결을 전제로 사용한다.

MySQL StatefulSet Replica를 1개로 유지한 이유와도 연결된다.

---

## 19. StatefulSet과 volumeClaimTemplates

StatefulSet에서는 `volumeClaimTemplates`를 사용해 Pod별 PVC를 자동 생성할 수 있다.

개념적 예시:

```yaml
apiVersion: apps/v1
kind: StatefulSet

metadata:
  name: mysql

spec:
  serviceName: mysql-service
  replicas: 1

  template:
    spec:
      containers:
        - name: mysql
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

StatefulSet 이름:

```text
mysql
```

Pod 이름:

```text
mysql-0
```

PVC 이름:

```text
mysql-data-mysql-0
```

PVC 이름은 일반적으로 다음 형태로 생성된다.

```text
<volumeClaimTemplate 이름>-<StatefulSet Pod 이름>
```

이번 프로젝트:

```text
mysql-data
+
mysql-0
=
mysql-data-mysql-0
```

---

## 20. volumeMounts와 volumes의 역할

### volumeMounts

컨테이너 내부 어디에 Volume을 연결할지 지정한다.

```yaml
volumeMounts:
  - name: mysql-data
    mountPath: /var/lib/mysql
```

의미:

```text
mysql-data Volume
→ Container 내부 /var/lib/mysql
```

### volumes

일반 Pod나 Deployment에서는 사용할 Volume 소스를 선언한다.

하지만 StatefulSet의 `volumeClaimTemplates`를 사용할 경우 Pod별 PVC가 자동 생성되고, `volumeMounts`의 이름과 연결된다.

### 전체 흐름

```text
volumeClaimTemplates.name: mysql-data
→ PVC 생성
→ PV Binding
→ EBS 연결
→ volumeMounts.name: mysql-data
→ /var/lib/mysql Mount
```

---

## 21. Headless Service와 StatefulSet DNS

MySQL StatefulSet은 Headless Service를 사용한다.

```yaml
clusterIP: None
```

Headless Service는 일반 ClusterIP 하나를 제공하는 대신 StatefulSet Pod별 DNS를 지원한다.

예:

```text
mysql-0.mysql-service.petclinic.svc.cluster.local
```

구성:

```text
Pod 이름
.
Service 이름
.
Namespace
.
svc.cluster.local
```

이번 프로젝트에서 PetClinic은 Service 이름인 `mysql-service`를 통해 MySQL에 접근했다.

StatefulSet Pod별 고정 DNS가 필요한 구성에서는 전체 FQDN을 사용할 수 있다.

---

## 22. Deployment와 StatefulSet 스토리지 차이

### Deployment

Deployment Pod 이름은 임의 Hash를 포함한다.

```text
petclinic-7ddf979b59-xdc8g
petclinic-7ddf979b59-8s52v
```

Pod는 대체 가능한 Stateless 인스턴스로 취급된다.

### StatefulSet

StatefulSet Pod 이름은 순서를 가진다.

```text
mysql-0
mysql-1
mysql-2
```

Pod마다 고정된 PVC를 가질 수 있다.

```text
mysql-data-mysql-0
mysql-data-mysql-1
mysql-data-mysql-2
```

### 비교

| 항목 | Deployment | StatefulSet |
|---|---|---|
| Pod 이름 | 임의 Hash | 고정 순번 |
| 시작/종료 순서 | 일반적으로 중요하지 않음 | 순서 보장 가능 |
| 고정 DNS | 기본 제공 안 함 | Headless Service와 사용 |
| Pod별 PVC | 별도 설계 필요 | volumeClaimTemplates 지원 |
| 적합 대상 | Web, API | DB, Broker, Stateful App |
| 이번 프로젝트 | Nginx, PetClinic | MySQL |

---

## 23. StatefulSet Replica를 늘리면 MySQL 복제가 되는가

아니다.

```yaml
replicas: 3
```

으로 변경하면 MySQL Pod 3개와 PVC 3개가 생성될 수 있다.

```text
mysql-0
mysql-1
mysql-2
```

그러나 이것만으로 다음이 자동 구성되지는 않는다.

- Primary/Replica 관계
- 데이터 복제
- Failover
- Leader Election
- 데이터 충돌 방지

MySQL 복제를 위해서는 추가 구성이 필요하다.

예:

```text
MySQL Operator
InnoDB Cluster
Group Replication
Primary/Replica 설정
```

이번 프로젝트에서는 MySQL Replica를 1개로 유지했다.

---

## 24. 데이터 영속성 테스트

이번 프로젝트에서는 다음 절차로 데이터 영속성을 검증했다.

### 24.1 테스트 전 데이터 생성

PetClinic Web UI에서 Owner 데이터를 추가했다.

### 24.2 MySQL Pod 삭제

```bash
kubectl delete pod mysql-0 \
  -n petclinic
```

### 24.3 Pod 상태 관찰

```bash
watch -n 2 \
  'kubectl get pods -n petclinic -o wide'
```

관찰 흐름:

```text
mysql-0 Terminating
→ mysql-0 ContainerCreating
→ mysql-0 Running
```

### 24.4 데이터 확인

브라우저에서 기존 Owner 데이터가 유지되는지 확인했다.

결과:

```text
Pod 삭제
→ Pod 재생성
→ PVC 재연결
→ EBS 데이터 유지
→ Owner 데이터 유지
```

이 테스트를 통해 다음을 확인했다.

```text
Pod는 일시적
데이터는 영구 Volume에 저장
```

---

## 25. PVC와 Pod 삭제의 차이

### Pod만 삭제

```bash
kubectl delete pod mysql-0 \
  -n petclinic
```

결과:

```text
StatefulSet이 Pod 재생성
기존 PVC 유지
기존 EBS 유지
데이터 유지
```

### StatefulSet 삭제

```bash
kubectl delete statefulset mysql \
  -n petclinic
```

기본적으로 StatefulSet이 삭제돼도 PVC는 자동 삭제되지 않는 경우가 많다.

하지만 실제 동작은 StatefulSet PVC Retention 설정과 Kubernetes 버전, 삭제 방식에 따라 확인해야 한다.

### PVC 삭제

```bash
kubectl delete pvc mysql-data-mysql-0 \
  -n petclinic
```

현재 StorageClass:

```yaml
reclaimPolicy: Delete
```

이므로 PV와 실제 EBS Volume이 삭제될 수 있다.

운영 데이터에는 매우 위험한 명령이다.

---

## 26. reclaimPolicy

StorageClass 또는 PV의 Reclaim Policy는 PVC가 삭제됐을 때 실제 스토리지를 어떻게 처리할지 결정한다.

### Delete

```text
PVC 삭제
→ PV 삭제
→ 실제 EBS 삭제 가능
```

장점:

- 실습 환경 정리 편리
- 불필요한 EBS 비용 방지

단점:

- 실수로 PVC를 삭제하면 데이터 손실 가능

### Retain

```text
PVC 삭제
→ PV Released
→ 실제 EBS 유지
```

장점:

- 데이터 보호
- 수동 복구 가능성

단점:

- 수동 정리 필요
- 사용하지 않는 EBS 비용 발생 가능

### 이번 프로젝트

```yaml
reclaimPolicy: Delete
```

학습 환경의 비용과 정리 편의를 고려한 설정이다.

운영 데이터베이스에서는 `Retain`과 백업 정책을 함께 검토해야 한다.

---

## 27. allowVolumeExpansion

이번 StorageClass는 다음 설정을 사용한다.

```yaml
allowVolumeExpansion: true
```

PVC 용량을 더 크게 변경할 수 있도록 허용한다.

예:

```yaml
resources:
  requests:
    storage: 20Gi
```

기존 10Gi PVC를 20Gi로 확장할 수 있다.

주의:

- 일반적으로 축소는 지원되지 않음
- File System 확장 과정이 필요할 수 있음
- Workload와 CSI Driver 지원 상태 확인 필요
- 변경 전 백업 필요

---

## 28. MySQL 백업과 영속성은 다르다

PVC와 EBS가 있다고 해서 백업이 완료된 것은 아니다.

```text
영속성
=
Pod 삭제에도 데이터 유지

백업
=
데이터를 별도 위치에 복사해 복구 가능
```

EBS Volume 자체가 손상되거나 PVC가 삭제되면 데이터가 사라질 수 있다.

운영 환경에서는 다음을 고려해야 한다.

- MySQL Dump
- EBS Snapshot
- AWS Backup
- 정기 복구 테스트
- Point-in-Time Recovery가 필요한 경우 RDS/Aurora 검토

---

## 29. EBS와 EFS 비교

| 항목 | EBS | EFS |
|---|---|---|
| 저장 형태 | Block Storage | Network File System |
| AZ | 특정 AZ 종속 | Multi-AZ 접근 가능 |
| 일반 Access Mode | ReadWriteOnce | ReadWriteMany 가능 |
| 성능 특성 | DB와 Block I/O에 적합 | 공유 파일에 적합 |
| Pod 여러 개 동시 공유 | 제한적 | 가능 |
| 이번 프로젝트 | MySQL 데이터 | 사용하지 않음 |

MySQL 데이터 저장에는 EBS가 더 자연스럽다.

Nginx 여러 Pod가 같은 정적 파일을 공유하는 구조라면 EFS를 검토할 수 있다.

---

## 30. EBS와 RDS 비교

이번 프로젝트는 학습 목적으로 MySQL을 StatefulSet으로 운영했다.

### Kubernetes MySQL + EBS

장점:

- StatefulSet, PVC, PV, CSI 학습 가능
- Kubernetes 내부 DB 운영 경험
- Pod 재생성과 Volume 재연결 실습 가능

단점:

- DB 백업 직접 구성
- 복제 직접 구성
- 장애 조치 직접 구성
- 업그레이드 직접 수행
- AZ 장애 대응 제한
- 운영 복잡성 증가

### Amazon RDS

장점:

- 자동 백업
- Multi-AZ
- 패치와 유지관리 자동화
- Monitoring 통합
- 장애 조치 기능

단점:

- Kubernetes 스토리지 학습 범위 감소
- 비용 증가 가능
- 관리형 서비스 제약

운영 환경에서는 일반적으로 RDS 또는 Aurora가 더 적절할 수 있다.

---

## 31. 장애 시나리오별 동작

### 31.1 MySQL Container Process 장애

```text
Liveness Probe 실패
→ Container 재시작
→ 동일 Pod와 동일 Volume 사용
```

### 31.2 MySQL Pod 삭제

```text
StatefulSet Desired Replica 1
→ mysql-0 재생성
→ 기존 PVC 재연결
```

### 31.3 Worker Node 장애

```text
mysql-0 종료
→ Scheduler가 새 Node 탐색
→ 기존 EBS와 같은 AZ Node 필요
→ EBS Attach
→ mysql-0 재생성
```

같은 AZ에 적절한 Worker Node가 없으면 Pending 상태가 될 수 있다.

### 31.4 PVC 삭제

```text
PVC 삭제
→ Reclaim Policy Delete
→ PV/EBS 삭제 가능
→ 데이터 손실 위험
```

### 31.5 AZ 전체 장애

단일 AZ EBS는 다른 AZ Worker Node에 바로 연결할 수 없다.

이번 구성만으로는 AZ 전체 장애에 대한 DB 고가용성을 보장하지 못한다.

---

## 32. 확인 명령어

### StorageClass 확인

```bash
kubectl get storageclass
```

```bash
kubectl describe storageclass gp3
```

### PVC 확인

```bash
kubectl get pvc \
  -n petclinic
```

```bash
kubectl describe pvc mysql-data-mysql-0 \
  -n petclinic
```

### PV 확인

```bash
kubectl get pv
```

```bash
kubectl describe pv <PV_NAME>
```

### StatefulSet 확인

```bash
kubectl get statefulset mysql \
  -n petclinic
```

```bash
kubectl describe statefulset mysql \
  -n petclinic
```

### Pod Mount 확인

```bash
kubectl describe pod mysql-0 \
  -n petclinic
```

### MySQL 파일 시스템 확인

```bash
kubectl exec -n petclinic mysql-0 -- \
  df -h /var/lib/mysql
```

### CSI Driver 확인

```bash
kubectl get csidriver
```

```bash
kubectl get pods \
  -n kube-system \
  | grep ebs-csi
```

---

## 33. 자주 발생하는 문제

### 33.1 PVC가 Pending 상태

가능한 원인:

- EBS CSI Driver 미설치
- StorageClass 이름 불일치
- IAM 권한 부족
- Worker Node Scheduling 실패
- AZ 제약 충돌

확인:

```bash
kubectl describe pvc mysql-data-mysql-0 \
  -n petclinic
```

```bash
kubectl get events \
  -n petclinic \
  --sort-by=.lastTimestamp
```

---

### 33.2 Pod가 ContainerCreating에서 멈춤

가능한 원인:

- EBS Attach 실패
- Volume Mount 실패
- File System 오류
- Node와 EBS AZ 불일치

확인:

```bash
kubectl describe pod mysql-0 \
  -n petclinic
```

Event에서 다음 메시지를 확인한다.

```text
FailedAttachVolume
FailedMount
Multi-Attach error
```

---

### 33.3 UnauthorizedOperation

예:

```text
UnauthorizedOperation
AccessDenied
```

원인:

```text
EBS CSI Driver IAM Role 권한 부족
Pod Identity Association 오류
```

확인:

```bash
aws eks list-pod-identity-associations \
  --cluster-name petclinic-cluster \
  --region ap-northeast-2
```

---

### 33.4 Multi-Attach Error

EBS Volume이 이미 다른 Node에 연결되어 있는데 새 Node에 동시에 연결하려고 할 때 발생할 수 있다.

```text
Multi-Attach error for volume
```

대응:

- 기존 Node의 Volume Detach 확인
- 이전 Pod가 완전히 종료됐는지 확인
- 강제 삭제를 남용하지 않음
- AWS 콘솔에서 Attachment 상태 확인

---

### 33.5 잘못된 StorageClass

StatefulSet에서 다음 값이 실제 StorageClass와 다르면 PVC가 Pending될 수 있다.

```yaml
storageClassName: gp3
```

확인:

```bash
kubectl get storageclass gp3
```

---

## 34. 이번 프로젝트에서 확인한 결과

| 검증 항목 | 결과 |
|---|---|
| EBS CSI Driver Controller | 정상 |
| EBS CSI Driver Node Pod | Worker Node 3대에서 정상 |
| StorageClass | `gp3` 생성 |
| Volume Binding Mode | `WaitForFirstConsumer` |
| PVC | `mysql-data-mysql-0` Bound |
| PV | 자동 생성 및 Bound |
| EBS | gp3 10Gi 생성 |
| MySQL Mount Path | `/var/lib/mysql` |
| MySQL Pod 삭제 | 재생성 성공 |
| PVC 재연결 | 성공 |
| Owner 데이터 | 유지 |
| MySQL Replica | 1개 유지 |

---

## 35. 운영 환경 개선안

### 35.1 Reclaim Policy 검토

현재:

```text
Delete
```

운영 환경:

```text
Retain 검토
```

### 35.2 Snapshot과 Backup 구성

- 정기 EBS Snapshot
- MySQL Logical Backup
- AWS Backup
- 실제 Restore 테스트

### 35.3 DB 고가용성

- Amazon RDS Multi-AZ
- Amazon Aurora
- MySQL Operator
- InnoDB Cluster

### 35.4 AZ 장애 대응

현재 단일 EBS는 한 AZ에 종속된다.

운영 환경에서는 관리형 DB나 복제 기반 구조를 고려해야 한다.

### 35.5 Secret 관리

MySQL Password를 Kubernetes Secret만으로 관리하기보다 다음을 고려한다.

```text
AWS Secrets Manager
+
External Secrets Operator
```

---

## 36. 면접 예상 질문

### Q1. PV와 PVC의 차이는 무엇인가

PVC는 애플리케이션이 요청하는 저장 공간이고, PV는 Kubernetes가 실제 저장 공간을 추상화해 표현한 리소스다.

이번 프로젝트에서는 PVC가 생성되면 EBS CSI Driver가 EBS Volume을 생성하고 이에 대응하는 PV를 자동 생성했다.

---

### Q2. StorageClass는 무엇인가

StorageClass는 동적 스토리지 생성 규칙이다.

이번 프로젝트에서는 `ebs.csi.aws.com` Provisioner를 사용하는 `gp3` StorageClass를 생성했다.

---

### Q3. 왜 WaitForFirstConsumer를 사용했는가

EBS는 특정 AZ에 종속되기 때문이다.

Pod가 배치될 Worker Node의 AZ를 먼저 고려한 뒤 같은 AZ에 EBS를 생성하도록 하기 위해 사용했다.

---

### Q4. Pod를 삭제해도 데이터가 유지된 이유는 무엇인가

MySQL 데이터가 Pod의 임시 파일 시스템이 아니라 PVC, PV, EBS에 저장됐기 때문이다.

새 `mysql-0` Pod가 기존 PVC를 다시 연결해 같은 데이터를 사용했다.

---

### Q5. StatefulSet Replica를 늘리면 MySQL 복제가 되는가

아니다.

Pod와 PVC만 여러 개 생성될 뿐, MySQL Primary/Replica 구성이나 데이터 복제는 자동으로 만들어지지 않는다.

---

### Q6. 동적 프로비저닝과 정적 프로비저닝의 차이는 무엇인가

정적 프로비저닝은 관리자가 EBS와 PV를 미리 생성한다.

동적 프로비저닝은 PVC 요청을 기반으로 StorageClass와 CSI Driver가 EBS와 PV를 자동 생성한다.

---

### Q7. EBS가 다른 AZ의 Node로 이동할 수 있는가

EBS Volume은 생성된 AZ에 종속된다.

다른 AZ의 Worker Node에는 직접 연결할 수 없다.

---

### Q8. PVC를 삭제하면 데이터가 어떻게 되는가

현재 `reclaimPolicy: Delete`이므로 PV와 실제 EBS Volume도 삭제될 수 있다.

운영 환경에서는 Retain 정책과 Backup을 함께 고려해야 한다.

---

### Q9. EBS CSI Driver는 왜 필요한가

Kubernetes가 CSI 표준을 통해 Amazon EBS Volume을 생성, 연결, 마운트, 삭제할 수 있도록 하기 위해 필요하다.

---

### Q10. Kubernetes에서 DB를 직접 운영한 이유는 무엇인가

StatefulSet, Headless Service, PVC, PV, StorageClass, EBS CSI Driver의 관계를 학습하기 위해서다.

운영 환경에서는 RDS나 Aurora 같은 관리형 데이터베이스가 더 적합할 수 있다.

---

## 37. 핵심 요약

```text
StorageClass
=
스토리지 생성 규칙

PVC
=
애플리케이션의 저장 공간 요청

PV
=
Kubernetes가 표현하는 실제 저장 공간

EBS
=
AWS의 실제 Block Storage

EBS CSI Driver
=
Kubernetes와 EBS를 연결하는 구성 요소
```

이번 프로젝트의 최종 구조:

```text
mysql-0 StatefulSet Pod
  │
  ▼
/var/lib/mysql
  │
  ▼
PVC: mysql-data-mysql-0
  │
  ▼
PV
  │
  ▼
EBS gp3 10Gi
```

핵심 검증 결과:

```text
mysql-0 삭제
→ StatefulSet 재생성
→ 기존 PVC 재연결
→ EBS 데이터 유지
→ Owner 데이터 유지
```

이번 실습을 통해 다음을 확인했다.

```text
Pod는 교체될 수 있다.
PVC와 EBS는 Pod와 분리되어 데이터를 유지한다.
StatefulSet은 고정된 Pod 식별자와 전용 PVC를 관리한다.
EBS는 AZ에 종속되므로 Scheduling과 장애 복구에 제약이 있다.
영속성은 백업과 동일하지 않다.
```
