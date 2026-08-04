# syntax=docker/dockerfile:1

# 1단계: 애플리케이션 빌드
FROM eclipse-temurin:17-jdk-alpine AS builder

WORKDIR /workspace

COPY .mvn .mvn
COPY mvnw pom.xml ./

RUN chmod +x mvnw

# 의존성 레이어 캐시
RUN ./mvnw -B -DskipTests dependency:go-offline

COPY src src

RUN ./mvnw -B clean package -DskipTests \
    && cp target/spring-petclinic-*.jar /workspace/petclinic.jar

# 2단계: 실제 실행 이미지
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
