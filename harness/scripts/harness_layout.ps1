# RootDir always means the target repository; engine paths are resolved separately.
function Get-HarnessEngineRoot {
    param([Parameter(Mandatory=$true)][string]$RootDir)
    $root = [IO.Path]::GetFullPath($RootDir)
    $standalone = Test-Path -LiteralPath (Join-Path $root 'scripts/harness_common.ps1')
    $nested = Test-Path -LiteralPath (Join-Path $root 'harness/scripts/harness_common.ps1')
    if ($standalone -and $nested) { throw 'ambiguous Harness layout: both root/scripts and harness/scripts exist' }
    if ($standalone) { return $root }
    # A profile-only target is also used by diagnostics and isolated state tests.
    return Join-Path $root 'harness'
}

function Convert-HarnessLayoutPath {
    param([string]$RootDir, [string]$Path)
    if ([string]::Equals((Get-HarnessEngineRoot $RootDir), [IO.Path]::GetFullPath($RootDir), (Get-HarnessPathComparison))) {
        if ($Path -match '^harness[/\\](.+)$') { return $Matches[1] }
    }
    return $Path
}

function Resolve-HarnessEnginePath {
    param([string]$RootDir, [string]$ProjectPath, [string]$Label = 'Harness path')
    $path = Convert-HarnessLayoutPath $RootDir $ProjectPath
    return Resolve-ProjectPath -RootDir $RootDir -ProjectPath $path -Label $Label
}

function Convert-HarnessLayoutText {
    param([string]$RootDir, [AllowEmptyString()][string]$Text)
    # Only generated instructions/default commands, never arbitrary intake text.
    if ([string]::Equals((Get-HarnessEngineRoot $RootDir), [IO.Path]::GetFullPath($RootDir), (Get-HarnessPathComparison))) {
        return ($Text -replace '(?<![A-Za-z0-9_./-])harness/(?=(scripts|configs|project|reports|state|assignments|docs|githooks|release-artifacts)(/|\b)|AGENT\.md)', '')
    }
    return $Text
}
