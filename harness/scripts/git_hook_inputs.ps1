# Loaded by git_workflow_common.ps1. Inputs that Git hooks receive: pending merge state in the Git directory and pushed ref updates.
function Get-GitPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$PathName
    )

    $result = Invoke-GitCommand -RootDir $RootDir -Arguments @("rev-parse", "--git-path", $PathName) -AllowFailure
    if (-not $result.Success -or [string]::IsNullOrWhiteSpace($result.Output)) {
        return ""
    }

    return $result.Output.Trim()
}

function Get-GitDirectoryPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $dotGitPath = Join-Path $RootDir ".git"
    if (Test-Path -LiteralPath $dotGitPath -PathType Container) {
        return [System.IO.Path]::GetFullPath($dotGitPath)
    }

    if (-not (Test-Path -LiteralPath $dotGitPath -PathType Leaf)) {
        return ""
    }

    $gitFileLine = ""
    foreach ($line in (Get-Content -LiteralPath $dotGitPath -ErrorAction SilentlyContinue)) {
        if (-not [string]::IsNullOrWhiteSpace($line)) {
            $gitFileLine = $line.Trim()
            break
        }
    }

    if ([string]::IsNullOrWhiteSpace($gitFileLine) -or -not $gitFileLine.StartsWith("gitdir:", [System.StringComparison]::OrdinalIgnoreCase)) {
        return ""
    }

    $gitDirValue = $gitFileLine.Substring("gitdir:".Length).Trim()
    if ([string]::IsNullOrWhiteSpace($gitDirValue)) {
        return ""
    }

    if ([System.IO.Path]::IsPathRooted($gitDirValue)) {
        return [System.IO.Path]::GetFullPath($gitDirValue)
    }

    return [System.IO.Path]::GetFullPath((Join-Path $RootDir $gitDirValue))
}

function Get-GitDirectoryFileFirstLine {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$FileName
    )

    $gitDirPath = Get-GitDirectoryPath -RootDir $RootDir
    if ([string]::IsNullOrWhiteSpace($gitDirPath)) {
        return ""
    }

    $filePath = Join-Path $gitDirPath $FileName
    if (-not (Test-Path -LiteralPath $filePath)) {
        return ""
    }

    foreach ($line in (Get-Content -LiteralPath $filePath -ErrorAction SilentlyContinue)) {
        if ($null -ne $line) {
            return ([string]$line).Trim()
        }
    }

    return ""
}

function Get-GitPendingMergeSourceBranch {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $mergeMsg = Get-GitDirectoryFileFirstLine -RootDir $RootDir -FileName "MERGE_MSG"
    if ([string]::IsNullOrWhiteSpace($mergeMsg)) {
        return ""
    }

    $match = [System.Text.RegularExpressions.Regex]::Match(
        $mergeMsg,
        "^Merge branch '([^']+)'(?: into .+)?$"
    )
    if ($match.Success) {
        return $match.Groups[1].Value.Trim()
    }

    return ""
}

function Get-GitPendingMergeHeadCommit {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $gitDirPath = Get-GitDirectoryPath -RootDir $RootDir
    if (-not [string]::IsNullOrWhiteSpace($gitDirPath)) {
        $mergeHeadFile = Join-Path $gitDirPath "MERGE_HEAD"
        if (Test-Path -LiteralPath $mergeHeadFile) {
            foreach ($line in (Get-Content -LiteralPath $mergeHeadFile -ErrorAction SilentlyContinue)) {
                if (-not [string]::IsNullOrWhiteSpace($line)) {
                    $candidate = $line.Trim()
                    if ($candidate -match '^[0-9a-fA-F]{40}$') {
                        return $candidate.ToLowerInvariant()
                    }
                    break
                }
            }
        }
    }

    $mergeHead = Get-GitMergeHeadCommit -RootDir $RootDir
    if (-not [string]::IsNullOrWhiteSpace($mergeHead)) {
        return $mergeHead
    }

    $mergeHeadPath = Get-GitPath -RootDir $RootDir -PathName "MERGE_HEAD"
    if ([string]::IsNullOrWhiteSpace($mergeHeadPath) -or -not (Test-Path -LiteralPath $mergeHeadPath)) {
        return ""
    }

    $firstLine = ""
    foreach ($line in (Get-Content -LiteralPath $mergeHeadPath -ErrorAction SilentlyContinue)) {
        if (-not [string]::IsNullOrWhiteSpace($line)) {
            $firstLine = $line.Trim()
            break
        }
    }

    if ($firstLine -match '^[0-9a-fA-F]{40}$') {
        return $firstLine.ToLowerInvariant()
    }

    return ""
}

function Test-GitZeroObjectId {
    param(
        [AllowNull()]
        [string]$Sha
    )

    if ([string]::IsNullOrWhiteSpace($Sha)) {
        return $true
    }

    return ($Sha -match "^[0]{40}$")
}

function Get-GitPushRefUpdates {
    param(
        [string]$RefUpdateFile
    )

    if ([string]::IsNullOrWhiteSpace($RefUpdateFile) -or -not (Test-Path -LiteralPath $RefUpdateFile)) {
        return @()
    }

    $records = New-Object System.Collections.Generic.List[object]
    foreach ($line in (Get-Content -LiteralPath $RefUpdateFile)) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }

        $parts = @($line -split "\s+" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($parts.Count -lt 4) {
            continue
        }

        $localRef = [string]$parts[0]
        $localSha = [string]$parts[1]
        $remoteRef = [string]$parts[2]
        $remoteSha = [string]$parts[3]

        $records.Add([pscustomobject]@{
                LocalRef = $localRef
                LocalSha = $localSha
                RemoteRef = $remoteRef
                RemoteSha = $remoteSha
                LocalBranch = Get-GitBranchNameFromRef -RefName $localRef
                RemoteBranch = Get-GitBranchNameFromRef -RefName $remoteRef
                IsDelete = (($localRef -eq "(delete)") -or (Test-GitZeroObjectId -Sha $localSha))
                IsCreate = (Test-GitZeroObjectId -Sha $remoteSha)
            }) | Out-Null
    }

    return $records.ToArray()
}
