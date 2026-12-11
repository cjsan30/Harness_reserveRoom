# Loaded by harness_common.ps1. PowerShell runtime discovery, child processes, executable checks and configured (logged, redacted) shell commands.
function Get-HarnessPowerShellExecutable {
    if (-not [string]::IsNullOrWhiteSpace($script:HarnessPowerShellExecutable)) {
        return $script:HarnessPowerShellExecutable
    }

    try {
        $currentProcess = Get-Process -Id $PID -ErrorAction Stop
        if (-not [string]::IsNullOrWhiteSpace($currentProcess.Path) -and (Test-Path -LiteralPath $currentProcess.Path)) {
            $script:HarnessPowerShellExecutable = $currentProcess.Path
            return $script:HarnessPowerShellExecutable
        }
    } catch {
        # Fall back to PATH lookup below.
    }

    foreach ($candidate in @("pwsh", "powershell", "powershell.exe")) {
        $command = Get-Command $candidate -ErrorAction SilentlyContinue
        if ($null -ne $command) {
            $script:HarnessPowerShellExecutable = $command.Source
            return $script:HarnessPowerShellExecutable
        }
    }

    throw "no PowerShell executable found; install PowerShell 7+ (`pwsh`) or Windows PowerShell"
}

function Invoke-HarnessProcess {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Executable,
        [object[]]$Arguments = @(),
        [string]$WorkingDirectory = "",
        [AllowNull()]
        [string]$InputText = $null,
        [switch]$AllowFailure
    )

    $previousPreference = $ErrorActionPreference
    $previousLocation = $null
    # Git always writes UTF-8, but PowerShell decodes native output with the console
    # code page (949 on Korean Windows), which corrupts non-ASCII paths. Other tools
    # follow the system locale and keep the console encoding.
    $utf8Process = ([IO.Path]::GetFileNameWithoutExtension($Executable) -ieq 'git')
    $previousConsoleEncoding = $null
    $previousOutputEncoding = $OutputEncoding
    try {
        if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
            $previousLocation = Get-Location
            Push-Location -LiteralPath $WorkingDirectory
        }
        if ($utf8Process) {
            $previousConsoleEncoding = [Console]::OutputEncoding
            $OutputEncoding = New-Object System.Text.UTF8Encoding($false)
            [Console]::OutputEncoding = $OutputEncoding
        }

        $ErrorActionPreference = "Continue"
        if ($null -ne $InputText) {
            $output = $InputText | & $Executable @Arguments 2>&1 | ForEach-Object { $_.ToString() }
        } else {
            $output = & $Executable @Arguments 2>&1 | ForEach-Object { $_.ToString() }
        }
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousPreference
        if ($null -ne $previousConsoleEncoding) {
            [Console]::OutputEncoding = $previousConsoleEncoding
            $OutputEncoding = $previousOutputEncoding
        }
        if ($null -ne $previousLocation) {
            Pop-Location
        }
    }

    $text = (($output | Out-String).TrimEnd())
    if (-not $AllowFailure -and $exitCode -ne 0) {
        throw "command failed: $Executable $($Arguments -join ' ')`n$text"
    }

    return [pscustomobject]@{
        ExitCode = $exitCode
        Success = ($exitCode -eq 0)
        Output = $text
    }
}

function Invoke-HarnessPowerShellFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,
        [object[]]$Arguments = @(),
        [switch]$AllowFailure
    )

    $powerShell = Get-HarnessPowerShellExecutable
    $invokeArgs = @("-NoProfile")
    if (Test-HarnessIsWindows) {
        $invokeArgs += @("-ExecutionPolicy", "Bypass")
    }
    $invokeArgs += @("-File", $FilePath) + @($Arguments)
    return Invoke-HarnessProcess -Executable $powerShell -Arguments $invokeArgs -AllowFailure:$AllowFailure
}

function Invoke-HarnessPowerShellCommand {
    param(
        [Parameter(Mandatory = $true)]
        [string]$CommandText,
        [switch]$AllowFailure
    )

    $powerShell = Get-HarnessPowerShellExecutable
    $invokeArgs = @("-NoProfile")
    if (Test-HarnessIsWindows) {
        $invokeArgs += @("-ExecutionPolicy", "Bypass")
    }
    $invokeArgs += @("-Command", $CommandText)
    return Invoke-HarnessProcess -Executable $powerShell -Arguments $invokeArgs -AllowFailure:$AllowFailure
}

function ConvertTo-HarnessPortableWrapperCommand {
    # A profile written on Windows names repository wrappers as ".\gradlew.bat" or ".\mvnw.cmd"
    # (cmd.exe needs the explicit path). On a POSIX host (for example Linux CI) the same leading
    # wrapper runs as "sh ./<name>" when that POSIX sibling is checked in; "sh" avoids depending
    # on the executable bit, which a Windows checkout often loses. Anything else is unchanged.
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$CommandText,
        [bool]$WindowsHost = (Test-HarnessIsWindows)
    )

    $trimmed = $CommandText.Trim()
    if ($WindowsHost) { return $trimmed }
    $match = [System.Text.RegularExpressions.Regex]::Match($trimmed, '^\.[\\/](?<name>[A-Za-z0-9_][A-Za-z0-9_.-]*)\.(?:bat|cmd)(?=\s|$)', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $match.Success) { return $trimmed }
    $name = $match.Groups['name'].Value
    if (-not (Test-Path -LiteralPath (Join-Path $RootDir $name) -PathType Leaf)) { return $trimmed }
    return 'sh ./' + $name + $trimmed.Substring($match.Length)
}

function Invoke-HarnessShellCommand {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$CommandText,
        [switch]$AllowFailure
    )

    $resolvedCommandText = ConvertTo-HarnessPortableWrapperCommand -RootDir $RootDir -CommandText $CommandText
    foreach ($powerShellName in @("powershell.exe", "powershell", "pwsh")) {
        if ($resolvedCommandText -match ("^" + [Regex]::Escape($powerShellName) + "(?=\s|$)")) {
            $powerShell = Get-HarnessPowerShellExecutable
            $quotedPowerShell = if (Test-HarnessIsWindows) {
                '"' + $powerShell.Replace('"', '\"') + '"'
            } else {
                "'" + $powerShell.Replace("'", "'\''") + "'"
            }
            $resolvedCommandText = $quotedPowerShell + $resolvedCommandText.Substring($powerShellName.Length)
            if (-not (Test-HarnessIsWindows)) {
                $resolvedCommandText = [System.Text.RegularExpressions.Regex]::Replace($resolvedCommandText, "\s+-ExecutionPolicy\s+\S+", "", [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
            }
            break
        }
    }

    if (Test-HarnessIsWindows) {
        return Invoke-HarnessProcess -Executable "cmd.exe" -Arguments @("/d", "/s", "/c", $resolvedCommandText) -WorkingDirectory $RootDir -AllowFailure:$AllowFailure
    }

    if ($null -ne (Get-Command bash -ErrorAction SilentlyContinue)) {
        return Invoke-HarnessProcess -Executable "bash" -Arguments @("-e", "-o", "pipefail", "-c", $resolvedCommandText) -WorkingDirectory $RootDir -AllowFailure:$AllowFailure
    }

    return Invoke-HarnessProcess -Executable "sh" -Arguments @("-e", "-c", $resolvedCommandText) -WorkingDirectory $RootDir -AllowFailure:$AllowFailure
}

function Get-HarnessValidationCommandIssues {
    param(
        [AllowNull()]
        [string]$CommandText
    )

    $issues = New-Object System.Collections.Generic.List[string]
    if ([string]::IsNullOrWhiteSpace($CommandText)) {
        $issues.Add("validation command is empty") | Out-Null
        return @($issues)
    }

    $normalized = [System.Text.RegularExpressions.Regex]::Replace($CommandText.Trim(), "\s+", " ").ToLowerInvariant()
    if ($normalized -match "^(true|:|exit 0|echo(\s+.*)?|printf(\s+.*)?|write-output(\s+.*)?|write-host(\s+.*)?)$") {
        $issues.Add("validation command is a no-op and cannot prove tests passed") | Out-Null
    }

    if ($normalized -match "\|\|\s*(true|:|exit\s+0)\b") {
        $issues.Add("validation command masks failures with '|| true' or equivalent") | Out-Null
    }

    if ($normalized -match ";\s*(true|:|exit\s+0)\s*$") {
        $issues.Add("validation command ends with a success no-op that can hide the meaningful command result") | Out-Null
    }

    return @($issues)
}

function Invoke-LoggedShellCommand {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$CommandText,
        [Parameter(Mandatory = $true)]
        [string]$LogPath
    )

    $resolvedCommandText = $CommandText
    if ($resolvedCommandText -match '(^|\s)make(?=\s|$)' -and
        $null -eq (Get-Command make -ErrorAction SilentlyContinue) -and
        $null -ne (Get-Command mingw32-make -ErrorAction SilentlyContinue)) {
        $resolvedCommandText = [System.Text.RegularExpressions.Regex]::Replace(
            $resolvedCommandText,
            '(^|\s)make(?=\s|$)',
            '${1}mingw32-make'
        )
    }

    Push-Location -LiteralPath $RootDir
    try {
        $result = Invoke-HarnessShellCommand -RootDir $RootDir -CommandText $resolvedCommandText -AllowFailure
        # Gate logs land in reports and console output; mask credentials first.
        $text = Protect-HarnessSecretText $result.Output
        Write-Utf8File -Path $LogPath -Content $text
        return [pscustomobject]@{
            ExitCode = $result.ExitCode
            Success = $result.Success
            Output = $text.TrimEnd()
        }
    } finally {
        Pop-Location
    }
}

function Test-HarnessFileExecutable {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path)) {
        return $false
    }

    if (Test-HarnessIsWindows) {
        return $true
    }

    try {
        $mode = [System.IO.File]::GetUnixFileMode($Path)
        $executeMask = [System.IO.UnixFileMode]::UserExecute -bor [System.IO.UnixFileMode]::GroupExecute -bor [System.IO.UnixFileMode]::OtherExecute
        return (($mode -band $executeMask) -ne 0)
    } catch {
        if ($null -ne (Get-Command sh -ErrorAction SilentlyContinue)) {
            $escapedPath = "'" + $Path.Replace("'", "'\''") + "'"
            $result = Invoke-HarnessProcess -Executable "sh" -Arguments @("-c", "test -x $escapedPath") -AllowFailure
            return $result.Success
        }
    }

    return $false
}
