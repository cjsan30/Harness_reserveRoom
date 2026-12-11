param([string]$OutputDirectory = '')
$ErrorActionPreference = 'Stop'
# Tests never send real notifications: drop the operator's notification secrets (F-26).
foreach ($harnessNotifySecret in @('HARNESS_TELEGRAM_BOT_TOKEN', 'HARNESS_TELEGRAM_CHAT_ID', 'HARNESS_DISCORD_WEBHOOK_URL', 'HARNESS_NOTIFY_PROVIDER')) { [Environment]::SetEnvironmentVariable($harnessNotifySecret, $null, 'Process') }
. (Join-Path $PSScriptRoot 'harness_common.ps1')
. (Join-Path $PSScriptRoot 'git_workflow_common.ps1')

# End-to-end regression for dispatch_retry_prompt.ps1 (the cycle-report retry path):
# prompt selection, owner escalation, assignment and packet creation, pending reuse and
# the worker launch, against an isolated nested-layout fixture with a fake Codex worker.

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

function New-RetryFixture {
    $fixture = Join-Path $testRoot ('retry [e2e] ' + [Guid]::NewGuid().ToString('N'))
    Ensure-HarnessDirectory (Join-Path $fixture 'harness/project/configs')
    Copy-Item -LiteralPath (Join-Path $engineRoot 'scripts') -Destination (Join-Path $fixture 'harness/scripts') -Recurse
    Copy-Item -LiteralPath (Join-Path $engineRoot 'configs') -Destination (Join-Path $fixture 'harness/configs') -Recurse
    Copy-Item -LiteralPath (Join-Path $engineRoot 'configs/project_profile.template.json') -Destination (Join-Path $fixture 'harness/project/configs/project_profile.json')
    Invoke-HarnessProcess git @('init', '-b', 'main', $fixture) | Out-Null
    Write-Utf8File (Join-Path $fixture 'baseline.txt') 'fixture'
    Invoke-HarnessProcess git @('-C', $fixture, 'add', 'baseline.txt') | Out-Null
    Invoke-HarnessProcess git @('-C', $fixture, '-c', 'core.hooksPath=', '-c', 'user.name=Harness Test', '-c', 'user.email=test@example.invalid', 'commit', '-m', 'fixture') | Out-Null
    Ensure-HarnessDirectory (Get-HarnessConfiguredPath -RootDir $fixture -Name 'retry_prompts' -FallbackRelativePath 'harness/reports/retry_prompts')
    # The fake worker completes the in-progress assignment with the next scripted result
    # and records each call; with no scripted result left it fails like a broken worker.
    Write-Utf8File (Join-Path $fixture 'fake-codex.ps1') @'
if ($args -contains '--version') { 'fake-codex for retry dispatch test'; return }
if ($args[0] -ne 'exec') { throw 'unexpected fake command' }
$root = $env:CODEX_HARNESS_ROOT
. (Join-Path $root 'harness/scripts/harness_common.ps1')
$queuePath = Join-Path $root 'fake-results.txt'
$queue = @()
if (Test-Path -LiteralPath $queuePath) { $queue = @([IO.File]::ReadAllLines($queuePath) | Where-Object { $_.Trim() }) }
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

function Add-RetryPrompt([string]$Fixture, [string]$PromptId, [string]$FailureType) {
    $dir = Get-HarnessConfiguredPath -RootDir $Fixture -Name 'retry_prompts' -FallbackRelativePath 'harness/reports/retry_prompts'
    Write-Utf8File (Join-Path $dir ($PromptId + '.md')) @"
# Retry Prompt

## Meta

- prompt_id: $PromptId
- source_cycle: cycle-1
- agent: $owner
- attempt: 2

## Failure

- type: $FailureType
- module: sample-module
- command: git cat-file -e HEAD:baseline.txt
- task: fix the sample failure
- failure_signature: sig-$PromptId
"@
}

function Set-FakeResults([string]$Fixture, [string[]]$Results) {
    Write-Utf8File (Join-Path $Fixture 'fake-results.txt') (($Results -join "`n") + "`n")
}

function Get-FakeCallCount([string]$Fixture) {
    $path = Join-Path $Fixture 'fake-calls.txt'
    if (-not (Test-Path -LiteralPath $path)) { return 0 }
    return @([IO.File]::ReadAllLines($path) | Where-Object { $_.Trim() }).Count
}

function Invoke-RetryDispatch([string]$Fixture, [string[]]$Arguments) {
    $previous = @{}
    foreach ($name in @('CODEX_HARNESS_ROOT', 'CODEX_GIT_WORKSPACE_ROOT', 'HARNESS_CODEX_PATH')) {
        $previous[$name] = [Environment]::GetEnvironmentVariable($name)
    }
    try {
        $env:CODEX_HARNESS_ROOT = $Fixture
        $env:CODEX_GIT_WORKSPACE_ROOT = $null
        $env:HARNESS_CODEX_PATH = Join-Path $Fixture 'fake-codex.ps1'
        return Invoke-HarnessPowerShellFile (Join-Path $Fixture 'harness/scripts/dispatch_retry_prompt.ps1') $Arguments -AllowFailure
    } finally {
        foreach ($name in $previous.Keys) { [Environment]::SetEnvironmentVariable($name, $previous[$name]) }
    }
}

function Get-RetryAssignments([string]$Fixture, [string]$PromptId) {
    $root = Get-HarnessConfiguredPath -RootDir $Fixture -Name 'assignments_root' -FallbackRelativePath 'harness/assignments'
    return @(Get-ChildItem -LiteralPath $root -Recurse -Filter "${PromptId}__*.md" -File -ErrorAction SilentlyContinue)
}

try {
    $fixture = New-RetryFixture

    Test-Case 'a passing latest report needs no dispatch' {
        Write-Utf8File (Get-HarnessConfiguredPath -RootDir $fixture -Name 'latest_report' -FallbackRelativePath 'harness/reports/latest_report.md') "# Latest Report`n`n- status: pass`n- last_cycle: cycle-1`n"
        $r = Invoke-RetryDispatch $fixture @()
        Assert-True ($r.Success -and $r.Output.Contains('latest report is pass; dispatch not needed')) $r.Output
    }

    Test-Case 'an unknown prompt id creates nothing' {
        $r = Invoke-RetryDispatch $fixture @('-PromptId', 'missing-prompt')
        Assert-True ($r.Success -and $r.Output.Contains('retry prompt not found for prompt_id: missing-prompt')) $r.Output
        Assert-True ((Get-RetryAssignments $fixture 'missing-prompt').Count -eq 0) 'assignment created for an unknown prompt'
    }

    Test-Case 'create-only run writes the assignment, packet and dispatch log without a worker' {
        Add-RetryPrompt $fixture 'p-impl' 'implementation'
        $r = Invoke-RetryDispatch $fixture @('-PromptId', 'p-impl')
        Assert-True $r.Success $r.Output
        $files = @(Get-RetryAssignments $fixture 'p-impl')
        Assert-True ($files.Count -eq 1 -and (Split-Path -Leaf $files[0].DirectoryName) -eq 'inbox') "expected one inbox assignment`n$($r.Output)"
        $assignmentId = $files[0].BaseName
        $text = [IO.File]::ReadAllText($files[0].FullName)
        foreach ($line in @("- assignment_id: $assignmentId", '- source_prompt: p-impl.md', "- owner: $owner", '- failure_type: implementation', '- validation: git cat-file -e HEAD:baseline.txt', '- escalation: no', '- attempt: 2', '- failure_signature: sig-p-impl', '- task: fix the sample failure', '## Retry Prompt')) {
            Assert-True ($text.Contains($line)) "assignment is missing '$line'`n$text"
        }
        $packet = Join-Path (Get-HarnessConfiguredPath -RootDir $fixture -Name 'dispatch_packets' -FallbackRelativePath 'harness/reports/dispatch_packets') ($assignmentId + '.md')
        $packetText = [IO.File]::ReadAllText($packet)
        $branch = Get-GitExpectedAssignmentBranch -RootDir $fixture -Owner $owner -AssignmentId $assignmentId
        foreach ($line in @("- feature_branch: $branch", '- rule: live execution must happen on the assignment feature branch, not on main, dev, or test branches', "Then claim assignment $assignmentId,", "-Agent $owner -AssignmentId $assignmentId", '- validation: git cat-file -e HEAD:baseline.txt')) {
            Assert-True ($packetText.Contains($line)) "packet is missing '$line'`n$packetText"
        }
        Assert-True (-not $packetText.Contains('serial_dispatch_note')) 'retry packet gained the seed-only serial note'
        $log = [IO.File]::ReadAllText((Get-HarnessConfiguredPath -RootDir $fixture -Name 'dispatch_log' -FallbackRelativePath 'harness/reports/dispatch_log.md'))
        Assert-True ($log.Contains("- assignment_id: $assignmentId") -and $log.Contains('- reason: owner accepted from retry prompt')) "dispatch log entry missing`n$log"
        foreach ($line in @("selected owner: $owner", 'reason: owner accepted from retry prompt', "assignment_id: $assignmentId")) {
            Assert-True ($r.Output.Contains($line)) "output is missing '$line'`n$($r.Output)"
        }
        Assert-True ((Get-FakeCallCount $fixture) -eq 0) 'create-only run launched a worker'
    }

    Test-Case 'a compile failure is escalated to the compile owner' {
        Add-RetryPrompt $fixture 'p-compile' 'compile'
        $r = Invoke-RetryDispatch $fixture @('-PromptId', 'p-compile')
        Assert-True $r.Success $r.Output
        $expectedOwner = Get-DispatchConfigValue -RootDir $fixture -Name 'compile_owner' -Fallback 'manager-main'
        Assert-True ($r.Output.Contains("selected owner: $expectedOwner") -and $r.Output.Contains('reason: compile failures are escalated first') -and $r.Output.Contains('escalation: yes')) $r.Output
        $files = @(Get-RetryAssignments $fixture 'p-compile')
        Assert-True ($files.Count -eq 1 -and [IO.File]::ReadAllText($files[0].FullName).Contains("- owner: $expectedOwner")) 'escalated assignment not created for the compile owner'
    }

    Test-Case 'a pending assignment is reported instead of creating another' {
        $r = Invoke-RetryDispatch $fixture @('-PromptId', 'p-impl')
        Assert-True ($r.Success -and $r.Output.Contains('assignment already pending:')) $r.Output
        Assert-True ((Get-RetryAssignments $fixture 'p-impl').Count -eq 1) 'a second assignment was created'
        Assert-True ((Get-FakeCallCount $fixture) -eq 0) 'pending report launched a worker'
    }

    Test-Case 'live run launches the worker for the pending assignment' {
        Set-FakeResults $fixture @('pass')
        $r = Invoke-RetryDispatch $fixture @('-PromptId', 'p-impl', '-InvokeCodex')
        Assert-True $r.Success $r.Output
        Assert-True ((Get-FakeCallCount $fixture) -eq 1) "worker was not launched once`n$($r.Output)"
        $files = @(Get-RetryAssignments $fixture 'p-impl')
        Assert-True ($files.Count -eq 1 -and $files[0].Name.EndsWith('__pass.md')) "assignment did not pass`n$($r.Output)"
    }

    Test-Case 'a failed worker launch fails the dispatch with the worker exit code' {
        $failing = New-RetryFixture
        Add-RetryPrompt $failing 'p-fail' 'implementation'
        $r = Invoke-RetryDispatch $failing @('-PromptId', 'p-fail', '-InvokeCodex')
        Assert-True (-not $r.Success -and $r.ExitCode -ne 0) "worker failure did not fail the dispatch`n$($r.Output)"
        Assert-True ($r.Output.Contains('selected owner:')) "assignment output missing before the failure`n$($r.Output)"
    }
} finally {
    Write-Utf8File (Join-Path $testRoot 'results.json') ($results.ToArray() | ConvertTo-Json -Depth 5)
}

$failed = @($results | Where-Object { -not $_.passed }).Count
Write-Output ("Retry dispatch results: {0}/{1} passed; artifacts: {2}" -f ($results.Count - $failed), $results.Count, $testRoot)
if ($failed -gt 0) { exit 1 }
