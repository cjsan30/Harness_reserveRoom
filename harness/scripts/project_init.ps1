# Project initialization functions used by init_project_adapter.ps1: requirement
# text, stack inference, owner and preset composition (presets are data in
# configs/adapter_presets.json), and seeding of rule files. Functions that touch
# the repository take -RootDir.

function Normalize-ProfileKey {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ""
    }

    return $Value.Trim().ToLowerInvariant()
}

function Set-ProfileProperty {
    param(
        [Parameter(Mandatory = $true)]
        [object]$Object,
        [Parameter(Mandatory = $true)]
        [string]$Name,
        [AllowNull()]
        [object]$Value
    )

    if ($null -eq $Object.PSObject.Properties[$Name]) {
        $Object | Add-Member -NotePropertyName $Name -NotePropertyValue $Value
    } else {
        $Object.$Name = $Value
    }
}

function Get-RequirementsText {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [string]$InlineRequirements,
        [string]$FilePath
    )

    if (-not [string]::IsNullOrWhiteSpace($InlineRequirements)) {
        return $InlineRequirements.Trim()
    }

    if (-not [string]::IsNullOrWhiteSpace($FilePath)) {
        $resolvedPath = Resolve-ProjectPath -RootDir $rootDir -ProjectPath $FilePath -Label "RequirementsFile"
        if (-not (Test-Path -LiteralPath $resolvedPath)) {
            throw "requirements file not found: $FilePath"
        }
        return (Get-Content -Raw -LiteralPath $resolvedPath).Trim()
    }

    return ""
}

function Get-RequirementSummary {
    param([string]$Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return "replace-with-one-paragraph-product-summary"
    }

    $singleLine = (($Text -replace "\r?\n", " ") -replace "\s+", " ").Trim()
    if ($singleLine.Length -gt 180) {
        return $singleLine.Substring(0, 177) + "..."
    }

    return $singleLine
}

function Convert-RequirementsToCriteria {
    param([string]$Text)

    $criteria = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($Text)) {
        foreach ($line in ($Text -split "\r?\n")) {
            $trimmed = ($line -replace "^[\s#>*-]+", "").Trim()
            if ($trimmed.Length -lt 8) {
                continue
            }
            $criteria.Add($trimmed) | Out-Null
            if ($criteria.Count -ge 5) {
                break
            }
        }
    }

    if ($criteria.Count -eq 0) {
        $criteria.Add("build command passes") | Out-Null
        $criteria.Add("unit command passes") | Out-Null
        $criteria.Add("integration command passes") | Out-Null
    }

    return @($criteria)
}

function Add-InferenceSignal {
    param(
        [System.Collections.Generic.List[object]]$Signals,
        [string]$LanguageName,
        [string]$FrameworkName,
        [string]$ApplicationKind,
        [int]$Score,
        [string]$Reason
    )

    $Signals.Add([pscustomobject]@{
        language = $LanguageName
        framework = $FrameworkName
        application_type = $ApplicationKind
        score = $Score
        reason = $Reason
    }) | Out-Null
}

function Get-InferredAdapterTarget {
    param([string]$Text)

    $signals = New-Object System.Collections.Generic.List[object]
    $normalized = Normalize-ProfileKey -Value $Text

    if ([string]::IsNullOrWhiteSpace($normalized)) {
        return [pscustomobject]@{
            language = ""
            framework = ""
            application_type = ""
            confidence = "none"
            reason = "no requirements supplied"
        }
    }

    if ($normalized -match "\bnext(\.js)?\b|react|frontend|dashboard|spa|web app|ui\b") {
        Add-InferenceSignal -Signals $signals -LanguageName "typescript" -FrameworkName "next" -ApplicationKind "frontend" -Score 5 -Reason "frontend or Next/React requirement"
    }
    if ($normalized -match "\bvue\b|nuxt") {
        Add-InferenceSignal -Signals $signals -LanguageName "typescript" -FrameworkName "nuxt" -ApplicationKind "frontend" -Score 5 -Reason "Vue/Nuxt requirement"
    }
    if ($normalized -match "\bsvelte\b|sveltekit") {
        Add-InferenceSignal -Signals $signals -LanguageName "typescript" -FrameworkName "sveltekit" -ApplicationKind "frontend" -Score 5 -Reason "Svelte/SvelteKit requirement"
    }
    if ($normalized -match "\bapi\b|backend|server|rest|graphql|auth|database|db\b") {
        Add-InferenceSignal -Signals $signals -LanguageName "python" -FrameworkName "fastapi" -ApplicationKind "backend" -Score 3 -Reason "backend/API requirement"
    }
    if ($normalized -match "fastapi") {
        Add-InferenceSignal -Signals $signals -LanguageName "python" -FrameworkName "fastapi" -ApplicationKind "backend" -Score 6 -Reason "FastAPI explicitly mentioned"
    }
    if ($normalized -match "\bdjango\b") {
        Add-InferenceSignal -Signals $signals -LanguageName "python" -FrameworkName "django" -ApplicationKind "backend" -Score 6 -Reason "Django explicitly mentioned"
    }
    if ($normalized -match "\bflask\b") {
        Add-InferenceSignal -Signals $signals -LanguageName "python" -FrameworkName "flask" -ApplicationKind "backend" -Score 6 -Reason "Flask explicitly mentioned"
    }
    if ($normalized -match "\bexpress\b|node api|node\.js|nodejs") {
        Add-InferenceSignal -Signals $signals -LanguageName "typescript" -FrameworkName "express" -ApplicationKind "backend" -Score 6 -Reason "Node backend explicitly mentioned"
    }
    if ($normalized -match "\bspring\b|spring boot") {
        Add-InferenceSignal -Signals $signals -LanguageName "java" -FrameworkName "gradle" -ApplicationKind "backend" -Score 6 -Reason "Spring requirement"
    }
    if ($normalized -match "\bcli\b|command line|native|embedded|systems|parser|compiler|database engine|storage engine|b\+ tree|b-tree") {
        Add-InferenceSignal -Signals $signals -LanguageName "c11" -FrameworkName "none" -ApplicationKind "systems" -Score 4 -Reason "systems or CLI requirement"
    }
    if ($normalized -match "\brust\b|cargo") {
        Add-InferenceSignal -Signals $signals -LanguageName "rust" -FrameworkName "none" -ApplicationKind "systems" -Score 7 -Reason "Rust explicitly mentioned"
    }
    if ($normalized -match "\bgo\b|golang") {
        Add-InferenceSignal -Signals $signals -LanguageName "go" -FrameworkName "none" -ApplicationKind "backend" -Score 6 -Reason "Go explicitly mentioned"
    }
    if ($normalized -match "\.net|dotnet|c#|csharp") {
        Add-InferenceSignal -Signals $signals -LanguageName "dotnet" -FrameworkName "none" -ApplicationKind "backend" -Score 7 -Reason ".NET explicitly mentioned"
    }

    if ($signals.Count -eq 0) {
        return [pscustomobject]@{
            language = ""
            framework = ""
            application_type = ""
            confidence = "none"
            reason = "requirements do not mention a recognizable stack"
        }
    }

    $best = $signals | Sort-Object -Property score -Descending | Select-Object -First 1
    $confidence = "low"
    if ($best.score -ge 6) {
        $confidence = "high"
    } elseif ($best.score -ge 4) {
        $confidence = "medium"
    }

    return [pscustomobject]@{
        language = $best.language
        framework = $best.framework
        application_type = $best.application_type
        confidence = $confidence
        reason = $best.reason
    }
}

function New-OwnerProfile {
    param(
        [string[]]$Read,
        [string]$WorkArea,
        [string]$Validation,
        [string[]]$FailureScope
    )

    return [pscustomobject]@{
        read = @($Read)
        work_area = $WorkArea
        validation = $Validation
        failure_scope = @($FailureScope)
    }
}

function New-StandardOwners {
    param(
        [string]$Kind,
        [string]$BuildCommand,
        [string]$UnitCommand,
        [string]$IntegrationCommand,
        [string]$BenchmarkCommand,
        [string]$SourceLayout = ""
    )

    # Every worker invocation reads these files, so keep the list to what an
    # implementation task needs. Managers below keep the wider planning set.
    $commonDocs = @(
        "AGENT.md",
        "docs/requirements.md",
        "docs/env_manifest.md"
    )

    $owners = [ordered]@{}
    $normalizedKind = Normalize-ProfileKey -Value $Kind
    switch ($normalizedKind) {
        "frontend" {
            $owners["agent-runtime"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/app" -Validation $IntegrationCommand -FailureScope @("app shell", "routing", "bootstrap")
            $owners["agent-ui"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/components" -Validation $UnitCommand -FailureScope @("components", "layout", "interaction")
            $owners["agent-state"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/state" -Validation $UnitCommand -FailureScope @("state", "client data flow", "hooks")
            $owners["agent-data"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/lib" -Validation $IntegrationCommand -FailureScope @("api client", "schema", "data transformation")
        }
        { $_ -eq "backend" -and $SourceLayout -eq "jvm" } {
            $owners["agent-runtime"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/main/resources" -Validation $BuildCommand -FailureScope @("application configuration", "security configuration", "startup")
            $owners["agent-api"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/main/java" -Validation $UnitCommand -FailureScope @("routes", "controllers", "request handling")
            $owners["agent-domain"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/main/java" -Validation $UnitCommand -FailureScope @("business rules", "services", "validation")
            $owners["agent-data"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/main/resources" -Validation $UnitCommand -FailureScope @("database migrations", "persistence mapping", "database constraints")
            $owners["agent-tests"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/test" -Validation $UnitCommand -FailureScope @("unit tests", "integration tests", "fixtures")
            break
        }
        "backend" {
            $owners["agent-runtime"] = New-OwnerProfile -Read $commonDocs -WorkArea "src" -Validation $IntegrationCommand -FailureScope @("entrypoint", "server startup", "configuration")
            $owners["agent-api"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/api" -Validation $IntegrationCommand -FailureScope @("routes", "controllers", "request handling")
            $owners["agent-domain"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/domain" -Validation $UnitCommand -FailureScope @("business rules", "services", "validation")
            $owners["agent-data"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/data" -Validation $IntegrationCommand -FailureScope @("database", "repository", "persistence")
        }
        "systems" {
            $owners["agent-runtime"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/runtime" -Validation $IntegrationCommand -FailureScope @("entrypoint", "cli", "bootstrap")
            $owners["agent-core"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/core" -Validation $UnitCommand -FailureScope @("core logic", "algorithms", "data structures")
            $owners["agent-storage"] = New-OwnerProfile -Read $commonDocs -WorkArea "src/storage" -Validation $IntegrationCommand -FailureScope @("io", "persistence", "serialization")
            $owners["agent-interface"] = New-OwnerProfile -Read $commonDocs -WorkArea "include" -Validation $BuildCommand -FailureScope @("headers", "public contract", "module boundary")
        }
        default {
            $owners["agent-runtime"] = New-OwnerProfile -Read $commonDocs -WorkArea "src" -Validation $IntegrationCommand -FailureScope @("entrypoint", "runtime", "bootstrap")
            $owners["agent-core"] = New-OwnerProfile -Read $commonDocs -WorkArea "src" -Validation $UnitCommand -FailureScope @("core logic", "module behavior", "interfaces")
            $owners["agent-tests"] = New-OwnerProfile -Read $commonDocs -WorkArea "tests" -Validation $UnitCommand -FailureScope @("unit tests", "integration tests", "fixtures")
        }
    }

    if (-not $owners.Contains("agent-tests")) {
        $owners["agent-tests"] = New-OwnerProfile -Read $commonDocs -WorkArea "tests" -Validation $UnitCommand -FailureScope @("unit tests", "integration tests", "fixtures")
    }

    $owners["manager-main"] = New-OwnerProfile -Read @(
        "AGENT.md",
        "docs/requirements.md",
        "docs/requirements_raw_links.md",
        "docs/env_manifest.md",
        "docs/subagent_plan.md",
        "docs/subagent_first_prompts.md",
        "harness/AGENT.md",
        "harness/project/prompts/manager_main.md",
        "harness/project/prompts/manager_main_seed.md",
        "harness/configs/git_policy.md"
    ) -WorkArea "project-wide" -Validation $BuildCommand -FailureScope @("cross-module", "interface reconciliation", "integration ownership")

    $owners["manager-harness"] = New-OwnerProfile -Read @(
        "AGENT.md",
        "docs/requirements.md",
        "docs/requirements_raw_links.md",
        "docs/env_manifest.md",
        "docs/subagent_plan.md",
        "docs/subagent_first_prompts.md",
        "harness/AGENT.md",
        "harness/project/prompts/manager_harness.md",
        "harness/configs/git_policy.md",
        "harness/configs/retry_dispatch_policy.md"
    ) -WorkArea "harness" -Validation "pwsh -NoProfile -File harness/scripts/run_harness_cycle.ps1 -SkipRetryPrompt" -FailureScope @("tooling", "dispatch", "automation")

    $ownerObject = [pscustomobject]@{}
    foreach ($entry in $owners.GetEnumerator()) {
        Set-ProfileProperty -Object $ownerObject -Name $entry.Key -Value $entry.Value
    }

    return $ownerObject
}

function Get-AdapterPresetCatalog {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $path = Resolve-HarnessEnginePath -RootDir $RootDir -ProjectPath "harness/configs/adapter_presets.json" -Label "adapter presets"
    if (-not (Test-Path -LiteralPath $path)) {
        throw "missing adapter presets: $path"
    }

    return (Get-Content -Raw -Encoding UTF8 -LiteralPath $path | ConvertFrom-Json)
}

# Layers apply in order: catalog default, the language preset, then the framework
# entry of that preset. A later layer replaces kind, runtime, source layout, or
# tool, and replaces only the commands it names.
function Get-AdapterPreset {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [string]$LanguageName,
        [string]$FrameworkName
    )

    $catalog = Get-AdapterPresetCatalog -RootDir $RootDir
    $languageKey = Normalize-ProfileKey -Value $LanguageName
    $frameworkKey = Normalize-ProfileKey -Value $FrameworkName

    $layers = New-Object System.Collections.Generic.List[object]
    $layers.Add($catalog.default) | Out-Null
    $preset = @($catalog.presets | Where-Object { @($_.languages) -contains $languageKey }) | Select-Object -First 1
    if ($null -ne $preset) {
        $layers.Add($preset) | Out-Null
        $frameworks = Get-ProjectObjectProperty -Object $preset -Name "frameworks"
        if (-not [string]::IsNullOrWhiteSpace($frameworkKey)) {
            $framework = Get-ProjectObjectProperty -Object $frameworks -Name $frameworkKey
            if ($null -ne $framework) {
                $layers.Add($framework) | Out-Null
            }
        }
    }

    $kind = ""
    $runtimeValue = ""
    $sourceLayout = ""
    $tool = $null
    $commands = [ordered]@{}
    foreach ($layer in $layers) {
        foreach ($field in @("kind", "runtime", "source_layout")) {
            $value = Get-ProjectObjectProperty -Object $layer -Name $field
            if ($null -eq $value) {
                continue
            }
            switch ($field) {
                "kind" { $kind = [string]$value }
                "runtime" { $runtimeValue = [string]$value }
                "source_layout" { $sourceLayout = [string]$value }
            }
        }
        $layerTool = Get-ProjectObjectProperty -Object $layer -Name "tool"
        if ($null -ne $layerTool) {
            $tool = $layerTool
        }
        $layerCommands = Get-ProjectObjectProperty -Object $layer -Name "commands"
        if ($null -ne $layerCommands) {
            foreach ($property in $layerCommands.PSObject.Properties) {
                $commands[$property.Name] = [string]$property.Value
            }
        }
    }

    if ($null -ne $tool) {
        # A checked-in wrapper pins the build tool version, so use it when present.
        # The path is explicit: cmd with NoDefaultCurrentDirectoryInExePath=1
        # does not search the current directory for a bare "gradlew.bat".
        $toolCommand = [string]$tool.name
        if (Test-Path -LiteralPath (Join-Path $RootDir ([string]$tool.wrapper)) -PathType Leaf) {
            $toolCommand = if (Test-HarnessIsWindows) { [string]$tool.windows } else { [string]$tool.unix }
        }
        foreach ($key in @($commands.Keys)) {
            $commands[$key] = $commands[$key].Replace("{tool}", $toolCommand)
        }
    }

    $commandObject = [pscustomobject]@{}
    foreach ($entry in $commands.GetEnumerator()) {
        Set-ProfileProperty -Object $commandObject -Name $entry.Key -Value $entry.Value
    }

    return [pscustomobject]@{
        kind = $kind
        runtime = $runtimeValue
        commands = $commandObject
        owners = New-StandardOwners -Kind $kind -BuildCommand $commands.build -UnitCommand $commands.unit -IntegrationCommand $commands.integration -BenchmarkCommand $commands.benchmark_smoke -SourceLayout $sourceLayout
    }
}

# Ignore/attribute files usually already exist (framework generators create them).
# Append only the harness rules that are missing, under one marked section, instead
# of skipping the file and silently losing the harness runtime ignores.
function Merge-SeedRuleFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [string]$Content,
        [Parameter(Mandatory = $true)]
        [string]$SectionTitle
    )

    $relativePath = Get-RelativeProjectPath -RootDir $rootDir -AbsolutePath $Path
    if (-not (Test-Path -LiteralPath $Path)) {
        Write-Utf8File -Path $Path -Content $Content
        Write-Output "wrote seed: $relativePath"
        return
    }

    $existingText = [IO.File]::ReadAllText($Path)
    $existingRules = @{}
    foreach ($line in ($existingText -split "\r?\n")) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -gt 0) { $existingRules[$trimmed] = $true }
    }

    $missing = New-Object System.Collections.Generic.List[string]
    foreach ($line in ($Content -split "\r?\n")) {
        $trimmed = $line.Trim()
        if ($trimmed.Length -eq 0 -or $trimmed.StartsWith('#')) { continue }
        if (-not $existingRules.ContainsKey($trimmed)) { $missing.Add($trimmed) | Out-Null }
    }

    if ($missing.Count -eq 0) {
        Write-Output "kept existing (harness rules present): $relativePath"
        return
    }

    $separator = if ($existingText.Length -gt 0 -and -not $existingText.EndsWith("`n")) { "`n`n" } else { "`n" }
    $section = $separator + "# " + $SectionTitle + "`n" + ($missing -join "`n") + "`n"
    Write-Utf8File -Path $Path -Content ($existingText + $section)
    Write-Output "merged $($missing.Count) harness rule(s) into: $relativePath"
}

function Write-SeedFileIfMissing {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [string]$Content
    )

    if (Test-Path -LiteralPath $Path) {
        Write-Output "kept existing: $(Get-RelativeProjectPath -RootDir $rootDir -AbsolutePath $Path)"
        return
    }

    Write-Utf8File -Path $Path -Content $Content
    Write-Output "wrote seed: $(Get-RelativeProjectPath -RootDir $rootDir -AbsolutePath $Path)"
}

# Init only writes files. Live work needs a first commit, which stays a separate,
# approved step, so point to it while the repository has no commit yet.
function Get-InitNextStepLines {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $head = Invoke-HarnessProcess -Executable "git" -Arguments @("rev-parse", "--verify", "--quiet", "HEAD") -WorkingDirectory $RootDir -AllowFailure
    # A missing HEAD is the expected answer here, not a failure of the calling script.
    $global:LASTEXITCODE = 0
    if ($head.Success) {
        return @()
    }

    $enginePrefix = if ((Get-HarnessEngineRoot $RootDir) -eq [IO.Path]::GetFullPath($RootDir)) {
        ""
    } else {
        "harness/"
    }
    return @(
        "next step: no Git commit exists yet; create the first commit before live work",
        "- check: pwsh -NoProfile -File ${enginePrefix}scripts/bootstrap_initial_commit.ps1 -DryRun",
        "- commit: pwsh -NoProfile -File ${enginePrefix}scripts/bootstrap_initial_commit.ps1 -Commit -RequestApproval"
    )
}
