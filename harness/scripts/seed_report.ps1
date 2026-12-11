# Loaded by dispatch_seed_plan.ps1. The dispatch summary file and the end-of-run notification.
# Both take -Run, the context built by New-SeedRunContext (seed_run.ps1), and the plan from Read-SeedPlan (seed_plan.ps1).
function Write-SeedDispatchSummary {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Plan
    )

    $resultLines = @()
    foreach ($row in $Run.ResultRows) {
        $resultLines += @(
            "- index: $($row.Index)"
            "  - owner: $($row.Owner)"
            "  - title: $($row.Title)"
            "  - assignment_id: $($row.AssignmentId)"
            "  - action: $($row.Action)"
            "  - status: $($row.Status)"
            "  - result: $($row.Result)"
            "  - attempts: $($row.Attempts)"
            "  - assignment: $($row.Assignment)"
            "  - packet: $($row.Packet)"
        ) -join [Environment]::NewLine
    }
    if ($resultLines.Count -eq 0) {
        $resultLines = @("- none")
    }

    $candidate = $Run.ApprovalCandidate
    $summary = @"
# Seed Dispatch Summary

## Meta

- plan_file: $($Plan.RelativePath)
- plan_id: $($Plan.Id)
- dispatch_mode: $($Plan.DispatchMode)
- invoke_mode: $($Run.InvokeMode)
- resume: $(if ($Run.Resume) { "true" } else { "false" })
- max_worker_attempts: $(if ($Run.MaxWorkerAttempts -gt 0) { $Run.MaxWorkerAttempts } else { "profile" })
- stale_after_seconds: $($Run.StaleAfterSeconds)
- stop_on_worker_failure: $(if ($Run.StopOnWorkerFailure) { "true" } else { "false" })
- auto_advance_git: $(if ($Run.SkipAutoAdvanceGit) { "false" } else { "true" })
- status: $($Run.OverallStatus)
- recorded_at: $((Get-Date).ToString("o"))

## Plan

- summary: $(if ([string]::IsNullOrWhiteSpace($Plan.Summary)) { "none" } else { $Plan.Summary })
- assignment_count: $(@($Plan.Blocks).Count)

## Failure

- message: $(if ([string]::IsNullOrWhiteSpace($Run.FailureMessage)) { "none" } else { $Run.FailureMessage })

## Stop

- kind: $($Run.StopKind)
- assignment_id: $(if ([string]::IsNullOrWhiteSpace($Run.StopAssignmentId)) { "none" } else { $Run.StopAssignmentId })
- reason: $(if ([string]::IsNullOrWhiteSpace($Run.StopReason)) { "none" } else { $Run.StopReason })

## Git Advance

- status: $($Run.GitAdvanceStatus)
- failure: $(if ([string]::IsNullOrWhiteSpace($Run.GitAdvanceFailure)) { "none" } else { $Run.GitAdvanceFailure })
- test_branch: $(if ($null -eq $candidate) { "none" } else { $candidate.TestBranch })
- approval_id: $(if ($null -eq $candidate -or [string]::IsNullOrWhiteSpace($candidate.ApprovalId)) { "none" } else { $candidate.ApprovalId })
- test_worktree: $(if ($null -eq $candidate) { "none" } else { $candidate.TestWorktreePath })

## Dev Promotions

$(if ($Run.PromotionQueue.Count -eq 0) { "- none" } else { ($Run.PromotionQueue | ForEach-Object { "- $($_.AssignmentId) ($($_.FeatureBranch)): promoted; cleanup: $($_.Cleanup)" }) -join [Environment]::NewLine })

## Results

$($resultLines -join [Environment]::NewLine)
"@
    Write-Utf8File -Path $Plan.SummaryFile -Content $summary
}

# Every live run ends with a notification: a classified stop, completion, or an
# unexpected error that ended the run without a stop kind (F-25).
# A notification problem is reported but never changes the run result.
function Send-SeedRunNotification {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Plan
    )

    try {
        $projectName = (Get-ProjectProfile -RootDir $Run.RootDir).project.name
        $notifyEvent = if ($Run.StopKind -eq "budget") {
            "budget"
        } elseif ($Run.StopKind -ne "none" -or $Run.OverallStatus -ne "pass") {
            "stop"
        } else {
            "completion"
        }
        $kind = if ($Run.StopKind -ne "none") {
            $Run.StopKind
        } elseif ($Run.OverallStatus -ne "pass") {
            "error"
        } else {
            "completion"
        }
        $reasonText = if ($kind -eq "error") { $Run.FailureMessage } else { $Run.StopReason }
        $text = Format-HarnessStopNotification $projectName $kind $(if ($Run.StopAssignmentId) { $Run.StopAssignmentId } else { "none" }) $reasonText $Plan.RelativePath
        foreach ($sent in @(Send-HarnessNotification $Run.RootDir $notifyEvent $text)) {
            Write-Output ("notification: {0} {1}{2}" -f $sent.channel, $sent.status, $(if ($sent.status -ne 'sent' -and $sent.detail) { " (" + $sent.detail + ")" } else { "" }))
        }
    } catch {
        Write-Output ("warning: notification failed: " + (Protect-HarnessNotificationText $_.Exception.Message))
    }
}
