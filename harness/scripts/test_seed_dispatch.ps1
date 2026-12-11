param([string]$OutputDirectory = '')
$ErrorActionPreference = 'Stop'
# Tests never send real notifications: drop the operator's notification secrets (F-26).
foreach ($harnessNotifySecret in @('HARNESS_TELEGRAM_BOT_TOKEN', 'HARNESS_TELEGRAM_CHAT_ID', 'HARNESS_DISCORD_WEBHOOK_URL', 'HARNESS_NOTIFY_PROVIDER')) { [Environment]::SetEnvironmentVariable($harnessNotifySecret, $null, 'Process') }
. (Join-Path $PSScriptRoot 'harness_common.ps1')

# End-to-end regression for dispatch_seed_plan.ps1: the whole orchestration body runs
# against an isolated nested-layout fixture with a fake Codex worker. Promotion into dev
# is skipped here; the promotion functions have their own tests.

$engineRoot = Split-Path -Parent $PSScriptRoot
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $engineRoot '.test-output' }
$testRoot = Join-Path $OutputDirectory ([Guid]::NewGuid().ToString('N'))
Ensure-HarnessDirectory $testRoot
$results = New-Object 'System.Collections.Generic.List[object]'
function Assert-True($Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; $results.Add(@{ name = $Name; passed = $true }); Write-Output "PASS $Name" }
    catch {
        $results.Add(@{ name = $Name; passed = $false; error = $_.Exception.Message })
        Write-Output "FAIL $Name : $($_.Exception.Message)"
    }
}

$owner = 'agent-tests'
$planId = 'seed-e2e'
$assignmentId = 'seed-e2e__01__first-task'

function New-SeedFixture([hashtable]$ExecutionPolicy = $null) {
    $fixture = Join-Path $testRoot ('seed [e2e] ' + [Guid]::NewGuid().ToString('N'))
    Ensure-HarnessDirectory (Join-Path $fixture 'harness/project/configs')
    Copy-Item -LiteralPath (Join-Path $engineRoot 'scripts') -Destination (Join-Path $fixture 'harness/scripts') -Recurse
    Copy-Item -LiteralPath (Join-Path $engineRoot 'configs') -Destination (Join-Path $fixture 'harness/configs') -Recurse
    $profile = [IO.File]::ReadAllText((Join-Path $engineRoot 'configs/project_profile.template.json')) | ConvertFrom-Json
    if ($null -ne $ExecutionPolicy) { $profile | Add-Member -NotePropertyName execution_policy -NotePropertyValue ([pscustomobject]$ExecutionPolicy) -Force }
    Write-Utf8File (Join-Path $fixture 'harness/project/configs/project_profile.json') ($profile | ConvertTo-Json -Depth 20)
    Invoke-HarnessProcess git @('init', '-b', 'main', $fixture) | Out-Null
    Write-Utf8File (Join-Path $fixture 'baseline.txt') 'fixture'
    Invoke-HarnessProcess git @('-C', $fixture, 'add', 'baseline.txt') | Out-Null
    Invoke-HarnessProcess git @('-C', $fixture, '-c', 'core.hooksPath=', '-c', 'user.name=Harness Test', '-c', 'user.email=test@example.invalid', 'commit', '-m', 'fixture') | Out-Null
    Write-Utf8File (Join-Path $fixture 'plan.md') @"
# Seed Plan

- plan_id: $planId
- summary: end-to-end dispatch fixture

## Assignment

- owner: $owner
- title: first task
- validation: git cat-file -e HEAD:baseline.txt

### Task

Do the fixture task.

### Acceptance

- the fixture validation passes
"@
    # The fake worker completes the in-progress assignment with the next scripted result
    # and records each call, so tests can prove a worker did or did not run.
    Write-Utf8File (Join-Path $fixture 'fake-codex.ps1') @'
if ($args -contains '--version') { 'fake-codex for seed dispatch test'; return }
if ($args[0] -ne 'exec') { throw 'unexpected fake command' }
$root = $env:CODEX_HARNESS_ROOT
. (Join-Path $root 'harness/scripts/harness_common.ps1')
$queuePath = Join-Path $root 'fake-results.txt'
$queue = @([IO.File]::ReadAllLines($queuePath) | Where-Object { $_.Trim() })
if ($queue.Count -eq 0) { throw 'fake worker has no scripted result left' }
$result = $queue[0].Trim()
[IO.File]::WriteAllLines($queuePath, [string[]]@($queue | Select-Object -Skip 1))
$dirs = Get-AssignmentDirectories $root 'agent-tests'
$current = @(Get-ChildItem -LiteralPath $dirs.InProgress -Filter '*.md' -File) | Select-Object -First 1
if ($null -eq $current) { throw 'fake worker found no in-progress assignment' }
Append-Utf8File (Join-Path $root 'fake-calls.txt') ($current.BaseName + ' ' + $result)
$r = Invoke-HarnessPowerShellFile (Join-Path $root 'harness/scripts/complete_assignment.ps1') @('-Agent', 'agent-tests', '-AssignmentId', $current.BaseName, '-Result', $result) -AllowFailure
if (-not $r.Success) { throw $r.Output }
$global:LASTEXITCODE = 0
'fake completed'
'@
    return $fixture
}

function Set-FakeResults([string]$Fixture, [string[]]$Results) {
    Write-Utf8File (Join-Path $Fixture 'fake-results.txt') (($Results -join "`n") + "`n")
}

function Get-FakeCallCount([string]$Fixture) {
    $path = Join-Path $Fixture 'fake-calls.txt'
    if (-not (Test-Path -LiteralPath $path)) { return 0 }
    return @([IO.File]::ReadAllLines($path) | Where-Object { $_.Trim() }).Count
}

function Invoke-SeedDispatch([string]$Fixture, [string[]]$Arguments) {
    $previous = @{}
    foreach ($name in @('CODEX_HARNESS_ROOT', 'CODEX_GIT_WORKSPACE_ROOT', 'HARNESS_CODEX_PATH')) {
        $previous[$name] = [Environment]::GetEnvironmentVariable($name)
    }
    try {
        $env:CODEX_HARNESS_ROOT = $Fixture
        $env:CODEX_GIT_WORKSPACE_ROOT = $null
        $env:HARNESS_CODEX_PATH = Join-Path $Fixture 'fake-codex.ps1'
        $r = Invoke-HarnessPowerShellFile (Join-Path $Fixture 'harness/scripts/dispatch_seed_plan.ps1') (@('-PlanFile', 'plan.md', '-ProviderRetryDelaySeconds', '0') + $Arguments) -AllowFailure
    } finally {
        foreach ($name in $previous.Keys) { [Environment]::SetEnvironmentVariable($name, $previous[$name]) }
    }
    $summaryPath = Join-Path $Fixture "harness/reports/seed_plans/${planId}__dispatch_summary.md"
    $summary = if (Test-Path -LiteralPath $summaryPath) { [IO.File]::ReadAllText($summaryPath) } else { '' }
    return [pscustomobject]@{ Success = $r.Success; Output = $r.Output; Summary = $summary }
}

function Assert-Summary($Run, [string[]]$Lines) {
    foreach ($line in $Lines) {
        Assert-True ($Run.Summary.Contains($line)) "summary is missing '$line'`n$($Run.Summary)`n$($Run.Output)"
    }
}

$live = @('-InvokeCodex', '-SkipAutoAdvanceGit')

try {
    $fixture = New-SeedFixture
    $dirs = Get-AssignmentDirectories $fixture $owner

    Test-Case 'create-only run writes the assignment, packet, logs and summary without a worker' {
        $run = Invoke-SeedDispatch $fixture @()
        Assert-True $run.Success $run.Output
        $inbox = Join-Path $dirs.Inbox ($assignmentId + '.md')
        Assert-True (Test-Path -LiteralPath $inbox) "assignment was not created`n$($run.Output)"
        $text = [IO.File]::ReadAllText($inbox)
        Assert-True ($text.Contains("- seed_task_key: $owner|first task") -and $text.Contains('- validation: git cat-file -e HEAD:baseline.txt')) 'assignment metadata is wrong'
        Assert-True (Test-Path -LiteralPath (Join-Path $fixture "harness/reports/dispatch_packets/$assignmentId.md")) 'dispatch packet was not created'
        Assert-True ([IO.File]::ReadAllText((Join-Path $fixture 'harness/reports/seed_dispatch_log.md')).Contains("assignment_id: $assignmentId")) 'seed dispatch log entry missing'
        Assert-Summary $run @('- status: pass', '- invoke_mode: create_only', '- action: created', '- result: not-run')
        Assert-True ((Get-FakeCallCount $fixture) -eq 0) 'create-only run launched a worker'
    }

    Test-Case 'dry run reuses the pending assignment and launches no worker' {
        $run = Invoke-SeedDispatch $fixture @('-InvokeCodex', '-DryRun')
        Assert-True $run.Success $run.Output
        Assert-Summary $run @('- status: pass', '- invoke_mode: dry_run', '- result: not-run')
        Assert-True ((Get-FakeCallCount $fixture) -eq 0) 'dry run launched a worker'
        Assert-True (Test-Path -LiteralPath (Join-Path $dirs.Inbox ($assignmentId + '.md'))) 'dry run moved the assignment'
    }

    Test-Case 'live run completes the assignment once and records a skipped Git advance' {
        Set-FakeResults $fixture @('pass')
        $run = Invoke-SeedDispatch $fixture ($live + @('-MaxWorkerAttempts', '1'))
        Assert-True $run.Success $run.Output
        Assert-True (Test-Path -LiteralPath (Join-Path $dirs.Done ($assignmentId + '__pass.md'))) "assignment did not pass`n$($run.Output)"
        Assert-Summary $run @('- status: pass', '- invoke_mode: live', '- action: reused_and_invoked', '- attempts: 1', '- result: pass', '## Git Advance', '- status: skipped')
        Assert-True ((Get-FakeCallCount $fixture) -eq 1) 'worker did not run exactly once'
    }

    Test-Case 'rerun skips an already passed assignment without launching a worker' {
        $run = Invoke-SeedDispatch $fixture $live
        Assert-True $run.Success $run.Output
        Assert-Summary $run @('- status: pass', '- action: already_passed', '- status: skipped')
        Assert-True ((Get-FakeCallCount $fixture) -eq 1) 'passed assignment was run again'
    }

    Test-Case 'unresolved worker prevents accepting a previous pass' {
        $paths = Get-AssignmentWorkerPaths $fixture $assignmentId
        $record = [IO.File]::ReadAllText($paths.Record) | ConvertFrom-Json
        $record.status = 'running'
        Write-Utf8File $paths.Record ($record | ConvertTo-Json -Depth 8)
        $run = Invoke-SeedDispatch $fixture $live
        Assert-True (-not $run.Success) 'dispatch accepted a pass while its worker was unresolved'
        # The completion evidence check refuses the unconfirmed worker before the pass is reused.
        Assert-True ($run.Output.Contains('worker exit is not confirmed')) $run.Output
        Assert-Summary $run @('- status: fail')
        Assert-True ((Get-FakeCallCount $fixture) -eq 1) 'unresolved worker state launched another worker'
    }

    $fixture = New-SeedFixture
    $dirs = Get-AssignmentDirectories $fixture $owner
    Test-Case 'failed attempt is requeued with failure analysis and the next attempt passes' {
        Set-FakeResults $fixture @('fail', 'pass')
        $run = Invoke-SeedDispatch $fixture ($live + @('-MaxWorkerAttempts', '2'))
        Assert-True $run.Success $run.Output
        $done = Join-Path $dirs.Done ($assignmentId + '__pass.md')
        Assert-True (Test-Path -LiteralPath $done) "assignment did not pass after a retry`n$($run.Output)"
        Assert-True ([IO.File]::ReadAllText($done).Contains('## Previous Failure Analysis')) 'retried assignment has no failure analysis'
        Assert-True ([IO.File]::ReadAllText((Join-Path $fixture "harness/reports/dispatch_packets/$assignmentId.md")).Contains('## Previous Failure Analysis')) 'packet has no failure analysis'
        Assert-True ([IO.File]::ReadAllText((Join-Path $fixture 'harness/reports/assignment_log.md')).Contains('action: requeue')) 'requeue was not logged'
        Assert-Summary $run @('- status: pass', '- attempts: 2', '- result: pass')
        Assert-True ((Get-FakeCallCount $fixture) -eq 2) 'worker did not run twice'
    }

    $fixture = New-SeedFixture
    $dirs = Get-AssignmentDirectories $fixture $owner
    Test-Case 'exhausted attempts fail the plan and keep the failed assignment' {
        Set-FakeResults $fixture @('fail', 'fail')
        $run = Invoke-SeedDispatch $fixture ($live + @('-MaxWorkerAttempts', '2'))
        Assert-True (-not $run.Success) 'plan passed after every attempt failed'
        Assert-True (Test-Path -LiteralPath (Join-Path $dirs.Done ($assignmentId + '__fail.md'))) "failed assignment was not kept`n$($run.Output)"
        Assert-Summary $run @('- status: fail', '- attempts: 2', '- result: fail')
        Assert-True ((Get-FakeCallCount $fixture) -eq 2) 'worker did not run twice'
    }

    Test-Case 'previous failure requires -Resume and launches no worker' {
        Set-FakeResults $fixture @('pass')
        $run = Invoke-SeedDispatch $fixture $live
        Assert-True (-not $run.Success) 'previous failure was accepted without -Resume'
        Assert-Summary $run @('- status: fail', '- action: previous_failed_resume_required', "previous failed assignment requires resume: $assignmentId")
        Assert-True ((Get-FakeCallCount $fixture) -eq 2) 'worker ran without -Resume'
    }

    Test-Case '-Resume requeues the failed assignment and the retry passes' {
        $run = Invoke-SeedDispatch $fixture ($live + @('-Resume', '-MaxWorkerAttempts', '1'))
        Assert-True $run.Success $run.Output
        Assert-True ($run.Output.Contains('requeued failed assignment for resume')) $run.Output
        Assert-True (Test-Path -LiteralPath (Join-Path $dirs.Done ($assignmentId + '__pass.md'))) 'resumed assignment did not pass'
        Assert-Summary $run @('- status: pass', '- result: pass')
        Assert-True ((Get-FakeCallCount $fixture) -eq 3) 'resume did not run the worker once more'
    }

    $fixture = New-SeedFixture @{ max_attempts_per_assignment = 2 }
    $dirs = Get-AssignmentDirectories $fixture $owner
    Test-Case 'without -MaxWorkerAttempts the profile attempt limit decides, and a higher value only gets a note' {
        Set-FakeResults $fixture @('fail', 'fail', 'pass')
        $run = Invoke-SeedDispatch $fixture $live
        Assert-True (-not $run.Success) 'plan passed past the profile attempt limit'
        Assert-Summary $run @('- max_worker_attempts: profile', '- status: fail', '- attempts: 2', '- result: fail')
        Assert-True ((Get-FakeCallCount $fixture) -eq 2) "profile limit 2 was not applied`n$($run.Output)"
        $run = Invoke-SeedDispatch $fixture ($live + @('-Resume', '-MaxWorkerAttempts', '5'))
        Assert-True ($run.Output.Contains('note: -MaxWorkerAttempts 5 is above the profile max_attempts_per_assignment 2')) $run.Output
        Assert-Summary $run @('- kind: budget', 'execution budget reached: max_attempts_per_assign', '- attempts: 0')
        Assert-True ((Get-FakeCallCount $fixture) -eq 2) 'a worker ran past the profile limit on resume'
    }

    $fixture = New-SeedFixture @{ max_invocations = 0 }
    $dirs = Get-AssignmentDirectories $fixture $owner
    Test-Case 'exhausted execution budget stops the plan before any worker launch' {
        Set-FakeResults $fixture @('pass')
        $run = Invoke-SeedDispatch $fixture $live
        Assert-True (-not $run.Success) 'plan passed with no execution budget'
        Assert-Summary $run @('- status: fail', '## Stop', '- kind: budget', "- assignment_id: $assignmentId", '- action: stopped_budget', '- attempts: 0')
        Assert-True ((Get-FakeCallCount $fixture) -eq 0) 'worker launched without budget'
        # The worker entry point claims the assignment before the reservation is refused;
        # the assignment stays claimed for the operator instead of being failed or requeued.
        Assert-True (Test-Path -LiteralPath (Join-Path $dirs.InProgress ($assignmentId + '.md'))) 'refused assignment was not kept in progress'
        Assert-True (@(Get-ChildItem -LiteralPath $dirs.Done -File -ErrorAction SilentlyContinue).Count -eq 0) 'refused assignment was completed'
    }
} finally { Write-Utf8File (Join-Path $testRoot 'results.json') ($results.ToArray() | ConvertTo-Json -Depth 5) }
$failed = @($results | Where-Object { -not $_.passed }).Count
Write-Output "Seed dispatch results: $($results.Count - $failed)/$($results.Count) passed; artifacts: $testRoot"
if ($failed) { exit 1 }
