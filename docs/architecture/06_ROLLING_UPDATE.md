# 06. Kubernetes Rolling Update와 Rollback

## Spring PetClinic Deployment의 무중단 교체, Revision 관리, 장애 복구 이해

이 문서는 PetClinic EKS 3-Tier 프로젝트에서 수행한 **Rolling Update와 Rollback 실습**을 바탕으로 Kubernetes Deployment의 배포 동작을 정리한 문서다.

이번 프로젝트에서 실제로 확인한 흐름은 다음과 같다.

```text
기존 이미지
petclinic:v2.0

↓

Deployment의 Pod Template 변경

↓

새 ReplicaSet 생성

↓

새 Pod 생성

↓

Startup / Readiness Probe 통과

↓

Service Endpoint에 새 Pod 편입

↓

기존 Pod 순차 종료

↓

petclinic:v3.0 배포 완료

↓

kubectl rollout undo

↓

이전 Revision의 Pod Template 복원

↓

petclinic:v2.0으로 Rollback
```

실습에서는 애플리케이션 기능을 바꾸지 않고 기존 `v2.0` 이미지에 `v3.0` 태그를 추가했다.

따라서 이번 실습의 목적은 기능 변경 검증이 아니라 다음 메커니즘을 직접 관찰하는 것이었다.

```text
Deployment Revision 생성
ReplicaSet 교체
RollingUpdate 전략
Readiness 기반 트래픽 전환
Rollout 상태 확인
이전 Revision Rollback
```

---

# 0. 문서의 기준과 범위

## 0.1 프로젝트에서 직접 검증한 사실

Day 4 작업 일지를 기준으로 다음 항목을 직접 검증했다.

| 항목 | 검증 결과 |
|---|---|
| 기존 이미지 | `petclinic:v2.0` |
| 배포 대상 이미지 | `petclinic:v3.0` |
| 업데이트 명령 | `kubectl set image` |
| 업데이트 방식 | Deployment RollingUpdate |
| 관찰 대상 | ReplicaSet, Pod |
| 완료 확인 | `kubectl rollout status` |
| Rollback | `kubectl rollout undo` |
| Rollback 결과 | `v2.0` 복귀 |
| 부가 검증 | Deployment Pod 삭제 후 Self Healing |
| HPA 상태 | 최소 2개, 최대 6개 |

## 0.2 프로젝트 문서에 정의된 배포 전략

프로젝트 참고 매니페스트에는 다음과 같은 Deployment 전략이 정의되어 있다.

```yaml
spec:
  replicas: 2
  revisionHistoryLimit: 3

  strategy:
    type: RollingUpdate
    rollingUpdate:
      maxSurge: 1
      maxUnavailable: 0
```

이 설정의 의미는 다음과 같다.

```text
기본 Replica
2개

업데이트 중 추가 허용
최대 1개

업데이트 중 사용 불가 허용
0개

따라서
기존 가용 Pod를 유지한 상태에서
새 Pod를 1개씩 준비
```

## 0.3 이 문서가 다루는 내용

이 문서는 다음 범위를 다룬다.

- Deployment와 ReplicaSet 관계
- Pod Template 변경과 Revision 생성
- RollingUpdate와 Recreate 전략
- `maxSurge`와 `maxUnavailable`
- Startup, Readiness, Liveness Probe
- Service Endpoint 전환
- Rolling Update 실습
- Rollout History와 Rollback
- HPA, Self Healing과의 관계
- 배포 장애 분석
- 운영 환경 개선안
- 실무 명령어와 면접 질문

---

# Part 1. Rolling Update 기본 원리

# 1. Rolling Update란 무엇인가

Rolling Update는 기존 Pod를 한 번에 모두 종료하지 않고, 새 버전 Pod를 점진적으로 생성하면서 기존 Pod를 순차적으로 교체하는 배포 방식이다.

```text
기존 상태

v2 Pod A
v2 Pod B

↓

업데이트 시작

v2 Pod A
v2 Pod B
v3 Pod C 생성

↓

v3 Pod C Ready

↓

v2 Pod A 종료

↓

v3 Pod D 생성

↓

v3 Pod D Ready

↓

v2 Pod B 종료

↓

완료

v3 Pod C
v3 Pod D
```

핵심은 **새 Pod가 준비되기 전에 기존 가용 Pod를 성급하게 제거하지 않는 것**이다.

---

# 2. 왜 Rolling Update가 필요한가

애플리케이션을 새 버전으로 배포할 때 기존 Pod를 전부 종료한 뒤 새 Pod를 시작하면 서비스 공백이 생길 수 있다.

```text
기존 Pod 전체 종료

↓

Service Endpoint 0개

↓

새 Pod 시작 대기

↓

사용자 요청 실패
```

Rolling Update는 이 공백을 줄이기 위해 사용한다.

```text
기존 Pod 유지

↓

새 Pod 준비

↓

Ready 확인

↓

기존 Pod 일부 종료
```

Rolling Update가 제공하는 핵심 가치는 다음과 같다.

- 서비스 가용성 유지
- 점진적 교체
- 문제 발생 시 진행 상태 확인
- 이전 Revision으로 복구 가능
- 배포 중 장애 범위 축소

---

# 3. Deployment는 Pod를 직접 관리하는가

Deployment는 일반적으로 Pod를 직접 생성하고 유지하지 않는다.

```text
Deployment
    │
    ▼
ReplicaSet
    │
    ▼
Pod
```

각 객체의 역할은 다음과 같다.

| 객체 | 역할 |
|---|---|
| Deployment | 배포 전략과 Pod Template 관리 |
| ReplicaSet | 특정 Pod Template의 Replica 수 유지 |
| Pod | 실제 애플리케이션 컨테이너 실행 |

Rolling Update 중에는 보통 두 ReplicaSet이 동시에 존재한다.

```text
Deployment/petclinic
        │
        ├── Old ReplicaSet
        │      └── v2.0 Pod
        │
        └── New ReplicaSet
               └── v3.0 Pod
```

Deployment Controller는 새 ReplicaSet을 증가시키고 기존 ReplicaSet을 감소시키며 교체를 수행한다.

---

# 4. Pod Template이란 무엇인가

Deployment의 `spec.template`은 새 Pod를 만들 때 사용할 설계도다.

```yaml
spec:
  template:
    metadata:
      labels:
        app.kubernetes.io/name: petclinic

    spec:
      containers:
        - name: petclinic
          image: ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0
```

다음과 같은 값이 Pod Template에 포함된다.

- Container Image
- Environment Variable
- Label
- Annotation
- Resource Request와 Limit
- Probe
- Volume과 VolumeMount
- SecurityContext
- Scheduling 설정

Pod Template이 바뀌면 Deployment는 새로운 ReplicaSet을 만든다.

---

# 5. 무엇이 Rolling Update를 발생시키는가

Deployment의 Pod Template이 바뀌면 새 Rollout이 시작된다.

대표적인 변경은 다음과 같다.

```text
Container Image 변경
Environment Variable 변경
Pod Label 변경
Pod Annotation 변경
Resource 설정 변경
Probe 설정 변경
VolumeMount 변경
SecurityContext 변경
```

예:

```bash
kubectl set image deployment/petclinic \
  petclinic=ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0 \
  -n petclinic
```

이 명령은 Deployment의 다음 값을 바꾼다.

```text
spec.template.spec.containers[].image
```

따라서 새 ReplicaSet과 새 Revision이 생성된다.

---

# 6. 무엇은 새 Rolling Update를 발생시키지 않는가

Deployment의 모든 변경이 새 ReplicaSet을 만드는 것은 아니다.

예를 들어 Deployment 자체의 Replica 수만 바꾸는 작업은 기존 Pod Template을 바꾸지 않는다.

```bash
kubectl scale deployment/petclinic \
  --replicas=4 \
  -n petclinic
```

이 경우 일반적으로 기존 ReplicaSet의 Replica 수만 조정한다.

```text
Pod Template
변경 없음

↓

새 ReplicaSet
생성하지 않음

↓

기존 ReplicaSet
Replica 증가
```

반면 다음 명령은 Pod Template Annotation을 변경하므로 새 Rollout을 발생시킨다.

```bash
kubectl rollout restart deployment/petclinic \
  -n petclinic
```

---

# 7. `kubectl rollout restart`의 의미

`kubectl rollout restart`는 Container Image를 바꾸지 않고도 Pod Template에 재시작용 Annotation을 기록해 새 Rollout을 유도한다.

```text
Image
변경 없음

Pod Template Annotation
변경

↓

새 ReplicaSet 생성

↓

Pod 순차 재생성
```

사용 예:

```bash
kubectl rollout restart deployment/petclinic \
  -n petclinic
```

주요 사용 상황:

- 외부 Secret 동기화 후 Pod 재기동
- 같은 이미지로 전체 Pod 재생성
- 일시적인 애플리케이션 상태 초기화
- ConfigMap 변경 후 재기동이 필요한 구조

단, ConfigMap이나 Secret 내용만 변경했다고 해서 항상 Deployment Rollout이 자동 발생하는 것은 아니다.

---

# 8. Deployment Revision이란 무엇인가

Deployment가 새로운 Pod Template을 생성할 때 Rollout Revision이 증가한다.

```text
Revision 1
v1.0

Revision 2
v2.0

Revision 3
v3.0
```

확인:

```bash
kubectl rollout history deployment/petclinic \
  -n petclinic
```

특정 Revision 확인:

```bash
kubectl rollout history deployment/petclinic \
  -n petclinic \
  --revision=2
```

Revision은 Rollback의 기준점으로 사용된다.

---

# 9. ReplicaSet 이름과 Pod Template Hash

Deployment가 만든 ReplicaSet 이름에는 일반적으로 Pod Template Hash가 포함된다.

예:

```text
petclinic-7b8f7d9f45
petclinic-5fd6bcf9d8
```

개념적으로 다음 흐름으로 이해할 수 있다.

```text
Pod Template 내용

↓

Hash 계산

↓

pod-template-hash Label

↓

새 ReplicaSet 구분
```

이미지나 Probe처럼 Pod Template 내용이 바뀌면 Hash도 달라지고 새 ReplicaSet이 만들어진다.

---

# 10. Deployment Controller의 Reconciliation

Rolling Update도 Kubernetes Controller Pattern으로 수행된다.

```text
Desired State

Deployment Template = v3.0
Replica = 2

↓

Current State

v2.0 Pod = 2
v3.0 Pod = 0

↓

Deployment Controller

↓

새 ReplicaSet Scale Up
기존 ReplicaSet Scale Down

↓

Desired State 달성
```

Controller는 한 번 명령을 실행하고 끝나는 것이 아니라 현재 상태를 반복적으로 확인한다.

---

# 11. RollingUpdate와 Recreate 비교

Deployment는 대표적으로 두 가지 배포 전략을 지원한다.

```yaml
strategy:
  type: RollingUpdate
```

또는

```yaml
strategy:
  type: Recreate
```

## 11.1 RollingUpdate

```text
새 Pod 생성
→ Ready 확인
→ 기존 Pod 종료
```

장점:

- 서비스 중단 최소화
- 점진적 교체
- 다중 Replica 애플리케이션에 적합

주의점:

- 일정 시간 동안 구버전과 신버전이 공존
- 추가 Cluster 자원 필요
- DB Schema와 API 호환성 고려 필요

## 11.2 Recreate

```text
기존 Pod 전체 종료
→ 새 Pod 전체 생성
```

장점:

- 두 버전이 동시에 실행되지 않음
- 상호 배타적 실행이 필요한 애플리케이션에 단순함

단점:

- 서비스 중단 가능
- 새 Pod 기동 실패 시 공백이 길어짐

## 11.3 이번 프로젝트의 선택

Spring PetClinic Application Tier는 Stateless Deployment이므로 RollingUpdate 전략이 적합하다.

MySQL은 StatefulSet으로 운영하며 Application Deployment처럼 단순 교체 대상으로 보지 않았다.

---

# Part 2. RollingUpdate 전략 값 이해

# 12. `maxSurge`란 무엇인가

`maxSurge`는 업데이트 중 원래 Replica 수보다 얼마나 많은 Pod를 추가로 생성할 수 있는지 지정한다.

프로젝트 설정:

```yaml
rollingUpdate:
  maxSurge: 1
```

기본 Replica가 2라면 업데이트 중 최대 Pod 수는 다음과 같다.

```text
Desired Replica
2

maxSurge
1

업데이트 중 최대
3
```

따라서 다음 상태가 가능하다.

```text
v2 Pod 2개
+
v3 Pod 1개
=
총 3개
```

---

# 13. `maxUnavailable`이란 무엇인가

`maxUnavailable`은 업데이트 중 Desired Replica 중 사용 불가능한 상태를 얼마나 허용할지 지정한다.

프로젝트 설정:

```yaml
rollingUpdate:
  maxUnavailable: 0
```

Replica가 2일 때 최소 가용 Pod 수는 다음과 같다.

```text
Desired Replica
2

maxUnavailable
0

최소 Available
2
```

즉 새 Pod가 Ready가 되기 전에는 기존 가용 Pod를 줄이지 않는 방향으로 동작한다.

---

# 14. 프로젝트 설정 조합 해석

프로젝트 설정:

```yaml
rollingUpdate:
  maxSurge: 1
  maxUnavailable: 0
```

동작:

```text
초기
v2 = 2
v3 = 0
Available = 2

↓

새 Pod 생성
v2 = 2
v3 = 1
Available = 2

↓

v3 Ready
Available = 3

↓

기존 v2 하나 종료
v2 = 1
v3 = 1
Available = 2

↓

다음 v3 생성
v2 = 1
v3 = 2
Available = 2

↓

v3 Ready

↓

마지막 v2 종료
v2 = 0
v3 = 2
Available = 2
```

이 설정은 가용성을 우선하는 대신 업데이트 중 추가 Pod를 실행할 Cluster 여유 자원이 필요하다.

---

# 15. `maxSurge`와 `maxUnavailable`은 정수와 비율을 사용할 수 있다

예:

```yaml
rollingUpdate:
  maxSurge: 25%
  maxUnavailable: 25%
```

또는:

```yaml
rollingUpdate:
  maxSurge: 1
  maxUnavailable: 0
```

정수는 Pod 수를 직접 의미한다.

비율은 Desired Replica를 기준으로 계산된다.

작은 Replica에서는 반올림 규칙의 영향이 커질 수 있으므로 실제 결과를 확인해야 한다.

---

# 16. Replica 2개에서 전략 값 비교

| 설정 | 업데이트 특성 |
|---|---|
| `maxSurge: 1`, `maxUnavailable: 0` | 최대 3개, 가용 Pod 2개 유지 |
| `maxSurge: 0`, `maxUnavailable: 1` | 추가 Pod 없이 기존 1개 제거 후 교체 |
| `maxSurge: 1`, `maxUnavailable: 1` | 빠를 수 있지만 가용 Pod 감소 허용 |
| `maxSurge: 100%`, `maxUnavailable: 0` | 자원은 많이 쓰지만 새 Replica를 빠르게 준비 가능 |

이번 프로젝트는 다음 방향을 선택했다.

```text
속도보다
가용성 우선
```

---

# 17. HPA로 Replica가 6개일 때의 해석

HPA가 PetClinic을 6개까지 확장한 상태에서 같은 전략을 사용한다고 가정한다.

```text
Desired Replica
6

maxSurge
1

업데이트 중 최대 Pod
7

maxUnavailable
0

최소 Available Pod
6
```

즉 업데이트 중 Worker Node에는 7번째 PetClinic Pod를 배치할 여유가 필요할 수 있다.

만약 CPU와 Memory가 부족하면 새 Pod가 Pending 상태에 머물고 Rollout이 진행되지 않을 수 있다.

---

# 18. 가용성과 Cluster 여유 자원의 관계

`maxUnavailable: 0`은 가용성에는 유리하지만 무료 안전장치는 아니다.

```text
새 Pod를 먼저 띄워야 함

↓

추가 CPU 필요
추가 Memory 필요
추가 Pod IP 필요
Scheduling 가능한 Node 필요
```

따라서 운영 환경에서는 다음을 함께 확인해야 한다.

- Worker Node CPU 여유
- Worker Node Memory 여유
- VPC CNI가 할당할 Pod IP 여유
- TopologySpreadConstraint
- NodeSelector와 Taint
- ResourceQuota
- LimitRange

---

# 19. `minReadySeconds`

`minReadySeconds`는 새 Pod가 Ready가 된 후 Available로 인정되기까지 최소 유지해야 하는 시간을 지정한다.

예:

```yaml
spec:
  minReadySeconds: 10
```

흐름:

```text
Readiness Probe 성공

↓

10초 동안 Ready 유지

↓

Available로 인정
```

애플리케이션이 기동 직후 잠깐 정상처럼 보였다가 불안정해지는 경우 보호막이 될 수 있다.

프로젝트 실습에서 필수로 사용한 값은 아니지만 운영 환경에서 고려할 수 있다.

---

# 20. `progressDeadlineSeconds`

`progressDeadlineSeconds`는 Deployment Rollout이 진척되지 않는 상태를 얼마나 기다릴지 지정한다.

예:

```yaml
spec:
  progressDeadlineSeconds: 600
```

새 Pod가 계속 Ready가 되지 않으면 Deployment 상태에서 진행 실패를 확인할 수 있다.

```text
ProgressDeadlineExceeded
```

이 값이 Rollback을 자동으로 실행한다는 뜻은 아니다.

문제를 감지하고 운영자 또는 배포 시스템이 대응할 수 있도록 상태를 제공한다.

---

# 21. `revisionHistoryLimit`

프로젝트 참고 매니페스트:

```yaml
spec:
  revisionHistoryLimit: 3
```

이는 Rollback을 위해 보존할 이전 ReplicaSet 수를 제한한다.

```text
최근 Revision 일부
보존

너무 오래된 ReplicaSet
정리
```

값이 너무 작으면 오래된 Revision으로 돌아갈 수 없다.

값이 너무 크면 사용하지 않는 ReplicaSet 객체가 많이 남는다.

---

# 22. Deployment를 Pause하고 Resume하기

여러 설정을 한 번에 변경하면서 중간 Revision 생성을 줄이고 싶다면 Rollout을 일시 중지할 수 있다.

Pause:

```bash
kubectl rollout pause deployment/petclinic \
  -n petclinic
```

변경:

```bash
kubectl set image deployment/petclinic \
  petclinic=ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0 \
  -n petclinic
```

Resume:

```bash
kubectl rollout resume deployment/petclinic \
  -n petclinic
```

단순 실습에서는 필요하지 않았지만 여러 Pod Template 변경을 묶을 때 사용할 수 있다.

---

# Part 3. Probe와 트래픽 전환

# 23. Readiness Probe가 중요한 이유

Rolling Update의 핵심은 새 Pod가 **실제로 요청을 처리할 준비가 되었는지** 판단하는 것이다.

Container가 Running이라고 해서 애플리케이션이 준비된 것은 아니다.

```text
Container Process 시작
≠
애플리케이션 준비 완료
```

Spring Boot는 다음 작업에 시간이 필요할 수 있다.

- JVM 시작
- Spring Context 초기화
- Bean 생성
- DB 연결
- Schema 확인
- 내부 Cache 준비

Readiness Probe는 새 Pod가 Service 트래픽을 받을 준비가 되었는지 판단한다.

---

# 24. 프로젝트의 Readiness Probe 구조

프로젝트 참고 매니페스트에는 다음 형태의 Readiness Probe가 사용된다.

```yaml
readinessProbe:
  httpGet:
    path: /actuator/health/readiness
    port: http

  periodSeconds: 10
  failureThreshold: 3
```

동작:

```text
Probe 성공

↓

Pod Ready = True

↓

Service EndpointSlice에 정상 Backend로 반영

↓

Nginx 또는 Service 요청 수신
```

Probe 실패:

```text
Pod Running
하지만 Ready = False

↓

Service 트래픽 제외

↓

기존 Pod 유지
```

---

# 25. Startup Probe의 역할

Spring Boot처럼 시작 시간이 긴 애플리케이션은 Startup Probe가 유용하다.

프로젝트 참고 매니페스트:

```yaml
startupProbe:
  httpGet:
    path: /actuator/health
    port: http

  failureThreshold: 40
  periodSeconds: 3
```

최대 허용 시작 시간의 개념:

```text
40회 × 3초
=
약 120초
```

Startup Probe가 성공하기 전에는 Liveness Probe가 성급하게 Container를 재시작하지 않도록 보호한다.

---

# 26. Liveness Probe의 역할

Liveness Probe는 애플리케이션 프로세스가 살아 있지만 정상 동작을 회복하지 못하는 상태를 감지한다.

```yaml
livenessProbe:
  httpGet:
    path: /actuator/health/liveness
    port: http

  periodSeconds: 15
  failureThreshold: 3
```

Readiness와 차이:

| Probe | 질문 | 실패 시 |
|---|---|---|
| Startup | 애플리케이션 시작이 완료됐는가 | 시작 대기 또는 재시작 |
| Readiness | 지금 요청을 받을 준비가 됐는가 | Service 트래픽 제외 |
| Liveness | 복구 불가능한 비정상 상태인가 | Container 재시작 |

---

# 27. 잘못된 Readiness Probe가 만드는 장애

Readiness Probe가 너무 느슨하면 아직 준비되지 않은 Pod가 트래픽을 받는다.

```text
Pod Ready 판정

↓

실제 DB 연결 미완료

↓

사용자 요청 오류
```

반대로 Probe가 너무 엄격하면 정상 Pod가 계속 Unready 상태에 머문다.

```text
새 Pod Ready 실패

↓

기존 Pod Scale Down 불가

↓

Rollout 정체
```

따라서 Health Endpoint는 다음 조건을 만족해야 한다.

- 애플리케이션 준비 상태를 정확히 반영
- 외부 의존성 장애를 어디까지 반영할지 명확
- 지나치게 느리거나 무거운 검사 금지
- 인증 없이 Cluster 내부 Probe가 접근 가능

---

# 28. Service와 EndpointSlice 전환

Service는 Deployment의 버전을 직접 알지 못한다.

Service는 Label Selector와 Ready Endpoint를 기준으로 트래픽을 전달한다.

```text
Service/was-service

↓

EndpointSlice

↓

Ready Pod IP 목록
```

Rolling Update 중에는 구버전과 신버전 Pod가 모두 Ready일 수 있다.

```text
EndpointSlice

10.0.x.10  v2 Ready
10.0.x.11  v2 Ready
10.0.x.20  v3 Ready
```

이 시간에는 두 버전으로 요청이 분산될 수 있다.

따라서 Rolling Update를 사용하는 애플리케이션은 일정 시간 구버전과 신버전이 공존해도 문제가 없어야 한다.

---

# 29. 이번 프로젝트의 요청 흐름과 Rolling Update

외부 요청 흐름:

```text
Client

↓

Route 53

↓

ALB

↓

Nginx Service

↓

Nginx Pod

↓

was-service

↓

PetClinic Pod
```

PetClinic Rolling Update 중에도 `was-service`는 Ready 상태의 PetClinic Pod에 요청을 전달한다.

```text
기존 v2 Ready Pod
+
새 v3 Ready Pod

↓

was-service Endpoint
```

ALB는 PetClinic Pod에 직접 연결되는 것이 아니라 Nginx Tier를 통해 접근하므로 Application Tier 교체와 ALB Target Group 교체는 별개의 계층에서 일어난다.

---

# 30. Graceful Termination이 필요한 이유

기존 Pod가 종료될 때 처리 중인 요청이 남아 있을 수 있다.

종료 흐름을 단순화하면 다음과 같다.

```text
Pod 종료 요청

↓

Endpoint에서 제외 진행

↓

Container에 SIGTERM 전달

↓

애플리케이션 종료 대기

↓

grace period 초과 시 강제 종료
```

Spring Boot와 Reverse Proxy 환경에서는 처리 중 요청이 갑자기 끊기지 않도록 종료 유예 시간을 고려해야 한다.

예:

```yaml
spec:
  terminationGracePeriodSeconds: 30
```

---

# 31. `preStop` Hook

필요한 경우 종료 전에 짧은 대기나 애플리케이션 종료 작업을 수행할 수 있다.

예시:

```yaml
lifecycle:
  preStop:
    exec:
      command:
        - sh
        - -c
        - sleep 10
```

목적:

```text
Endpoint 반영 시간 확보
+
진행 중 요청 정리 시간 확보
```

무조건 긴 `sleep`을 넣는 것은 해결책이 아니다.

Service, 애플리케이션 종료 방식, Load Balancer 연결 종료 시간을 함께 분석해야 한다.

---

# Part 4. 프로젝트 Rolling Update 실습

# 32. 실습 전 기준 상태

Rolling Update 전에 PetClinic Deployment와 Pod 상태를 확인한다.

```bash
kubectl get deployment petclinic \
  -n petclinic
```

Pod 확인:

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic \
  -o wide
```

ReplicaSet 확인:

```bash
kubectl get rs \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic
```

현재 이미지 확인:

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

실습 기준:

```text
Image
petclinic:v2.0

Pod
2개

HPA Minimum
2개
```

---

# 33. `v3.0` 이미지 태그 준비

Docker Host에서 기존 `v2.0` 이미지에 `v3.0` 태그를 추가했다.

공개 문서에서는 AWS Account ID를 Placeholder로 표현한다.

```bash
docker tag \
  ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0 \
  ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0
```

확인:

```bash
docker images | grep petclinic
```

실습에서는 두 태그가 같은 Image ID를 가리키는 것을 확인했다.

---

# 34. 같은 이미지에 다른 태그를 사용한 이유

이번 실습의 목표는 애플리케이션 기능 변경이 아니었다.

```text
목표
Rolling Update 메커니즘 관찰

필요한 변화
Deployment Pod Template의 Image 문자열 변경
```

따라서 동일한 이미지 내용에 새 태그를 부여했다.

```text
v2.0 Tag
→ Same Image ID

v3.0 Tag
→ Same Image ID
```

Deployment 관점에서는 이미지 문자열이 달라졌기 때문에 새 Pod Template과 ReplicaSet을 생성한다.

---

# 35. 이 실습이 실제 릴리스 검증과 다른 점

같은 Image ID를 사용했으므로 다음은 검증하지 않았다.

- 새 기능 정상 동작
- 애플리케이션 코드 차이
- 신규 DB Migration
- API 호환성
- 신버전 성능
- 신버전 장애

검증한 것은 다음이다.

- 새 ReplicaSet 생성
- Pod 교체 순서
- Readiness 기반 진행
- Rollout 완료 상태
- Rollback 동작

따라서 문서에는 이를 명확하게 구분해야 한다.

---

# 36. ECR 로그인 중 시간 오차 문제

`v3.0` 이미지를 Push하는 과정에서 다음 오류가 발생했다.

```text
InvalidSignatureException
Signature expired
password is empty
```

원인은 Docker Host 시스템 시간이 AWS 기준 시간과 크게 어긋난 것이었다.

확인:

```bash
date
timedatectl
```

NTP 활성화:

```bash
sudo timedatectl set-ntp true
```

Chrony 활성화:

```bash
sudo systemctl enable --now chronyd
sudo systemctl restart chronyd
sudo chronyc makestep
```

확인:

```bash
timedatectl
chronyc tracking
date
```

핵심 교훈:

```text
AWS API Signature
=
요청 시간에 민감

Host 시간 오차
→ 인증 실패 가능
```

이 문제는 Rolling Update 자체의 장애가 아니라 **이미지 공급 단계의 장애**였다.

---

# 37. ECR 로그인

시간 동기화 후 ECR에 로그인했다.

```bash
aws ecr get-login-password \
  --region ap-northeast-2 \
  | docker login \
    --username AWS \
    --password-stdin \
    ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com
```

확인할 항목:

- AWS CLI Credential
- Region
- ECR Repository 주소
- Host 시간
- Docker Daemon 상태

---

# 38. `v3.0` 이미지 Push

```bash
docker push \
  ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0
```

실습에서는 기존 Layer가 이미 ECR에 존재했으므로 일부 Layer가 재사용될 수 있다.

Push 후 확인:

```bash
aws ecr describe-images \
  --repository-name petclinic \
  --region ap-northeast-2
```

---

# 39. Deployment 이미지 변경

EKS Admin EC2에서 다음 명령을 실행했다.

```bash
kubectl set image deployment/petclinic \
  petclinic=ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0 \
  -n petclinic
```

명령 구조:

```text
deployment/petclinic
→ 변경 대상 Deployment

petclinic=
→ Container Name

.../petclinic:v3.0
→ 새 Container Image

-n petclinic
→ Namespace
```

Container 이름이 틀리면 이미지가 변경되지 않는다.

---

# 40. Rolling Update 실시간 관찰

ReplicaSet과 Pod를 함께 관찰했다.

```bash
watch -n 2 \
  'kubectl get rs,pods -n petclinic -l app.kubernetes.io/name=petclinic'
```

관찰된 흐름:

```text
기존 ReplicaSet 유지

↓

신규 ReplicaSet 생성

↓

신규 Pod 생성

↓

신규 Pod ContainerCreating

↓

신규 Pod Running

↓

신규 Pod Ready

↓

기존 Pod Terminating

↓

기존 ReplicaSet Scale Down
```

이 화면은 Rolling Update를 이해하는 데 가장 중요한 증거다.

---

# 41. `kubectl get deployment`의 열 해석

```bash
kubectl get deployment petclinic \
  -n petclinic
```

대표 열:

| 열 | 의미 |
|---|---|
| READY | Ready Replica / Desired Replica |
| UP-TO-DATE | 최신 Pod Template을 사용하는 Replica |
| AVAILABLE | 최소 준비 조건을 만족한 Replica |
| AGE | Deployment 생성 후 경과 시간 |

업데이트 중 예시:

```text
READY       2/2
UP-TO-DATE  1
AVAILABLE   2
```

의미:

```text
원하는 가용 Pod 2개는 유지
최신 버전 Pod는 아직 1개
```

---

# 42. Rollout 완료 확인

```bash
kubectl rollout status deployment/petclinic \
  -n petclinic \
  --timeout=5m
```

성공 결과:

```text
deployment "petclinic" successfully rolled out
```

이 명령은 단순히 명령 실행이 성공했는지가 아니라 Deployment가 새 상태로 진행되었는지 기다린다.

CI/CD에서는 배포 명령 뒤에 Rollout Status를 확인해야 한다.

---

# 43. 실제 이미지 확인

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

실습 결과:

```text
ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0
```

Pod별 이미지 확인:

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic \
  -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{.spec.containers[0].image}{"\n"}{end}'
```

---

# 44. 실제 Image ID 확인

Tag 문자열만 확인하면 실제 실행된 Artifact를 완전히 구분하기 어렵다.

Pod의 Image ID 확인:

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic \
  -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{.status.containerStatuses[0].imageID}{"\n"}{end}'
```

이 값으로 실제 Digest를 확인할 수 있다.

이번 실습에서는 `v2.0`과 `v3.0`이 같은 이미지 내용임을 인지한 상태에서 메커니즘만 검증했다.

---

# 45. ReplicaSet 상태 분석

```bash
kubectl get rs \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic
```

업데이트 완료 후 일반적인 모습:

```text
Old ReplicaSet
Desired 0
Current 0
Ready 0

New ReplicaSet
Desired 2
Current 2
Ready 2
```

기존 ReplicaSet은 즉시 삭제되지 않을 수 있다.

Rollback을 위해 `revisionHistoryLimit` 범위 안에서 보존된다.

---

# 46. Rollout History 확인

```bash
kubectl rollout history deployment/petclinic \
  -n petclinic
```

특정 Revision 상세 확인:

```bash
kubectl rollout history deployment/petclinic \
  -n petclinic \
  --revision=2
```

Revision에 변경 원인을 남기려면 배포 파이프라인, Git Commit, Image Tag 정책을 함께 관리하는 편이 좋다.

---

# 47. Rollback 수행

실습에서는 이전 Revision으로 되돌렸다.

```bash
kubectl rollout undo deployment/petclinic \
  -n petclinic
```

특정 Revision으로 되돌리려면:

```bash
kubectl rollout undo deployment/petclinic \
  -n petclinic \
  --to-revision=2
```

Rollback도 Pod를 즉시 덮어쓰는 것이 아니라 이전 Pod Template을 다시 적용하는 새로운 Rollout으로 이해해야 한다.

---

# 48. Rollback 상태 확인

```bash
kubectl rollout status deployment/petclinic \
  -n petclinic \
  --timeout=5m
```

ReplicaSet과 Pod 관찰:

```bash
watch -n 2 \
  'kubectl get rs,pods -n petclinic -l app.kubernetes.io/name=petclinic'
```

이미지 확인:

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

실습 결과:

```text
petclinic:v2.0
```

---

# 49. Rollback은 무엇을 되돌리는가

Deployment Rollback은 Deployment가 보존한 이전 Pod Template을 복원한다.

대상 예:

- Container Image
- Pod Template Label
- Pod Template Annotation
- Resource 설정
- Probe 설정
- Environment Variable 정의
- VolumeMount
- SecurityContext

하지만 Deployment 외부 리소스까지 자동 복구하는 것은 아니다.

---

# 50. Rollback이 자동으로 되돌리지 않는 것

다음은 Deployment Rollback만으로 복구되지 않을 수 있다.

- ConfigMap의 현재 데이터
- Secret의 현재 데이터
- Service 설정
- Ingress 설정
- HPA 설정
- NetworkPolicy
- DB Schema Migration
- 외부 AWS 리소스 변경
- ECR Image 삭제
- 애플리케이션이 이미 변경한 데이터

따라서 진짜 릴리스 Rollback은 애플리케이션과 데이터 변경 전체를 고려해야 한다.

---

# 51. 프로젝트 캡처 자료

Day 4에는 Rolling Update 증거 자료가 다음 파일명으로 정리되어 있다.

```text
day4-14-petclinic-v3-tag-push.png
day4-15-rolling-update-in-progress.png
day4-16-rolling-update-complete.png
```

문서 저장소에서는 다음과 같이 배치하는 구성이 자연스럽다.

```text
screenshots/
└── day4/
    ├── day4-14-petclinic-v3-tag-push.png
    ├── day4-15-rolling-update-in-progress.png
    └── day4-16-rolling-update-complete.png
```

Markdown 삽입 예:

```markdown
![PetClinic v3.0 ECR Push](../screenshots/day4/day4-14-petclinic-v3-tag-push.png)

![Rolling Update 진행](../screenshots/day4/day4-15-rolling-update-in-progress.png)

![Rolling Update 완료](../screenshots/day4/day4-16-rolling-update-complete.png)
```

실제 저장소 경로에 맞춰 상대 경로는 조정해야 한다.

---

# Part 5. Rolling Update 실패 시 동작

# 52. 새 Pod가 Ready가 되지 않으면

프로젝트 전략:

```yaml
maxSurge: 1
maxUnavailable: 0
```

새 Pod가 Ready가 되지 않으면 다음 상태가 될 수 있다.

```text
기존 v2 Pod 2개
Ready

새 v3 Pod 1개
NotReady

↓

기존 Pod 유지

↓

Rollout 정체
```

이 경우 서비스는 기존 Pod로 계속 제공될 수 있지만 새 버전 배포는 완료되지 않는다.

---

# 53. 존재하지 않는 이미지 태그

잘못된 태그 예:

```text
petclinic:v999.0
```

증상:

```text
ErrImagePull
ImagePullBackOff
```

확인:

```bash
kubectl get pods \
  -n petclinic
```

상세 확인:

```bash
kubectl describe pod <new-pod-name> \
  -n petclinic
```

ECR 확인:

```bash
aws ecr describe-images \
  --repository-name petclinic \
  --region ap-northeast-2
```

---

# 54. ECR 권한 문제

Worker Node 또는 Image Pull 경로에 권한 문제가 있으면 새 Pod가 이미지를 가져오지 못한다.

대표 증상:

```text
Failed to pull image
no basic auth credentials
403
AccessDenied
```

확인 포인트:

- ECR Repository 존재
- Image Tag 또는 Digest 존재
- Node IAM Role의 ECR Pull 권한
- Registry 주소와 Region
- Network 경로
- NAT Gateway 또는 VPC Endpoint 구성

---

# 55. Readiness Probe 실패

증상:

```text
Pod Running
READY 0/1

Deployment Rollout 미완료
```

확인:

```bash
kubectl describe pod <new-pod-name> \
  -n petclinic
```

로그:

```bash
kubectl logs <new-pod-name> \
  -n petclinic
```

Health Endpoint 직접 확인:

```bash
kubectl exec \
  -n petclinic \
  <debug-pod-name> \
  -- wget -qO- \
  http://<new-pod-ip>:8080/actuator/health/readiness
```

확인 항목:

- Path
- Port
- Spring Actuator Endpoint 활성화
- DB 연결
- Startup 시간
- NetworkPolicy
- Container Listen Address

---

# 56. Startup Probe 실패

Spring Boot 시작이 허용 시간보다 오래 걸리면 Container가 반복 재시작될 수 있다.

확인:

```bash
kubectl describe pod <new-pod-name> \
  -n petclinic
```

이벤트 예:

```text
Startup probe failed
Container failed startup probe
```

개선 방향:

- 실제 시작 시간 측정
- `failureThreshold × periodSeconds` 조정
- DB 준비 대기 확인
- JVM Resource 부족 확인
- Init Container 지연 확인

---

# 57. CrashLoopBackOff

새 버전이 기동 직후 종료되면 다음 상태가 나타날 수 있다.

```text
CrashLoopBackOff
```

확인:

```bash
kubectl logs <new-pod-name> \
  -n petclinic \
  --previous
```

상세:

```bash
kubectl describe pod <new-pod-name> \
  -n petclinic
```

대표 원인:

- Environment Variable 누락
- Secret Key 이름 오류
- DB 연결 실패
- JVM Memory 부족
- File Permission 오류
- Read-only Root Filesystem와 쓰기 경로 충돌
- Application Exception

---

# 58. Cluster 자원 부족

`maxSurge: 1`은 추가 Pod를 먼저 생성할 자원이 필요하다.

증상:

```text
Pending
```

확인:

```bash
kubectl describe pod <new-pod-name> \
  -n petclinic
```

대표 이벤트:

```text
Insufficient cpu
Insufficient memory
Too many pods
node(s) didn't match Pod's node affinity
```

Node 자원:

```bash
kubectl top nodes
```

Pod Request:

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{.spec.template.spec.containers[0].resources}{"\n"}'
```

---

# 59. VPC CNI Pod IP 부족

EKS에서 Pod가 VPC IP를 사용하는 구성에서는 새 Pod 생성에 IP가 필요하다.

증상 예:

```text
FailedCreatePodSandBox
failed to assign an IP address to container
```

확인:

```bash
kubectl describe pod <new-pod-name> \
  -n petclinic
```

CNI 로그:

```bash
kubectl logs \
  -n kube-system \
  daemonset/aws-node \
  -c aws-node
```

Rolling Update 중 Surge Pod를 고려해 Subnet과 Node의 IP 여유도 확인해야 한다.

---

# 60. TopologySpreadConstraint 때문에 Pending

프로젝트 참고 매니페스트는 Availability Zone 분산을 위해 다음 구조를 사용한다.

```yaml
topologySpreadConstraints:
  - maxSkew: 1
    topologyKey: topology.kubernetes.io/zone
    whenUnsatisfiable: ScheduleAnyway
```

`ScheduleAnyway`는 분산을 선호하지만 완전히 막지는 않는다.

운영 환경에서 `DoNotSchedule`을 사용하면 조건을 만족하지 못한 새 Pod가 Pending이 될 수 있다.

---

# 61. Init Container에서 DB 대기

프로젝트 참고 구조에는 PetClinic 시작 전 MySQL 연결을 기다리는 Init Container가 있다.

```text
wait-for-db

↓

mysql-0.mysql...:3306 확인

↓

DB 접근 가능

↓

PetClinic Container 시작
```

DB가 준비되지 않으면 새 Pod는 Init 단계에서 대기한다.

확인:

```bash
kubectl get pod <new-pod-name> \
  -n petclinic
```

Init Container 로그:

```bash
kubectl logs <new-pod-name> \
  -n petclinic \
  -c wait-for-db
```

이 경우 Deployment가 고장 난 것이 아니라 Application Dependency가 준비되지 않은 것이다.

---

# 62. ConfigMap 또는 Secret 불일치

신버전이 새로운 Environment Variable을 필요로 하지만 ConfigMap이나 Secret이 준비되지 않았다면 기동 실패가 발생할 수 있다.

배포 순서 예:

```text
ConfigMap / Secret 적용

↓

호환 가능한 DB 변경

↓

Deployment Image 변경
```

주의:

```text
Deployment Rollback
≠
ConfigMap 자동 Rollback
```

Git에서 리소스 버전을 함께 관리해야 한다.

---

# 63. Service Selector 불일치

신규 Pod Label이 Service Selector와 맞지 않으면 Pod는 Ready여도 Service 트래픽을 받지 못한다.

확인:

```bash
kubectl get service was-service \
  -n petclinic \
  -o yaml
```

Pod Label:

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic \
  --show-labels
```

EndpointSlice:

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service
```

---

# 64. NetworkPolicy 영향

신규 Pod Label이 기존 NetworkPolicy Selector와 맞지 않으면 통신이 차단될 수 있다.

예:

```text
Pod는 Running
Pod는 Ready
하지만 Nginx → PetClinic 연결 실패
```

확인:

```bash
kubectl get networkpolicy \
  -n petclinic
```

상세:

```bash
kubectl describe networkpolicy \
  -n petclinic
```

NetworkPolicy는 Label 기반이므로 배포 중 Label 변경은 보안 정책에도 영향을 준다.

---

# 65. ProgressDeadlineExceeded

확인:

```bash
kubectl describe deployment petclinic \
  -n petclinic
```

Condition 예:

```text
Type: Progressing
Status: False
Reason: ProgressDeadlineExceeded
```

대응:

1. 새 Pod 상태 확인
2. Event 확인
3. Container Log 확인
4. Probe 확인
5. Image와 ECR 확인
6. 자원과 Scheduling 확인
7. 필요 시 Rollback

---

# 66. 자동 Rollback이라고 오해하면 안 되는 이유

Deployment가 진행 실패 상태를 표시해도 Kubernetes가 모든 상황에서 자동으로 이전 버전으로 되돌리는 것은 아니다.

```text
Rollout 실패 감지

↓

운영자 또는 CI/CD 판단

↓

kubectl rollout undo
```

자동 Rollback을 원하면 배포 파이프라인 또는 별도 Progressive Delivery 도구에서 정책을 구성해야 한다.

---

# 67. 장애 분석 명령 순서

## 67.1 Deployment 상태

```bash
kubectl get deployment petclinic \
  -n petclinic
```

## 67.2 Rollout 상태

```bash
kubectl rollout status deployment/petclinic \
  -n petclinic \
  --timeout=5m
```

## 67.3 ReplicaSet

```bash
kubectl get rs \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic
```

## 67.4 Pod

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic \
  -o wide
```

## 67.5 Event

```bash
kubectl get events \
  -n petclinic \
  --sort-by='.lastTimestamp'
```

## 67.6 Pod 상세

```bash
kubectl describe pod <new-pod-name> \
  -n petclinic
```

## 67.7 로그

```bash
kubectl logs <new-pod-name> \
  -n petclinic
```

## 67.8 이전 Container 로그

```bash
kubectl logs <new-pod-name> \
  -n petclinic \
  --previous
```

---

# 68. 증상별 빠른 진단표

| 증상 | 우선 확인 |
|---|---|
| 새 ReplicaSet이 없음 | Pod Template 변경 여부 |
| 새 Pod가 Pending | CPU, Memory, IP, Scheduling |
| ImagePullBackOff | ECR Tag, 권한, Registry 주소 |
| Init 상태에서 대기 | DB 접근, Init Container 로그 |
| Running이지만 0/1 | Readiness Probe |
| CrashLoopBackOff | `logs --previous`, 환경 변수 |
| 기존 Pod가 줄지 않음 | 새 Pod Ready와 Available 상태 |
| Rollout Timeout | Deployment Condition, Event |
| 서비스 오류 | Service Selector, EndpointSlice |
| Nginx 연결 실패 | NetworkPolicy, Port, Pod Label |
| Rollback 후에도 오류 | ConfigMap, Secret, DB 변경 |
| AWS 인증 오류 | Host 시간, Credential, Region |

---

# Part 6. Rollback 심화

# 69. Rollback 판단 기준

다음 상황에서는 Rollback을 고려할 수 있다.

- 새 Pod가 반복적으로 Crash
- Readiness를 통과하지 못함
- 주요 API 오류율 증가
- 응답 지연 급증
- DB 호환성 문제
- 사용자 기능 장애
- 치명적인 보안 문제
- 배포 목표 시간 초과

단순히 배포가 느리다는 이유만으로 즉시 Rollback하기보다 원인과 영향 범위를 확인해야 한다.

---

# 70. 특정 Revision으로 Rollback

현재 바로 이전 Revision이 아니라 특정 Revision으로 돌아갈 수 있다.

```bash
kubectl rollout history deployment/petclinic \
  -n petclinic
```

```bash
kubectl rollout undo deployment/petclinic \
  -n petclinic \
  --to-revision=2
```

단, 해당 ReplicaSet이 `revisionHistoryLimit` 범위 내에 남아 있어야 한다.

---

# 71. Rollback 전 기록할 것

Rollback 전에 최소한 다음 증거를 남기는 것이 좋다.

```text
배포 시각
새 Image Tag와 Digest
Git Commit
Deployment YAML
새 Pod 로그
Event
Probe 실패 내용
오류율과 응답 시간
Rollback 결정 시각
```

문제를 바로 없애는 것도 중요하지만 원인 분석에 필요한 증거를 잃지 않는 것이 중요하다.

---

# 72. Rollback 후 검증

Rollback 명령이 성공했다는 메시지만으로 복구 완료라고 판단하면 안 된다.

확인:

```bash
kubectl rollout status deployment/petclinic \
  -n petclinic
```

이미지:

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

Pod:

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic
```

Service Endpoint:

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service
```

애플리케이션:

```bash
curl -I https://www.example.com/
```

핵심 기능도 직접 확인해야 한다.

---

# 73. DB Migration과 Rollback

애플리케이션 이미지는 이전 버전으로 돌아가도 DB Schema가 이미 변경되었다면 완전히 복구되지 않을 수 있다.

위험한 흐름:

```text
신버전 배포

↓

비호환 DB Schema 변경

↓

애플리케이션 장애

↓

구버전 Rollback

↓

구버전이 새 Schema를 이해하지 못함
```

안전한 접근:

```text
Expand
→ 새 Column 추가 등 호환 변경

Deploy
→ 구버전과 신버전 모두 호환

Migrate
→ 데이터 이동

Contract
→ 충분한 시간 후 오래된 구조 제거
```

이번 태그 교체 실습에서는 실제 DB Migration이 없었으므로 이 문제는 발생하지 않았다.

---

# 74. API 호환성

Rolling Update 중에는 구버전과 신버전이 잠시 공존한다.

따라서 다음이 호환되어야 한다.

- Nginx와 PetClinic 간 요청 형식
- Session 처리
- DB Schema
- Cache Key
- Message Format
- ConfigMap과 Secret
- Health Endpoint

구버전과 신버전이 동시에 실행될 수 없는 변경이라면 단순 Rolling Update보다 별도 배포 전략이 필요할 수 있다.

---

# Part 7. HPA와 Rolling Update

# 75. HPA와 Deployment의 관계

HPA는 Deployment의 Replica 수를 조절한다.

```text
HPA

↓

Deployment Scale Subresource

↓

Replica 수 변경

↓

ReplicaSet과 Pod 조정
```

Rolling Update는 Pod Template을 교체한다.

```text
Deployment Template 변경

↓

새 ReplicaSet

↓

Pod 버전 교체
```

두 기능은 같은 Deployment를 대상으로 동시에 동작할 수 있다.

---

# 76. HPA가 관리 중인 `spec.replicas`

HPA를 사용하는 Deployment에서 Git의 `spec.replicas` 값을 반복 적용하면 HPA와 선언값이 충돌하는 운영 경험을 만들 수 있다.

프로젝트에서는 기본 Replica 2개와 HPA 최소 Replica 2개가 일치했다.

```text
Deployment 기본
2

HPA minReplicas
2
```

운영에서는 배포 도구와 HPA의 역할을 명확히 분리해야 한다.

---

# 77. Scale-out 상태에서 Rolling Update

HPA가 6개로 확장한 상태라면 Rolling Update는 현재 Desired Replica를 기준으로 진행한다.

프로젝트 전략 가정:

```text
Desired
6

maxSurge
1

최대 실행
7

maxUnavailable
0

최소 Available
6
```

따라서 배포 전 Cluster 여유 자원을 확인해야 한다.

---

# 78. Rollout 중 HPA Metric 변화

새 Pod는 시작 직후 CPU 사용 패턴이 기존 Pod와 다를 수 있다.

예:

```text
JVM 시작
Spring Context 초기화
Class Loading
DB 연결
```

이 과정이 CPU Metric에 영향을 줄 수 있다.

HPA와 Rolling Update가 동시에 일어날 때는 다음을 함께 관찰한다.

```bash
kubectl get hpa \
  -n petclinic
```

```bash
kubectl top pods \
  -n petclinic
```

```bash
kubectl get rs,pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic
```

---

# 79. HPA와 `maxSurge` 자원 계획

PetClinic Resource Request 예시:

```yaml
resources:
  requests:
    cpu: "500m"
    memory: "768Mi"
```

Surge Pod 1개를 띄우려면 최소한 이 Request를 수용할 Scheduling 여유가 필요하다.

```text
추가 CPU Request
500m

추가 Memory Request
768Mi
```

실제 사용량이 아니라 Request를 기준으로 Scheduler가 판단한다.

---

# Part 8. Self Healing과의 차이

# 80. Rolling Update와 Self Healing 비교

| 항목 | Rolling Update | Self Healing |
|---|---|---|
| 원인 | Pod Template 변경 | Pod 장애 또는 삭제 |
| 새 ReplicaSet | 생성될 수 있음 | 일반적으로 기존 ReplicaSet 사용 |
| 목적 | 버전 교체 | 원하는 Replica 유지 |
| 대표 Controller | Deployment Controller | ReplicaSet Controller 중심 |
| 실습 | v2.0 → v3.0 | Pod 직접 삭제 |

---

# 81. 프로젝트 Self Healing 실습

PetClinic Pod 하나를 직접 삭제했다.

```bash
kubectl delete pod <petclinic-pod-name> \
  -n petclinic
```

관찰:

```bash
watch -n 2 \
  'kubectl get pods -n petclinic -o wide'
```

흐름:

```text
기존 Pod
Running

↓

삭제

↓

Terminating

↓

새 Pod 생성

↓

ContainerCreating

↓

Running / Ready
```

Desired Replica를 유지하기 위해 Controller가 새 Pod를 생성했다.

---

# 82. Self Healing은 같은 버전 복구다

Pod 삭제로 생성된 새 Pod는 현재 ReplicaSet의 Pod Template을 사용한다.

```text
현재 Deployment Image
v2.0

↓

Pod 삭제

↓

새 Pod
v2.0
```

이는 버전 교체가 아니라 현재 Desired State 복구다.

---

# 83. StatefulSet Self Healing과 차이

MySQL은 StatefulSet으로 운영되었다.

```text
mysql-0 삭제

↓

mysql-0 재생성

↓

동일 PVC 재연결
```

Deployment PetClinic Pod는 교체 가능한 Stateless Replica다.

StatefulSet MySQL Pod는 안정적인 이름과 Storage 연결을 유지한다.

Rolling Update 문서에서는 두 Workload의 목적을 구분해야 한다.

---

# Part 9. 운영용 Deployment 설계

# 84. 프로젝트형 Deployment 전략 예시

아래 예시는 프로젝트에서 확인한 전략과 Probe 구조를 합쳐 정리한 운영용 참고 형태다.

실제 저장소의 Label, ConfigMap, Secret 이름과 일치하는지 검수 후 사용해야 한다.

```yaml
apiVersion: apps/v1
kind: Deployment

metadata:
  name: petclinic
  namespace: petclinic

  labels:
    app.kubernetes.io/name: petclinic
    app.kubernetes.io/component: application

spec:
  replicas: 2

  revisionHistoryLimit: 3

  progressDeadlineSeconds: 600

  minReadySeconds: 10

  strategy:
    type: RollingUpdate

    rollingUpdate:
      maxSurge: 1
      maxUnavailable: 0

  selector:
    matchLabels:
      app.kubernetes.io/name: petclinic
      app.kubernetes.io/component: application

  template:
    metadata:
      labels:
        app.kubernetes.io/name: petclinic
        app.kubernetes.io/component: application

    spec:
      terminationGracePeriodSeconds: 30

      topologySpreadConstraints:
        - maxSkew: 1
          topologyKey: topology.kubernetes.io/zone
          whenUnsatisfiable: ScheduleAnyway

          labelSelector:
            matchLabels:
              app.kubernetes.io/name: petclinic
              app.kubernetes.io/component: application

      initContainers:
        - name: wait-for-db
          image: busybox:1.36

          command:
            - sh
            - -c
            - |
              until nc -z -w 3 mysql-service.petclinic.svc.cluster.local 3306; do
                echo "waiting for mysql"
                sleep 5
              done

      containers:
        - name: petclinic
          image: ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0
          imagePullPolicy: IfNotPresent

          ports:
            - name: http
              containerPort: 8080

          envFrom:
            - configMapRef:
                name: petclinic-config

          resources:
            requests:
              cpu: "500m"
              memory: "768Mi"

            limits:
              cpu: "1000m"
              memory: "1536Mi"

          startupProbe:
            httpGet:
              path: /actuator/health
              port: http

            failureThreshold: 40
            periodSeconds: 3

          readinessProbe:
            httpGet:
              path: /actuator/health/readiness
              port: http

            periodSeconds: 10
            failureThreshold: 3

          livenessProbe:
            httpGet:
              path: /actuator/health/liveness
              port: http

            periodSeconds: 15
            failureThreshold: 3

          lifecycle:
            preStop:
              exec:
                command:
                  - sh
                  - -c
                  - sleep 10
```

---

# 85. YAML 적용 방식과 `kubectl set image` 비교

## 선언형 방식

```bash
kubectl apply \
  -f manifests/petclinic/deployment.yaml
```

장점:

- Git에 최종 상태 보존
- 변경 리뷰 가능
- 재현 가능
- GitOps에 적합

## 명령형 방식

```bash
kubectl set image deployment/petclinic \
  petclinic=.../petclinic:v3.0 \
  -n petclinic
```

장점:

- 빠른 실습
- 즉시 이미지 변경
- 동작 원리 관찰에 편리

운영에서는 명령형 변경 후 반드시 Git 매니페스트와 실제 Cluster 상태가 어긋나지 않도록 관리해야 한다.

---

# 86. Image Tag와 Digest

Tag 사용:

```yaml
image: .../petclinic:v3.0
```

Digest 사용:

```yaml
image: .../petclinic@sha256:abcdef...
```

Tag는 사람이 이해하기 쉽지만 같은 Tag가 다른 이미지로 덮어써질 수 있다.

Digest는 정확한 Artifact를 고정한다.

권장 흐름:

```text
Version Tag
+
Git Commit
+
Image Digest
```

실습에서는 Tag 변경을 관찰 대상으로 사용했다.

---

# 87. Mutable Tag의 위험

같은 `v3.0` Tag에 다른 이미지를 Push하면 환경에 따라 어떤 Artifact가 실행되는지 혼란이 생길 수 있다.

특히:

```yaml
imagePullPolicy: IfNotPresent
```

에서는 Node에 기존 이미지가 있으면 Registry에서 다시 Pull하지 않을 수 있다.

운영 권장:

- 릴리스 Tag 재사용 금지
- 고유 Version Tag
- Build ID 또는 Git SHA
- 필요 시 Digest Pinning
- ECR Tag Immutability 검토

---

# 88. `latest` Tag를 피해야 하는 이유

```yaml
image: petclinic:latest
```

문제:

- 어떤 코드인지 추적 어려움
- Rollback 기준 불명확
- Node Cache 영향
- 재현성 저하
- 감사와 장애 분석 어려움

프로젝트처럼 명시적 버전 Tag를 사용하는 편이 낫다.

---

# 89. Resource Request와 배포 안정성

Rolling Update의 Surge Pod도 Resource Request를 만족해야 Scheduling된다.

Request가 없으면 HPA 계산과 Scheduling 예측이 불안정해질 수 있다.

Request가 지나치게 크면 새 Pod가 Pending될 수 있다.

따라서 다음 데이터를 기반으로 조정한다.

```text
kubectl top
애플리케이션 부하 테스트
JVM Heap
GC
응답 시간
Node 여유 자원
```

---

# 90. PodDisruptionBudget

PDB는 자발적 중단 상황에서 최소 가용 Pod 수를 보호하는 데 사용한다.

예:

```yaml
apiVersion: policy/v1
kind: PodDisruptionBudget

metadata:
  name: petclinic
  namespace: petclinic

spec:
  minAvailable: 1

  selector:
    matchLabels:
      app.kubernetes.io/name: petclinic
```

PDB가 Rolling Update의 `maxUnavailable`을 대신하는 것은 아니다.

PDB는 Node Drain 같은 자발적 중단과 함께 이해해야 한다.

---

# 91. Topology 분산

PetClinic Pod가 하나의 Worker Node 또는 Availability Zone에 몰리면 Rolling Update 중 장애 위험이 커질 수 있다.

프로젝트는 여러 Worker Node와 두 Availability Zone을 사용했다.

확인:

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic \
  -o wide
```

분산에 사용할 수 있는 설정:

- topologySpreadConstraints
- Pod Anti-Affinity
- Multi-AZ Worker Node Group

---

# 92. 배포 중 로그와 Metric 관찰

배포 성공 여부는 Pod READY만으로 끝나지 않는다.

관찰할 항목:

```text
HTTP 5xx
HTTP 4xx
응답 시간
JVM CPU
JVM Memory
Restart Count
Readiness 실패
DB Connection
Nginx Upstream 오류
```

프로젝트의 후속 모니터링 구성에서는 Prometheus와 Grafana를 통해 배포 전후를 비교할 수 있다.

---

# 93. 배포 알림

운영 환경에서는 다음 이벤트에 알림을 연결할 수 있다.

- Rollout Timeout
- ProgressDeadlineExceeded
- CrashLoopBackOff
- ImagePullBackOff
- Ready Replica 부족
- Restart 급증
- 5xx 증가
- 응답 시간 임계치 초과

배포 명령 성공보다 사용자 서비스 상태를 확인하는 것이 중요하다.

---

# Part 10. 배포 방식 확장

# 94. Rolling Update의 한계

기본 Rolling Update는 새 버전 Pod를 점진적으로 늘리지만 정교한 트래픽 비율 제어 도구는 아니다.

예:

```text
신버전 5% 트래픽
10분 관찰
이상 없으면 25%
이상 없으면 50%
```

이런 Progressive Delivery는 기본 Deployment만으로 세밀하게 구성하기 어렵다.

---

# 95. Canary Deployment

Canary는 일부 사용자나 일부 트래픽만 신버전으로 전달해 위험을 줄이는 방식이다.

```text
Stable v2
90%

Canary v3
10%
```

필요 요소:

- 별도 Deployment
- 트래픽 분할 기능
- Metric 분석
- 자동 승격 또는 중단 정책

이번 프로젝트에서는 기본 Rolling Update만 검증했다.

---

# 96. Blue-Green Deployment

Blue-Green은 두 환경을 동시에 준비한 뒤 트래픽 대상을 전환한다.

```text
Blue
현재 운영

Green
새 버전 준비

↓

검증 완료

↓

Service 또는 Router 전환
```

장점:

- 빠른 전환과 복귀

단점:

- 자원 비용 증가
- 데이터 계층 호환성 필요
- 전환 절차 설계 필요

---

# 97. GitOps와 Rolling Update

GitOps에서는 Image Tag 변경을 Git Commit으로 관리한다.

```text
Git Image Tag 변경

↓

Pull Request Review

↓

Merge

↓

GitOps Controller 감지

↓

Deployment 적용

↓

Rolling Update
```

장점:

- 변경 이력
- 승인 절차
- 실제 상태와 선언 상태 비교
- Rollback 기준 명확화

---

# 98. CI/CD 배포 단계 예시

```text
1. Source Build

2. Unit Test

3. Container Build

4. Image Scan

5. ECR Push

6. Manifest Image 변경

7. kubectl apply 또는 GitOps Sync

8. rollout status

9. Smoke Test

10. Metric 확인

11. 성공 또는 Rollback
```

이번 실습은 주로 5번부터 11번의 핵심 메커니즘을 수동으로 확인했다.

---

# Part 11. 실무 체크리스트

# 99. 배포 전 체크리스트

## Artifact

- [ ] 새 Image Tag가 고유한가
- [ ] ECR에 Image가 존재하는가
- [ ] Image Digest를 기록했는가
- [ ] 취약점 검사 결과를 확인했는가
- [ ] Architecture가 Worker Node와 맞는가

## Kubernetes

- [ ] Deployment YAML 검증
- [ ] Container Name 확인
- [ ] Namespace 확인
- [ ] `maxSurge`와 `maxUnavailable` 확인
- [ ] Probe Path와 Port 확인
- [ ] Resource Request 확인
- [ ] Cluster 여유 자원 확인
- [ ] HPA 현재 Replica 확인
- [ ] PDB와 Scheduling 정책 확인

## Application

- [ ] 구버전과 신버전 공존 가능
- [ ] DB Schema 하위 호환
- [ ] ConfigMap과 Secret 준비
- [ ] Health Endpoint 정상
- [ ] Smoke Test 항목 정의
- [ ] Rollback 기준 정의

---

# 100. 배포 중 체크리스트

- [ ] 새 ReplicaSet 생성 확인
- [ ] 새 Pod Scheduling 확인
- [ ] Image Pull 확인
- [ ] Init Container 확인
- [ ] Startup Probe 확인
- [ ] Readiness Probe 확인
- [ ] Ready Replica 유지
- [ ] 기존 Pod 종료 순서 확인
- [ ] Event 확인
- [ ] Application Log 확인
- [ ] Error Rate 확인
- [ ] Response Time 확인

---

# 101. 배포 후 체크리스트

- [ ] `rollout status` 성공
- [ ] 새 Image Tag 확인
- [ ] Image ID 또는 Digest 확인
- [ ] 모든 Pod Ready
- [ ] Restart Count 이상 없음
- [ ] Service Endpoint 정상
- [ ] Nginx → PetClinic 통신 정상
- [ ] 주요 사용자 기능 정상
- [ ] HPA 정상
- [ ] 기존 ReplicaSet 상태 확인
- [ ] 캡처와 작업 일지 기록

---

# 102. Rollback 체크리스트

- [ ] 장애 증거 저장
- [ ] 현재 Revision 확인
- [ ] 복귀할 Revision 확인
- [ ] DB 호환성 확인
- [ ] ConfigMap과 Secret 상태 확인
- [ ] `rollout undo` 실행
- [ ] Rollback 상태 관찰
- [ ] 이전 Image 복귀 확인
- [ ] 사용자 기능 재검증
- [ ] 장애 원인과 재발 방지 기록

---

# Part 12. 명령어 모음

# 103. 현재 Deployment 확인

```bash
kubectl get deployment petclinic \
  -n petclinic
```

---

# 104. 현재 이미지 확인

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{.spec.template.spec.containers[0].image}{"\n"}'
```

---

# 105. Deployment 전략 확인

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{.spec.strategy}{"\n"}'
```

---

# 106. ReplicaSet 확인

```bash
kubectl get rs \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic
```

Label이 실제 저장소와 다르면 다음 명령으로 전체를 확인한다.

```bash
kubectl get rs \
  -n petclinic
```

---

# 107. Pod 실시간 관찰

```bash
watch -n 2 \
  'kubectl get pods -n petclinic -l app.kubernetes.io/name=petclinic -o wide'
```

---

# 108. ReplicaSet과 Pod 동시 관찰

```bash
watch -n 2 \
  'kubectl get rs,pods -n petclinic -l app.kubernetes.io/name=petclinic'
```

---

# 109. 이미지 변경

```bash
kubectl set image deployment/petclinic \
  petclinic=ACCOUNT_ID.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v3.0 \
  -n petclinic
```

---

# 110. Rollout 상태

```bash
kubectl rollout status deployment/petclinic \
  -n petclinic \
  --timeout=5m
```

---

# 111. Rollout History

```bash
kubectl rollout history deployment/petclinic \
  -n petclinic
```

---

# 112. 특정 Revision 확인

```bash
kubectl rollout history deployment/petclinic \
  -n petclinic \
  --revision=2
```

---

# 113. 이전 Revision으로 Rollback

```bash
kubectl rollout undo deployment/petclinic \
  -n petclinic
```

---

# 114. 특정 Revision으로 Rollback

```bash
kubectl rollout undo deployment/petclinic \
  -n petclinic \
  --to-revision=2
```

---

# 115. Rollout Restart

```bash
kubectl rollout restart deployment/petclinic \
  -n petclinic
```

---

# 116. Pause와 Resume

```bash
kubectl rollout pause deployment/petclinic \
  -n petclinic
```

```bash
kubectl rollout resume deployment/petclinic \
  -n petclinic
```

---

# 117. Deployment 상세

```bash
kubectl describe deployment petclinic \
  -n petclinic
```

---

# 118. Event 정렬

```bash
kubectl get events \
  -n petclinic \
  --sort-by='.lastTimestamp'
```

---

# 119. 새 Pod 로그

```bash
kubectl logs <new-pod-name> \
  -n petclinic
```

---

# 120. 이전 Container 로그

```bash
kubectl logs <new-pod-name> \
  -n petclinic \
  --previous
```

---

# 121. Service Endpoint 확인

```bash
kubectl get endpointslice \
  -n petclinic \
  -l kubernetes.io/service-name=was-service \
  -o wide
```

---

# 122. Pod Image ID 확인

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic \
  -o jsonpath='{range .items[*]}{.metadata.name}{"\t"}{.status.containerStatuses[0].imageID}{"\n"}{end}'
```

---

# 123. HPA 동시 확인

```bash
kubectl get hpa,pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic
```

환경에 따라 HPA Label이 다르면 각각 조회한다.

```bash
kubectl get hpa \
  -n petclinic
```

```bash
kubectl get pods \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic
```

---

# 124. Node 자원 확인

```bash
kubectl top nodes
```

---

# 125. Pod 자원 확인

```bash
kubectl top pods \
  -n petclinic
```

---

# Part 13. 프로젝트 결과 정리

# 126. 실습에서 확인한 업데이트 흐름

```text
1.
v2.0 이미지 상태 확인

2.
동일 이미지에 v3.0 Tag 추가

3.
Docker Host 시간 오차 수정

4.
ECR Login

5.
v3.0 Push

6.
kubectl set image

7.
새 ReplicaSet 생성

8.
새 Pod 생성

9.
새 Pod Ready

10.
기존 Pod 순차 종료

11.
rollout status 성공

12.
v3.0 이미지 확인
```

---

# 127. 실습에서 확인한 Rollback 흐름

```text
1.
kubectl rollout undo

2.
이전 Pod Template 복원

3.
v2.0 ReplicaSet Scale Up

4.
v2.0 Pod Ready

5.
v3.0 ReplicaSet Scale Down

6.
rollout status 성공

7.
Deployment 이미지 v2.0 확인
```

---

# 128. 이번 실습의 핵심 성과

- Deployment가 Pod를 직접 교체하는 것이 아니라 ReplicaSet을 통해 관리함을 확인했다.
- Pod Template의 Image 문자열 변경이 새 ReplicaSet을 생성함을 확인했다.
- `maxSurge: 1`, `maxUnavailable: 0` 방식의 가용성 중심 교체 흐름을 이해했다.
- 새 Pod가 Ready가 될 때까지 기존 Pod가 유지되는 과정을 관찰했다.
- `kubectl rollout status`로 배포 완료를 검증했다.
- `kubectl rollout undo`로 이전 Revision을 복원했다.
- 동일 이미지 Tag 실습과 실제 기능 릴리스의 차이를 구분했다.
- Image 공급 단계에서 Host 시간 오차가 AWS 인증을 실패시킬 수 있음을 경험했다.
- Rolling Update와 Self Healing의 차이를 실제 Pod 삭제로 검증했다.

---

# 129. 포트폴리오 설명 예시

> Spring PetClinic Application Tier를 Kubernetes Deployment로 구성하고 `RollingUpdate` 전략을 적용했습니다. `maxSurge: 1`, `maxUnavailable: 0` 설정을 통해 신규 Pod가 Readiness Probe를 통과하기 전까지 기존 가용 Pod를 유지하도록 설계했습니다. Day 4 실습에서는 ECR 이미지 태그를 `v2.0`에서 `v3.0`으로 변경해 신규 ReplicaSet 생성, 신규 Pod Ready, 기존 ReplicaSet 축소 과정을 관찰했고, 이후 `kubectl rollout undo`를 통해 이전 Revision으로 복구했습니다. 또한 배포 과정에서 발생한 AWS Signature 만료 오류를 Docker Host 시간 불일치 문제로 진단하고 Chrony 동기화로 해결했습니다.

---

# 130. 이력서 한 줄 예시

```text
AWS EKS에서 Spring PetClinic Deployment의 Rolling Update, Readiness 기반 무중단 교체, Revision Rollback 및 Self Healing을 직접 검증
```

---

# Part 14. 자주 발생하는 오해

# 131. `kubectl set image` 성공이면 배포가 끝난 것인가

아니다.

```text
명령 접수 성공
≠
새 Pod Ready
≠
서비스 기능 정상
```

반드시 다음을 확인한다.

```bash
kubectl rollout status deployment/petclinic \
  -n petclinic
```

그리고 사용자 기능을 검증한다.

---

# 132. Pod가 Running이면 준비된 것인가

아니다.

```text
Running
→ Container Process 실행

Ready
→ Service 요청 처리 가능
```

Rolling Update에서는 Ready가 더 중요하다.

---

# 133. Rollback하면 모든 변경이 복원되는가

아니다.

Deployment Pod Template만 복원할 수 있으며 DB, ConfigMap, Secret, Service 등의 외부 변경은 별도로 관리해야 한다.

---

# 134. `maxUnavailable: 0`이면 절대 장애가 없는가

아니다.

다음 장애는 여전히 가능하다.

- 모든 기존 Pod가 동시에 장애
- Service Selector 오류
- NetworkPolicy 오류
- DB 장애
- Cluster 장애
- 잘못된 Readiness 판단
- 애플리케이션 논리 오류

이 값은 Rolling Update 과정의 가용 Pod 수를 제어하는 설정이다.

---

# 135. 새 버전과 구버전은 공존하지 않는가

Rolling Update에서는 일정 시간 공존할 수 있다.

따라서 API와 DB가 호환되어야 한다.

---

# 136. 같은 Tag를 덮어쓰면 자동 배포되는가

Deployment Pod Template 문자열이 바뀌지 않으면 새 Rollout이 자동으로 발생하지 않을 수 있다.

같은 Tag 재사용은 추적성과 재현성을 낮추므로 피하는 편이 좋다.

---

# 137. Rollback은 과거 ReplicaSet을 그대로 활성화하는가

개념적으로 이전 Pod Template을 현재 Desired State로 되돌리고 ReplicaSet Scale을 조절한다.

운영자는 Revision History와 현재 상태를 함께 확인해야 한다.

---

# Part 15. 면접 예상 질문

# 138. Q1. Rolling Update란 무엇인가

기존 Pod를 한 번에 모두 종료하지 않고 새 버전 Pod를 점진적으로 생성하면서 기존 Pod를 순차적으로 교체하는 Deployment 전략이다.

새 Pod가 Ready 상태가 된 뒤 기존 Pod를 줄여 서비스 중단을 최소화한다.

---

# 139. Q2. Deployment와 ReplicaSet은 어떤 관계인가

Deployment는 Pod Template과 배포 전략을 관리하고 ReplicaSet은 해당 Template의 Pod 개수를 유지한다.

Rolling Update 중 Deployment는 신규 ReplicaSet을 Scale Up하고 기존 ReplicaSet을 Scale Down한다.

---

# 140. Q3. 새 ReplicaSet은 언제 생성되는가

Deployment의 `spec.template`이 변경될 때 생성된다.

Container Image, Environment Variable, Probe, Resource 설정처럼 Pod Template에 포함되는 값이 바뀌면 새 Rollout이 시작된다.

---

# 141. Q4. `maxSurge`란 무엇인가

업데이트 중 Desired Replica 수를 초과해 추가로 생성할 수 있는 Pod 수 또는 비율이다.

프로젝트의 `maxSurge: 1`은 업데이트 중 Pod를 최대 1개 더 실행할 수 있다는 의미다.

---

# 142. Q5. `maxUnavailable`이란 무엇인가

업데이트 중 Desired Replica 중 사용 불가능 상태를 허용할 Pod 수 또는 비율이다.

프로젝트의 `maxUnavailable: 0`은 새 Pod가 Ready가 되기 전에 기존 가용 Pod 수를 줄이지 않는 방향을 의미한다.

---

# 143. Q6. Readiness Probe가 Rolling Update에서 왜 중요한가

새 Pod가 실제 요청을 처리할 준비가 되었는지 판단하기 때문이다.

Readiness Probe를 통과하지 못한 Pod는 Service 트래픽에서 제외되며 기존 Pod 교체도 진행되지 않을 수 있다.

---

# 144. Q7. Startup Probe와 Liveness Probe 차이는 무엇인가

Startup Probe는 애플리케이션 초기 기동 완료를 판단한다.

Liveness Probe는 기동 후 복구 불가능한 비정상 상태를 감지해 Container 재시작을 유도한다.

---

# 145. Q8. `kubectl rollout status`는 왜 필요한가

이미지 변경 명령이 API Server에 접수된 것과 실제 새 ReplicaSet이 Ready 상태로 배포 완료된 것은 다르기 때문이다.

Rollout 진행과 완료 여부를 확인하기 위해 사용한다.

---

# 146. Q9. `kubectl rollout undo`는 무엇을 되돌리는가

Deployment가 보존한 이전 Revision의 Pod Template을 다시 현재 상태로 적용한다.

DB Schema나 ConfigMap의 현재 데이터까지 모두 자동 복원하지는 않는다.

---

# 147. Q10. Rolling Update 중 구버전과 신버전이 함께 실행될 수 있는가

그렇다.

새 Pod가 Ready가 된 뒤 기존 Pod를 줄이는 과정에서 두 버전이 일정 시간 공존할 수 있다.

따라서 API와 DB Schema의 호환성이 필요하다.

---

# 148. Q11. `maxUnavailable: 0`의 단점은 무엇인가

가용성에는 유리하지만 새 Pod를 먼저 띄울 추가 CPU, Memory, Pod IP와 Scheduling 여유가 필요하다.

Cluster 자원이 부족하면 Rollout이 Pending 상태에 머물 수 있다.

---

# 149. Q12. ImagePullBackOff가 발생하면 무엇을 확인하는가

Image Tag와 Registry 주소, ECR Repository, IAM 권한, Network 경로, Node Architecture, Image Pull Policy를 확인한다.

Pod Event가 가장 중요한 첫 번째 단서다.

---

# 150. Q13. 새 Pod가 Running이지만 Deployment가 완료되지 않는 이유는 무엇인가

Pod가 Running이어도 Readiness Probe를 통과하지 못해 Ready 또는 Available 상태가 아닐 수 있다.

`kubectl describe pod`와 Probe Event, Application Log를 확인한다.

---

# 151. Q14. HPA와 Rolling Update가 동시에 동작할 수 있는가

가능하다.

HPA는 Replica 수를 조절하고 Rolling Update는 Pod Template을 교체한다.

다만 Surge Pod를 포함한 Cluster 자원과 Metric 변화를 함께 관찰해야 한다.

---

# 152. Q15. Rolling Update와 Self Healing 차이는 무엇인가

Rolling Update는 Pod Template 변경에 따른 버전 교체다.

Self Healing은 Pod 장애나 삭제 시 현재 Template을 사용해 Desired Replica 수를 복구하는 동작이다.

---

# 153. Q16. 같은 이미지에 `v2.0`, `v3.0` 태그를 붙인 실습에서 무엇을 검증했는가

애플리케이션 기능 차이가 아니라 Deployment의 Image 문자열 변경, ReplicaSet 생성, Pod 순차 교체, Rollout 완료, Rollback 메커니즘을 검증했다.

---

# 154. Q17. Rollback 후에도 장애가 계속될 수 있는 이유는 무엇인가

DB Schema, ConfigMap, Secret, Service, Ingress, 외부 AWS 리소스처럼 Deployment Rollback 대상이 아닌 변경이 남아 있을 수 있기 때문이다.

---

# 155. Q18. Revision History가 필요한 이유는 무엇인가

이전 Pod Template을 보존해 Rollout History를 확인하고 과거 Revision으로 Rollback할 수 있도록 하기 위해서다.

`revisionHistoryLimit`으로 보존 수를 제어한다.

---

# 156. Q19. Rolling Update에서 DB 변경을 어떻게 설계해야 하는가

구버전과 신버전이 공존할 수 있으므로 양쪽이 모두 사용할 수 있는 하위 호환 Schema 변경을 먼저 적용해야 한다.

Expand, Deploy, Migrate, Contract 방식이 대표적이다.

---

# 157. Q20. 프로젝트에서 Rolling Update를 어떻게 설명할 수 있는가

Spring PetClinic Deployment의 이미지를 `v2.0`에서 `v3.0`으로 변경해 신규 ReplicaSet과 Pod가 생성되고 Readiness 통과 후 기존 Pod가 종료되는 과정을 관찰했다.

`kubectl rollout status`로 완료를 확인하고 `kubectl rollout undo`로 이전 Revision인 `v2.0`으로 복구했다.

---

# 158. 핵심 요약

```text
Deployment
→ 배포 전략과 Pod Template 관리

ReplicaSet
→ 특정 Template의 Pod 수 유지

Pod Template 변경
→ 새 ReplicaSet 생성

RollingUpdate
→ 새 Pod를 준비하면서 기존 Pod 순차 교체

maxSurge
→ 추가 생성 허용 수

maxUnavailable
→ 사용 불가 허용 수

Readiness Probe
→ Service 트래픽 수신 준비 판단

Rollout Status
→ 배포 진행과 완료 확인

Rollout Undo
→ 이전 Deployment Revision 복원

Self Healing
→ 현재 Template 기준 Replica 복구
```

이번 프로젝트의 핵심 배포 흐름:

```text
v2.0
→ v3.0 Tag 준비
→ ECR Push
→ Deployment Image 변경
→ New ReplicaSet
→ New Pod Ready
→ Old Pod 종료
→ Rollout 완료
→ Rollback
→ v2.0 복귀
```

가장 중요한 결론:

> Rolling Update는 단순히 Container Image를 바꾸는 명령이 아니다. Deployment Controller가 새 ReplicaSet을 만들고, Probe와 가용성 조건을 확인하며, Service가 사용할 Ready Endpoint를 유지한 채 Pod를 점진적으로 교체하는 상태 조정 과정이다.

---

# 159. 공식 참고 자료

- Kubernetes Deployments  
  `https://kubernetes.io/docs/concepts/workloads/controllers/deployment/`

- Performing a Rolling Update  
  `https://kubernetes.io/docs/tutorials/kubernetes-basics/update/update-intro/`

- Configure Liveness, Readiness and Startup Probes  
  `https://kubernetes.io/docs/tasks/configure-pod-container/configure-liveness-readiness-startup-probes/`

- Kubernetes Images  
  `https://kubernetes.io/docs/concepts/containers/images/`

- Pod Lifecycle  
  `https://kubernetes.io/docs/concepts/workloads/pods/pod-lifecycle/`

- Amazon ECR User Guide  
  `https://docs.aws.amazon.com/AmazonECR/latest/userguide/what-is-ecr.html`

---

# 160. 문서 완료 상태

이 문서는 다음 프로젝트 자료를 기준으로 작성했다.

```text
day04.md
README.md
PetClinic 3-Tier 참고 매니페스트
Day 4 Rolling Update 캡처 파일
```

직접 검증한 내용과 운영 확장 설명을 구분해 작성했다.

최종 저장 위치 권장:

```text
docs/architecture/06_ROLLING_UPDATE.md
```
