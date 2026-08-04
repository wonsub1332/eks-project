# Day 2 - Container Image Build and Local Verification

## 작업 일자

2026-08-03

## 목표

- Spring PetClinic 애플리케이션 이미지 빌드
- 외부 MySQL 데이터베이스 연결 검증
- 멀티 스테이지 빌드를 통한 이미지 최적화
- 기존 Nginx Proxy 이미지 재사용 검증
- Docker Hub 및 Amazon ECR 이미지 배포
- Nginx → PetClinic → MySQL 전체 통신 검증

---

## 1. 기존 환경 확인

기존 Spring PetClinic 소스와 빌드 산출물을 MacBook에서 확인했다.

### 애플리케이션 정보

- Spring PetClinic 버전: `4.0.0-SNAPSHOT`
- Java 버전: `17`
- 패키징 방식: Spring Boot 실행형 JAR
- 빌드 도구: Maven Wrapper
- 기본 데이터베이스: H2
- 외부 데이터베이스 프로파일: MySQL 지원

### 기존 빌드 방식

기존에는 MacBook에서 JAR 파일을 빌드한 뒤 Docker Host로 전송하여 이미지를 생성했다.

```text
MacBook
  ↓ Maven Build
Spring PetClinic JAR
  ↓ SCP
Docker Host
  ↓ Docker Build
petclinic:v1.0
```

기존 Dockerfile은 다음과 같았다.

```dockerfile
FROM eclipse-temurin:17-jre

WORKDIR /app

COPY spring-petclinic-4.0.0-SNAPSHOT.jar /app/petclinic.jar

EXPOSE 8080

ENTRYPOINT ["java", "-jar", "/app/petclinic.jar"]
```

---

## 2. 애플리케이션 재빌드

MacBook에서 Maven Wrapper를 사용하여 현재 소스 기준으로 애플리케이션을 다시 빌드했다.

```bash
./mvnw clean package -DskipTests
```

빌드 결과:

```text
BUILD SUCCESS
```

생성된 실행형 JAR:

```text
target/spring-petclinic-4.0.0-SNAPSHOT.jar
```

JAR 크기:

```text
65,829,457 bytes
약 63MB
```

### 고정된 파일 수정 시각

빌드 후 JAR 파일의 수정 시각이 `2024-11-28`로 표시됐다.

`pom.xml`에서 다음 설정을 확인했다.

```xml
<project.build.outputTimestamp>2024-11-28T14:37:52Z</project.build.outputTimestamp>
```

이는 재현 가능한 빌드를 위해 산출물의 타임스탬프를 고정하는 설정이다.

따라서 파일 날짜는 과거로 표시되지만, 실제 Maven 빌드는 2026-08-03에 정상적으로 새로 수행됐다.

---

## 3. MySQL 프로파일 확인

`application-mysql.properties`에서 MySQL 연결 설정을 확인했다.

```properties
database=mysql
spring.datasource.url=${MYSQL_URL:jdbc:mysql://localhost/petclinic}
spring.datasource.username=${MYSQL_USER:petclinic}
spring.datasource.password=${MYSQL_PASS:petclinic}
```

PetClinic 컨테이너 실행 시 다음 환경변수를 주입하도록 구성했다.

```text
SPRING_PROFILES_ACTIVE=mysql
MYSQL_URL=jdbc:mysql://petclinic-mysql:3306/petclinic
MYSQL_USER=petclinic
MYSQL_PASS=<Secret>
```

DB 접속 주소와 비밀번호는 Docker 이미지 내부에 저장하지 않고 실행 환경에서 주입한다.

Kubernetes에서는 다음과 같이 분리할 예정이다.

```text
ConfigMap
├── SPRING_PROFILES_ACTIVE
├── MYSQL_URL
└── MYSQL_USER

Secret
└── MYSQL_PASS
```

---

## 4. 멀티 스테이지 Dockerfile 적용

기존 방식은 MacBook에서 JAR 파일을 생성한 뒤 Docker Host로 전송하는 방식이었다.

이번 프로젝트에서는 Dockerfile 하나로 애플리케이션 빌드와 실행 이미지 생성을 처리하도록 멀티 스테이지 빌드를 적용했다.

### Dockerfile

```dockerfile
# syntax=docker/dockerfile:1

FROM eclipse-temurin:17-jdk-alpine AS builder

WORKDIR /workspace

COPY .mvn .mvn
COPY mvnw pom.xml ./

RUN chmod +x mvnw
RUN ./mvnw -B -DskipTests dependency:go-offline

COPY src src

RUN ./mvnw -B clean package -DskipTests \
    && cp target/spring-petclinic-*.jar /workspace/petclinic.jar

FROM eclipse-temurin:17-jre-alpine

RUN addgroup -S petclinic \
    && adduser -S petclinic -G petclinic

WORKDIR /app

COPY --from=builder \
    --chown=petclinic:petclinic \
    /workspace/petclinic.jar \
    /app/petclinic.jar

USER petclinic

EXPOSE 8080

ENTRYPOINT ["java", "-jar", "/app/petclinic.jar"]
```

### `.dockerignore`

```dockerignore
.git
.github
.idea
.vscode
target
*.log
.DS_Store
docker-compose.yml
```

`target` 디렉터리를 제외하여 MacBook에서 생성된 기존 JAR가 Docker 빌드 컨텍스트에 포함되지 않도록 했다.

Docker 내부에서 소스를 기준으로 새 JAR를 생성한다.

---

## 5. Docker Host로 소스 전송

MacBook에서 Docker Host로 Spring PetClinic 소스를 전송했다.

```bash
rsync -av \
  --exclude '.git' \
  --exclude 'target' \
  spring-petclinic/ \
  rocky@10.10.10.220:/home/rocky/petclinic-build/
```

초기 실행 시 Docker Host에 `rsync`가 설치되어 있지 않아 오류가 발생했다.

```text
bash: rsync: 명령어를 찾을 수 없음
```

Docker Host에서 다음 명령으로 해결했다.

```bash
sudo dnf install -y rsync
```

설치 후 소스 전송이 정상적으로 완료됐다.

---

## 6. PetClinic 이미지 빌드

Docker Host에서 다음 명령으로 이미지를 빌드했다.

```bash
cd ~/petclinic-build

docker build \
  --progress=plain \
  -t petclinic:v2.0 .
```

이미지 아키텍처 확인:

```bash
docker image inspect petclinic:v2.0 \
  --format 'OS={{.Os}} Architecture={{.Architecture}}'
```

결과:

```text
OS=linux Architecture=amd64
```

EKS Managed Node Group의 `t3.large` 인스턴스와 호환되는 아키텍처임을 확인했다.

---

## 7. 이미지 크기 최적화

단일 스테이지 이미지와 멀티 스테이지 이미지를 비교했다.

```text
단일 스테이지 이미지
DISK USAGE:   546MB
CONTENT SIZE: 169MB

멀티 스테이지 이미지
DISK USAGE:   380MB
CONTENT SIZE: 127MB
```

감소량:

```text
DISK USAGE:   166MB 감소
CONTENT SIZE: 42MB 감소
```

최종 이미지:

```text
petclinic:v2.0
```

멀티 스테이지 빌드를 통해 최종 이미지에서 다음 항목을 제외했다.

- Maven
- JDK
- 애플리케이션 소스
- 빌드 캐시
- 테스트 파일
- 기존 target 디렉터리

실행 이미지에는 Java 17 JRE와 실행형 JAR만 포함했다.

---

## 8. MySQL 컨테이너 구성

외부 MySQL 연결을 검증하기 위해 Docker Network와 MySQL 컨테이너를 생성했다.

### Docker Network

```bash
docker network create petclinic-net
```

### Docker Volume

```bash
docker volume create petclinic-mysql-data
```

### MySQL 컨테이너

```bash
docker run -d \
  --name petclinic-mysql \
  --network petclinic-net \
  -e MYSQL_ROOT_PASSWORD=rootpass \
  -e MYSQL_DATABASE=petclinic \
  -e MYSQL_USER=petclinic \
  -e MYSQL_PASSWORD=petclinic \
  -v petclinic-mysql-data:/var/lib/mysql \
  mysql:8.0
```

구성:

```text
Image:      mysql:8.0
Container:  petclinic-mysql
Database:   petclinic
User:       petclinic
Port:       3306
Volume:     petclinic-mysql-data
Network:    petclinic-net
```

---

## 9. PetClinic과 MySQL 연결

PetClinic 컨테이너를 MySQL 프로파일로 실행했다.

```bash
docker run -d \
  --name petclinic-v2 \
  --network petclinic-net \
  --network-alias was-service \
  -p 8081:8080 \
  -e SPRING_PROFILES_ACTIVE=mysql \
  -e MYSQL_URL='jdbc:mysql://petclinic-mysql:3306/petclinic' \
  -e MYSQL_USER=petclinic \
  -e MYSQL_PASS=petclinic \
  petclinic:v2.0
```

PetClinic은 Docker 내부 DNS를 통해 다음 주소로 MySQL에 연결했다.

```text
jdbc:mysql://petclinic-mysql:3306/petclinic
```

### 애플리케이션 로그 확인

```text
Database JDBC URL [jdbc:mysql://petclinic-mysql:3306/petclinic]
Database driver: MySQL Connector/J
Database dialect: MySQLDialect
Database version: 8.0.46
Default catalog/schema: petclinic
Tomcat started on port 8080
```

이를 통해 PetClinic이 H2가 아니라 외부 MySQL 데이터베이스를 사용하고 있음을 확인했다.

---

## 10. HTTP 응답 확인

PetClinic 직접 접속을 확인했다.

```bash
curl -s -o /dev/null \
  -w 'HTTP Status: %{http_code}\n' \
  http://localhost:8081/
```

결과:

```text
HTTP Status: 200
```

PetClinic 애플리케이션이 정상적으로 기동되고 요청에 응답함을 확인했다.

---

## 11. MySQL 테이블 확인

MySQL 컨테이너 내부에서 PetClinic 데이터베이스의 테이블을 확인했다.

```bash
docker exec petclinic-mysql \
  mysql -upetclinic -ppetclinic \
  -e 'USE petclinic; SHOW TABLES;'
```

결과:

```text
owners
pets
specialties
types
vet_specialties
vets
visits
```

PetClinic 애플리케이션이 MySQL 데이터베이스에 필요한 테이블을 정상적으로 생성했음을 확인했다.

---

## 12. Nginx Proxy 이미지 재사용

기존에 제작한 다음 이미지를 재사용했다.

```text
nginx-proxy:v1.0
```

Nginx 설정은 Kubernetes Service 이름을 기준으로 다음 upstream을 사용한다.

```nginx
upstream was_backend {
    server was-service:8080;
}
```

Nginx 컨테이너를 단독으로 실행했을 때 다음 오류가 발생했다.

```text
host not found in upstream "was-service:8080"
```

원인은 Docker Network 내부에 `was-service`라는 DNS 이름이 존재하지 않았기 때문이다.

PetClinic 컨테이너 실행 시 다음 Network Alias를 추가하여 해결했다.

```bash
--network-alias was-service
```

---

## 13. Nginx Proxy 실행

Nginx 컨테이너를 PetClinic과 동일한 Docker Network에 실행했다.

```bash
docker run -d \
  --name nginx-proxy-test \
  --network petclinic-net \
  -p 8082:80 \
  nginx-proxy:v1.0
```

최종 통신 구조:

```text
Client
  ↓ localhost:8082
Nginx Proxy
  ↓ was-service:8080
PetClinic v2.0
  ↓ petclinic-mysql:3306
MySQL 8.0
```

---

## 14. 전체 통신 검증

PetClinic 직접 접속:

```bash
curl -s -o /dev/null \
  -w 'PetClinic HTTP: %{http_code}\n' \
  http://localhost:8081/
```

결과:

```text
PetClinic HTTP: 200
```

Nginx Proxy 경유 접속:

```bash
curl -s -o /dev/null \
  -w 'Nginx Proxy HTTP: %{http_code}\n' \
  http://localhost:8082/
```

결과:

```text
Nginx Proxy HTTP: 200
```

다음 전체 통신이 정상적으로 동작함을 확인했다.

```text
Nginx
  ↓
PetClinic
  ↓
MySQL
```

---

## 15. Docker Hub Push

최종 PetClinic 이미지를 Docker Hub용으로 태그했다.

```bash
docker tag \
  petclinic:v2.0 \
  subway1332/petclinic:v2.0
```

Docker Hub에 Push했다.

```bash
docker push subway1332/petclinic:v2.0
```

최종 Docker Hub 이미지:

```text
subway1332/petclinic:v2.0
```

---

## 16. Amazon ECR Push

ECR Registry 주소를 설정했다.

```bash
export AWS_REGION=ap-northeast-2

export AWS_ACCOUNT_ID=$(aws sts get-caller-identity \
  --query Account \
  --output text)

export ECR_REGISTRY="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
export ECR_IMAGE="${ECR_REGISTRY}/petclinic:v2.0"
```

ECR 로그인:

```bash
aws ecr get-login-password \
  --region "${AWS_REGION}" \
  | docker login \
      --username AWS \
      --password-stdin \
      "${ECR_REGISTRY}"
```

이미지 태그:

```bash
docker tag petclinic:v2.0 "${ECR_IMAGE}"
```

ECR Push:

```bash
docker push "${ECR_IMAGE}"
```

최종 ECR 이미지:

```text
<ACCOUNT_ID>.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0
```

---

## 17. ECR 이미지 확인

다음 명령으로 ECR에 등록된 이미지를 확인했다.

```bash
aws ecr describe-images \
  --region "${AWS_REGION}" \
  --repository-name petclinic \
  --image-ids imageTag=v2.0 \
  --query 'imageDetails[0].{
    Tags:imageTags,
    PushedAt:imagePushedAt,
    Digest:imageDigest,
    Size:imageSizeInBytes
  }' \
  --output table
```

결과:

```text
Tag:      v2.0
PushedAt: 2026-08-03 15:44 KST
Size:     127,380,094 bytes
Digest:   sha256:85919255819bcfa1828bb8d9ec0006edeeac18091cde69e0c335cb64780bcf67
```

멀티 스테이지로 최적화한 이미지가 ECR에 정상적으로 등록됐다.

---

## 18. 트러블슈팅

### 18.1 원격 rsync 실패

오류:

```text
bash: rsync: 명령어를 찾을 수 없음
rsync: error: unexpected end of file
```

원인:

Docker Host에 `rsync`가 설치되어 있지 않았다.

해결:

```bash
sudo dnf install -y rsync
```

---

### 18.2 ECR InvalidSignatureException

오류:

```text
InvalidSignatureException
Signature expired
password is empty
```

원인:

Docker Host의 시스템 시간이 실제 시간보다 약 3일 뒤처져 있었다.

AWS 요청 서명 시간이 허용 범위를 벗어나 ECR 인증이 거부됐다.

해결:

```bash
sudo dnf install -y chrony
sudo systemctl enable --now chronyd
sudo timedatectl set-ntp true
sudo chronyc makestep
```

시간대 설정:

```bash
sudo timedatectl set-timezone Asia/Seoul
```

확인 결과:

```text
System time: 0 seconds fast of NTP time
Leap status: Normal
```

시간 동기화 후 ECR 로그인과 Push가 정상적으로 완료됐다.

---

### 18.3 Nginx upstream DNS 오류

오류:

```text
host not found in upstream "was-service:8080"
```

원인:

Nginx 설정은 `was-service:8080`을 찾도록 구성됐지만 Docker Network 내부에 해당 DNS 이름이 없었다.

해결:

PetClinic 컨테이너에 Network Alias를 추가했다.

```bash
--network-alias was-service
```

이후 Nginx가 Docker DNS를 통해 PetClinic 컨테이너를 정상적으로 찾았다.

---

## 19. 캡처 목록

```text
day2-01-mysql-connection-log.png
day2-02-http-db-verification.png
day2-03-containers-running.png
day2-04-dockerhub-petclinic-v2-push.png
day2-05-ecr-petclinic-v2-verification.png
day2-06-nginx-petclinic-proxy-verification.png
```

스크린샷은 보안상 Git 저장소에 포함하지 않고 로컬에만 보관한다.

---

## 20. Day 2 완료 결과

- [x] Spring PetClinic 소스 확인
- [x] Java 17 및 실행형 JAR 확인
- [x] Maven Wrapper를 이용한 JAR 재빌드
- [x] MySQL 프로파일 확인
- [x] 멀티 스테이지 Dockerfile 작성
- [x] `.dockerignore` 작성
- [x] `linux/amd64` 이미지 빌드
- [x] 이미지 크기 최적화
- [x] MySQL 8.0 컨테이너 구성
- [x] PetClinic과 외부 MySQL 연결
- [x] MySQL 테이블 생성 확인
- [x] PetClinic 직접 접속 HTTP 200 확인
- [x] 기존 Nginx Proxy 이미지 재사용
- [x] Nginx → PetClinic → MySQL 통신 확인
- [x] Nginx 경유 HTTP 200 확인
- [x] Docker Hub Push
- [x] Amazon ECR Push
- [x] ECR 이미지 등록 확인

---

## 최종 이미지

```text
Web: nginx-proxy:v1.0
App: petclinic:v2.0
DB: mysql:8.0
```

## 최종 로컬 검증 구조

```text
Client
  ↓
Nginx Proxy
  ↓
PetClinic
  ↓
MySQL
  ↓
Docker Volume
```

## 다음 작업

Day 3에서는 다음 작업을 진행한다.

- EKS 클러스터 생성
- EBS CSI Driver 확인
- Namespace 작성
- Secret 작성
- ConfigMap 작성
- StorageClass 확인
- MySQL StatefulSet 배포
- MySQL Service 및 PVC 구성
- PetClinic Deployment 및 Service 배포
- Nginx Deployment 및 Service 배포
- EKS 내부 전체 통신 검증
