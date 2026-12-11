# Loaded by dispatch_seed_plan.ps1. The run context, one plan assignment step and the main candidate at the end.
# Functions that need run settings take -Run, the context built by New-SeedRunContext.
# Functions that write progress lines with Write-Output return nothing; results go into the run context.

function New-SeedRunContext {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [hashtable]$Options
    )

    $run = [pscustomobject]@{
        RootDir = $RootDir
        SeedPlansDir = Get-HarnessConfiguredPath -RootDir $RootDir -Name "seed_plans" -FallbackRelativePath "harness/reports/seed_plans"
        SeedDispatchLog = Get-HarnessConfiguredPath -RootDir $RootDir -Name "seed_dispatch_log" -FallbackRelativePath "harness/reports/seed_dispatch_log.md"
        DispatchLog = Get-HarnessConfiguredPath -RootDir $RootDir -Name "dispatch_log" -FallbackRelativePath "harness/reports/dispatch_log.md"
        AssignmentsRoot = Get-HarnessConfiguredPath -RootDir $RootDir -Name "assignments_root" -FallbackRelativePath "harness/assignments"
        DispatchPackets = Get-HarnessConfiguredPath -RootDir $RootDir -Name "dispatch_packets" -FallbackRelativePath "harness/reports/dispatch_packets"
        AgentRunsDir = Get-HarnessConfiguredPath -RootDir $RootDir -Name "agent_runs" -FallbackRelativePath "harness/reports/agent_runs"
        AssignmentLog = Get-HarnessConfiguredPath -RootDir $RootDir -Name "assignment_log" -FallbackRelativePath "harness/reports/assignment_log.md"
        LockRoot = Get-HarnessLockRoot -RootDir $RootDir
        GitConfig = Get-GitWorkflowConfig -RootDir $RootDir
        InvokeCodex = [bool]$Options.InvokeCodex
        Ephemeral = [bool]$Options.Ephemeral
        Model = [string]$Options.Model
        DryRun = [bool]$Options.DryRun
        PreflightOnly = [bool]$Options.PreflightOnly
        Resume = [bool]$Options.Resume
        MaxWorkerAttempts = [int]$Options.MaxWorkerAttempts
        ProviderRetryDelaySeconds = [int]$Options.ProviderRetryDelaySeconds
        StaleAfterSeconds = [int]$Options.StaleAfterSeconds
        StopOnWorkerFailure = [bool]$Options.StopOnWorkerFailure
        SkipAutoAdvanceGit = [bool]$Options.SkipAutoAdvanceGit
        KeepMergedAssignmentBranches = [bool]$Options.KeepMergedAssignmentBranches
        # Provider outages retried per assignment in one run before the plan stops.
        ProviderRetryLimit = 2
        # Declared environment repairs per assignment in one run before the plan stops.
        EnvironmentRepairLimit = 2
        Live = $false
        AutoAdvance = $false
        InvokeMode = ""
        PromotionQueue = New-Object System.Collections.Generic.List[object]
        ResultRows = New-Object System.Collections.Generic.List[object]
        OverallStatus = "pass"
        FailureMessage = ""
        StopKind = "none"
        StopReason = ""
        StopAssignmentId = ""
        GitAdvanceStatus = "not-run"
        GitAdvanceFailure = ""
        ApprovalCandidate = $null
    }

    # 0 means not given: the profile's max_attempts_per_assignment decides.
    if ($run.MaxWorkerAttempts -lt 0) {
        throw "MaxWorkerAttempts must not be negative"
    }
    if ($run.ProviderRetryDelaySeconds -lt 0) {
        throw "ProviderRetryDelaySeconds must not be negative"
    }
    if ($run.StaleAfterSeconds -lt 1) {
        throw "StaleAfterSeconds must be at least 1"
    }

    # A live run launches paid workers; automatic Git advance additionally promotes into dev.
    $run.Live = $run.InvokeCodex -and -not $run.DryRun -and -not $run.PreflightOnly
    $run.AutoAdvance = $run.Live -and -not $run.SkipAutoAdvanceGit
    $run.InvokeMode = if ($run.PreflightOnly) {
        "preflight"
    } elseif ($run.DryRun) {
        "dry_run"
    } elseif ($run.InvokeCodex) {
        "live"
    } else {
        "create_only"
    }

    Ensure-HarnessDirectory -Path $run.SeedPlansDir
    Ensure-HarnessDirectory -Path $run.DispatchPackets
    if (-not (Test-Path -LiteralPath $run.SeedDispatchLog)) {
        Write-Utf8File -Path $run.SeedDispatchLog -Content "# Seed Dispatch Log`n`n## Entries`n"
    }
    if (-not (Test-Path -LiteralPath $run.DispatchLog)) {
        Write-Utf8File -Path $run.DispatchLog -Content "# Dispatch Log`n`n## Entries`n"
    }

    return $run
}

# Marks the run failed and keeps the first failure message.
function Set-SeedRunFailure {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [string]$Message = ""
    )

    $Run.OverallStatus = "fail"
    if ([string]::IsNullOrWhiteSpace($Run.FailureMessage)) {
        $Run.FailureMessage = $Message
    }
}

function Get-SeedRelativePacketPath {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [AllowNull()]
        [string]$PacketFile
    )

    if (-not [string]::IsNullOrWhiteSpace($PacketFile) -and (Test-Path -LiteralPath $PacketFile)) {
        return Get-RelativeProjectPath -RootDir $Run.RootDir -AbsolutePath $PacketFile
    }
    return "none"
}

function Add-SeedResultRow {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Definition,
        [string]$AssignmentId,
        [string]$Action,
        [string]$Status,
        [int]$Attempts,
        [string]$Result,
        [string]$Assignment,
        [string]$Packet
    )

    $Run.ResultRows.Add([pscustomobject]@{
        Index = $Definition.Index
        Owner = $Definition.Owner
        Title = $Definition.Title
        AssignmentId = $AssignmentId
        Action = $Action
        Status = $Status
        Attempts = $Attempts
        Result = $Result
        Assignment = $Assignment
        Packet = $Packet
    }) | Out-Null
}

function Format-SeedEnvironmentBlocker($Readiness) {
    return ((@($Readiness.requirements | Where-Object { $_.state -notin @('ok', 'repaired') }) | ForEach-Object { "$($_.id) ($($_.state)): $($_.message)" }) -join "; ")
}

# Checks declared tools before any worker spends tokens; declared repairs run here.
function Assert-SeedEnvironmentReady {
    param(
        [Parameter(Mandatory = $true)]
        $Run
    )

    $readiness = Get-HarnessEnvironmentReadiness $Run.RootDir -Repair
    foreach ($item in @($readiness.requirements | Where-Object { $_.state -eq 'repaired' })) {
        Write-Output "environment repaired: $($item.id): $($item.message)"
    }
    if ($readiness.status -eq "undeclared") {
        Write-Output "warning: the profile declares no environment requirements; tool problems will stop the run instead of being repaired"
    }
    if ($readiness.status -eq "blocked") {
        $Run.StopKind = "needs_operator"
        $Run.StopReason = "environment not ready before any worker launch: " + (Format-SeedEnvironmentBlocker $readiness)
        throw $Run.StopReason
    }
}

# The same check before each worker launch, without output: returns the blocking
# requirements, or an empty string when the launch may go ahead (declared repairs run first).
function Get-SeedEnvironmentBlocker {
    param(
        [Parameter(Mandatory = $true)]
        $Run
    )

    $readiness = Get-HarnessEnvironmentReadiness $Run.RootDir -Repair
    if ($readiness.status -eq "blocked") {
        return (Format-SeedEnvironmentBlocker $readiness)
    }
    return ""
}

# Validates one plan block against the profile and resolves its work area and validation.
function Resolve-SeedAssignmentSettings {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Owners,
        [Parameter(Mandatory = $true)]
        $Block
    )

    $definition = Get-SeedAssignmentDefinition -Block $Block
    if ([string]::IsNullOrWhiteSpace($definition.Owner)) {
        throw "seed assignment block $($definition.Index) is missing owner"
    }
    if ([string]::IsNullOrWhiteSpace($definition.Title)) {
        throw "seed assignment block $($definition.Index) is missing title"
    }

    $ownerConfig = Get-ProjectObjectProperty -Object $Owners -Name $definition.Owner
    if ($null -eq $ownerConfig) {
        throw "seed assignment block $($definition.Index) references an unknown owner: $($definition.Owner)"
    }

    $handoffContext = Get-OwnerHandoffContext -Owner $definition.Owner -RootDir $Run.RootDir
    $workArea = $definition.WorkArea
    if ([string]::IsNullOrWhiteSpace($workArea)) {
        $workArea = $handoffContext.WorkArea
    } elseif ($workArea -ne "project-wide") {
        $workArea = Get-RelativeProjectPath -RootDir $Run.RootDir -AbsolutePath (
            Resolve-ProjectPath -RootDir $Run.RootDir -ProjectPath $workArea -Label ("seed.assignment[" + $definition.Index + "].work_area")
        )
    }

    $validation = $definition.Validation
    if ([string]::IsNullOrWhiteSpace($validation)) {
        $validation = Get-OwnerValidationCommand -RootDir $Run.RootDir -Owner $definition.Owner
    }
    if ([string]::IsNullOrWhiteSpace($validation)) {
        throw "seed assignment block $($definition.Index) has no validation command for owner $($definition.Owner)"
    }

    if ([string]::IsNullOrWhiteSpace($definition.Task)) {
        throw "seed assignment block $($definition.Index) has no Task section"
    }

    return [pscustomobject]@{
        Definition = $definition
        HandoffContext = $handoffContext
        WorkArea = $workArea
        Validation = $validation
        TaskKey = ($definition.Owner + "|" + $definition.Title.Trim()).ToLowerInvariant()
    }
}

# A pass from an earlier run is reused; a live run promotes it if that has not happened yet.
function Use-PreviousSeedPass {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Settings,
        [Parameter(Mandatory = $true)]
        $PassedFile
    )

    $definition = $Settings.Definition
    $passedContent = Get-Content -LiteralPath $PassedFile.FullName
    $passedAssignmentId = Get-MarkdownValue -Content $passedContent -Key "assignment_id"
    if ([string]::IsNullOrWhiteSpace($passedAssignmentId)) {
        $passedAssignmentId = ($PassedFile.BaseName -replace "__pass$", "")
    }
    if (Test-AssignmentWorkerUnsettled $Run.RootDir $passedAssignmentId) { throw 'unresolved worker prevents accepting previous pass' }
    $passedFeatureBranch = Get-MarkdownValue -Content $passedContent -Key "feature_branch"
    if ([string]::IsNullOrWhiteSpace($passedFeatureBranch)) {
        $passedFeatureBranch = Get-GitExpectedAssignmentBranch -RootDir $Run.RootDir -Owner $definition.Owner -AssignmentId $passedAssignmentId
    }
    $relativeDonePath = Get-RelativeProjectPath -RootDir $Run.RootDir -AbsolutePath $PassedFile.FullName
    Add-SeedResultRow -Run $Run -Definition $definition -AssignmentId $passedAssignmentId -Action "already_passed" -Status "skipped" `
        -Attempts ([int](Get-MarkdownValue -Content $passedContent -Key "retry_attempt")) -Result "pass" -Assignment $relativeDonePath -Packet "none"
    if ($Run.AutoAdvance -and -not (Test-SeedAssignmentPromoted -Run $Run -FeatureBranch $passedFeatureBranch)) {
        $Run.GitAdvanceStatus = "promoting"
        Invoke-SeedAssignmentPromotion -Run $Run -Owner $definition.Owner -AssignmentId $passedAssignmentId -FeatureBranch $passedFeatureBranch
    }
}

# A failure from an earlier run blocks the plan unless -Resume requeues it with its failure context.
# Returns nothing; $Settings.SkipAssignment is set when the plan must move past this block.
function Resolve-PreviousSeedFailure {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Settings,
        [Parameter(Mandatory = $true)]
        $FailedFile
    )

    $definition = $Settings.Definition
    $failedContent = Get-Content -LiteralPath $FailedFile.FullName
    $failedAssignmentId = Get-MarkdownValue -Content $failedContent -Key "assignment_id"
    if ([string]::IsNullOrWhiteSpace($failedAssignmentId)) {
        $failedAssignmentId = ($FailedFile.BaseName -replace "__fail$", "")
    }

    if (-not $Run.Resume) {
        Set-SeedRunFailure -Run $Run -Message "previous failed assignment requires resume: $failedAssignmentId"
        Add-SeedResultRow -Run $Run -Definition $definition -AssignmentId $failedAssignmentId -Action "previous_failed_resume_required" -Status "fail" `
            -Attempts ([int](Get-MarkdownValue -Content $failedContent -Key "retry_attempt")) -Result "fail" `
            -Assignment (Get-RelativeProjectPath -RootDir $Run.RootDir -AbsolutePath $FailedFile.FullName) `
            -Packet (Get-SeedRelativePacketPath -Run $Run -PacketFile (Join-Path $Run.DispatchPackets ($failedAssignmentId + ".md")))
        if ($Run.StopOnWorkerFailure) {
            throw $Run.FailureMessage
        }
        $Settings.SkipAssignment = $true
        return
    }

    $retryAttemptRaw = Get-MarkdownValue -Content $failedContent -Key "retry_attempt"
    $nextRetryAttempt = 1
    if (-not [string]::IsNullOrWhiteSpace($retryAttemptRaw)) {
        [int]$parsedRetryAttempt = 0
        if ([int]::TryParse($retryAttemptRaw, [ref]$parsedRetryAttempt)) {
            $nextRetryAttempt = $parsedRetryAttempt + 1
        }
    }
    $failureContext = Get-AssignmentFailureContext -Run $Run -AssignmentId $failedAssignmentId -FallbackFile $FailedFile.FullName
    $requeuedPath = Requeue-FailedAssignment -Run $Run -Owner $definition.Owner -AssignmentId $failedAssignmentId -NextAttempt $nextRetryAttempt -FailureContext $failureContext
    Write-Output "requeued failed assignment for resume: $requeuedPath"
}

# Runs one plan block: reuse or resume earlier results, create the assignment if needed,
# launch the worker with retries, promote a pass and record the result row.
function Invoke-SeedPlanAssignment {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Plan,
        [Parameter(Mandatory = $true)]
        $Owners,
        [Parameter(Mandatory = $true)]
        $Block
    )

    $settings = Resolve-SeedAssignmentSettings -Run $Run -Owners $Owners -Block $Block
    $settings | Add-Member -NotePropertyName SkipAssignment -NotePropertyValue $false
    $definition = $settings.Definition

    if ($Run.Resume) {
        $recoveredAssignments = @(Restore-StaleInProgressAssignments -RootDir $Run.RootDir -Owner $definition.Owner -StaleAfterSeconds $Run.StaleAfterSeconds)
        foreach ($recoveredAssignment in $recoveredAssignments) {
            Write-Output "recovered stale assignment for resume: $recoveredAssignment"
        }
    }

    $queueLease = Enter-AssignmentQueue $Run.RootDir $definition.Owner
    Release-HarnessLock $queueLease
    $existingState = Get-ExistingSeedAssignmentState -Run $Run -PlanId $Plan.Id -TaskKey $settings.TaskKey
    if ($null -ne $existingState.Passed) {
        Use-PreviousSeedPass -Run $Run -Settings $settings -PassedFile $existingState.Passed
        return
    }

    if ($null -ne $existingState.Failed) {
        Resolve-PreviousSeedFailure -Run $Run -Settings $settings -FailedFile $existingState.Failed
        if ($settings.SkipAssignment) {
            return
        }
        $existingState = Get-ExistingSeedAssignmentState -Run $Run -PlanId $Plan.Id -TaskKey $settings.TaskKey
    }

    $target = $null
    $action = "created"
    if ($null -ne $existingState.Pending) {
        $target = Get-PendingSeedAssignmentTarget -Run $Run -Definition $definition -PendingFile $existingState.Pending
        $action = "reused"

        if ($Run.Live -and (Split-Path -Leaf $existingState.Pending.DirectoryName) -eq "in_progress") {
            $invokeLockPath = Get-AssignmentInvokeLockPath -RootDir $Run.RootDir -AssignmentId $target.AssignmentId
            if (Test-HarnessLockActive -LockPath $invokeLockPath -MaxAgeSeconds $Run.StaleAfterSeconds) {
                Set-SeedRunFailure -Run $Run -Message "assignment is already running with an active invoke lock: $($target.AssignmentId)"
                Add-SeedResultRow -Run $Run -Definition $definition -AssignmentId $target.AssignmentId -Action "already_running" -Status "running" -Attempts 0 -Result "running" `
                    -Assignment (Get-RelativeProjectPath -RootDir $Run.RootDir -AbsolutePath $target.AssignmentFile) `
                    -Packet (Get-SeedRelativePacketPath -Run $Run -PacketFile $target.PacketFile)
                if ($Run.StopOnWorkerFailure) {
                    throw $Run.FailureMessage
                }
                return
            }
        }
    } else {
        $target = Get-NewSeedAssignmentTarget -Run $Run -Plan $Plan -Definition $definition
        New-SeedAssignment -Run $Run -Plan $Plan -Settings $settings -Target $target
    }

    $assignmentId = $target.AssignmentId
    $workerAttempts = 0
    $assignmentResult = if ($Run.Live) { "pending" } else { "not-run" }
    if ($Run.InvokeCodex) {
        $workerOutcome = Invoke-AssignmentWorkerWithRetry -Run $Run -Owner $definition.Owner -AssignmentId $assignmentId
        $workerAttempts = $workerOutcome.Attempts
        $assignmentResult = $workerOutcome.Result
        if ($workerOutcome.Success) {
            $action = $action + "_and_invoked"
            if ($Run.AutoAdvance) {
                # A failed promotion stops the plan: later assignments would start
                # from a dev that lacks this work.
                $Run.GitAdvanceStatus = "promoting"
                try {
                    Invoke-SeedAssignmentPromotion -Run $Run -Owner $definition.Owner -AssignmentId $assignmentId -FeatureBranch $target.FeatureBranch
                } catch {
                    $Run.GitAdvanceStatus = "fail"
                    $Run.GitAdvanceFailure = $_.Exception.Message
                    throw ("promotion into dev failed for " + $assignmentId + ": " + $Run.GitAdvanceFailure)
                }
            }
        } else {
            $action = $action + "_and_failed"
            $Run.OverallStatus = "fail"
            if ($workerOutcome.StopKind -ne "none") {
                # The plan stops here and keeps the assignment and its worktree for the operator.
                $Run.StopKind = $workerOutcome.StopKind
                $Run.StopReason = $workerOutcome.StopReason
                $Run.StopAssignmentId = $assignmentId
                $action = "stopped_" + $Run.StopKind
                Set-SeedRunFailure -Run $Run -Message "stopped ($($Run.StopKind)) at ${assignmentId}: $($Run.StopReason)"
            } elseif ([string]::IsNullOrWhiteSpace($Run.FailureMessage)) {
                $message = "assignment failed after $workerAttempts attempt(s): $assignmentId"
                if (-not [string]::IsNullOrWhiteSpace($workerOutcome.Error)) {
                    $message += "`n" + $workerOutcome.Error
                }
                Set-SeedRunFailure -Run $Run -Message $message
            }
            if ($Run.StopOnWorkerFailure) {
                throw $Run.FailureMessage
            }
        }
    }

    $currentState = Get-AssignmentLifecycleRecord -Run $Run -Owner $definition.Owner -AssignmentId $assignmentId
    $assignmentPathForSummary = $target.AssignmentFile
    if ($currentState.State -ne "missing" -and -not [string]::IsNullOrWhiteSpace($currentState.File)) {
        $assignmentPathForSummary = $currentState.File
    }
    Add-SeedResultRow -Run $Run -Definition $definition -AssignmentId $assignmentId -Action $action `
        -Status $(if ($assignmentResult -eq "fail") { "fail" } else { "ok" }) -Attempts $workerAttempts -Result $assignmentResult `
        -Assignment (Get-RelativeProjectPath -RootDir $Run.RootDir -AbsolutePath $assignmentPathForSummary) `
        -Packet (Get-SeedRelativePacketPath -Run $Run -PacketFile $target.PacketFile)
}

# Each passing assignment was already promoted into dev as it finished; a passing live run
# ends with a final-gated test branch and a main approval request.
function Complete-SeedGitAdvance {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Plan
    )

    if ($Run.AutoAdvance -and $Run.OverallStatus -eq "pass") {
        try {
            $Run.ApprovalCandidate = Prepare-MainApprovalCandidate -Run $Run -PlanId $Plan.Id
            $Run.GitAdvanceStatus = "approval_requested"
        } catch {
            $Run.GitAdvanceStatus = "fail"
            $Run.GitAdvanceFailure = $_.Exception.Message
            Set-SeedRunFailure -Run $Run -Message $Run.GitAdvanceFailure
        }
    } elseif ($Run.Live -and $Run.SkipAutoAdvanceGit) {
        $Run.GitAdvanceStatus = "skipped"
    }
}
