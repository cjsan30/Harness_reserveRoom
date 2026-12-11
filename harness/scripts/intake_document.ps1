# Intake document reading shared by start_from_intake, review_project_intake and
# generate_env_manifest: section and block parsing, placeholder checks, and the
# credential guard below.

function Get-IntakeSectionText {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]]$Lines,
        [Parameter(Mandatory = $true)]
        [string]$SectionName,
        [int]$Level = 2
    )

    $header = ("#" * $Level) + " " + $SectionName
    $startIndex = -1
    for ($i = 0; $i -lt $Lines.Count; $i++) {
        if ($Lines[$i].Trim() -eq $header) {
            $startIndex = $i + 1
            break
        }
    }

    if ($startIndex -lt 0 -or $startIndex -ge $Lines.Count) {
        return ""
    }

    $endIndex = $Lines.Count
    for ($i = $startIndex; $i -lt $Lines.Count; $i++) {
        $trimmed = $Lines[$i].Trim()
        if ($trimmed -match "^#{1,$Level} ") {
            $endIndex = $i
            break
        }
    }

    if ($endIndex -le $startIndex) {
        return ""
    }

    return (@($Lines[$startIndex..($endIndex - 1)]) -join [Environment]::NewLine).Trim()
}

function Get-IntakeBlocks {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [AllowEmptyString()]
        [string[]]$Lines,
        [Parameter(Mandatory = $true)]
        [string]$Header
    )

    $blocks = @()
    $current = @()
    $inside = $false
    foreach ($line in $Lines) {
        $trimmed = $line.Trim()
        if ($trimmed -eq $Header) {
            if ($inside) {
                $blocks += ,@($current)
                $current = @()
            }
            $inside = $true
            continue
        }

        if ($inside -and $trimmed.StartsWith("## ") -and $trimmed -ne $Header) {
            $blocks += ,@($current)
            $current = @()
            $inside = $false
            continue
        }

        if ($inside) {
            $current += $line
        }
    }

    if ($inside) {
        $blocks += ,@($current)
    }

    return @($blocks)
}

function Test-IntakePlaceholder {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $true
    }

    $trimmed = $Value.Trim()
    $normalized = ($trimmed -replace "^[\s>*-]+", "").Trim()
    return ($normalized -eq "none" -or
        $normalized -eq "no known constraints" -or
        $normalized -eq "observable pass condition" -or
        $normalized.StartsWith("<") -or
        $trimmed.StartsWith("Write a concrete task") -or
        $trimmed.StartsWith("Describe what must be built") -or
        $trimmed.StartsWith("Leave command values blank") -or
        $trimmed.StartsWith("Add one or more"))
}

function Test-IntakeScalarUnset {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return $true
    }

    $trimmed = $Value.Trim()
    return ($trimmed.StartsWith("<") -or
        $trimmed.StartsWith("Write a concrete task") -or
        $trimmed.StartsWith("Describe what must be built") -or
        $trimmed.StartsWith("Leave command values blank") -or
        $trimmed.StartsWith("Add one or more"))
}

# Intake is a specification, never a credential store. The sensitive section
# accepts a variable name at the start of each line and discards everything else.
function ConvertTo-SafeHarnessIntake {
    param([AllowEmptyCollection()][string[]]$Lines)
    $safe = New-Object 'System.Collections.Generic.List[string]'
    $inSecrets = $false
    foreach ($line in $Lines) {
        if ($line -match '^\s*#{1,2}\s+') {
            $inSecrets = $line -match '^\s*##\s+Secrets And Access\s*$'
            $safe.Add($line)
            if ($inSecrets) { $safe.Add('- Values and free text omitted. Supply credentials only through the local environment or a secret store.') }
            continue
        }
        if ($inSecrets) {
            # Do not scan arbitrary uppercase words: those may be credential values.
            if ($line -cmatch '^\s*(?:[-*]\s*)?`?([A-Z][A-Z0-9_]{1,63})`?\s*(?:[:=].*)?$') {
                $safe.Add('- ' + $Matches[1])
            }
        } else { $safe.Add($line) }
    }
    return $safe.ToArray()
}

function Assert-HarnessIntakeHasNoCredentials {
    param([AllowEmptyCollection()][string[]]$Lines)
    $text = $Lines -join "`n"
    # Fail without including the offending line/value in the error. This catches
    # common misplaced credentials; it is not an arbitrary-secret detector.
    $patterns = @(
        '(?i)\b(?:sk-(?:proj-)?[a-z0-9_-]{16,}|gh[pousr]_[a-z0-9]{20,}|github_pat_[a-z0-9_]{20,})\b',
        '-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----',
        '(?im)^\s*[-*]?\s*["''`]?\w*(?:api[_-]?key|token|password|secret)\w*["''`]?\s*[:=]\s*["'']?[^\s"''#][^\r\n]*',
        '(?i)\b[a-z][a-z0-9+.-]*://[^\s/:]+:[^\s/@]+@'
    )
    foreach ($pattern in $patterns) {
        if ($text -match $pattern) { throw 'possible credential outside Secrets And Access; remove values before processing intake' }
    }
}
