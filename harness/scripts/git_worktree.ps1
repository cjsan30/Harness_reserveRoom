# Loaded by git_workflow_common.ps1. Assignment branch names, base branches and managed worktrees.
function Get-GitAssignmentWorktreeRoot {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    return Get-HarnessConfiguredPath -RootDir $RootDir -Name "assignment_worktrees_root" -FallbackRelativePath "harness/state/worktrees"
}

function Get-GitManagedWorktreePath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Category,
        [Parameter(Mandatory = $true)]
        [string]$Token
    )

    $worktreeRoot = Get-GitAssignmentWorktreeRoot -RootDir $RootDir
    $safeCategory = Assert-SafePathToken -Token $Category -Label "worktree category"
    $safeToken = Get-GitSafeBranchToken -Value $Token
    $categoryDir = Join-Path $worktreeRoot $safeCategory
    Ensure-HarnessDirectory -Path $categoryDir
    return (Join-Path $categoryDir $safeToken)
}

function Get-GitAssignmentWorktreePath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Owner,
        [Parameter(Mandatory = $true)]
        [string]$AssignmentId
    )

    $worktreeRoot = Get-GitAssignmentWorktreeRoot -RootDir $RootDir
    $safeOwner = Assert-SafePathToken -Token $Owner -Label "owner"
    $safeAssignment = Get-GitSafeBranchToken -Value $AssignmentId
    $ownerDir = Join-Path $worktreeRoot $safeOwner
    Ensure-HarnessDirectory -Path $ownerDir
    return (Join-Path $ownerDir $safeAssignment)
}

function Get-GitWorktreeRecords {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $result = Invoke-GitCommand -RootDir $RootDir -Arguments @("worktree", "list", "--porcelain") -AllowFailure
    if (-not $result.Success -or [string]::IsNullOrWhiteSpace($result.Output)) {
        return @()
    }

    $records = New-Object System.Collections.Generic.List[object]
    $current = [ordered]@{}
    foreach ($line in ($result.Output -split "\r?\n")) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            if ($current.Contains("worktree")) {
                $records.Add([pscustomobject]@{
                        WorktreePath = [string]$current["worktree"]
                        Head = [string]$current["HEAD"]
                        BranchRef = [string]$current["branch"]
                        BranchName = $(if ([string]::IsNullOrWhiteSpace([string]$current["branch"])) { "" } else { Get-GitBranchNameFromRef -RefName ([string]$current["branch"]) })
                    }) | Out-Null
            }
            $current = [ordered]@{}
            continue
        }

        if ($line.StartsWith("worktree ")) {
            if ($current.Contains("worktree")) {
                $records.Add([pscustomobject]@{
                        WorktreePath = [string]$current["worktree"]
                        Head = [string]$current["HEAD"]
                        BranchRef = [string]$current["branch"]
                        BranchName = $(if ([string]::IsNullOrWhiteSpace([string]$current["branch"])) { "" } else { Get-GitBranchNameFromRef -RefName ([string]$current["branch"]) })
                    }) | Out-Null
                $current = [ordered]@{}
            }

            $current["worktree"] = $line.Substring("worktree ".Length).Trim()
            continue
        }

        if ($line.StartsWith("HEAD ")) {
            $current["HEAD"] = $line.Substring("HEAD ".Length).Trim()
            continue
        }

        if ($line.StartsWith("branch ")) {
            $current["branch"] = $line.Substring("branch ".Length).Trim()
            continue
        }
    }

    if ($current.Contains("worktree")) {
        $records.Add([pscustomobject]@{
                WorktreePath = [string]$current["worktree"]
                Head = [string]$current["HEAD"]
                BranchRef = [string]$current["branch"]
                BranchName = $(if ([string]::IsNullOrWhiteSpace([string]$current["branch"])) { "" } else { Get-GitBranchNameFromRef -RefName ([string]$current["branch"]) })
            }) | Out-Null
    }

    return $records.ToArray()
}

function Ensure-GitAssignmentWorktree {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Owner,
        [Parameter(Mandatory = $true)]
        [string]$AssignmentId
    )

    $expectedBranch = Get-GitExpectedAssignmentBranch -RootDir $RootDir -Owner $Owner -AssignmentId $AssignmentId
    $worktreePath = Get-GitAssignmentWorktreePath -RootDir $RootDir -Owner $Owner -AssignmentId $AssignmentId
    $baseBranch = Get-GitAssignmentBaseBranch -RootDir $RootDir
    return Ensure-GitBranchWorktree -RootDir $RootDir -BranchName $expectedBranch -WorktreePath $worktreePath -BaseBranch $baseBranch
}

function Ensure-GitBranchWorktree {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$BranchName,
        [Parameter(Mandatory = $true)]
        [string]$WorktreePath,
        [string]$BaseBranch = ""
    )

    $expectedBranch = $BranchName
    $worktreeRecords = @(Get-GitWorktreeRecords -RootDir $RootDir)
    $existingBranchRecord = $worktreeRecords | Where-Object { $_.BranchName -eq $expectedBranch } | Select-Object -First 1
    if ($null -ne $existingBranchRecord) {
        return [pscustomobject]@{
            ExpectedBranch = $expectedBranch
            WorktreePath = [System.IO.Path]::GetFullPath($existingBranchRecord.WorktreePath)
            CreatedWorktree = $false
            CreatedBranch = $false
            BaseBranch = ""
            ReusedExisting = $true
        }
    }

    if (Test-Path -LiteralPath $worktreePath) {
        $existingPathRecord = $worktreeRecords | Where-Object {
            [System.IO.Path]::GetFullPath($_.WorktreePath).TrimEnd((Get-HarnessPathTrimChars)) -eq [System.IO.Path]::GetFullPath($worktreePath).TrimEnd((Get-HarnessPathTrimChars))
        } | Select-Object -First 1
        if ($null -ne $existingPathRecord) {
            return [pscustomobject]@{
                ExpectedBranch = $(if ([string]::IsNullOrWhiteSpace($existingPathRecord.BranchName)) { $expectedBranch } else { $existingPathRecord.BranchName })
                WorktreePath = [System.IO.Path]::GetFullPath($existingPathRecord.WorktreePath)
                CreatedWorktree = $false
                CreatedBranch = $false
                BaseBranch = ""
                ReusedExisting = $true
            }
        }

        throw "assignment worktree path already exists but is not registered with git worktree: $worktreePath"
    }

    $branchCommit = Get-GitBranchCommit -RootDir $RootDir -BranchName $expectedBranch
    $createdBranch = $false
    $baseBranch = ""
    if ([string]::IsNullOrWhiteSpace($branchCommit)) {
        if ([string]::IsNullOrWhiteSpace($BaseBranch)) {
            $config = Get-GitWorkflowConfig -RootDir $RootDir
            $branchInfo = Get-GitBranchDescriptor -RootDir $RootDir -BranchName $expectedBranch
            if ($expectedBranch -eq $config.DevBranch) {
                $BaseBranch = $config.MainBranch
            } elseif ($branchInfo.Kind -eq "test") {
                $BaseBranch = $config.DevBranch
            } else {
                $BaseBranch = Get-GitAssignmentBaseBranch -RootDir $RootDir
            }
        }

        Invoke-GitCommand -RootDir $RootDir -Arguments @("worktree", "add", "-b", $expectedBranch, $worktreePath, $BaseBranch) | Out-Null
        $createdBranch = $true
        $baseBranch = $BaseBranch
    } else {
        Invoke-GitCommand -RootDir $RootDir -Arguments @("worktree", "add", $worktreePath, $expectedBranch) | Out-Null
    }

    return [pscustomobject]@{
        ExpectedBranch = $expectedBranch
        WorktreePath = [System.IO.Path]::GetFullPath($worktreePath)
        CreatedWorktree = $true
        CreatedBranch = $createdBranch
        BaseBranch = $baseBranch
        ReusedExisting = $false
    }
}

function Get-GitSafeBranchToken {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Value
    )

    $token = $Value.ToLowerInvariant() -replace "[^a-z0-9/_-]", "-"
    $token = $token -replace "-{2,}", "-"
    $token = $token.Trim('-', '/')
    if ([string]::IsNullOrWhiteSpace($token)) {
        throw "cannot derive a safe branch token from value: $Value"
    }

    return $token
}

function Get-GitExpectedAssignmentBranch {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Owner,
        [Parameter(Mandatory = $true)]
        [string]$AssignmentId
    )

    $config = Get-GitWorkflowConfig -RootDir $RootDir
    $taskToken = Get-GitSafeBranchToken -Value $AssignmentId
    return ($config.FeatureBranchPrefix + $Owner + "/" + $taskToken)
}

function Get-GitAssignmentBaseBranch {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    # Serial plans promote each passing assignment into dev, so the next assignment
    # must start from dev to see earlier work. Before the first promotion dev does
    # not exist yet and main (or the bootstrap branch) is the baseline.
    $config = Get-GitWorkflowConfig -RootDir $RootDir
    foreach ($candidate in @($config.DevBranch, $config.MainBranch, $config.BootstrapBranch)) {
        if ([string]::IsNullOrWhiteSpace($candidate)) {
            continue
        }

        $branchCommit = Get-GitBranchCommit -RootDir $RootDir -BranchName $candidate
        if (-not [string]::IsNullOrWhiteSpace($branchCommit)) {
            return $candidate
        }
    }

    throw "cannot create an assignment branch because none of '$($config.DevBranch)', '$($config.MainBranch)', '$($config.BootstrapBranch)' exists locally"
}

function Ensure-GitAssignmentBranch {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Owner,
        [Parameter(Mandatory = $true)]
        [string]$AssignmentId
    )

    $expectedBranch = Get-GitExpectedAssignmentBranch -RootDir $RootDir -Owner $Owner -AssignmentId $AssignmentId
    $currentBranch = Get-GitCurrentBranch -RootDir $RootDir
    if ($currentBranch -eq $expectedBranch) {
        return [pscustomobject]@{
            ExpectedBranch = $expectedBranch
            PreviousBranch = $currentBranch
            CurrentBranch = $currentBranch
            Switched = $false
            Created = $false
            BaseBranch = ""
        }
    }

    $analysis = Get-GitStatusAnalysis -RootDir $RootDir
    if ($analysis.Lines.Count -gt 0) {
        throw "cannot switch to assignment branch '$expectedBranch' because the worktree is not clean"
    }

    $branchCommit = Get-GitBranchCommit -RootDir $RootDir -BranchName $expectedBranch
    $created = $false
    $baseBranch = ""
    if ([string]::IsNullOrWhiteSpace($branchCommit)) {
        $baseBranch = Get-GitAssignmentBaseBranch -RootDir $RootDir
        Invoke-GitCommand -RootDir $RootDir -Arguments @("switch", "-c", $expectedBranch, $baseBranch) | Out-Null
        $created = $true
    } else {
        Invoke-GitCommand -RootDir $RootDir -Arguments @("switch", $expectedBranch) | Out-Null
    }

    $resolvedBranch = Get-GitCurrentBranch -RootDir $RootDir
    if ($resolvedBranch -ne $expectedBranch) {
        throw "failed to switch to assignment branch '$expectedBranch'"
    }

    return [pscustomobject]@{
        ExpectedBranch = $expectedBranch
        PreviousBranch = $currentBranch
        CurrentBranch = $resolvedBranch
        Switched = $true
        Created = $created
        BaseBranch = $baseBranch
    }
}
