# Assignment Seed Plan

## Meta

- plan_id: reserve-room-v1
- summary: Study room reservation API in six serial assignments
- dispatch_mode: serial

## Assignment

- owner: agent-data
- title: schema-foundation
- work_area: src/main/resources

### Task

Create the database foundation described in docs/requirements.md. Add Flyway migration V1 with tables for members (id, email unique, password_hash, name, role, created_at), rooms (id, name unique, capacity, location, active, created_at) and reservations (id, member_id, room_id, start_at, end_at, status, created_at, canceled_at) with foreign keys and sensible indexes. Add a second migration that inserts the seed admin account with a BCrypt hash of the development password listed in docs/env_manifest.md. Configure application.properties to read DB_URL, DB_USERNAME, DB_PASSWORD from the environment, set spring.jpa.hibernate.ddl-auto=validate and the Asia/Seoul JDBC time zone. Add JPA entities for the three tables so validation passes.

### Acceptance

- ./gradlew test passes with Testcontainers PostgreSQL and the migrations applied
- an integration test confirms the seed admin row exists with role ADMIN and a BCrypt hash, not a plain password

### Notes

Do not implement endpoints yet. Keep later concurrency work possible: reservations must store start_at and end_at as timestamps.

## Assignment

- owner: agent-runtime
- title: auth-jwt
- work_area: project-wide
- validation: .\gradlew.bat test --tests *AuthApiTests && .\gradlew.bat test --tests *MemberMeApiTests && .\gradlew.bat test --tests *ErrorResponseTests

### Task

Implement sign-up, login and the current-member endpoint from docs/requirements.md section 1, plus the shared error handling and test support that later assignments reuse.

1. Authentication: Spring Security with stateless JWT (HS256) Bearer tokens. Use Spring Security's own JWT support through `spring-boot-starter-security-oauth2-resource-server` (Nimbus encoder and decoder with the HS256 secret key); do not add a third-party JWT library. Read the signing key from JWT_SECRET. Tokens carry the member id as `sub` and the role as a `role` claim; `expiresIn` is 3600 seconds. Passwords are BCrypt.
2. Common error handling in package `common`, following the decisions in docs/requirements.md: an `ErrorCode` enum holding code and HTTP status, an `ApiException` carrying an `ErrorCode`, an `ErrorResponse` record `{code, message}`, and one `@RestControllerAdvice` that maps bean validation failures, malformed JSON and path or query type mismatches to 400 VALIDATION_FAILED, unknown paths to 404 NOT_FOUND, and `ApiException` to its own status. Security rejections must use the same body: a JSON `AuthenticationEntryPoint` for 401 UNAUTHORIZED and a JSON `AccessDeniedHandler` for 403 FORBIDDEN.
3. Test support in `src/test/java/io/github/cjsan30/reserveroom/support`: a helper that signs up a member with unique values and returns its access token, and a helper that returns an admin access token by logging in as the seed admin. Later assignments reuse these.
4. In `TestcontainersConfiguration`, replace `postgres:latest` with `postgres:18` so the database major version is fixed.

### Acceptance

- `AuthApiTests` cover sign-up 201, duplicate e-mail 409 DUPLICATE_EMAIL, sign-up validation 400 VALIDATION_FAILED, login success with `{accessToken, tokenType: "Bearer", expiresIn: 3600}`, wrong password 401 INVALID_CREDENTIALS, and seed admin login
- `MemberMeApiTests` cover `/api/members/me` with a valid token, without a token (401 UNAUTHORIZED) and with an invalid or expired token (401 UNAUTHORIZED)
- `ErrorResponseTests` cover malformed JSON 400, an unknown path 404 and a security rejection, each asserting the exact `{code, message}` body
- the validation command passes, and ./gradlew test passes

### Notes

Edit build.gradle for the resource-server starter; that is why this work area is project-wide. Do not touch harness/. Follow the test rules and Spring Boot 4 notes in AGENT.md. Later assignments add values to `ErrorCode` instead of creating new exception handlers.

## Assignment

- owner: agent-api
- title: rooms-api
- work_area: src
- validation: .\gradlew.bat test --tests *RoomApiTests

### Task

Implement the room endpoints from docs/requirements.md section 2 and its decisions: list active rooms for members, and create, update and deactivate for admins only. Enforce name uniqueness (409 DUPLICATE_ROOM_NAME, including names of inactive rooms) and capacity 1 to 20 (400 VALIDATION_FAILED) on both create and update. Update or deactivate of a missing or inactive room returns 404 ROOM_NOT_FOUND. Use the common error handling and test support from auth-jwt.

### Acceptance

- `RoomApiTests` cover member list, admin create 201, duplicate name 409, invalid capacity 400 on create and on update, update, deactivation removing the room from the list, update of an inactive room 404, no token 401, and a USER calling create, update and deactivate 403
- the validation command passes, and ./gradlew test passes

### Notes

Assert that a created room is in the list, not the total list size.

## Assignment

- owner: agent-domain
- title: reservation-rules
- work_area: src
- validation: .\gradlew.bat test --tests *ReservationRuleTests && .\gradlew.bat test --tests *ReservationCancelApiTests && .\gradlew.bat test --tests *MyReservationsApiTests

### Task

Implement reservation create, cancel and my-reservations from docs/requirements.md section 3 and its decisions, with every reservation rule: 30-minute units and 30 minutes to 4 hours, 09:00 to 22:00 on one date, and no past times (all 400 INVALID_RESERVATION_TIME); half-open overlap with a CONFIRMED reservation in the same room (409 RESERVATION_CONFLICT); the same member holding an overlapping CONFIRMED reservation in any room (409 MEMBER_TIME_CONFLICT); an inactive or missing room (404 ROOM_NOT_FOUND). When both conflicts apply, return RESERVATION_CONFLICT. Cancel is allowed only for the owner (403 FORBIDDEN otherwise), only before start (409 RESERVATION_ALREADY_STARTED) and only once (409 RESERVATION_ALREADY_CANCELED); a missing reservation returns 404 RESERVATION_NOT_FOUND. My reservations include CANCELED ones with their status, ordered by start time ascending.

### Acceptance

- `ReservationRuleTests` cover each rule above, including the boundary case 10:00-11:00 followed by 11:00-12:00 succeeding, a canceled reservation not blocking the same time, and no token 401
- `ReservationCancelApiTests` cover owner cancel, another member 403, after start 409, twice 409 and missing 404
- `MyReservationsApiTests` cover ordering and the inclusion of canceled reservations
- the validation command passes, and ./gradlew test passes

### Notes

Make the current time injectable (a `Clock` bean) so time-dependent rules are testable; tests build dates relative to that clock, never fixed calendar dates.

## Assignment

- owner: agent-data
- title: concurrency-guarantee
- work_area: src
- validation: .\gradlew.bat test --tests *ReservationConcurrencyTests && .\gradlew.bat test --tests *ReservationRuleTests

### Task

Guarantee at the database level, as required by docs/requirements.md section 4, that CONFIRMED reservations never overlap in the same room and that one member never holds overlapping CONFIRMED reservations, even under concurrent requests. Add a new Flyway migration with the btree_gist extension and two exclusion constraints on a half-open time range for CONFIRMED rows: one per room and one per member. Translate the violations (SQLState 23P01) into 409 RESERVATION_CONFLICT or 409 MEMBER_TIME_CONFLICT by constraint name, so the violation surfaces inside the request (for example with saveAndFlush) rather than as a 500. Explain the chosen approach in a code comment.

### Acceptance

- `ReservationConcurrencyTests` send at least 10 simultaneous overlapping requests for one room from different members and assert exactly one 201 and the rest 409 RESERVATION_CONFLICT, and send at least 10 simultaneous requests from one member for the same time in different rooms and assert exactly one 201 and the rest 409 MEMBER_TIME_CONFLICT
- these tests commit real data, so they use unique rooms and members and delete their own rows afterwards
- the validation command passes, and ./gradlew test passes, including all earlier tests

### Notes

Do not edit existing migration files; add a new one. The Java translation of the violation is part of this assignment.

## Assignment

- owner: agent-api
- title: availability-api
- work_area: src
- validation: .\gradlew.bat test --tests *RoomAvailabilityApiTests

### Task

Implement GET /api/rooms/{id}/availability?date=YYYY-MM-DD from docs/requirements.md section 3 and its decisions: return `{roomId, date, slots: [{startAt, endAt, available}]}` with the 26 thirty-minute slots between 09:00 and 22:00. Only CONFIRMED reservations block a slot, and slots that have already started are not available.

### Acceptance

- `RoomAvailabilityApiTests` cover a day with no reservations (26 available slots), a reservation blocking exactly its slots, a canceled reservation not blocking, past slots unavailable on today's date, an invalid date 400 VALIDATION_FAILED, a missing or inactive room 404 ROOM_NOT_FOUND, and no token 401
- the validation command passes, and ./gradlew test passes

### Notes

Use the injectable Clock for "already started"; the common error handling already exists.
