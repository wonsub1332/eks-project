# 03. Kubernetes NetworkPolicy

## Kubernetes NetworkPolicy와 AWS Security Group 이해

> PetClinic EKS 3-Tier 프로젝트에서 적용한 NetworkPolicy 설계와 검증 과정을 정리한 문서입니다.

---

# 1. NetworkPolicy란?

NetworkPolicy는 **Pod 간 네트워크 통신을 제어하는 Kubernetes 리소스**이다.

Deployment나 StatefulSet이 "애플리케이션을 어떻게 실행할지" 정의한다면,

NetworkPolicy는

```text
누가
↓

어디로

↓

어떤 포트로

↓

통신할 수 있는가
```

를 정의한다.

쉽게 말하면 Kubernetes 내부의 방화벽 역할이다.

---

# 2. 왜 필요한가?

기본 Kubernetes는 같은 Namespace 안의 Pod들이 서로 자유롭게 통신할 수 있다.

```text
Nginx
 ↕
PetClinic
 ↕
MySQL
```

심지어

```text
임시 BusyBox Pod
↓

MySQL 접속 가능
```

한 애플리케이션이 침해되면 다른 Pod로 쉽게 이동할 수 있다.

이를 방지하기 위해 **최소 권한 통신**을 구현한다.

---

# 3. 이번 프로젝트 목표

허용

```text
ALB
↓

Nginx

↓

PetClinic

↓

MySQL
```

차단

```text
Internet → MySQL

Internet → PetClinic

Nginx → MySQL

Label 없는 Pod → MySQL

Label 없는 Pod → PetClinic
```

---

# 4. AWS Security Group과 차이

| 항목 | Security Group | NetworkPolicy |
|---|---|---|
| 적용 대상 | ENI / EC2 | Pod |
| 계층 | AWS 네트워크 | Kubernetes |
| 제어 단위 | 인스턴스 | Pod |
| 범위 | VPC | Cluster |
| 이번 프로젝트 | ALB, Worker Node | Nginx, PetClinic, MySQL |

둘은 경쟁 관계가 아니라 함께 사용한다.

```text
Internet
↓

Security Group

↓

ALB

↓

Worker Node

↓

NetworkPolicy

↓

Pod
```

---

# 5. Ingress와 Egress

Ingress

```text
외부

↓

내 Pod
```

Egress

```text
내 Pod

↓

외부
```

예시

```text
Nginx
↓

PetClinic
```

PetClinic 기준

Ingress

Nginx 기준

Egress

---

# 6. Stateless인가?

NetworkPolicy는 일반적으로 **Stateful 동작**을 한다.

Ingress를 허용하면 응답 패킷은 별도 Egress 정책 없이 정상적으로 반환된다.

따라서 AWS Security Group처럼 응답 트래픽을 별도로 허용할 필요는 없다.

---

# 7. 기본 정책(Default Deny)

가장 먼저 적용한 정책

```yaml
podSelector: {}

policyTypes:
- Ingress
- Egress
```

의미

```text
모든 Pod

↓

기본적으로

↓

수신 차단

송신 차단
```

---

# 8. DNS 허용

Default Deny만 적용하면 DNS도 막힌다.

```text
PetClinic

↓

mysql-service
```

이름을 IP로 변환할 수 없어 서비스가 동작하지 않는다.

따라서 CoreDNS만 허용했다.

허용 포트

```text
UDP 53

TCP 53
```

---

# 9. Web → App

허용

```text
Nginx

↓

TCP 8080

↓

PetClinic
```

Policy 대상

```text
PetClinic Pod
```

허용 대상

```text
app.kubernetes.io/name=nginx
```

---

# 10. App → DB

허용

```text
PetClinic

↓

TCP 3306

↓

MySQL
```

Policy 대상

```text
MySQL Pod
```

허용 대상

```text
app.kubernetes.io/name=petclinic
```

---

# 11. ALB → Nginx

외부 요청을 받기 위해

```text
ALB

↓

TCP 80

↓

Nginx
```

를 허용했다.

---

# 12. 최종 구조

```text
Internet
↓

ALB
↓

Nginx
↓

PetClinic
↓

MySQL
```

그 외 모든 경로는 차단된다.

---

# 13. 검증

### HTTPS

```bash
curl -I https://www.godgpt.cloud
```

HTTP/2 200 확인

### Nginx → PetClinic

```bash
kubectl exec -n petclinic <nginx-pod> -- \
wget -qO- http://was-service:8080/actuator/health
```

정상 응답 확인

### Nginx → MySQL

```bash
nc -z -w 5 mysql-service 3306
```

결과

```text
BLOCKED - 정상
```

### Label 없는 Pod → MySQL

```bash
kubectl run intruder \
--image=busybox:1.36 \
...
```

결과

```text
BLOCKED - 정상
```

---

# 14. 이번 프로젝트 정책

```text
default-deny

allow-dns

allow-alb-ingress-to-nginx

allow-nginx-egress-to-petclinic

allow-petclinic-ingress-from-nginx

allow-petclinic-egress-to-mysql

allow-mysql-ingress-from-petclinic
```

---

# 15. 자주 발생하는 문제

### DNS 차단

증상

```text
UnknownHostException

Name resolution failed
```

원인

DNS Policy 없음

---

### Label 불일치

Policy는 Label 기반이다.

Selector가 틀리면 허용되지 않는다.

확인

```bash
kubectl get pods -n petclinic --show-labels
```

---

### CNI 미지원

NetworkPolicy는 CNI가 지원해야 한다.

이번 프로젝트에서는

```text
Amazon VPC CNI

+

NetworkPolicy 기능
```

을 사용했다.

---

# 16. 면접 질문

### Q. Security Group과 차이는?

Security Group은 EC2 수준,

NetworkPolicy는 Pod 수준 방화벽이다.

---

### Q. 왜 Default Deny부터 적용했는가?

최소 권한 원칙을 적용하기 위해서다.

필요한 통신만 하나씩 허용했다.

---

### Q. DNS를 따로 허용한 이유는?

Service 이름을 IP로 변환하기 위해 CoreDNS 접근이 필요하기 때문이다.

---

### Q. Nginx에서 MySQL을 차단한 이유는?

3-Tier 구조에서 Web Tier는 DB에 직접 접근하지 않아야 하기 때문이다.

---

### Q. 이번 프로젝트에서 무엇을 검증했는가?

- HTTPS 정상
- Nginx → PetClinic 허용
- PetClinic → MySQL 허용
- Nginx → MySQL 차단
- Label 없는 Pod → MySQL 차단

---

# 17. 핵심 요약

```text
Default Deny

↓

DNS 허용

↓

ALB → Nginx

↓

Nginx → PetClinic

↓

PetClinic → MySQL

↓

나머지 차단
```

NetworkPolicy는 Pod 간 최소 권한 통신을 구현하는 핵심 보안 기능이며,

이번 프로젝트에서는 AWS Security Group과 함께 사용하여 **AWS 레벨과 Kubernetes 레벨의 다중 방어(Defense in Depth)** 를 구성했다.
