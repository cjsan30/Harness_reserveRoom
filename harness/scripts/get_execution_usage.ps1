param(
    # Stops earlier invocations from counting toward run-wide budgets; requires -Reason.
    # The ledger keeps every record and per-assignment attempts are unchanged.
    [switch]$ResetBudget,
    [string]$Reason,
    [switch]$Json
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'harness_common.ps1')
$root = Get-HarnessRoot $PSScriptRoot
if (-not $ResetBudget -and -not [string]::IsNullOrWhiteSpace($Reason)) { throw '-Reason is only used with -ResetBudget' }
$reset = $null
if ($ResetBudget) { $reset = Add-HarnessUsageBudgetReset $root $Reason 'cli' }
$lease = Acquire-HarnessLock (Get-HarnessLockRoot $root) 'execution_budget'
if ($null -eq $lease) { throw 'execution accounting is busy; retry report' }
try {
    $records = @(Read-HarnessUsageRecords $root)
    $report = [pscustomobject]@{
        scope = 'all retained Harness invocations in this project'
        policy = (Get-HarnessExecutionPolicy $root)
        totals = (Get-HarnessUsageTotals $records)
        budget_scope = 'invocations counted toward run-wide limits (after budget resets)'
        budget_totals = (Get-HarnessUsageTotals @(Get-HarnessUsageBudgetRecords $root $records))
        resets = @(Read-HarnessUsageResets $root)
        invocations = $records
    }
} finally { Release-HarnessLock $lease }
if ($Json) { $report | ConvertTo-Json -Depth 10 }
else {
    if ($null -ne $reset) { Write-Output ("budget reset recorded: {0} invocation(s) no longer count toward run-wide limits" -f @($reset.excluded_invocation_ids).Count) }
    Write-Output 'all retained invocations:'
    $report.totals | Format-List | Out-String | Write-Output
    Write-Output 'counted toward run-wide limits:'
    $report.budget_totals | Format-List | Out-String | Write-Output
    if ($null -ne $report.policy.max_invocations) { Write-Output ("invocation limit: {0} of {1} used" -f $report.budget_totals.invocation_count, $report.policy.max_invocations) }
    foreach ($item in $report.resets) { Write-Output ("- reset {0}: {1} invocation(s), reason: {2}" -f (Format-HarnessTimestamp $item.reset_at), @($item.excluded_invocation_ids).Count, $item.reason) }
    Write-Output 'Token/time thresholds stop subsequent launches; they do not interrupt a running worker. Unknown usage is not zero. No subscription quota or billing amount is inferred.'
}
