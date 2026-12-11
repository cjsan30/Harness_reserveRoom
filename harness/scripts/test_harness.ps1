param(
    [switch]$SyntaxOnly,
    # Suites that run at the same time, each in its own PowerShell process. 1 runs them one
    # by one. Suites use their own fixture directories, so they do not share state.
    [ValidateRange(1, 16)]
    [int]$MaxParallel = 4
)
$ErrorActionPreference = 'Stop'
# Tests never send real notifications: drop the operator's notification secrets (F-26).
foreach ($harnessNotifySecret in @('HARNESS_TELEGRAM_BOT_TOKEN', 'HARNESS_TELEGRAM_CHAT_ID', 'HARNESS_DISCORD_WEBHOOK_URL', 'HARNESS_NOTIFY_PROVIDER')) { [Environment]::SetEnvironmentVariable($harnessNotifySecret, $null, 'Process') }
$root = Split-Path -Parent $PSScriptRoot
$failures = New-Object 'System.Collections.Generic.List[string]'
$scripts = @(Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File)
. (Join-Path $PSScriptRoot 'whitespace_style.ps1')
$styleIssues = 0
foreach ($file in $scripts) {
    $tokens = $null; $errors = $null
    [Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors) | Out-Null
    foreach ($parseIssue in $errors) {
        $failures.Add("$($file.Name):$($parseIssue.Extent.StartLineNumber) $($parseIssue.Message)")
    }
    foreach ($issue in @(Get-HarnessWhitespaceIssues $file.FullName)) {
        $styleIssues++
        $failures.Add("$($file.Name):$($issue.line) missing space (PSUseConsistentWhitespace style)")
    }
}
foreach ($directory in @('configs', 'project', '.harness')) {
    if (-not (Test-Path -LiteralPath (Join-Path $root $directory) -PathType Container)) { continue }
    foreach ($file in @(Get-ChildItem -LiteralPath (Join-Path $root $directory) -Filter '*.json' -File -Recurse -Force)) {
        try { Get-Content -Raw -Encoding UTF8 -LiteralPath $file.FullName | ConvertFrom-Json | Out-Null }
        catch { $failures.Add("invalid JSON: $($file.FullName)") }
    }
}
if ($failures.Count -gt 0) { $failures | Write-Output; exit 1 }
Write-Output "Syntax: $($scripts.Count) PowerShell scripts and configuration JSON passed (whitespace style checked)"
if ($SyntaxOnly) { exit 0 }
. (Join-Path $PSScriptRoot 'harness_common.ps1')

# Report order. Entrypoint runs after Shell because it reuses Shell's fixture.
$suites = @('test_harness_safety.ps1', 'test_harness_recovery.ps1', 'test_execution_usage.ps1', 'test_failure_policy.ps1', 'test_environment_repair.ps1', 'test_notifications.ps1', 'test_assignment_evidence.ps1', 'test_seed_dispatch.ps1', 'test_retry_dispatch.ps1', 'test_harness_layout.ps1', 'test_harness_cli.ps1', 'test_provider_contract.ps1', 'test_provider_claude.ps1', 'test_harness_shell.ps1', 'test_harness_entrypoints.ps1', 'test_harness_dashboard.ps1', 'test_git_workflow_policy.ps1', 'test_project_adapter.ps1', 'test_project_init.ps1')
# Start order: the longest suites first (Shell first, since Entrypoint waits for it), so
# the slowest chain does not start last.
$startFirst = @('test_harness_shell.ps1', 'test_seed_dispatch.ps1', 'test_harness_layout.ps1', 'test_project_init.ps1', 'test_provider_claude.ps1', 'test_assignment_evidence.ps1')
$pending = New-Object 'System.Collections.Generic.List[string]'
foreach ($suite in @($startFirst + $suites)) {
    if ($suite -ne 'test_harness_entrypoints.ps1' -and -not $pending.Contains($suite)) { $pending.Add($suite) }
}

$powerShell = Get-HarnessPowerShellExecutable
$runDirectory = Join-Path (Join-Path $root '.test-output') ('runner-' + [Guid]::NewGuid().ToString('N'))
Ensure-HarnessDirectory $runDirectory
# A child writes with the console encoding when its output is redirected to a file.
$childEncoding = [Console]::OutputEncoding
$results = @{}
$running = @{}
$entrypointArguments = $null

function ConvertTo-RunnerArgument([string]$Value) {
    if ($Value -notmatch '[\s"]') { return $Value }
    return '"' + ($Value -replace '"', '\"') + '"'
}

function Start-RunnerSuite([string]$Suite, [string[]]$Arguments = @()) {
    $out = Join-Path $runDirectory ($Suite + '.out')
    $err = Join-Path $runDirectory ($Suite + '.err')
    $argumentList = @('-NoProfile')
    if (Test-HarnessIsWindows) { $argumentList += @('-ExecutionPolicy', 'Bypass') }
    $argumentList += @('-File', (Join-Path $PSScriptRoot $Suite)) + @($Arguments)
    $quoted = @($argumentList | ForEach-Object { ConvertTo-RunnerArgument ([string]$_) }) -join ' '
    $process = Start-Process -FilePath $powerShell -ArgumentList $quoted -WorkingDirectory $root -NoNewWindow -PassThru -RedirectStandardOutput $out -RedirectStandardError $err
    # Touch the handle now: without it Windows PowerShell can report a null exit code.
    $null = $process.Handle
    $running[$Suite] = [pscustomobject]@{ Process = $process; Out = $out; Err = $err }
}

function Read-RunnerText([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { return '' }
    return [IO.File]::ReadAllText($Path, $childEncoding)
}

$printed = 0
$failed = $false
try {
    while ($pending.Count -gt 0 -or $running.Count -gt 0) {
        while ($running.Count -lt $MaxParallel -and $pending.Count -gt 0) {
            $next = $pending[0]
            $pending.RemoveAt(0)
            if ($next -eq 'test_harness_entrypoints.ps1') { Start-RunnerSuite $next $entrypointArguments }
            else { Start-RunnerSuite $next }
        }
        $finished = @($running.Keys | Where-Object { $running[$_].Process.HasExited })
        if ($finished.Count -eq 0) {
            Start-Sleep -Milliseconds 200
            continue
        }
        foreach ($suite in $finished) {
            $job = $running[$suite]
            $job.Process.WaitForExit()
            $text = ((Read-RunnerText $job.Out) + (Read-RunnerText $job.Err)).TrimEnd()
            $exitCode = $job.Process.ExitCode
            $running.Remove($suite)
            $results[$suite] = [pscustomobject]@{ Output = $text; Success = ($exitCode -eq 0) }
            if ($suite -eq 'test_harness_shell.ps1') {
                if ($exitCode -eq 0) {
                    $fixtureMatch = [regex]::Match($text, 'Shell results: (\d+)/\1 passed; artifacts: ([^\r\n]+)')
                    if (-not $fixtureMatch.Success) { throw 'shell fixture path missing for entrypoint regression' }
                    $entrypointArguments = @('-FixtureDirectory', $fixtureMatch.Groups[2].Value.Trim())
                    $pending.Insert(0, 'test_harness_entrypoints.ps1')
                } else {
                    # Entrypoint needs a passing Shell fixture; it is reported as not run.
                    $results['test_harness_entrypoints.ps1'] = [pscustomobject]@{ Output = 'Entrypoint regression not run: Shell suite failed'; Success = $false }
                }
            }
        }
        # Print in report order as soon as each next suite has finished.
        while ($printed -lt $suites.Count -and $results.ContainsKey($suites[$printed])) {
            $result = $results[$suites[$printed]]
            Write-Output $result.Output
            if (-not $result.Success) { $failed = $true }
            $printed++
        }
    }
} finally {
    # On an error or Ctrl+C, do not leave suite processes running behind the runner.
    foreach ($job in @($running.Values)) {
        if (-not $job.Process.HasExited) {
            try { $job.Process.Kill() } catch { Write-Output "could not stop suite process $($job.Process.Id)" }
        }
    }
}
Remove-Item -LiteralPath $runDirectory -Recurse -Force -ErrorAction SilentlyContinue
if ($failed) { exit 1 }
exit 0
