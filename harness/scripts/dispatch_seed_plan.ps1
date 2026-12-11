# Unknown options must fail: a mistyped switch (for example -Preview) would otherwise start a paid run.
[CmdletBinding()]
param(
    [switch]$InvokeCodex,
    [switch]$Ephemeral,
    [string]$Model,
    [switch]$DryRun,
    [switch]$PreflightOnly,
    [switch]$Resume,
    [int]$MaxWorkerAttempts = 3,
    # Wait before retrying an attempt that failed on a temporary provider outage or rate limit.
    [int]$ProviderRetryDelaySeconds = 60,
    [int]$StaleAfterSeconds = 7200,
    [switch]$StopOnWorkerFailure,
    [switch]$SkipAutoAdvanceGit,
    # Keep merged assignment worktrees and local branches instead of removing them.
    [switch]$KeepMergedAssignmentBranches,
    [string]$PlanFile
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "harness_common.ps1")
. (Join-Path $PSScriptRoot "git_workflow_common.ps1")
# Split by responsibility (R4): plan parsing, queue records, the retry loop, promotion, the run step and its report.
. (Join-Path $PSScriptRoot 'seed_plan.ps1')
. (Join-Path $PSScriptRoot 'seed_assignment.ps1')
. (Join-Path $PSScriptRoot 'seed_retry.ps1')
. (Join-Path $PSScriptRoot 'seed_promotion.ps1')
. (Join-Path $PSScriptRoot 'seed_run.ps1')
. (Join-Path $PSScriptRoot 'seed_report.ps1')
. (Join-Path $PSScriptRoot 'seed_report.ps1')

$Run = New-SeedRunContext -RootDir (Get-HarnessRoot -ScriptDirectory $PSScriptRoot) -Options @{
    InvokeCodex = $InvokeCodex
    Ephemeral = $Ephemeral
    Model = $Model
    DryRun = $DryRun
    PreflightOnly = $PreflightOnly
    Resume = $Resume
    MaxWorkerAttempts = $MaxWorkerAttempts
    ProviderRetryDelaySeconds = $ProviderRetryDelaySeconds
    StaleAfterSeconds = $StaleAfterSeconds
    StopOnWorkerFailure = $StopOnWorkerFailure
    SkipAutoAdvanceGit = $SkipAutoAdvanceGit
    KeepMergedAssignmentBranches = $KeepMergedAssignmentBranches
}

$plan = Read-SeedPlan -Run $Run -PlanFile $PlanFile
if ($null -eq $plan) {
    Write-Output "no seed plan found"
    exit 0
}

$owners = Get-ProjectObjectProperty -Object (Get-ProjectProfile -RootDir $Run.RootDir) -Name "owners"
$dispatchLock = Acquire-HarnessLock -LockRoot $Run.LockRoot -LockName ("seed_dispatch_" + $plan.Id) -MaxAgeSeconds 1800
if ($null -eq $dispatchLock) {
    Write-Output "seed dispatch lock is already held for plan: $($plan.Id)"
    exit 0
}

if ($Run.AutoAdvance) {
    try {
        Assert-SeedDevCheckoutReady -Run $Run
    } catch {
        Release-HarnessLock $dispatchLock
        throw
    }
}

try {
    if ($Run.Live) {
        Assert-SeedEnvironmentReady -Run $Run
    }
    foreach ($block in $plan.Blocks) {
        Invoke-SeedPlanAssignment -Run $Run -Plan $plan -Owners $owners -Block $block
        if ($Run.StopKind -ne "none") {
            break
        }
    }
    Complete-SeedGitAdvance -Run $Run -Plan $plan
} catch {
    $Run.OverallStatus = "fail"
    $Run.FailureMessage = $_.Exception.Message
} finally {
    Write-SeedDispatchSummary -Run $Run -Plan $plan
    Release-HarnessLock -LockPath $dispatchLock
    if ($Run.Live) {
        Send-SeedRunNotification -Run $Run -Plan $plan
    }
}

Write-Output "plan: $($plan.Path)"
Write-Output "plan_id: $($plan.Id)"
Write-Output "dispatch_mode: $($plan.DispatchMode)"
Write-Output "summary: $($plan.SummaryFile)"
Write-Output "status: $($Run.OverallStatus)"
if ($null -ne $Run.ApprovalCandidate) {
    Write-Output "test_branch: $($Run.ApprovalCandidate.TestBranch)"
    Write-Output "approval_id: $($Run.ApprovalCandidate.ApprovalId)"
}
if (-not [string]::IsNullOrWhiteSpace($Run.FailureMessage)) {
    Write-Output "failure: $($Run.FailureMessage)"
}
if ($Run.StopKind -ne "none") {
    Write-Output "stop: $($Run.StopKind)"
    Write-Output "stop_reason: $($Run.StopReason)"
}

$statusScript = Join-Path $PSScriptRoot "get_harness_status.ps1"
if (Test-Path -LiteralPath $statusScript) {
    Invoke-HarnessPowerShellFile -FilePath $statusScript -Arguments @("-Quiet") -AllowFailure | Out-Null
}

if ($Run.OverallStatus -ne "pass") {
    throw $Run.FailureMessage
}
