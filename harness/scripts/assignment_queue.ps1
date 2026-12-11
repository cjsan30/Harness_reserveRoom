# Loaded by harness_common.ps1. Stale recovery, retry counts and handoff context.
function Restore-StaleInProgressAssignments {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Owner,
        [int]$StaleAfterSeconds = 7200
    )

    $ownerDirs = Get-AssignmentDirectories -RootDir $RootDir -Owner $Owner
    $assignmentLog = Get-HarnessConfiguredPath -RootDir $RootDir -Name "assignment_log" -FallbackRelativePath "harness/reports/assignment_log.md"
    $now = Get-Date
    $recovered = New-Object System.Collections.Generic.List[string]

    $queueLease = Enter-AssignmentQueue $RootDir $Owner
    try {
    foreach ($item in (Get-ChildItem -LiteralPath $ownerDirs.InProgress -Filter '*.md' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime)) {
        $ageSeconds = ($now - $item.LastWriteTime).TotalSeconds
        if ($ageSeconds -lt $StaleAfterSeconds) {
            continue
        }

        $content = Get-Content -LiteralPath $item.FullName
        $assignmentId = Get-MarkdownValue -Content $content -Key "assignment_id"
        if ([string]::IsNullOrWhiteSpace($assignmentId)) {
            $assignmentId = $item.BaseName
        }

        $invokeLockPath = Get-AssignmentInvokeLockPath -RootDir $RootDir -AssignmentId $assignmentId
        # Acquire instead of probing: launch and recovery must not race.
        $invokeLease = Acquire-HarnessLock (Split-Path -Parent $invokeLockPath) (Split-Path -Leaf $invokeLockPath)
        if ($null -eq $invokeLease) {
            continue
        }
        try {
        if (Test-AssignmentWorkerUnsettled $RootDir $assignmentId) {
            Write-Warning "worker execution requires reconciliation; not requeued: $assignmentId"
            continue
        }
        $updatedContent = Get-Content -Raw -LiteralPath $item.FullName
        $updatedContent = $updatedContent -replace "- status: in_progress", "- status: inbox"
        $recoveryNote = @"

## Recovery

- recovered_at: $($now.ToString("o"))
- recovered_by: harness stale assignment recovery
- reason: in_progress assignment exceeded $StaleAfterSeconds seconds without an active invoke lock
"@
        $updatedContent += $recoveryNote
        $targetPath = Join-Path $ownerDirs.Inbox $item.Name
        Move-FileWithUpdatedContent -SourcePath $item.FullName -TargetPath $targetPath -UpdatedContent $updatedContent -QueueLease $queueLease

        $entry = @"
- time: $($now.ToString("yyyy-MM-dd HH:mm:ss"))
  - action: recover
  - owner: $Owner
  - assignment_id: $assignmentId
  - assignment: $($item.Name)
  - reason: stale in_progress without invoke lock
"@
        Append-Utf8File -Path $assignmentLog -Content $entry
        $recovered.Add($targetPath) | Out-Null
        } finally { Release-HarnessLock $invokeLease }
    }
    } finally { Release-HarnessLock $queueLease }

    return $recovered.ToArray()
}

function Get-RetryAttemptInfo {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RetryDir,
        [Parameter(Mandatory = $true)]
        [string]$FailureSignature,
        [Parameter(Mandatory = $true)]
        [string]$SourceCycle
    )

    Ensure-HarnessDirectory -Path $RetryDir

    $existingPrompts = Get-ChildItem -LiteralPath $RetryDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne ".gitkeep" }

    $sameCycle = $null
    $maxAttempt = 0

    foreach ($prompt in $existingPrompts) {
        $content = Get-Content -LiteralPath $prompt.FullName
        $signature = Get-MarkdownValue -Content $content -Key "failure_signature"
        if ($signature -ne $FailureSignature) {
            continue
        }

        $attempt = Get-MarkdownValue -Content $content -Key "attempt"
        $attemptValue = 0
        if ([int]::TryParse($attempt, [ref]$attemptValue)) {
            if ($attemptValue -gt $maxAttempt) {
                $maxAttempt = $attemptValue
            }
        }

        $cycle = Get-MarkdownValue -Content $content -Key "source_cycle"
        if ($cycle -eq $SourceCycle -and $null -eq $sameCycle) {
            $sameCycle = $prompt.FullName
        }
    }

    return @{
        ExistingPrompt = $sameCycle
        NextAttempt = ($maxAttempt + 1)
    }
}

function Get-ConsecutiveFailureCount {
    param(
        [Parameter(Mandatory = $true)]
        [string]$AssignmentsRoot,
        [Parameter(Mandatory = $true)]
        [string]$FailureSignature
    )

    if (-not (Test-Path -LiteralPath $AssignmentsRoot)) {
        return 0
    }

    $doneFiles = Get-ChildItem -LiteralPath $AssignmentsRoot -Recurse -File -ErrorAction SilentlyContinue |
        Where-Object { (Split-Path -Leaf $_.DirectoryName) -eq "done" } |
        Sort-Object LastWriteTime -Descending

    $count = 0
    foreach ($file in $doneFiles) {
        $content = Get-Content -LiteralPath $file.FullName
        $signature = Get-MarkdownValue -Content $content -Key "failure_signature"
        if ($signature -ne $FailureSignature) {
            continue
        }

        $result = Get-MarkdownValue -Content $content -Key "result"
        if ($result -eq "pass") {
            break
        }

        if ($result -eq "fail") {
            $count += 1
        }
    }

    return $count
}

function Get-OwnerHandoffContext {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Owner,
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $profile = Get-ProjectProfile -RootDir $RootDir
    $owners = Get-ProjectObjectProperty -Object $profile -Name "owners"
    $ownerConfig = Get-ProjectObjectProperty -Object $owners -Name $Owner
    $context = $null
    if ($null -ne $ownerConfig) {
        $read = Get-ProjectObjectProperty -Object $ownerConfig -Name "read"
        $workArea = Get-ProjectObjectProperty -Object $ownerConfig -Name "work_area"
        if ($null -ne $read -and -not [string]::IsNullOrWhiteSpace($workArea)) {
            $context = @{
                Read = Get-ProfileStringArray -Value $read
                WorkArea = [string]$workArea
            }
        }
    }

    if ($null -eq $context) {
        $defaultReadDocs = @(
            "AGENT.md",
            "docs/requirements.md",
            "docs/requirements_raw_links.md",
            "docs/env_manifest.md",
            "docs/subagent_plan.md",
            "docs/subagent_first_prompts.md",
            "harness/AGENT.md"
        )

        switch ($Owner) {
            "agent-runtime" {
                $context = @{
                    Read = $defaultReadDocs + @("src/runtime/AGENT.md")
                    WorkArea = "src/runtime"
                }
                break
            }
            "agent-query" {
                $context = @{
                    Read = $defaultReadDocs + @("src/query/AGENT.md")
                    WorkArea = "src/query"
                }
                break
            }
            "agent-storage" {
                $context = @{
                    Read = $defaultReadDocs + @("src/storage/AGENT.md")
                    WorkArea = "src/storage"
                }
                break
            }
            "agent-index" {
                $context = @{
                    Read = $defaultReadDocs + @("src/index/AGENT.md")
                    WorkArea = "src/index"
                }
                break
            }
            "agent-tests" {
                $context = @{
                    Read = $defaultReadDocs + @("tests/AGENT.md")
                    WorkArea = "tests"
                }
                break
            }
            "manager-harness" {
                $context = @{
                    Read = $defaultReadDocs + @("harness/project/prompts/manager_harness.md", "harness/configs/git_policy.md", "harness/configs/retry_dispatch_policy.md")
                    WorkArea = "harness"
                }
                break
            }
            default {
                $context = @{
                    Read = $defaultReadDocs + @("harness/project/prompts/manager_main.md", "harness/configs/git_policy.md")
                    WorkArea = "project-wide"
                }
                break
            }
        }
    }

    $validatedRead = @()
    foreach ($readItem in (Get-ProfileStringArray -Value $context.Read)) {
        $readPath = Resolve-HarnessEnginePath -RootDir $RootDir -ProjectPath $readItem -Label ("owners." + $Owner + ".read")
        $validatedRead += Get-RelativeProjectPath -RootDir $RootDir -AbsolutePath $readPath
    }

    $validatedWorkArea = [string]$context.WorkArea
    if ($validatedWorkArea -ne "project-wide") {
        $workAreaPath = Resolve-ProjectPath -RootDir $RootDir -ProjectPath $validatedWorkArea -Label ("owners." + $Owner + ".work_area")
        $validatedWorkArea = Get-RelativeProjectPath -RootDir $RootDir -AbsolutePath $workAreaPath
    }

    return @{
        Read = $validatedRead
        WorkArea = $validatedWorkArea
    }
}
