# 04. Kubernetes HPA

## Metrics Server, CPU Request, Scale-out, Scale-in 이해

이 문서는 PetClinic EKS 3-Tier 프로젝트에서 적용한 HorizontalPodAutoscaler(HPA)의 구조와 실제 부하 테스트 결과를 정리한 문서다.

이번 프로젝트에서는 Spring PetClinic Deployment에 CPU 기반 HPA를 적용했다.

최종 설정:

```text
Target Workload
→ Deployment/petclinic

Minimum Replicas
→ 2

Maximum Replicas
→ 6

Active Metric
→ CPU Utilization

Target CPU Utilization
→ 60%
```

실제 검증 결과:

```text
PetClinic Pod 2개
→ 부하 증가
→ 3개
→ 최대 6개
→ 부하 종료
→ 다시 2개
```

---

## 1. HPA란 무엇인가

HPA는 HorizontalPodAutoscaler의 약자다.

HPA는 CPU, Memory 또는 Custom Metric을 기준으로 Kubernetes Workload의 Replica 수를 자동 조절한다.

```text
부하 증가
→ Pod 수 증가

부하 감소
→ Pod 수 감소
```

Horizontal이라는 이름은 Pod의 개수를 가로 방향으로 늘린다는 의미다.

```text
Vertical Scaling
→ Pod 하나의 CPU/Memory 크기 증가

Horizontal Scaling
→ Pod 개수 증가
```

이번 프로젝트에서는 Spring PetClinic Pod 개수를 자동으로 조절했다.

---

## 2. 왜 HPA가 필요한가

고정 Replica만 사용하는 경우 다음 문제가 있다.

### 2.1 부하가 적을 때

```text
Replica 6개 고정
→ 실제 요청은 적음
→ 자원 낭비
```

### 2.2 부하가 많을 때

```text
Replica 2개 고정
→ 요청 증가
→ CPU 상승
→ 응답 지연
→ 장애 가능성 증가
```

HPA를 사용하면 부하에 맞춰 Pod 수를 조절할 수 있다.

```text
평상시
→ 2개

부하 증가
→ 최대 6개

부하 감소
→ 2개 복귀
```

---

## 3. 이번 프로젝트의 HPA 대상

HPA 대상은 Spring PetClinic Deployment다.

```text
Deployment
→ petclinic
```

Nginx에는 HPA를 적용하지 않았다.

MySQL StatefulSet에도 HPA를 적용하지 않았다.

이유:

```text
Nginx
→ 현재 Replica 2개로 충분
→ Reverse Proxy 역할

PetClinic
→ 실제 애플리케이션 처리
→ 부하에 따라 수평 확장 가능

MySQL
→ Stateful Workload
→ 단순 Replica 증가만으로 DB 복제 불가
```

따라서 Application Tier에만 HPA를 적용했다.

---

## 4. HPA와 Deployment 관계

HPA는 직접 Pod를 생성하지 않는다.

```text
HPA
→ Deployment의 replicas 값 조정
→ Deployment
→ ReplicaSet
→ Pod 생성 또는 삭제
```

전체 흐름:

```text
Metrics Server
→ 현재 CPU 수집
→ HPA Controller
→ Desired Replicas 계산
→ Deployment Replica 수정
→ ReplicaSet이 Pod 수 조정
```

---

## 5. HPA에 필요한 구성 요소

CPU와 Memory 기반 HPA가 동작하려면 다음이 필요하다.

```text
Metrics Server
Container Resource Requests
HPA Resource
Target Workload
```

이번 프로젝트에서 확인한 항목:

```text
Metrics Server 설치
PetClinic CPU Request 존재
autoscaling/v2 HPA 생성
Deployment/petclinic 대상 지정
```

---

## 6. Metrics Server란 무엇인가

Metrics Server는 Kubernetes Node와 Pod의 CPU, Memory 사용량을 수집해 Resource Metrics API로 제공한다.

흐름:

```text
kubelet
→ Metrics Server
→ Metrics API
→ kubectl top / HPA
```

Metrics Server가 없으면 다음 명령이 동작하지 않는다.

```bash
kubectl top nodes
kubectl top pods
```

또한 CPU/Memory Resource Metric 기반 HPA도 정상적으로 판단할 수 없다.

---

## 7. Metrics Server 미설치 확인

처음 확인했을 때 Metrics Server가 없었다.

```bash
kubectl get deployment metrics-server \
  -n kube-system
```

결과:

```text
Error from server (NotFound):
deployments.apps "metrics-server" not found
```

이 상태에서는 다음 명령도 정상 동작하지 않았다.

```bash
kubectl top nodes
```

---

## 8. Metrics Server 설치 후 확인

Metrics Server 설치 후 Node 자원 사용량을 확인했다.

```bash
kubectl top nodes
```

확인 예:

```text
NAME                                             CPU(cores)   CPU(%)   MEMORY(bytes)   MEMORY(%)
ip-10-0-10-183.ap-northeast-2.compute.internal   37m          1%       610Mi           18%
ip-10-0-10-71.ap-northeast-2.compute.internal    31m          1%       961Mi           29%
ip-10-0-11-139.ap-northeast-2.compute.internal   77m          3%       1721Mi          52%
```

Pod 자원 사용량:

```bash
kubectl top pods \
  -n petclinic
```

확인 예:

```text
mysql-0                      13m   396Mi
nginx Pod ×2                 1m    2Mi
petclinic Pod ×2             2~3m  약 280Mi
```

---

## 9. CPU 단위 이해

Kubernetes CPU 단위:

```text
1 CPU
=
1 vCPU
```

밀리코어:

```text
1000m
=
1 CPU
```

예:

```text
100m
=
0.1 CPU

250m
=
0.25 CPU

500m
=
0.5 CPU
```

`kubectl top` 결과:

```text
37m
```

의미:

```text
0.037 CPU 사용
```

---

## 10. Memory 단위 이해

예:

```text
610Mi
```

의미:

```text
약 610 MiB 메모리 사용
```

Kubernetes에서는 보통 다음 단위를 사용한다.

```text
Ki
Mi
Gi
```

---

## 11. Resource Request와 Limit

HPA를 이해하려면 Request와 Limit을 구분해야 한다.

### Request

Scheduler가 Pod 배치 시 보장해야 하는 최소 자원이다.

```yaml
resources:
  requests:
    cpu: 100m
    memory: 256Mi
```

의미:

```text
이 Pod는 최소 CPU 100m,
Memory 256Mi가 필요하다.
```

### Limit

Container가 사용할 수 있는 최대 자원이다.

```yaml
resources:
  limits:
    cpu: 500m
    memory: 512Mi
```

의미:

```text
CPU 최대 500m
Memory 최대 512Mi
```

---

## 12. HPA에서 CPU Request가 중요한 이유

CPU Utilization 기반 HPA는 현재 CPU 사용량을 CPU Request와 비교한다.

개념:

```text
CPU Utilization
=
현재 CPU 사용량
÷ CPU Request
× 100
```

예:

```text
CPU Request
100m

현재 사용량
60m
```

계산:

```text
60m ÷ 100m × 100
=
60%
```

따라서 CPU Request가 없으면 HPA가 Utilization 비율을 계산하기 어렵다.

---

## 13. 이번 프로젝트의 CPU 기준

HPA 목표:

```text
averageUtilization: 60
```

의미:

```text
모든 PetClinic Pod의 평균 CPU 사용률을
Request 대비 약 60% 수준으로 유지
```

예:

```text
PetClinic Pod A
70%

PetClinic Pod B
50%

평균
60%
```

목표치와 같다면 추가 확장이 필요하지 않을 수 있다.

---

## 14. HPA YAML 구조

파일:

```text
manifests/petclinic/hpa.yaml
```

구성:

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler

metadata:
  name: petclinic
  namespace: petclinic
```

`autoscaling/v2`를 사용했다.

이 버전에서는 여러 Metric과 Behavior 정책을 설정할 수 있다.

---

## 15. scaleTargetRef

```yaml
scaleTargetRef:
  apiVersion: apps/v1
  kind: Deployment
  name: petclinic
```

의미:

```text
이 HPA는
Deployment/petclinic을 조절한다.
```

HPA가 조절하는 대상은 Deployment다.

---

## 16. minReplicas

```yaml
minReplicas: 2
```

의미:

```text
부하가 거의 없어도
PetClinic Pod는 최소 2개 유지
```

최소 2개를 유지하는 이유:

- 한 Pod 장애 시 다른 Pod가 요청 처리
- Rolling Update 중 서비스 유지
- 기본적인 가용성 확보

---

## 17. maxReplicas

```yaml
maxReplicas: 6
```

의미:

```text
부하가 증가해도
최대 6개까지만 확장
```

최대값이 필요한 이유:

- 무한 확장 방지
- Worker Node 자원 보호
- 예상하지 못한 비용 증가 방지
- 부하 생성 오류로 인한 과도한 확장 방지

---

## 18. CPU Metric 설정

```yaml
metrics:
  - type: Resource

    resource:
      name: cpu

      target:
        type: Utilization
        averageUtilization: 60
```

의미:

```text
Resource Metric 사용
→ CPU 기준
→ Request 대비 평균 60%
```

---

## 19. Memory Metric을 주석 처리한 이유

처음에는 Memory Metric도 고려했다.

```yaml
- type: Resource
  resource:
    name: memory
    target:
      type: Utilization
      averageUtilization: 75
```

그러나 실습에서는 CPU만 활성화했다.

이유:

```text
Spring PetClinic
→ JVM 애플리케이션
→ Heap 확보
→ 부하 종료 후에도 메모리가 즉시 감소하지 않을 수 있음
```

Memory Metric을 함께 사용하면 다음 현상이 발생할 수 있다.

```text
CPU는 감소
Memory는 계속 높음
→ HPA가 Replica 감소를 하지 않음
```

HPA는 여러 Metric 중 더 많은 Replica를 요구하는 값을 따를 수 있다.

따라서 Scale-in 실습을 명확하게 보기 위해 CPU만 사용했다.

---

## 20. 여러 Metric 사용 시 동작

예:

```text
CPU 기준 Desired Replicas
3개

Memory 기준 Desired Replicas
5개
```

HPA는 보수적으로 더 큰 값인 5개를 선택할 수 있다.

```text
최종 Desired Replicas
5개
```

이 때문에 Memory가 오래 높게 유지되는 JVM 애플리케이션에서는 Scale-in이 늦어질 수 있다.

---

## 21. HPA Behavior란 무엇인가

`behavior`는 Scale-out과 Scale-in 속도를 제어한다.

```yaml
behavior:
  scaleUp:
    ...

  scaleDown:
    ...
```

단순히 Metric만 보고 즉시 Replica를 크게 변경하면 불안정한 동작이 발생할 수 있다.

---

## 22. Scale-out 정책

이번 프로젝트:

```yaml
scaleUp:
  stabilizationWindowSeconds: 30

  policies:
    - type: Percent
      value: 100
      periodSeconds: 30
```

의미:

```text
30초 동안 상태를 관찰

30초마다
현재 Pod 수의 최대 100%만큼 증가 가능
```

예:

```text
현재 2개
→ 최대 2개 추가
→ 4개 가능
```

```text
현재 3개
→ 최대 3개 추가
→ 6개 가능
```

---

## 23. Scale-in 정책

이번 프로젝트:

```yaml
scaleDown:
  stabilizationWindowSeconds: 60

  policies:
    - type: Pods
      value: 1
      periodSeconds: 60
```

의미:

```text
CPU 감소 후 60초 안정화

60초마다 최대 1개씩 감소
```

예:

```text
6
→ 5
→ 4
→ 3
→ 2
```

---

## 24. 왜 Scale-in을 느리게 하는가

Scale-in을 너무 빠르게 하면 다음 문제가 있다.

```text
부하 잠시 감소
→ Pod 즉시 삭제
→ 부하 재상승
→ Pod 다시 생성
→ 반복
```

이를 Flapping 또는 Thrashing이라고 볼 수 있다.

특히 Java 애플리케이션은 Pod 시작 비용이 크다.

```text
Container 시작
→ JVM 시작
→ Spring Context 초기화
→ DB 연결
→ Readiness 통과
```

따라서 Scale-in은 보통 Scale-out보다 보수적으로 설정한다.

---

## 25. 실습값과 운영값 차이

실습:

```text
Scale-in 안정화
60초
```

운영 예시:

```text
Scale-in 안정화
300초
```

실습에서는 결과를 빠르게 확인해야 하므로 60초를 사용했다.

운영에서는 갑작스러운 부하 변동을 고려해 더 긴 값을 사용할 수 있다.

---

## 26. HPA 적용

```bash
kubectl apply \
  -f manifests/petclinic/hpa.yaml
```

확인:

```bash
kubectl get hpa \
  -n petclinic
```

예:

```text
NAME        REFERENCE                 TARGETS    MINPODS   MAXPODS   REPLICAS
petclinic   Deployment/petclinic     0%/60%     2         6         2
```

---

## 27. HPA 상세 확인

```bash
kubectl describe hpa petclinic \
  -n petclinic
```

확인할 항목:

```text
Metrics
Minimum replicas
Maximum replicas
Current replicas
Desired replicas
ScaleUp behavior
ScaleDown behavior
Events
```

---

## 28. 부하 전 상태

부하 전:

```text
CPU
0% 또는 낮은 값

Replicas
2
```

관찰 명령:

```bash
watch -n 3 \
  'kubectl get hpa -n petclinic; echo; kubectl get pods -n petclinic -l app.kubernetes.io/name=petclinic'
```

---

## 29. 부하 생성

BusyBox Pod에서 반복 HTTP 요청을 생성했다.

```bash
kubectl run load-gen \
  -n petclinic \
  --rm -it \
  --restart=Never \
  --image=busybox:1.36 \
  -- sh -c \
  'while true; do wget -qO- http://nginx-service/ >/dev/null; done'
```

요청 흐름:

```text
load-gen Pod
→ nginx-service
→ Nginx Pod
→ was-service
→ PetClinic Pod
```

---

## 30. 처음 3개에서 멈춘 이유

처음에는 다음 흐름이었다.

```text
2개
→ 3개
→ 더 이상 증가하지 않음
```

원인:

```text
Pod 1개 추가
→ 요청이 3개 Pod로 분산
→ 평균 CPU 사용률 감소
→ 목표 60% 근처 또는 이하
→ 추가 Scale-out 불필요
```

HPA는 최대값까지 무조건 확장하지 않는다.

필요한 만큼만 확장한다.

---

## 31. 부하를 강화한 뒤 최대 확장

더 강한 부하를 발생시킨 뒤 다음 상태를 확인했다.

```text
TARGETS
143% / 60%

REPLICAS
6
```

흐름:

```text
2
→ 3
→ 6
```

새 Pod 상태:

```text
0/1 Running
→ 1/1 Running
```

Readiness Probe가 통과한 뒤 정상 Ready 상태가 됐다.

---

## 32. TARGETS 해석

예:

```text
cpu: 143%/60%
```

앞의 값:

```text
현재 평균 CPU 사용률
143%
```

뒤의 값:

```text
목표 CPU 사용률
60%
```

즉 현재 CPU가 목표보다 매우 높기 때문에 Scale-out이 필요하다.

---

## 33. 왜 CPU 사용률이 100%를 넘는가

CPU Utilization은 CPU Limit 기준이 아니라 Request 기준이다.

예:

```text
CPU Request
100m

현재 CPU 사용량
143m
```

계산:

```text
143m ÷ 100m × 100
=
143%
```

따라서 100%를 초과할 수 있다.

---

## 34. Desired Replicas 계산 개념

개념적으로 HPA는 다음과 같은 비율을 사용한다.

```text
Desired Replicas
≈
Current Replicas
×
Current Metric
÷
Target Metric
```

예:

```text
현재 Replica
2

현재 CPU
120%

목표 CPU
60%
```

계산:

```text
2 × 120 ÷ 60
=
4
```

따라서 약 4개가 필요할 수 있다.

실제 동작에는 안정화, 허용 오차, 준비되지 않은 Pod 처리, 정책 등이 추가로 반영된다.

---

## 35. 부하 종료

부하 생성 Terminal에서:

```text
Ctrl + C
```

부하가 중단되면 CPU가 감소한다.

---

## 36. Scale-in 관찰

```bash
watch -n 5 \
  'kubectl get hpa -n petclinic; echo; kubectl get pods -n petclinic -l app.kubernetes.io/name=petclinic'
```

관찰:

```text
6
→ 5
→ 4
→ 3
→ 2
```

최종적으로 `minReplicas: 2`까지 감소했다.

---

## 37. Readiness Probe와 HPA

새 Pod가 생성됐다고 바로 트래픽을 받아서는 안 된다.

Spring Boot가 완전히 시작되기 전에 요청을 받으면 실패할 수 있다.

Readiness Probe 흐름:

```text
Pod 생성
→ JVM 시작
→ Spring Boot 초기화
→ DB 연결
→ Readiness 성공
→ Service Endpoint 등록
→ 트래픽 수신
```

HPA Scale-out에서는 새 Pod의 Readiness가 매우 중요하다.

---

## 38. Liveness Probe와 차이

### Readiness Probe

```text
트래픽을 받을 준비가 되었는가
```

실패:

```text
Service Endpoint에서 제외
Container는 계속 실행 가능
```

### Liveness Probe

```text
Container가 살아 있는가
```

실패:

```text
Container 재시작
```

---

## 39. HPA와 Self Healing 차이

HPA:

```text
부하에 따라 Pod 수 조절
```

Self Healing:

```text
원하는 Replica 수와 실제 Replica 수가 다르면 복구
```

예:

```text
HPA가 Desired Replicas 6으로 설정

Pod 하나 삭제
→ Deployment가 다시 생성
→ 6개 유지
```

두 기능은 서로 다른 Controller가 협력한다.

---

## 40. HPA와 Rolling Update 관계

Rolling Update 중에도 HPA가 Replica를 조절할 수 있다.

하지만 실습에서는 복잡성을 줄이기 위해 다음 순서로 진행했다.

```text
HPA 테스트 완료
→ 부하 종료
→ Replica 2개 복귀
→ Rolling Update 수행
```

운영 환경에서는 HPA와 Rolling Update가 동시에 작동할 수 있으므로 다음을 고려해야 한다.

- `maxSurge`
- `maxUnavailable`
- Worker Node 여유 자원
- Readiness Probe
- PodDisruptionBudget
- HPA 최소/최대값

---

## 41. HPA는 Worker Node를 늘리지 않는다

HPA가 늘리는 것은 Pod다.

```text
HPA
→ Pod 수 증가
```

Worker Node는 늘리지 않는다.

```text
Node 3대 고정
```

Pod가 많아져 Node 자원이 부족하면:

```text
새 Pod
→ Pending
```

---

## 42. Cluster Autoscaler와 차이

| 항목 | HPA | Cluster Autoscaler |
|---|---|---|
| 확장 대상 | Pod | Worker Node |
| 기준 | CPU, Memory, Custom Metric | Pending Pod, Node 사용 상태 |
| 이번 프로젝트 | 사용 | 미사용 |
| 결과 | PetClinic 2~6개 | Node 수 변화 없음 |

---

## 43. Karpenter와 차이

Karpenter도 Worker Node 확장 도구다.

```text
Pending Pod
→ 필요한 인스턴스 유형 계산
→ 새 EC2 생성
```

HPA와 함께 사용 가능하다.

```text
HPA
→ Pod 증가
→ Node 부족
→ Karpenter
→ Worker Node 생성
```

이번 프로젝트에서는 Worker Node를 3대로 고정했다.

---

## 44. VPA와 차이

VPA는 VerticalPodAutoscaler다.

```text
Pod 개수 조절
→ HPA

Pod CPU/Memory Request 조절
→ VPA
```

| 항목 | HPA | VPA |
|---|---|---|
| 조절 대상 | Replica 수 | Resource Request |
| 확장 방식 | 수평 | 수직 |
| 재시작 가능성 | Pod 추가/삭제 | Request 변경 위해 재생성 가능 |
| 이번 프로젝트 | 사용 | 미사용 |

---

## 45. HPA와 JVM 특성

Spring PetClinic은 JVM 기반이다.

JVM 애플리케이션 특성:

- 시작 시간이 상대적으로 길 수 있음
- 초기 CPU 사용량이 높을 수 있음
- Heap Memory가 즉시 반환되지 않을 수 있음
- JIT Compilation으로 초기 부하가 발생할 수 있음

따라서 다음 설정이 중요하다.

```text
적절한 Readiness Probe
충분한 minReplicas
보수적인 Scale-in
CPU 기반 Metric 우선 검토
```

---

## 46. Resource Request를 너무 낮게 설정하면

예:

```text
CPU Request
10m

실제 사용량
100m
```

계산:

```text
100m ÷ 10m
=
1000%
```

HPA가 과도하게 Scale-out할 수 있다.

또한 Scheduler가 실제보다 적은 자원을 요구한다고 판단해 한 Node에 너무 많은 Pod를 배치할 수 있다.

---

## 47. Resource Request를 너무 높게 설정하면

예:

```text
CPU Request
1000m

실제 사용량
100m
```

계산:

```text
10%
```

실제로 부하가 있어도 HPA가 Scale-out하지 않을 수 있다.

또한 Scheduler가 Pod 배치를 어렵게 판단할 수 있다.

따라서 Request는 실제 사용량을 기반으로 조정해야 한다.

---

## 48. CPU Limit 주의점

CPU Limit에 도달하면 Container가 CPU Throttling을 겪을 수 있다.

```text
CPU 사용 요구
> CPU Limit

→ Throttling
→ 응답 지연
```

HPA가 Pod를 늘려도 Limit이 너무 낮으면 각 Pod 성능이 제한될 수 있다.

---

## 49. Memory Limit 주의점

Memory Limit을 초과하면 Container가 OOMKilled될 수 있다.

```text
Memory 사용
> Memory Limit

→ OOMKilled
→ Container 재시작
```

Memory Metric과 Limit은 별도로 이해해야 한다.

---

## 50. HPA가 UNKNOWN으로 표시될 때

예:

```text
TARGETS
<unknown>/60%
```

가능한 원인:

- Metrics Server 미설치
- Metrics API 오류
- CPU Request 없음
- Pod가 아직 Ready가 아님
- Target Deployment 이름 오류
- Metric 수집 지연

확인:

```bash
kubectl describe hpa petclinic \
  -n petclinic
```

---

## 51. Metrics Server 상태 확인

```bash
kubectl get deployment metrics-server \
  -n kube-system
```

```bash
kubectl get pods \
  -n kube-system \
  -l k8s-app=metrics-server
```

```bash
kubectl logs \
  -n kube-system \
  deployment/metrics-server
```

---

## 52. Metrics API 확인

```bash
kubectl get --raw \
  /apis/metrics.k8s.io/v1beta1/nodes
```

Pod Metric:

```bash
kubectl get --raw \
  /apis/metrics.k8s.io/v1beta1/namespaces/petclinic/pods
```

---

## 53. CPU Request 확인

```bash
kubectl get deployment petclinic \
  -n petclinic \
  -o jsonpath='{range .spec.template.spec.containers[*]}{.name}{" requests.cpu="}{.resources.requests.cpu}{" limits.cpu="}{.resources.limits.cpu}{"\n"}{end}'
```

---

## 54. HPA Event 확인

```bash
kubectl describe hpa petclinic \
  -n petclinic
```

Event 예:

```text
SuccessfulRescale
New size: 6
Reason: cpu resource utilization above target
```

Scale-in:

```text
SuccessfulRescale
New size: 2
Reason: All metrics below target
```

---

## 55. Deployment Replica 확인

```bash
kubectl get deployment petclinic \
  -n petclinic
```

```bash
kubectl get replicasets \
  -n petclinic \
  -l app.kubernetes.io/name=petclinic
```

---

## 56. Pod 자원 실시간 확인

```bash
watch -n 3 \
  'kubectl top pods -n petclinic -l app.kubernetes.io/name=petclinic'
```

HPA와 함께:

```bash
watch -n 3 \
  'kubectl get hpa -n petclinic; echo; kubectl top pods -n petclinic -l app.kubernetes.io/name=petclinic'
```

---

## 57. 부하 테스트 시 주의점

### 57.1 요청이 너무 약함

```text
CPU 상승 부족
→ HPA 확장 안 함
```

### 57.2 요청이 너무 강함

```text
최대 Replica 도달
→ Worker Node 자원 부족 가능
```

### 57.3 부하 Pod도 Cluster 자원을 사용함

Load Generator 역시 CPU와 Memory를 사용한다.

### 57.4 NetworkPolicy 영향

Default Deny 적용 후 Load Generator Pod에 필요한 Egress/Ingress가 없으면 요청이 차단될 수 있다.

이번 HPA 테스트는 NetworkPolicy 적용 전 또는 허용 경로를 고려해 진행했다.

---

## 58. HPA와 NetworkPolicy

NetworkPolicy 적용 후 Label 없는 `load-gen` Pod는 Nginx에 접근하지 못할 수 있다.

현재 정책이 다음만 허용한다면:

```text
ALB → Nginx
Nginx → PetClinic
PetClinic → MySQL
```

Namespace 내부 임시 Pod에서 Nginx로의 접근은 차단될 수 있다.

NetworkPolicy 적용 후 다시 부하 테스트하려면 다음 방법을 고려할 수 있다.

- 허용 Label을 가진 Load Generator 사용
- 테스트 전용 NetworkPolicy 추가
- 외부에서 ALB로 부하 생성

운영 환경에서는 테스트용 허용 정책을 영구 유지하지 않는 것이 좋다.

---

## 59. HPA와 비용

HPA는 Pod만 늘린다.

고정 Node 환경에서는 추가 EC2 비용이 즉시 발생하지 않을 수 있다.

하지만 다음 경우 비용이 증가할 수 있다.

```text
Cluster Autoscaler 또는 Karpenter 사용
→ Worker Node 증가
→ EC2 비용 증가
```

또한 Pod 증가로 다음 사용량이 늘 수 있다.

- Network Traffic
- Log 수집량
- Monitoring Metric
- 외부 API 호출
- DB 연결 수

---

## 60. 운영 환경 개선안

### 60.1 실제 부하 기반 Request 조정

Prometheus 또는 CloudWatch Metric을 수집해 CPU Request를 조정한다.

### 60.2 Custom Metric 사용

예:

```text
HTTP Request Rate
Request Latency
Queue Length
Active Connections
```

CPU만으로 애플리케이션 부하를 정확히 표현하지 못할 수 있다.

### 60.3 PodDisruptionBudget

동시에 너무 많은 Pod가 중단되지 않도록 구성한다.

### 60.4 Cluster Autoscaler 또는 Karpenter

Pod Scale-out으로 Node 자원이 부족할 때 Node도 자동 확장한다.

### 60.5 Alert 구성

- HPA Max Replicas 도달
- Pod Pending
- CPU 지속 초과
- Scale-out 반복
- Replica 부족

---

## 61. HPA Max Replicas 도달의 의미

```text
REPLICAS
6

MAXPODS
6

CPU
143%/60%
```

이 상태는 HPA가 할 수 있는 최대 확장을 완료했지만 CPU가 여전히 높다는 뜻이다.

가능한 대응:

- maxReplicas 증가 검토
- Pod CPU Request/Limit 조정
- 애플리케이션 성능 개선
- Worker Node 확장
- DB 병목 확인
- 외부 의존성 확인

---

## 62. HPA와 DB 연결 수

PetClinic Pod가 늘어나면 MySQL 연결도 증가할 수 있다.

```text
PetClinic Pod 2개
→ Connection Pool 2개

PetClinic Pod 6개
→ Connection Pool 6개
```

각 Pod의 Connection Pool 최대값이 크면 MySQL 연결 수가 급증할 수 있다.

운영 환경에서는 다음을 확인해야 한다.

- MySQL max_connections
- HikariCP Pool Size
- Pod 최대 Replica
- DB CPU/Memory
- Connection Timeout

---

## 63. HPA가 가용성을 보장하는가

HPA는 부하 대응 수단이다.

다음 모든 장애를 해결하지는 않는다.

```text
MySQL 장애
Network 장애
잘못된 배포
Application Deadlock
External API 장애
```

가용성은 다음 요소가 함께 구성한다.

```text
Replica
Readiness Probe
Liveness Probe
Rolling Update
Self Healing
HPA
NetworkPolicy
Monitoring
Alert
Backup
```

---

## 64. 이번 프로젝트에서 검증한 항목

| 검증 항목 | 결과 |
|---|---|
| Metrics Server 설치 | 성공 |
| `kubectl top nodes` | 성공 |
| `kubectl top pods` | 성공 |
| CPU Request 확인 | 성공 |
| HPA 생성 | 성공 |
| Minimum Replicas | 2 |
| Maximum Replicas | 6 |
| CPU Target | 60% |
| Scale-out | 2 → 3 → 6 |
| Scale-in | 6 → 2 |
| Max Replica 도달 | 성공 |
| 부하 종료 후 복귀 | 성공 |
| Memory Metric | 주석 처리 |
| Worker Node 자동 확장 | 미구성 |

---

## 65. 자주 발생하는 문제

### 65.1 HPA가 생성됐지만 TARGETS가 unknown

원인:

- Metrics Server 문제
- CPU Request 없음
- Pod Metric 미수집

### 65.2 HPA가 확장하지 않음

원인:

- 부하 부족
- Request가 너무 높음
- 평균 CPU가 목표 이하
- maxReplicas 이미 도달
- Metric 지연

### 65.3 HPA가 축소하지 않음

원인:

- 안정화 시간
- CPU가 아직 높음
- 다른 Metric이 높은 Replica 요구
- Memory Metric 영향
- 최소 Replica 도달

### 65.4 Pod가 Pending

원인:

- Worker Node 자원 부족
- Affinity/Selector 제약
- PVC Scheduling 제약
- maxReplicas가 Node 용량 초과

### 65.5 새 Pod가 Ready가 되지 않음

원인:

- Readiness Probe 실패
- DB 연결 실패
- Image Pull 실패
- ConfigMap/Secret 오류
- NetworkPolicy 차단

---

## 66. 문제 해결 순서

```text
1. kubectl get hpa

2. kubectl describe hpa

3. kubectl top pods

4. CPU Request 확인

5. Deployment/Pod 상태 확인

6. Pod Event 확인

7. Metrics Server 로그 확인

8. Worker Node 자원 확인
```

명령:

```bash
kubectl get hpa \
  -n petclinic
```

```bash
kubectl describe hpa petclinic \
  -n petclinic
```

```bash
kubectl top pods \
  -n petclinic
```

```bash
kubectl get pods \
  -n petclinic \
  -o wide
```

```bash
kubectl get events \
  -n petclinic \
  --sort-by=.lastTimestamp
```

---

## 67. 면접 예상 질문

### Q1. HPA란 무엇인가

Metric을 기준으로 Deployment 등의 Replica 수를 자동 조절하는 Kubernetes 리소스다.

이번 프로젝트에서는 PetClinic Deployment를 CPU 60% 기준으로 최소 2개, 최대 6개까지 확장했다.

---

### Q2. HPA는 Pod를 직접 생성하는가

아니다.

HPA가 Deployment의 Desired Replica 수를 변경하고, Deployment와 ReplicaSet이 Pod를 생성하거나 삭제한다.

---

### Q3. Metrics Server가 왜 필요한가

CPU와 Memory Resource Metric을 Kubernetes Metrics API로 제공하기 때문이다.

`kubectl top`과 Resource Metric 기반 HPA가 이를 사용한다.

---

### Q4. CPU Request가 왜 필요한가

CPU Utilization은 현재 CPU 사용량을 CPU Request와 비교해 계산하기 때문이다.

Request가 없으면 Utilization 기준 계산이 정상적으로 이루어지지 않을 수 있다.

---

### Q5. CPU 사용률이 왜 100%를 넘을 수 있는가

HPA CPU Utilization은 CPU Request 기준이다.

Request가 100m인데 현재 143m를 사용하면 143%로 표시된다.

---

### Q6. 왜 Memory Metric을 사용하지 않았는가

Spring PetClinic은 JVM 기반이며, Heap Memory가 부하 종료 후 즉시 감소하지 않을 수 있다.

Scale-in 실습을 명확하게 확인하기 위해 CPU Metric만 활성화했다.

---

### Q7. HPA가 3개에서 멈춘 이유는 무엇인가

새 Pod가 추가된 뒤 요청이 분산되어 평균 CPU가 목표 60% 근처 또는 이하로 떨어졌기 때문이다.

HPA는 최대값까지 무조건 확장하지 않는다.

---

### Q8. HPA와 Cluster Autoscaler 차이는 무엇인가

HPA는 Pod 수를 조절한다.

Cluster Autoscaler는 Worker Node 수를 조절한다.

---

### Q9. HPA의 Scale-in을 느리게 하는 이유는 무엇인가

일시적인 부하 감소 때문에 Pod를 너무 빨리 삭제하면 다시 Scale-out하는 Flapping이 발생할 수 있기 때문이다.

Java 애플리케이션은 시작 시간이 길 수 있어 더 보수적인 Scale-in이 필요하다.

---

### Q10. HPA Max Replicas에 도달했는데 CPU가 여전히 높다면

maxReplicas 증가, Node 확장, Request/Limit 재조정, 애플리케이션 최적화, DB 병목 분석 등을 검토해야 한다.

---

### Q11. HPA와 VPA 차이는 무엇인가

HPA는 Replica 수를 조절하고, VPA는 Pod의 CPU/Memory Request를 조절한다.

---

### Q12. HPA가 있으면 고가용성이 보장되는가

아니다.

HPA는 부하 대응 기능이다.

고가용성을 위해 Replica, Probe, Self Healing, Rolling Update, DB 고가용성, Monitoring 등이 함께 필요하다.

---

## 68. 핵심 요약

```text
Metrics Server
→ CPU/Memory Metric 수집

CPU Request
→ Utilization 계산 기준

HPA
→ Desired Replicas 계산

Deployment
→ Replica 수 변경

ReplicaSet
→ Pod 생성/삭제
```

이번 프로젝트 설정:

```text
Target
Deployment/petclinic

Minimum
2

Maximum
6

CPU Target
60%

Scale-out
2 → 3 → 6

Scale-in
6 → 2
```

이번 실습을 통해 확인한 핵심:

```text
HPA는 최대 Replica까지 무조건 확장하지 않는다.

평균 Metric과 목표 Metric을 기준으로
필요한 Replica 수를 계산한다.

CPU Utilization은 Request 기준이므로
Request 설정이 매우 중요하다.

HPA는 Pod만 확장하며
Worker Node는 확장하지 않는다.

JVM Memory 특성 때문에
실습에서는 CPU Metric만 활성화했다.

Scale-out은 빠르게,
Scale-in은 보수적으로 구성하는 것이 일반적이다.
```
