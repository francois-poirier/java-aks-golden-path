FROM maven:3.9-eclipse-temurin-21 AS b
WORKDIR /s
COPY . .
RUN mvn -q -B package -DskipTests
FROM eclipse-temurin:21-jre
COPY --from=b /s/target/app.jar /app.jar
ENTRYPOINT ["java","-jar","/app.jar"]
