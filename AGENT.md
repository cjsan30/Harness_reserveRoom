# reserve-room 작업 안내 (AI worker용)

## 프로젝트

스터디룸 예약 REST API. 요구사항 전체는 [docs/requirements.md](docs/requirements.md)에 있다. 이 문서와 요구사항이 다르면 요구사항을 따른다.

- Java 21, Spring Boot 4.1, Gradle(Groovy) wrapper
- 기본 패키지 `io.github.cjsan30.reserveroom`. 기능별 하위 패키지(`auth`, `member`, `room`, `reservation`, `common`)로 나눈다
- PostgreSQL + Flyway(`src/main/resources/db/migration/V<번호>__<설명>.sql`) + JPA(`ddl-auto=validate`)
- 테스트: JUnit 5 + Spring Boot Test + Testcontainers PostgreSQL. 기존 `TestcontainersConfiguration`을 `@Import`해서 쓴다

## 명령

- 테스트: `./gradlew test` (Docker 실행 필요)
- 빌드: `./gradlew build`

## 규칙

- 맡은 작업 범위만 바꾼다. 다른 작업이 만든 코드는 되돌리지 않는다
- 스키마 변경은 새 Flyway 파일로만 한다. 이미 있는 마이그레이션 파일은 고치지 않는다
- 비밀값(JWT 비밀키, DB 비밀번호)을 코드에 하드코딩하지 않는다. 환경 변수로 받고, 테스트용 기본값은 `src/test/resources`에 둔다
- 새 동작에는 반드시 통합 테스트를 붙인다. 테스트를 통과시키려고 검증을 지우거나 약하게 하지 않는다
- `harness/` 폴더는 수정하지 않는다. 작업 완료 보고는 프롬프트에 적힌 `complete_assignment.ps1` 명령으로만 한다
- 원격 push, 브랜치 삭제, 기록 재작성은 하지 않는다
- 오류 응답은 `common` 패키지의 `ErrorCode`·`ApiException`·공통 처리기를 쓴다. 새 예외 처리기(`@RestControllerAdvice`)를 따로 만들지 않고 `ErrorCode`에 값을 추가한다. 코드 값은 `docs/requirements.md`의 "결정 사항"을 따른다

## 테스트 규칙

모든 테스트 클래스가 PostgreSQL 컨테이너 하나와 Spring 문맥 하나를 함께 쓴다. 다른 테스트가 남긴 데이터 때문에 실행 순서에 따라 실패하지 않도록 다음을 지킨다.

- 이메일·룸 이름 같은 고유값은 테스트마다 무작위 접미사를 붙여 만든다(예: `room-<UUID 앞 8자>`). 회원·토큰·룸 준비는 `src/test/java/.../support`의 도우미를 쓴다
- 목록 검증은 "내가 만든 항목이 들어 있는지"로 한다. 전체 개수를 단정하지 않는다
- 실제로 커밋되는 테스트(여러 스레드, 실제 HTTP 서버)는 끝날 때 자기 데이터를 지운다
- 날짜·시각은 고정 날짜 대신 주입한 `Clock` 기준 상대값(예: 내일 10:00)으로 만든다
- 작업마다 지정된 테스트 클래스 이름을 그대로 쓴다. 작업 완료 검증은 그 클래스가 있어야 통과한다

## Spring Boot 4 주의

예전 버전 지식으로 쓰면 컴파일되지 않는 부분이다.

- MockMvc 테스트 설정은 `org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc`다
- JSON은 Jackson 3이다. `ObjectMapper` 등은 `tools.jackson.databind` 패키지에 있다. 어노테이션(`@JsonProperty` 등)은 `com.fasterxml.jackson.annotation` 그대로다
- JWT는 `spring-boot-starter-security-oauth2-resource-server`(Spring Security의 Nimbus 인코더·디코더)를 쓴다. 예전 이름 `spring-boot-starter-oauth2-resource-server`는 Boot 4에서 폐기 예정이다. 별도 JWT 라이브러리는 추가하지 않는다

## Harness

- profile: harness/project/configs/project_profile.json
- preflight: pwsh -NoProfile -File harness/scripts/run_harness_preflight.ps1
- full cycle: pwsh -NoProfile -File harness/scripts/run_harness_cycle.ps1
