# Loaded by git_workflow_common.ps1. Git facts: commands, HEAD, commits, trees, branches, status and merge heads.
function Invoke-GitCommand {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string[]]$Arguments,
        [switch]$AllowFailure
    )

    $gitRoot = [Environment]::GetEnvironmentVariable("CODEX_GIT_WORKSPACE_ROOT")
    if ([string]::IsNullOrWhiteSpace($gitRoot)) {
        $gitRoot = $RootDir
    }
    $gitRoot = [System.IO.Path]::GetFullPath($gitRoot)

    $gitArgs = @("-C", $gitRoot) + @($Arguments)
    $commandText = "git " + ($gitArgs -join " ")
    $result = Invoke-HarnessProcess -Executable "git" -Arguments $gitArgs -AllowFailure
    $text = $result.Output

    if (-not $AllowFailure -and -not $result.Success) {
        if ([string]::IsNullOrWhiteSpace($text)) {
            throw "git command failed: $commandText"
        }

        throw "git command failed: $commandText`n$text"
    }

    return [pscustomobject]@{
        ExitCode = $result.ExitCode
        Success = $result.Success
        Output = $text
    }
}

function Test-GitHeadExists {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $result = Invoke-GitCommand -RootDir $RootDir -Arguments @("rev-parse", "--verify", "HEAD") -AllowFailure
    return $result.Success
}

function Get-GitCurrentBranch {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $result = Invoke-GitCommand -RootDir $RootDir -Arguments @("branch", "--show-current")
    $branchName = $result.Output.Trim()
    if ([string]::IsNullOrWhiteSpace($branchName)) {
        throw "unable to resolve current branch name"
    }

    return $branchName
}

function Get-GitHeadCommit {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    if (-not (Test-GitHeadExists -RootDir $RootDir)) {
        return ""
    }

    return (Invoke-GitCommand -RootDir $RootDir -Arguments @("rev-parse", "HEAD")).Output.Trim()
}

function Get-GitCommitTree {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Commitish
    )

    if ([string]::IsNullOrWhiteSpace($Commitish)) {
        return ""
    }

    $result = Invoke-GitCommand -RootDir $RootDir -Arguments @("show", "-s", "--format=%T", $Commitish) -AllowFailure
    if (-not $result.Success) {
        return ""
    }

    return $result.Output.Trim()
}

function Get-GitHeadTree {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $headCommit = Get-GitHeadCommit -RootDir $RootDir
    if ([string]::IsNullOrWhiteSpace($headCommit)) {
        return ""
    }

    return Get-GitCommitTree -RootDir $RootDir -Commitish $headCommit
}

function Get-GitBranchCommit {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$BranchName
    )

    $result = Invoke-GitCommand -RootDir $RootDir -Arguments @("show-ref", "--verify", "--hash", ("refs/heads/" + $BranchName)) -AllowFailure
    if (-not $result.Success) {
        return ""
    }

    return $result.Output.Trim()
}

function Get-GitBranchTree {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$BranchName
    )

    $branchCommit = Get-GitBranchCommit -RootDir $RootDir -BranchName $BranchName
    if ([string]::IsNullOrWhiteSpace($branchCommit)) {
        return ""
    }

    return Get-GitCommitTree -RootDir $RootDir -Commitish $branchCommit
}

function Get-GitIndexTree {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    return (Invoke-GitCommand -RootDir $RootDir -Arguments @("write-tree")).Output.Trim()
}

function Get-GitStatusAnalysis {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $statusResult = Invoke-GitCommand -RootDir $RootDir -Arguments @("status", "--porcelain=v1", "--untracked-files=all")
    $lines = @()
    if (-not [string]::IsNullOrWhiteSpace($statusResult.Output)) {
        $lines = @($statusResult.Output -split "\r?\n" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    }

    $issues = New-Object System.Collections.Generic.List[string]
    $hasStagedChanges = $false
    $hasUnstagedChanges = $false
    $hasUntrackedChanges = $false
    $hasConflicts = $false

    foreach ($line in $lines) {
        if ($line.Length -lt 3) {
            continue
        }

        $xy = $line.Substring(0, 2)
        $path = $line.Substring(3).Trim()

        if ($xy -eq "??") {
            $hasUntrackedChanges = $true
            $issues.Add("untracked path: $path") | Out-Null
            continue
        }

        $x = $xy[0]
        $y = $xy[1]

        if ($x -ne ' ') {
            $hasStagedChanges = $true
        }

        if ($y -ne ' ') {
            $hasUnstagedChanges = $true
            $issues.Add("unstaged path: $path") | Out-Null
        }

        if ($x -eq 'U' -or $y -eq 'U' -or $xy -eq "AA" -or $xy -eq "DD") {
            $hasConflicts = $true
            $issues.Add("merge conflict path: $path") | Out-Null
        }
    }

    return [pscustomobject]@{
        Lines = $lines
        Issues = @($issues)
        HasStagedChanges = $hasStagedChanges
        HasUnstagedChanges = $hasUnstagedChanges
        HasUntrackedChanges = $hasUntrackedChanges
        HasConflicts = $hasConflicts
    }
}

function Assert-SealedGitCandidate {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [switch]$RequireStagedChanges
    )

    $analysis = Get-GitStatusAnalysis -RootDir $RootDir
    $blockingIssues = New-Object System.Collections.Generic.List[string]

    if ($analysis.HasConflicts) {
        foreach ($issue in $analysis.Issues | Where-Object { $_ -like "merge conflict*" }) {
            $blockingIssues.Add($issue) | Out-Null
        }
    }

    if ($analysis.HasUntrackedChanges) {
        foreach ($issue in $analysis.Issues | Where-Object { $_ -like "untracked path:*" }) {
            $blockingIssues.Add($issue) | Out-Null
        }
    }

    if ($analysis.HasUnstagedChanges) {
        foreach ($issue in $analysis.Issues | Where-Object { $_ -like "unstaged path:*" }) {
            $blockingIssues.Add($issue) | Out-Null
        }
    }

    if ($RequireStagedChanges -and -not $analysis.HasStagedChanges) {
        $blockingIssues.Add("no staged changes are present for the candidate tree") | Out-Null
    }

    if ($blockingIssues.Count -gt 0) {
        throw ("candidate tree is not sealed:`n- " + ($blockingIssues -join ([Environment]::NewLine + "- ")))
    }

    return $analysis
}

function Get-GitHooksPathSetting {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $result = Invoke-GitCommand -RootDir $RootDir -Arguments @("config", "--local", "--get", "core.hooksPath") -AllowFailure
    if (-not $result.Success) {
        return ""
    }

    return $result.Output.Trim()
}

function Get-GitCommitParents {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Commit
    )

    if ([string]::IsNullOrWhiteSpace($Commit)) {
        return @()
    }

    $result = Invoke-GitCommand -RootDir $RootDir -Arguments @("rev-list", "--parents", "-n", "1", $Commit) -AllowFailure
    if (-not $result.Success -or [string]::IsNullOrWhiteSpace($result.Output)) {
        return @()
    }

    $tokens = @($result.Output.Trim() -split "\s+" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($tokens.Count -le 1) {
        return @()
    }

    return @($tokens[1..($tokens.Count - 1)])
}

function Get-GitMergeHeadCommit {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $result = Invoke-GitCommand -RootDir $RootDir -Arguments @("rev-parse", "--verify", "MERGE_HEAD") -AllowFailure
    if (-not $result.Success) {
        return ""
    }

    return $result.Output.Trim()
}

function Get-GitBranchNameFromRef {
    param(
        [AllowNull()]
        [string]$RefName
    )

    if ([string]::IsNullOrWhiteSpace($RefName)) {
        return ""
    }

    if ($RefName.StartsWith("refs/heads/", [System.StringComparison]::OrdinalIgnoreCase)) {
        return $RefName.Substring("refs/heads/".Length)
    }

    return ""
}
