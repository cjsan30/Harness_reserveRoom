# 불변 규칙과 회귀 테스트 대응표

엔진이 어떤 변경에서도 지켜야 하는 불변 규칙 I1~I10과, 각 규칙을 지키는지 확인하는 회귀 테스트를 짝지은 표입니다.
리팩터링 중에는 이 표에 있는 테스트가 "동작이 바뀌지 않았다"는 판정 기준입니다. 규칙 정의의 출처는 `CLAUDE.md`의 "불변 규칙"과 핵심 설계서(`claude/great-gates-d5v6fu` 브랜치의 `docs/core_design.md` 4절)입니다.

- 형식: 테스트 줄은 `` - `<테스트 파일>` :: `<case 이름 또는 그 앞부분>` `` 입니다. 반복문으로 만드는 case(`$mode`, `$layout` 등)는 변수 앞의 고정 부분만 적습니다.
- 자동 확인: `test_harness_layout.ps1`의 `invariant table names existing regression cases` case가 이 문서의 모든 테스트 줄이 실제 테스트 파일에 있는지, I1~I10 각 절에 테스트가 하나 이상 있는지 검사합니다. case 이름을 바꾸거나 테스트를 옮기면 이 표도 함께 고칩니다.

## I1. 성공은 실행 증거 바인딩으로만 판정

코드 스냅샷·HEAD·검증 로그·worker 종료가 묶인 증거만 성공으로 인정합니다. `result: pass` 문자열이나 AI의 설명은 믿지 않습니다.
구현: `assignment_evidence.ps1`, `complete_assignment.ps1`

- `test_assignment_evidence.ps1` :: `success executes assertion and binds code command log and time`
- `test_assignment_evidence.ps1` :: `nonzero command exit leaves assignment incomplete with failure evidence`
- `test_assignment_evidence.ps1` :: `validation that edits source cannot certify its old snapshot`
- `test_assignment_evidence.ps1` :: `PowerShell validation errors cannot be hidden by a trailing exit zero`
- `test_assignment_evidence.ps1` :: `manually written legacy pass is unverified`
- `test_assignment_evidence.ps1` :: `worker nonzero exit, active exit and another attempt invalidate success`
- `test_assignment_evidence.ps1` :: `seed resume never trusts a legacy pass file`
- `test_assignment_evidence.ps1` :: `dispatch lifecycle rejects a pass after source changes`
- `test_assignment_evidence.ps1` :: `feature finalization rejects missing proof before touching Git`
- `test_harness_shell.ps1` :: `validation rejects success no-ops and masked failure`
- `test_harness_dashboard.ps1` :: `source change invalidates previous completion`

## I2. provider 실패 이벤트는 exit 0이어도 실패, 대체 실행 금지

provider가 명시적 실패나 불완전한 응답을 내면 프로세스 종료 코드가 0이어도 실패입니다. 선택된 provider가 없거나 지원하지 않으면 다른 provider로 바꿔 실행하지 않습니다.
구현: `provider_contract.ps1`, `provider_claude.ps1`

- `test_provider_claude.ps1` :: `failure or incomplete response cannot succeed: `
- `test_provider_claude.ps1` :: `missing Claude never falls back to Codex`
- `test_provider_contract.ps1` :: `normalized result separates process response and usage: `
- `test_provider_contract.ps1` :: `unsupported selection rejected: `
- `test_provider_contract.ps1` :: `missing explicit executable cannot fall back to installed Codex`
- `test_failure_policy.ps1` :: `provider texts in tool output or a normal result are not provider failures`
- `test_harness_cli.ps1` :: `child nonzero result is never converted to CLI success`

## I3. 모르는 사용량은 unknown, 미확정 예약은 환불하지 않음

사용량을 확인할 수 없으면 0이 아니라 unknown(null)으로 기록합니다. 종료가 확인되지 않은 실행의 예약은 자동으로 지우거나 환불하지 않습니다.
구현: `execution_usage.ps1`, `assignment_state.ps1`(`New-AssignmentWorkerIntent`)

- `test_execution_usage.ps1` :: `incomplete or malformed usage is unknown: `
- `test_execution_usage.ps1` :: `zero and malformed policy fail closed before reservation`
- `test_execution_usage.ps1` :: `token threshold blocks unknown, concurrent and exhausted usage`
- `test_execution_usage.ps1` :: `ledger identity and corrupt JSON fail closed`
- `test_provider_claude.ps1` :: `unknown token counts are not zero: `
- `test_provider_claude.ps1` :: `unknown Claude usage blocks the next Codex reservation`
- `test_harness_dashboard.ps1` :: `malformed usage is unavailable rather than zero`
- `test_harness_recovery.ps1` :: `running worker with a vanished process is neither requeued, relaunched nor refunded`

## I4. 종료가 확인되지 않은 worker는 자동 재실행·해제하지 않음

`starting`·`running` 상태로 남은 worker는 프로세스가 사라졌더라도 자동으로 다시 큐에 넣거나 다시 실행하지 않습니다. 사람이 확인할 때까지 실패로 닫습니다(fail closed).
구현: `assignment_state.ps1`, `assignment_queue.ps1`(`Restore-StaleInProgressAssignments`), `run_assignment_worker.ps1`

- `test_harness_recovery.ps1` :: `durable prelaunch intent blocks recovery and duplicate start`
- `test_harness_recovery.ps1` :: `running worker with a vanished process is neither requeued, relaunched nor refunded`
- `test_harness_recovery.ps1` :: `seed resume never reports pass with unresolved `
- `test_assignment_evidence.ps1` :: `ambiguous assignment state cannot move to done`
- `test_seed_dispatch.ps1` :: `unresolved worker prevents accepting a previous pass`

## I5. 잠금은 lease 객체로만, 경과 시간으로 소유자를 무시하지 않음

잠금은 lease를 받아(acquire) 반환(release)합니다. 오래됐다는 이유만으로 살아 있는 소유자의 잠금을 무시하거나 지우지 않습니다.
구현: `harness_lease.ps1`

- `test_harness_safety.ps1` :: `live lock cannot expire by age`
- `test_harness_safety.ps1` :: `another process cannot release owner lock`
- `test_harness_safety.ps1` :: `unknown legacy lock is not removed by age`
- `test_harness_safety.ps1` :: `old lease cannot release a new owner in the same process`
- `test_harness_safety.ps1` :: `killed owner permits immediate lock recovery`
- `test_harness_safety.ps1` :: `simultaneous processes have only one lock owner`
- `test_execution_usage.ps1` :: `two competing processes cannot overbook last launch`

## I6. 큐 전환은 journal을 거쳐 원자적·멱등으로 복구

작업 파일의 상태 이동은 journal에 먼저 기록하고, 중간에 끊겨도 같은 결과로 복구합니다. 충돌하면 덮어쓰지 않고 멈춥니다.
구현: `assignment_state.ps1`

- `test_harness_recovery.ps1` :: `killed queue writer recovers after `
- `test_harness_recovery.ps1` :: `blocks reconciliation without overwriting`
- `test_harness_recovery.ps1` :: `corrupt journal fails closed`
- `test_harness_recovery.ps1` :: `journal path escape is rejected before mutation`
- `test_harness_recovery.ps1` :: `two simultaneous reconcilers preserve one queue destination`
- `test_harness_recovery.ps1` :: `completion retry is idempotent and conflicting result is rejected`

## I7. 승인은 저장소·source branch/head·target·stage에 묶임

승격 승인은 저장소 루트, source 브랜치와 커밋, 대상 브랜치, 단계에 묶입니다. 범위가 다른 승인은 다시 쓰지 않습니다.
구현: `git_workflow_state.ps1`(`Get-BoundGitApproval`), `authorize_branch_promotion.ps1`, `merge_authorized_branch.ps1`, `merge_pr_if_allowed.ps1`

- `test_harness_safety.ps1` :: `matching approval permits promotion`
- `test_harness_safety.ps1` :: `foreign approval `
- `test_harness_safety.ps1` :: `legacy unbound approval is rejected`
- `test_harness_safety.ps1` :: `optimistic state update prevents lost approvals`
- `test_harness_safety.ps1` :: `approval request and decision retain repository scope`
- `test_harness_safety.ps1` :: `decision rejects a request for a different commit`
- `test_harness_safety.ps1` :: `PR merge rejects a foreign approval before calling merge`
- `test_harness_safety.ps1` :: `matching PR merge pins the remote head`
- `test_harness_safety.ps1` :: `local merge checks authorization even without hooks`

## I8. 권한을 넓혀 통과시키지 않음

권한 우회(bypassPermissions), 무제한 shell, 임의 스크립트 실행 같은 방법으로 작업을 통과시키지 않습니다. 권한 거부는 그대로 멈춤 사유가 됩니다.
구현: `provider_contract.ps1`, `provider_claude.ps1`의 인수 구성, `harness_cli.ps1`, `run_harness_shell.ps1`

- `test_provider_claude.ps1` :: `launch preserves literal model and denies permission bypass without executing`
- `test_provider_contract.ps1` :: `adapter builds the existing restricted Codex arguments`
- `test_harness_cli.ps1` :: `arbitrary script command cannot be selected`
- `test_harness_shell.ps1` :: `bridge refuses arbitrary entry point and help is side effect free`
- `test_failure_policy.ps1` :: `permission denials stop without counting and name the denied command`

## I9. 로그·증거는 쓰기 전에 비밀값을 가림

worker 출력, gate 로그, 실패 메모, 환경 manifest에 비밀값이 들어가기 전에 가립니다.
구현: `secret_redaction.ps1`

- `test_harness_safety.ps1` :: `runtime output masks credentials but keeps usage counters`
- `test_harness_safety.ps1` :: `masking keeps provider stream-json lines valid JSON`
- `test_harness_safety.ps1` :: `git gate logs mask credentials printed by the gate command`
- `test_harness_safety.ps1` :: `manifest never copies secret section values`
- `test_harness_safety.ps1` :: `misplaced credential blocks intake without echoing its value`
- `test_failure_policy.ps1` :: `failure memo stays under its cap and masks secrets in notes`

## I10. 실행 시간 상한을 넘으면 provider 트리만 종료, 결과는 실패·usage unknown

한 번의 실행이 `max_invocation_seconds`를 넘으면 provider 프로세스 트리만 끝냅니다. 그 밖의 프로세스는 건드리지 않습니다. 결과는 실패이고 사용량은 unknown입니다.
구현: `worker_timeout_watchdog.ps1`, `run_assignment_worker.ps1`

- `test_provider_contract.ps1` :: `worker exceeding max_invocation_seconds is stopped and recorded as a failed exit`
- `test_provider_contract.ps1` :: `max_invocation_seconds accepts null or a positive integer only`
- `test_failure_policy.ps1` :: `idle timeout is an environment hang and a busy timeout counts`

## R0에서 보강한 테스트 (2026-12-05)

| 규칙 | 보강 전 빈틈 | 추가한 검증 |
| --- | --- | --- |
| I3 | 종료 미확인 실행의 예약이 복구 시도 뒤에도 남는지 직접 확인하는 테스트가 없었음 | `running worker with a vanished process ...` case에서 예약이 `reserved`로 남고 unknown으로 집계되는지 확인 |
| I4 | `starting` 상태만 확인했고, 프로세스가 사라진 `running` worker는 확인하지 않았음 | 같은 case에서 stale 복구, 종료 정리(`Repair-AssignmentWorkerExit`), 재실행이 모두 거부되는지 확인 |
| I10 | provider 자식 프로세스가 종료되는 것만 확인했고, 관계없는 프로세스가 살아남는지는 확인하지 않았음 | 시간 초과 case에서 호출자가 띄운 별도 프로세스가 살아남는지 확인 |
