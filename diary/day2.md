# 프로젝트 작업 일지 - Day 2

## 1. 날짜

2026-08-03

---

## 2. 오늘의 목표

- Spring PetClinic 애플리케이션의 MySQL 연동 방식 확인
- 기존 H2 기반 이미지가 아닌 MySQL 연동용 PetClinic 이미지 재빌드
- 단일 스테이지 이미지를 Multi-stage 방식으로 최적화
- Nginx Reverse Proxy 이미지 구성 확인
- Docker Hub와 Amazon ECR에 PetClinic 이미지 Push
- ECR 이미지 Digest와 용량 검증
- Day 3의 EKS 배포에 사용할 최종 이미지 확정
- Docker 관련 산출물과 작업 내용을 Git 저장소에 반영

---

## 3. 수행한 작업

### 3.1 기존 PetClinic 이미지 확인

Docker Host 2에서 기존 이미지를 확인했다.

```bash
docker images | grep petclinic
```

확인된 주요 이미지:

```text
petclinic:v1.0
subway1332/petclinic:v1.0
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v1.0
```

기존 `petclinic:v1.0` 이미지는 Spring PetClinic 기본 설정을 사용하고 있어 H2 기반으로 실행될 가능성이 있다고 판단했다.

이에 따라 기존 이미지 재사용 대신 MySQL 연동이 보장되는 새 이미지를 다시 빌드하기로 결정했다.

---

### 3.2 로컬 Spring PetClinic 소스 확인

MacBook의 Spring PetClinic 프로젝트 디렉터리를 확인했다.

```bash
ls
```

확인된 주요 파일:

```text
pom.xml
build.gradle
src/
target/
docker-compose.yml
k8s/
```

빌드 산출물 확인:

```bash
ls -lh target/*.jar
```

확인 결과:

```text
target/spring-petclinic-4.0.0-SNAPSHOT.jar
```

프로젝트는 WAR가 아니라 실행 가능한 Spring Boot JAR 형태로 패키징되는 구조였다.

---

### 3.3 Java 버전과 빌드 설정 확인

`pom.xml`에서 Java 버전을 확인했다.

```bash
grep -nE 'java.version|maven.compiler|spring-boot.version' pom.xml
```

확인 결과:

```text
<java.version>17</java.version>
```

기존 Dockerfile 역시 Java 17 런타임을 사용하고 있었다.

```dockerfile
FROM eclipse-temurin:17-jre

WORKDIR /app

COPY spring-petclinic-4.0.0-SNAPSHOT.jar /app/petclinic.jar

EXPOSE 8080

ENTRYPOINT ["java", "-jar", "/app/petclinic.jar"]
```

---

### 3.4 MySQL 연결 설정 확인

PetClinic 소스에서 MySQL 관련 설정을 검색했다.

```bash
grep -RInE \
  'jdbc:h2|jdbc:mysql|spring.profiles.active|spring.datasource|mysql' \
  src/main/resources docker-compose.yml k8s 2>/dev/null
```

확인된 주요 설정:

```properties
database=mysql
spring.datasource.url=${MYSQL_URL:jdbc:mysql://localhost/petclinic}
spring.datasource.username=${MYSQL_USER:petclinic}
spring.datasource.password=${MYSQL_PASS:petclinic}
```

`docker-compose.yml`에서는 다음 기본값을 사용하고 있었다.

```yaml
MYSQL_USER=petclinic
MYSQL_PASSWORD=petclinic
MYSQL_DATABASE=petclinic
```

이를 통해 MySQL 연동 시 필요한 환경변수를 정리했다.

```text
SPRING_PROFILES_ACTIVE=mysql
MYSQL_URL=jdbc:mysql://<mysql-host>:3306/petclinic
MYSQL_USER=petclinic
MYSQL_PASS=petclinic
```

---

### 3.5 Maven 빌드 수행

MacBook에서 Maven 빌드를 수행했다.

```bash
./mvnw clean package -DskipTests
```

빌드 결과:

```text
BUILD SUCCESS
```

생성된 JAR:

```text
target/spring-petclinic-4.0.0-SNAPSHOT.jar
```

JAR 수정 시간이 과거 날짜로 표시되어 원인을 확인했다.

```bash
grep -RInE 'outputTimestamp|SOURCE_DATE_EPOCH' pom.xml .mvn 2>/dev/null
```

확인 결과:

```xml
<project.build.outputTimestamp>2024-11-28T14:37:52Z</project.build.outputTimestamp>
```

즉 Maven의 reproducible build 설정으로 인해 파일 내부 타임스탬프가 고정된 것이며, 빌드 실패나 오래된 JAR 문제가 아니었다.

---

### 3.6 빌드 산출물 Docker Host 2 전송

MacBook에서 생성된 JAR와 Docker 관련 파일을 Docker Host 2로 전송했다.

초기에는 `rsync`를 사용하려 했으나 원격 서버에 `rsync`가 설치되어 있지 않아 실패했다.

오류:

```text
bash: rsync: command not found
```

이후 `scp` 방식으로 전환해 파일을 정상 전송했다.

---

### 3.7 단일 스테이지 PetClinic 이미지 빌드

기존 방식으로 단일 스테이지 이미지를 빌드했다.

```bash
docker build -t petclinic:v2.0-single-stage .
```

확인 결과:

```text
petclinic:v2.0-single-stage
DISK USAGE: 546MB
CONTENT SIZE: 169MB
```

기능적으로는 정상 동작했으나 이미지 크기가 큰 편이었다.

---

### 3.8 Multi-stage Dockerfile 작성

이미지 크기를 줄이고 빌드 재현성을 높이기 위해 Multi-stage 방식으로 변경했다.

구조:

```text
Build Stage
- Maven
- Java 17
- 소스 코드 빌드

Runtime Stage
- Eclipse Temurin JRE 17
- 최종 JAR만 포함
```

최종 이미지 빌드:

```bash
docker build -t petclinic:v2.0 .
```

이미지 비교:

```text
petclinic:v2.0               380MB / 127MB
petclinic:v2.0-single-stage  546MB / 169MB
```

단일 스테이지 대비 디스크 사용량과 콘텐츠 크기가 모두 감소했다.

---

### 3.9 이미지 아키텍처 확인

Docker Host 2가 amd64 환경이므로 최종 이미지 아키텍처를 확인했다.

```bash
docker image inspect petclinic:v2.0 \
  --format 'OS={{.Os}} Architecture={{.Architecture}}'
```

확인 결과:

```text
OS=linux Architecture=amd64
```

EKS Worker Node와 호환되는 이미지임을 확인했다.

---

### 3.10 MySQL 컨테이너와 PetClinic 이미지 연동 테스트

Docker 네트워크를 통해 MySQL과 PetClinic을 연결했다.

PetClinic 실행:

```bash
docker run -d \
  --name petclinic-v2 \
  --network petclinic-net \
  -p 8081:8080 \
  -e SPRING_PROFILES_ACTIVE=mysql \
  -e MYSQL_URL='jdbc:mysql://petclinic-mysql:3306/petclinic' \
  -e MYSQL_USER=petclinic \
  -e MYSQL_PASS=petclinic \
  petclinic:v2.0
```

로그 확인:

```bash
docker logs petclinic-v2 2>&1 \
  | grep -E \
  'Database JDBC URL|Database driver|Database version|Started PetClinicApplication'
```

확인 결과:

```text
Database JDBC URL [jdbc:mysql://petclinic-mysql:3306/petclinic]
Database driver: MySQL Connector/J
Database version: 8.0.46
```

HTTP 응답 확인:

```bash
curl -s -o /dev/null \
  -w 'HTTP Status: %{http_code}\n' \
  http://localhost:8081/
```

결과:

```text
HTTP Status: 200
```

---

### 3.11 MySQL 테이블 생성 확인

MySQL 컨테이너 내부에서 PetClinic 테이블을 확인했다.

```bash
docker exec petclinic-mysql \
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

이를 통해 PetClinic 애플리케이션이 MySQL에 정상 연결되고 스키마 초기화까지 완료했음을 확인했다.

---

### 3.12 Nginx Reverse Proxy 이미지 확인

기존 Nginx 이미지의 upstream 설정을 확인했다.

```bash
docker run --rm nginx-proxy:v1.0 nginx -T
```

실행 결과:

```text
host not found in upstream "was-service:8080"
```

이는 단독 컨테이너 실행 환경에 `was-service`라는 DNS가 없기 때문에 발생한 정상적인 현상이었다.

Nginx 이미지가 다음 upstream을 사용한다는 것을 확인했다.

```text
was-service:8080
```

따라서 Day 3의 Kubernetes Service 이름을 `was-service`로 맞추기로 결정했다.

---

### 3.13 Nginx Reverse Proxy 연동 테스트

PetClinic 컨테이너와 Nginx 컨테이너를 같은 Docker 네트워크에 배치해 프록시 동작을 확인했다.

HTTP 응답 확인:

```bash
curl -s -o /dev/null \
  -w 'PetClinic HTTP: %{http_code}\n' \
  http://localhost:8082/
```

결과:

```text
PetClinic HTTP: 200
```

Nginx가 PetClinic 애플리케이션으로 요청을 정상 전달함을 확인했다.

---

### 3.14 Docker Hub Push

최종 PetClinic 이미지를 Docker Hub용 태그로 지정했다.

```bash
docker tag petclinic:v2.0 subway1332/petclinic:v2.0
```

Docker Hub에 Push했다.

```bash
docker push subway1332/petclinic:v2.0
```

---

### 3.15 Amazon ECR Push 준비

ECR용 태그를 생성했다.

```bash
docker tag petclinic:v2.0 \
  800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0
```

ECR 로그인 중 AWS CLI 서명 만료 오류가 발생했다.

```text
InvalidSignatureException
Signature expired
```

원인은 Docker Host 2의 시스템 시간이 실제 시간과 크게 어긋나 있었기 때문이다.

---

### 3.16 시스템 시간 동기화

`chronyc tracking`과 `date` 명령으로 시간 상태를 확인했다.

확인 결과 NTP 동기화는 정상 상태였으며 시스템 시간도 정상으로 교정되었다.

```text
Leap status: Normal
System time: NTP time과 동기화
```

시간 교정 후 ECR 로그인을 다시 수행했다.

---

### 3.17 Amazon ECR Push

최종 이미지를 ECR에 Push했다.

```bash
docker push \
  800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0
```

Push 완료 후 ECR 이미지 정보를 조회했다.

```bash
aws ecr describe-images \
  --region ap-northeast-2 \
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

확인 결과:

```text
Tag: v2.0
Digest: sha256:85919255819bcfa1828bb8d9ec0006edeeac18091cde69e0c335cb64780bcf67
Size: 127380094 bytes
```

최종 ECR 이미지:

```text
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0
```

---

### 3.18 Day 2 산출물 정리

최종 이미지:

```text
PetClinic:
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0

Nginx:
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/nginx-proxy:v1.0
```

최종 Kubernetes 연동 기준:

```text
Nginx upstream: was-service:8080
PetClinic DB profile: mysql
MySQL Service 예정 이름: mysql-service
```

---

## 4. 트러블슈팅

### 4.1 기존 PetClinic 이미지의 DB 설정 불확실

#### 문제

기존 `petclinic:v1.0` 이미지가 H2 기반인지 MySQL 기반인지 확실하지 않았다.

#### 원인

기존 이미지 빌드 당시 사용된 환경변수와 프로파일 정보가 명확하게 기록되어 있지 않았다.

#### 해결

소스 코드와 `application-mysql.properties`를 직접 확인하고 새 JAR와 새 이미지를 빌드했다.

#### 검증

로그에서 다음 내용을 확인했다.

```text
Database JDBC URL [jdbc:mysql://petclinic-mysql:3306/petclinic]
Database driver: MySQL Connector/J
```

---

### 4.2 JAR 수정 시간이 과거로 표시됨

#### 문제

새로 빌드한 JAR의 수정 시간이 2024년으로 표시되었다.

#### 원인

`pom.xml`의 `project.build.outputTimestamp` 설정으로 인해 reproducible build 타임스탬프가 고정되어 있었다.

#### 해결

빌드 로그의 `BUILD SUCCESS`와 실제 JAR 내용을 기준으로 정상 빌드임을 확인했다.

---

### 4.3 rsync 명령 실패

#### 문제

MacBook에서 Docker Host 2로 파일 전송 중 오류가 발생했다.

```text
rsync: command not found
```

#### 원인

원격 Rocky Linux 서버에 `rsync`가 설치되어 있지 않았다.

#### 해결

`scp`를 사용해 파일을 전송했다.

---

### 4.4 ECR 로그인 서명 만료

#### 문제

다음 오류가 발생했다.

```text
InvalidSignatureException
Signature expired
```

#### 원인

Docker Host 2의 시스템 시간이 AWS 기준 시간과 크게 어긋나 있었다.

#### 해결

NTP 상태와 시스템 시간을 점검하고 시간 동기화 후 ECR 로그인을 다시 수행했다.

---

### 4.5 Nginx 단독 실행 시 upstream DNS 오류

#### 문제

```text
host not found in upstream "was-service:8080"
```

#### 원인

Docker 단독 실행 환경에는 `was-service`라는 DNS가 존재하지 않았다.

#### 해결

Nginx 이미지 문제로 판단하지 않고, Kubernetes에서 Service 이름을 `was-service`로 맞추기로 했다.

---

## 5. 오늘 이해한 핵심 개념

### 5.1 Spring Profile

Spring Boot는 `SPRING_PROFILES_ACTIVE` 환경변수로 실행 프로파일을 선택할 수 있다.

```text
SPRING_PROFILES_ACTIVE=mysql
```

이를 통해 H2가 아니라 MySQL 설정을 활성화했다.

---

### 5.2 Multi-stage Build

Multi-stage Build는 빌드 도구가 포함된 단계와 실제 실행 단계로 이미지를 분리한다.

```text
Build Image
→ Maven / JDK / Source

Runtime Image
→ JRE / Final JAR
```

최종 이미지에는 실행에 필요한 파일만 포함된다.

---

### 5.3 Docker Image Tag

같은 Image ID에 여러 Tag를 지정할 수 있다.

```text
petclinic:v2.0
subway1332/petclinic:v2.0
ECR/petclinic:v2.0
```

Tag는 이미지 복사본이 아니라 같은 이미지를 가리키는 이름이다.

---

### 5.4 Docker Image Digest

Digest는 이미지 내용을 식별하는 불변 식별자다.

```text
sha256:859192...
```

Tag는 변경될 수 있지만 Digest는 이미지 내용이 바뀌면 달라진다.

---

### 5.5 Docker DNS와 Kubernetes DNS

Docker 사용자 정의 네트워크에서는 컨테이너 이름을 DNS처럼 사용할 수 있다.

Kubernetes에서는 Service 이름을 DNS처럼 사용한다.

```text
Docker:
petclinic-mysql

Kubernetes:
mysql-service
was-service
```

---

### 5.6 ECR 인증과 시스템 시간

AWS Signature Version 4는 요청 시각을 검증한다.

시스템 시간이 크게 어긋나면 정상 자격 증명이 있어도 서명 만료 오류가 발생할 수 있다.

---

## 6. 산출물

### Docker 이미지

```text
petclinic:v2.0
petclinic:v2.0-single-stage
nginx-proxy:v1.0
```

### Docker Hub 이미지

```text
subway1332/petclinic:v2.0
```

### Amazon ECR 이미지

```text
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/petclinic:v2.0
800677790191.dkr.ecr.ap-northeast-2.amazonaws.com/nginx-proxy:v1.0
```

### 프로젝트 파일

```text
docker/petclinic/Dockerfile
docker/petclinic/.dockerignore
docker/nginx/Dockerfile
docker/nginx/nginx.conf
diary/day2.md
```

---

## 7. 진행 상태

### 완료

- PetClinic MySQL 설정 확인
- Maven 빌드
- 단일 스테이지 이미지 빌드
- Multi-stage 이미지 빌드
- 이미지 크기 비교
- MySQL 연동 확인
- PetClinic HTTP 200 확인
- Nginx Reverse Proxy 연동 확인
- Docker Hub Push
- ECR Push
- ECR Digest와 Size 확인
- Day 3용 이미지 URI 확정

### 미완료

- EKS 클러스터 생성
- Kubernetes Manifest 적용
- MySQL StatefulSet 배포
- PetClinic Deployment 배포
- Nginx Deployment 배포
- Ingress와 ALB 구성

### 다음 작업

- Bastion EC2와 EKS Admin EC2 구성
- EKS Cluster 생성
- EBS CSI Driver 구성
- Kubernetes Manifest 작성 및 적용
- ALB를 통한 외부 접속 확인

---

## 8. 회고

오늘은 기존 PetClinic 이미지를 그대로 사용하는 대신 소스 설정을 다시 확인하고 MySQL 연동이 확실한 새 이미지를 제작했다.

단일 스테이지 이미지를 Multi-stage 방식으로 변경하면서 이미지 크기를 줄였고, 실행 환경에 필요한 파일만 포함하도록 구조를 개선했다.

Docker Hub와 Amazon ECR 양쪽에 이미지를 Push하고, ECR Digest와 이미지 크기까지 검증했다.

특히 시스템 시간 오차가 AWS 서명 오류로 이어질 수 있다는 점과, Nginx의 upstream DNS는 실제 실행 환경의 Service 이름과 정확히 일치해야 한다는 점을 실습을 통해 이해했다.

Day 2 결과로 EKS에 배포할 최종 애플리케이션 이미지와 Nginx 이미지가 준비되었다.
