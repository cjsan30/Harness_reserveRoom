# Loaded by git_workflow_common.ps1. Validation, approval and promotion records: load, save, reports and bound lookups.
$script:GitWorkflowStateCache = @{}
$script:GitWorkflowStateSnapshots = @{}

function New-GitWorkflowState {
    return [ordered]@{
        version = 1
        updated_at = ""
        validations = @()
        promotions = @()
        approvals = @()
        deletion_approvals = @()
    }
}

function Normalize-GitWorkflowState {
    param(
        [AllowNull()]
        $State
    )

    if ($null -eq $State) {
        $State = [pscustomobject](New-GitWorkflowState)
    }

    foreach ($propertyName in @("version", "updated_at", "validations", "promotions", "approvals", "deletion_approvals")) {
        if ($null -eq $State.PSObject.Properties[$propertyName]) {
            Add-Member -InputObject $State -NotePropertyName $propertyName -NotePropertyValue $null
        }
    }

    if ($null -eq $State.version) {
        $State.version = 1
    }

    if ($null -eq $State.updated_at) {
        $State.updated_at = ""
    }

    foreach ($collectionName in @("validations", "promotions", "approvals", "deletion_approvals")) {
        $collection = $State.$collectionName
        if ($null -eq $collection) {
            $State.$collectionName = @()
            continue
        }

        $State.$collectionName = @($collection)
    }

    return $State
}

function Get-GitWorkflowState {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $statePath = Get-GitWorkflowResolvedPath -RootDir $RootDir -Name "state_file"
    if ($script:GitWorkflowStateCache.ContainsKey($statePath)) {
        return $script:GitWorkflowStateCache[$statePath]
    }

    $state = $null
    $snapshot = $null
    if (Test-Path -LiteralPath $statePath) {
        $snapshot = [IO.File]::ReadAllText($statePath)
        $state = $snapshot | ConvertFrom-Json
    }

    $state = Normalize-GitWorkflowState -State $state
    $script:GitWorkflowStateCache[$statePath] = $state
    $script:GitWorkflowStateSnapshots[$statePath] = $snapshot
    return $state
}

function Save-GitWorkflowState {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        $State
    )

    $normalizedState = Normalize-GitWorkflowState -State $State
    $normalizedState.updated_at = (Get-Date).ToString("o")

    $statePath = Get-GitWorkflowResolvedPath -RootDir $RootDir -Name "state_file"
    $stateDir = Split-Path -Parent $statePath
    Ensure-HarnessDirectory -Path $stateDir

    $stateLock = Acquire-HarnessLock -LockRoot (Get-HarnessLockRoot -RootDir $RootDir) -LockName 'git_workflow_state'
    if ($null -eq $stateLock) { throw 'workflow state is busy; retry after the current update completes' }
    try {
        $current = if (Test-Path -LiteralPath $statePath) { [IO.File]::ReadAllText($statePath) } else { $null }
        if (-not $script:GitWorkflowStateSnapshots.ContainsKey($statePath) -or $current -cne $script:GitWorkflowStateSnapshots[$statePath]) {
            $script:GitWorkflowStateCache.Remove($statePath)
            $script:GitWorkflowStateSnapshots.Remove($statePath)
            throw 'workflow state changed since it was read; reload before applying this operation'
        }
        $json = $normalizedState | ConvertTo-Json -Depth 10
        Write-Utf8File -Path $statePath -Content $json
        $script:GitWorkflowStateCache[$statePath] = $normalizedState
        $script:GitWorkflowStateSnapshots[$statePath] = $json
    } finally { Release-HarnessLock $stateLock }
    return $statePath
}

function New-GitWorkflowRecordId {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Prefix
    )

    return ($Prefix + "_" + (Get-Date -Format "yyyyMMdd_HHmmss_fff") + "_" + [Guid]::NewGuid().ToString("N").Substring(0, 8))
}

function Write-GitWorkflowReport {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Prefix,
        [Parameter(Mandatory = $true)]
        [string]$Content,
        [string]$Extension = ".md"
    )

    $reportsDir = Get-GitWorkflowResolvedPath -RootDir $RootDir -Name "reports_dir"
    Ensure-HarnessDirectory -Path $reportsDir

    $timestamp = Get-Date -Format "yyyyMMdd_HHmmss_fff"
    $safePrefix = ($Prefix -replace "[^A-Za-z0-9_-]", "_")
    $path = Join-Path $reportsDir ($timestamp + "_" + $safePrefix + $Extension)
    Write-Utf8File -Path $path -Content $Content
    return $path
}

function Get-LatestGitValidation {
    param(
        [Parameter(Mandatory = $true)]
        $State,
        [string]$Branch = "",
        [string]$Stage = "",
        [string]$Status = "",
        [string]$TreeHash = ""
    )

    $matches = @($State.validations | Where-Object {
            ([string]::IsNullOrWhiteSpace($Branch) -or $_.branch -eq $Branch) -and
            ([string]::IsNullOrWhiteSpace($Stage) -or $_.stage -eq $Stage) -and
            ([string]::IsNullOrWhiteSpace($Status) -or $_.status -eq $Status) -and
            ([string]::IsNullOrWhiteSpace($TreeHash) -or $_.tree_hash -eq $TreeHash)
        } | Sort-Object executed_at -Descending)

    if ($matches.Count -eq 0) {
        return $null
    }

    return $matches[0]
}

function Get-GitValidationHint {
    param(
        [Parameter(Mandatory = $true)]
        $State,
        [Parameter(Mandatory = $true)]
        [string]$Stage,
        [Parameter(Mandatory = $true)]
        [string]$Status,
        [Parameter(Mandatory = $true)]
        [string]$TreeHash,
        [string]$ExcludedBranch = ""
    )

    if ([string]::IsNullOrWhiteSpace($TreeHash)) {
        return ""
    }

    $matches = @($State.validations | Where-Object {
            $_.stage -eq $Stage -and
            $_.status -eq $Status -and
            $_.tree_hash -eq $TreeHash -and
            ([string]::IsNullOrWhiteSpace($ExcludedBranch) -or $_.branch -ne $ExcludedBranch)
        } | Sort-Object executed_at -Descending)

    if ($matches.Count -eq 0) {
        return ""
    }

    $latest = $matches[0]
    return "matching $Stage gate exists for branch '$($latest.branch)' at the same tree hash; switch to that branch, rerun this gate on the current branch, or remove the duplicate branch if it was created by mistake"
}

function Get-ActiveGitGateStage {
    $stage = [Environment]::GetEnvironmentVariable("CODEX_ACTIVE_GIT_GATE_STAGE", "Process")
    if ([string]::IsNullOrWhiteSpace($stage)) {
        return ""
    }

    return $stage.Trim().ToLowerInvariant()
}

function Get-LatestGitPromotion {
    param(
        [Parameter(Mandatory = $true)]
        $State,
        [string]$SourceBranch = "",
        [string]$SourceHead = "",
        [string]$TargetBranch = "",
        [string]$Status = ""
    )

    $matches = @($State.promotions | Where-Object {
            ([string]::IsNullOrWhiteSpace($SourceBranch) -or $_.source_branch -eq $SourceBranch) -and
            ([string]::IsNullOrWhiteSpace($SourceHead) -or $_.source_head -eq $SourceHead) -and
            ([string]::IsNullOrWhiteSpace($TargetBranch) -or $_.target_branch -eq $TargetBranch) -and
            ([string]::IsNullOrWhiteSpace($Status) -or $_.status -eq $Status)
        } | Sort-Object authorized_at -Descending)

    if ($matches.Count -eq 0) {
        return $null
    }

    return $matches[0]
}

# A user-approved deletion of an unmerged feature/test branch, bound to the
# repository, remote, branch name and the exact remote head that will be deleted.
function Get-GitDeletionApproval {
    param(
        [Parameter(Mandatory = $true)]
        $State,
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Branch,
        [Parameter(Mandatory = $true)]
        [string]$Head,
        [string]$RemoteName = ""
    )

    $root = [System.IO.Path]::GetFullPath($RootDir)
    foreach ($record in @($State.deletion_approvals)) {
        if ($null -eq $record -or [string]$record.status -ne "approved") { continue }
        if ([string]$record.branch -cne $Branch -or [string]$record.head -ne $Head) { continue }
        if (-not [string]::IsNullOrWhiteSpace($RemoteName) -and [string]$record.remote -cne $RemoteName) { continue }
        if ([string]::IsNullOrWhiteSpace([string]$record.repository_root)) { continue }
        if (-not [string]::Equals([System.IO.Path]::GetFullPath([string]$record.repository_root), $root, (Get-HarnessPathComparison))) { continue }
        return $record
    }

    return $null
}

function Get-GitApprovalRecord {
    param(
        [Parameter(Mandatory = $true)]
        $State,
        [string]$ApprovalId = "",
        [string]$SourceBranch = "",
        [string]$SourceHead = "",
        [string]$Status = ""
    )

    $matches = @($State.approvals | Where-Object {
            ([string]::IsNullOrWhiteSpace($ApprovalId) -or $_.id -eq $ApprovalId) -and
            ([string]::IsNullOrWhiteSpace($SourceBranch) -or $_.source_branch -eq $SourceBranch) -and
            ([string]::IsNullOrWhiteSpace($SourceHead) -or $_.source_head -eq $SourceHead) -and
            ([string]::IsNullOrWhiteSpace($Status) -or $_.status -eq $Status)
        } | Sort-Object requested_at -Descending)

    if ($matches.Count -eq 0) {
        return $null
    }

    return $matches[0]
}

function Get-BoundGitApproval {
    param(
        [Parameter(Mandatory = $true)]$State,
        [Parameter(Mandatory = $true)][string]$RootDir,
        [Parameter(Mandatory = $true)][string]$SourceBranch,
        [Parameter(Mandatory = $true)][string]$SourceHead,
        [Parameter(Mandatory = $true)][string]$TargetBranch,
        [string]$Stage = 'final',
        [string]$ApprovalId = '',
        [string]$Status = 'approved'
    )
    # An ID identifies a record; it must never substitute for its authorization scope.
    $root = [IO.Path]::GetFullPath($RootDir).TrimEnd((Get-HarnessPathTrimChars))
    $matches = @($State.approvals | Where-Object {
        $record = $_
        $sameRepository = $false
        if (-not [string]::IsNullOrWhiteSpace($record.repository_root)) {
            try {
                $recordRoot = [IO.Path]::GetFullPath($record.repository_root).TrimEnd((Get-HarnessPathTrimChars))
                $sameRepository = $root.Equals($recordRoot, (Get-HarnessPathComparison))
            } catch { $sameRepository = $false }
        }
        $sameRepository -and
        ([string]::IsNullOrWhiteSpace($ApprovalId) -or $record.id -ceq $ApprovalId) -and
        $record.source_branch -ceq $SourceBranch -and
        $record.source_head -ceq $SourceHead -and
        $record.target_branch -ceq $TargetBranch -and
        $record.stage -ceq $Stage -and
        ([string]::IsNullOrWhiteSpace($Status) -or $record.status -ceq $Status)
    } | Sort-Object requested_at -Descending)
    if ($matches.Count -gt 0) { return $matches[0] }
    return $null
}
