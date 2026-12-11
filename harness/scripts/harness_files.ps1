# Loaded by harness_common.ps1. Platform paths, engine root, UTF-8 file writes and project path resolution.
function Test-HarnessIsWindows {
    return ([System.IO.Path]::DirectorySeparatorChar -eq '\')
}

function Get-HarnessPathTrimChars {
    return [char[]]@('\', '/')
}

function Get-HarnessPathComparison {
    if (Test-HarnessIsWindows) {
        return [System.StringComparison]::OrdinalIgnoreCase
    }

    return [System.StringComparison]::Ordinal
}

function ConvertTo-HarnessNativeRelativePath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $Path
    }

    if ([System.IO.Path]::IsPathRooted($Path)) {
        return $Path
    }

    $parts = @($Path -split '[\\/]' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($parts.Count -eq 0) {
        return "."
    }

    $result = $parts[0]
    for ($i = 1; $i -lt $parts.Count; $i++) {
        $result = Join-Path $result $parts[$i]
    }

    return $result
}

function Join-HarnessPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$BasePath,
        [Parameter(Mandatory = $true)]
        [string]$RelativePath
    )

    return Join-Path $BasePath (ConvertTo-HarnessNativeRelativePath -Path $RelativePath)
}

function Get-HarnessRoot {
    param(
        [Parameter(Mandatory = $true)]
        [string]$ScriptDirectory
    )

    $overrideRoot = [Environment]::GetEnvironmentVariable("CODEX_HARNESS_ROOT")
    if (-not [string]::IsNullOrWhiteSpace($overrideRoot)) {
        return [System.IO.Path]::GetFullPath($overrideRoot)
    }

    $harnessDirectory = Split-Path -Parent $ScriptDirectory
    if (Test-Path -LiteralPath (Join-Path $harnessDirectory ".git")) {
        return [System.IO.Path]::GetFullPath($harnessDirectory)
    }

    if ((Split-Path -Leaf $harnessDirectory) -eq 'harness') {
        return [System.IO.Path]::GetFullPath((Split-Path -Parent $harnessDirectory))
    }
    return [System.IO.Path]::GetFullPath($harnessDirectory)
}

function Ensure-HarnessDirectory {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        New-Item -ItemType Directory -Force -Path $Path | Out-Null
    }
}

function Get-HarnessScratchDirectory {
    if ([string]::IsNullOrWhiteSpace($script:HarnessScratchDirectory)) {
        $baseTemp = [System.IO.Path]::GetTempPath()
        $scratchDir = Join-Path $baseTemp "codex_harness_tmp"
        Ensure-HarnessDirectory -Path $scratchDir
        $script:HarnessScratchDirectory = $scratchDir
    }

    return $script:HarnessScratchDirectory
}

function Write-Utf8File {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [AllowNull()]
        [string]$Content = ""
    )

    $targetPath = [System.IO.Path]::GetFullPath($Path)
    $targetDir = Split-Path -Parent $targetPath
    if (-not [string]::IsNullOrWhiteSpace($targetDir)) {
        Ensure-HarnessDirectory -Path $targetDir
    }

    # A sibling temporary file permits an atomic rename on the same filesystem.
    $scratchDir = $targetDir
    $tempFileName = ([System.IO.Path]::GetFileName($targetPath) + ".tmp." + [Guid]::NewGuid().ToString("N"))
    $tempPath = Join-Path $scratchDir $tempFileName
    $backupPath = Join-Path $scratchDir ([System.IO.Path]::GetFileName($targetPath) + ".bak." + [Guid]::NewGuid().ToString("N"))

    try {
        [System.IO.File]::WriteAllText($tempPath, $Content, $script:HarnessUtf8NoBom)
        if (Test-Path -LiteralPath $targetPath) {
            $replaceSucceeded = $false
            $replaceException = $null
            foreach ($attempt in 1..3) {
                try {
                    [System.IO.File]::Replace($tempPath, $targetPath, $backupPath, $false)
                    $replaceSucceeded = $true
                    break
                } catch {
                    $replaceException = $_.Exception
                    Start-Sleep -Milliseconds (75 * $attempt)
                }
            }

            if (-not $replaceSucceeded) {
                throw $replaceException
            }

            if (Test-Path -LiteralPath $backupPath) {
                Remove-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue
            }
        } else {
            [System.IO.File]::Move($tempPath, $targetPath)
        }
    } finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $backupPath) {
            Remove-Item -LiteralPath $backupPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Append-Utf8File {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [AllowNull()]
        [string]$Content = ""
    )

    $targetPath = [System.IO.Path]::GetFullPath($Path)
    $targetDir = Split-Path -Parent $targetPath
    if (-not [string]::IsNullOrWhiteSpace($targetDir)) {
        Ensure-HarnessDirectory -Path $targetDir
    }

    $appendContent = [string]$Content
    if (Test-Path -LiteralPath $targetPath) {
        $fileInfo = Get-Item -LiteralPath $targetPath
        if ($fileInfo.Length -gt 0) {
            $existingContent = [System.IO.File]::ReadAllText($targetPath)
            if (-not $existingContent.EndsWith("`n") -and -not $appendContent.StartsWith("`n") -and -not $appendContent.StartsWith("`r")) {
                $appendContent = [Environment]::NewLine + $appendContent
            }
        }
    }

    if (-not $appendContent.EndsWith("`n")) {
        $appendContent += [Environment]::NewLine
    }

    [System.IO.File]::AppendAllText($targetPath, $appendContent, $script:HarnessUtf8NoBom)
}

function Resolve-ProjectPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$ProjectPath,
        [string]$Label = "path",
        [switch]$AllowProjectRoot
    )

    if ([string]::IsNullOrWhiteSpace($ProjectPath)) {
        throw "$Label is empty"
    }

    $trimChars = Get-HarnessPathTrimChars
    $comparison = Get-HarnessPathComparison
    $normalizedRoot = [System.IO.Path]::GetFullPath($RootDir).TrimEnd($trimChars)
    $candidate = $ProjectPath
    if ([System.IO.Path]::IsPathRooted($candidate)) {
        $resolved = [System.IO.Path]::GetFullPath($candidate)
    } else {
        $resolved = [System.IO.Path]::GetFullPath((Join-Path $normalizedRoot (ConvertTo-HarnessNativeRelativePath -Path $candidate)))
    }
    $resolved = $resolved.TrimEnd($trimChars)

    if ([string]::Equals($resolved, $normalizedRoot, $comparison) -and $AllowProjectRoot) {
        return $resolved
    }

    if ($resolved.StartsWith($normalizedRoot + [System.IO.Path]::DirectorySeparatorChar, $comparison)) {
        return $resolved
    }

    throw "$Label escapes repository root: $ProjectPath"
}

function Assert-SafePathToken {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Token,
        [string]$Label = "value"
    )

    if ([string]::IsNullOrWhiteSpace($Token)) {
        throw "$Label is empty"
    }

    if ($Token.Contains("\") -or $Token.Contains("/") -or $Token.Contains("..")) {
        throw "$Label contains an unsafe path token: $Token"
    }

    return $Token
}

function Get-RelativeProjectPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$AbsolutePath
    )

    $trimChars = Get-HarnessPathTrimChars
    $comparison = Get-HarnessPathComparison
    $normalizedRoot = [System.IO.Path]::GetFullPath($RootDir).TrimEnd($trimChars)
    $normalizedTarget = [System.IO.Path]::GetFullPath($AbsolutePath).TrimEnd($trimChars)
    if ([string]::Equals($normalizedTarget, $normalizedRoot, $comparison)) {
        return "."
    }

    if ($normalizedTarget.StartsWith($normalizedRoot + [System.IO.Path]::DirectorySeparatorChar, $comparison)) {
        $relative = $normalizedTarget.Substring($normalizedRoot.Length).TrimStart($trimChars)
        return ($relative -replace "\\", "/")
    }

    return $AbsolutePath
}

# Engine records store UTC ISO 8601 text. PowerShell 7's ConvertFrom-Json turns that
# text into DateTime, and the -f operator then prints it in the current culture
# (Korean AM/PM words that a non-UTF-8 console shows as broken characters). Print one
# fixed, culture-free local form with its offset instead, on both runtimes.
function Format-HarnessTimestamp($Value) {
    if ($null -eq $Value) { return '' }
    $invariant = [Globalization.CultureInfo]::InvariantCulture
    $moment = $null
    if ($Value -is [DateTime]) {
        $time = $Value
        if ($time.Kind -eq [DateTimeKind]::Unspecified) { $time = [DateTime]::SpecifyKind($time, [DateTimeKind]::Utc) }
        $moment = [DateTimeOffset]$time
    } else {
        $parsed = [DateTimeOffset]::MinValue
        if (-not [DateTimeOffset]::TryParse([string]$Value, $invariant, [Globalization.DateTimeStyles]::AssumeUniversal, [ref]$parsed)) { return [string]$Value }
        $moment = $parsed
    }
    return $moment.ToLocalTime().ToString('yyyy-MM-dd HH:mm:ss zzz', $invariant)
}
