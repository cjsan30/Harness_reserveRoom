param(
    [string]$ProjectName = "",
    [string]$Requirements = "",
    [string]$RequirementsFile = "",
    [string]$Language = "",
    [string]$Runtime = "",
    [string]$Framework = "",
    [string]$Ide = "",
    [string]$ApplicationType = "",
    [switch]$Interactive,
    [switch]$ListPresets,
    [switch]$Force,
    [switch]$RunPreflight,
    # start_from_intake prints the next steps once, after its own work.
    [switch]$SkipNextSteps
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "harness_common.ps1")
. (Join-Path $PSScriptRoot "project_init.ps1")

$rootDir = Get-HarnessRoot -ScriptDirectory $PSScriptRoot
$projectRoot = Resolve-HarnessEnginePath -RootDir $rootDir -ProjectPath "harness/project" -Label "harness.project"
$projectConfigs = Join-Path $projectRoot "configs"
$projectPrompts = Join-Path $projectRoot "prompts"
$templatePath = Resolve-HarnessEnginePath -RootDir $rootDir -ProjectPath "harness/configs/project_profile.template.json" -Label "profile template"
$profilePath = Join-Path $projectConfigs "project_profile.json"
$resolvedProjectName = $ProjectName
if ([string]::IsNullOrWhiteSpace($resolvedProjectName)) {
    $resolvedProjectName = Split-Path -Leaf $rootDir
}

function Read-AdapterChoice {
    param(
        [string]$Prompt,
        [string]$DefaultValue
    )

    $suffix = ""
    if (-not [string]::IsNullOrWhiteSpace($DefaultValue)) {
        $suffix = " [$DefaultValue]"
    }

    $value = Read-Host ($Prompt + $suffix)
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $DefaultValue
    }

    return $value.Trim()
}

if ($ListPresets) {
    Write-Output "Supported adapter presets:"
    foreach ($preset in @((Get-AdapterPresetCatalog -RootDir $rootDir).presets)) {
        Write-Output "- $($preset.label): $($preset.summary)"
    }
    Write-Output ""
    Write-Output "Requirement inference examples:"
    Write-Output "- -RequirementsFile docs/product.md -Interactive"
    Write-Output "- -Requirements 'Build a Next.js dashboard with auth' -Force"
    exit 0
}

function Write-AdapterFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,
        [Parameter(Mandatory = $true)]
        [string]$Content
    )

    if ((Test-Path -LiteralPath $Path) -and -not $Force) {
        Write-Output "kept existing: $(Get-RelativeProjectPath -RootDir $rootDir -AbsolutePath $Path)"
        return
    }

    if ([IO.Path]::GetFullPath($Path).StartsWith([IO.Path]::GetFullPath($projectPrompts) + [IO.Path]::DirectorySeparatorChar, (Get-HarnessPathComparison))) {
        $Content = Convert-HarnessLayoutText $rootDir $Content
    }
    Write-Utf8File -Path $Path -Content $Content
    Write-Output "wrote: $(Get-RelativeProjectPath -RootDir $rootDir -AbsolutePath $Path)"
}

if (-not (Test-Path -LiteralPath $templatePath)) {
    throw "missing profile template: $templatePath"
}

Ensure-HarnessDirectory -Path $projectConfigs
Ensure-HarnessDirectory -Path $projectPrompts

$requirementsText = Get-RequirementsText -RootDir $rootDir -InlineRequirements $Requirements -FilePath $RequirementsFile
$inferredTarget = Get-InferredAdapterTarget -Text $requirementsText

if ([string]::IsNullOrWhiteSpace($Language) -and $inferredTarget.confidence -in @("high", "medium")) {
    $Language = $inferredTarget.language
    Write-Output "inferred language: $Language ($($inferredTarget.reason), confidence: $($inferredTarget.confidence))"
}

if ([string]::IsNullOrWhiteSpace($Framework) -and $inferredTarget.confidence -in @("high", "medium")) {
    $Framework = $inferredTarget.framework
    Write-Output "inferred framework: $Framework"
}

if ([string]::IsNullOrWhiteSpace($ApplicationType) -and $inferredTarget.confidence -in @("high", "medium")) {
    $ApplicationType = $inferredTarget.application_type
    Write-Output "inferred application type: $ApplicationType"
}

if ($Interactive) {
    Write-Output "Interactive adapter setup. Press Enter to accept a default."
    if (-not [string]::IsNullOrWhiteSpace($inferredTarget.reason)) {
        Write-Output "Current inference: language=$($inferredTarget.language), framework=$($inferredTarget.framework), type=$($inferredTarget.application_type), confidence=$($inferredTarget.confidence)"
    }
    $ApplicationType = Read-AdapterChoice -Prompt "Application type (frontend/backend/systems/generic)" -DefaultValue $ApplicationType
    $Language = Read-AdapterChoice -Prompt "Language or runtime (typescript/python/c11/java/dotnet/go/rust)" -DefaultValue $Language
    $Framework = Read-AdapterChoice -Prompt "Framework or build system (next/express/fastapi/cmake/maven/none)" -DefaultValue $Framework
    $Runtime = Read-AdapterChoice -Prompt "Runtime or toolchain" -DefaultValue $Runtime
    $Ide = Read-AdapterChoice -Prompt "IDE or editor" -DefaultValue $Ide
}

if ([string]::IsNullOrWhiteSpace($Language) -and -not [string]::IsNullOrWhiteSpace($requirementsText)) {
    throw "requirements were supplied, but the script could not infer a stack confidently. Rerun with -Interactive or provide -Language and -Framework."
}

if ([string]::IsNullOrWhiteSpace($Framework)) {
    $Framework = "none"
}

$profile = Get-Content -Raw -LiteralPath $templatePath | ConvertFrom-Json
$shouldApplyPreset = -not [string]::IsNullOrWhiteSpace($Language)
if ($shouldApplyPreset) {
    $preset = Get-AdapterPreset -RootDir $rootDir -LanguageName $Language -FrameworkName $Framework
    if (-not [string]::IsNullOrWhiteSpace($ApplicationType)) {
        $preset.owners = New-StandardOwners -Kind $ApplicationType `
            -BuildCommand (Get-ProjectObjectProperty -Object $preset.commands -Name "build") `
            -UnitCommand (Get-ProjectObjectProperty -Object $preset.commands -Name "unit") `
            -IntegrationCommand (Get-ProjectObjectProperty -Object $preset.commands -Name "integration") `
            -BenchmarkCommand (Get-ProjectObjectProperty -Object $preset.commands -Name "benchmark_smoke")
    }
    Set-ProfileProperty -Object $profile -Name "commands" -Value $preset.commands
    Set-ProfileProperty -Object $profile -Name "owners" -Value $preset.owners
    if (-not [string]::IsNullOrWhiteSpace($preset.runtime) -and [string]::IsNullOrWhiteSpace($Runtime)) {
        $profile.project.runtime = $preset.runtime
    }
}
if (-not [string]::IsNullOrWhiteSpace($resolvedProjectName)) {
    $profile.project.name = $resolvedProjectName
}
if (-not [string]::IsNullOrWhiteSpace($Language)) {
    $profile.project.language = $Language
}
if (-not [string]::IsNullOrWhiteSpace($Runtime)) {
    $profile.project.runtime = $Runtime
}
if (-not [string]::IsNullOrWhiteSpace($Framework)) {
    $profile.project.framework = $Framework
}
if (-not [string]::IsNullOrWhiteSpace($Ide)) {
    $profile.project.ide = $Ide
}
if (-not [string]::IsNullOrWhiteSpace($requirementsText)) {
    $profile.project.summary = Get-RequirementSummary -Text $requirementsText
    $profile.requirements.success_criteria = @(Convert-RequirementsToCriteria -Text $requirementsText)
}

$profile = Set-HarnessProfileLayout $rootDir $profile
Write-AdapterFile -Path $profilePath -Content ($profile | ConvertTo-Json -Depth 20)

Write-AdapterFile -Path (Join-Path $projectPrompts "manager_main.md") -Content @'
# Manager Main Prompt

## Role

- own cross-module planning and integration decisions
- keep project work aligned with `harness/project/configs/project_profile.json`
- reconcile subagent output before promotion
- choose the smallest validation command that proves the current change

## Startup

1. read `AGENT.md`
2. read the active project profile
3. read the relevant requirement docs listed in the profile
4. check `harness/reports/latest_report.md` when available

## Output

- current priority
- owner assignment or direct fix
- validation command
- remaining risk
'@

Write-AdapterFile -Path (Join-Path $projectPrompts "manager_main_seed.md") -Content @'
# Manager Main Seed Plan Format

Use this when manager-main needs to create executable subagent work.

Write seed plans under `harness/reports/seed_plans/`.

## Required Shape

```md
# Assignment Seed Plan

## Meta

- plan_id: <short-unique-id>
- summary: <one-line summary>
- dispatch_mode: serial

## Assignment

- owner: <owner from project profile>
- title: <short stable task title>
- work_area: <optional override>
- validation: <optional override>

### Task

<concrete task>

### Acceptance

- <observable pass condition>

### Notes

none
```
'@

Write-AdapterFile -Path (Join-Path $projectPrompts "manager_harness.md") -Content @'
# Manager Harness Prompt

## Role

- maintain harness scripts, configs, reports, and git workflow safety
- keep reusable core separate from `harness/project/`
- classify failures and route retry work to the correct owner

## Standard Checks

1. `pwsh -NoProfile -File harness/scripts/run_harness_preflight.ps1`
2. `pwsh -NoProfile -File harness/scripts/run_harness_cycle.ps1`
3. targeted git gate commands when preparing commits or promotions

## Output

- command results
- failure class
- responsible owner
- next action
'@

Write-AdapterFile -Path (Join-Path $projectRoot "README.md") -Content @'
# Project Adapter

This directory contains project-specific harness configuration and prompts.

## Files

- `configs/project_profile.json`
- `prompts/manager_main.md`
- `prompts/manager_main_seed.md`
- `prompts/manager_harness.md`

The reusable harness core should not require project-specific edits outside this directory unless the profile schema itself is insufficient.
'@

Ensure-HarnessDirectory -Path (Join-Path $rootDir "docs")

$requirementsDocBody = @"
# Requirements

## Product Goal

Define the target product behavior for ``$resolvedProjectName``.

## Success Criteria

- build command passes
- unit command passes
- integration command passes
- benchmark or smoke command passes
"@

if (-not [string]::IsNullOrWhiteSpace($requirementsText)) {
    $criteriaLines = (Convert-RequirementsToCriteria -Text $requirementsText | ForEach-Object { "- $_" }) -join [Environment]::NewLine
    $requirementsDocBody = @"
# Requirements

## Product Goal

$requirementsText

## Success Criteria

$criteriaLines
"@
}

$enginePrefix = if ((Get-HarnessEngineRoot $rootDir) -eq [IO.Path]::GetFullPath($rootDir)) { '' } else { 'harness/' }
Write-SeedFileIfMissing -RootDir $rootDir -Path (Join-Path $rootDir "AGENT.md") -Content @"
# $resolvedProjectName Agent Guide

## Project

- language: $($profile.project.language)
- runtime: $($profile.project.runtime)
- framework: $($profile.project.framework)
- summary: $($profile.project.summary)

## Harness

- profile: ${enginePrefix}project/configs/project_profile.json
- preflight: pwsh -NoProfile -File ${enginePrefix}scripts/run_harness_preflight.ps1
- full cycle: pwsh -NoProfile -File ${enginePrefix}scripts/run_harness_cycle.ps1

Keep project-specific harness changes under ${enginePrefix}project/.
"@

if (-not [string]::IsNullOrWhiteSpace($requirementsText) -and $Force) {
    Write-AdapterFile -Path (Resolve-ProjectPath -RootDir $rootDir -ProjectPath "docs/requirements.md" -Label "requirements doc") -Content $requirementsDocBody
} else {
    Write-SeedFileIfMissing -RootDir $rootDir -Path (Resolve-ProjectPath -RootDir $rootDir -ProjectPath "docs/requirements.md" -Label "requirements doc") -Content $requirementsDocBody
}

Write-SeedFileIfMissing -RootDir $rootDir -Path (Resolve-ProjectPath -RootDir $rootDir -ProjectPath "docs/requirements_raw_links.md" -Label "requirement sources doc") -Content @"
# Requirement Sources

Add source links, notes, tickets, or upstream references used to define the project requirements.
"@

Write-SeedFileIfMissing -RootDir $rootDir -Path (Resolve-ProjectPath -RootDir $rootDir -ProjectPath "docs/env_manifest.md" -Label "env manifest doc") -Content @"
# Environment Manifest

## Policy

- Do not commit real private tokens, passwords, API keys, or personal credentials.
- Record required environment variable names and safe local/mock setup here.

## Environment Variables

| name | purpose | required_later | ``.env.example`` value |
| --- | --- | --- | --- |
| none | not specified | no | none |

## Prepared Data

- none

## External Dependencies

- none

## Secrets And Access

- none
"@

$subagentPlanTemplate = Resolve-HarnessEnginePath -RootDir $rootDir -ProjectPath "harness/docs/subagent_plan.template.md" -Label "subagent plan template"
if (Test-Path -LiteralPath $subagentPlanTemplate) {
    $subagentPlanContent = Get-Content -Raw -LiteralPath $subagentPlanTemplate
} else {
    $subagentPlanContent = @"
# Subagent Plan

Define owner boundaries, read order, validation commands, and delivery order for this project.
"@
}
Write-SeedFileIfMissing -RootDir $rootDir -Path (Resolve-ProjectPath -RootDir $rootDir -ProjectPath "docs/subagent_plan.md" -Label "subagent plan doc") -Content $subagentPlanContent

$firstPromptsTemplate = Resolve-HarnessEnginePath -RootDir $rootDir -ProjectPath "harness/docs/subagent_first_prompts.template.md" -Label "subagent first prompts template"
if (Test-Path -LiteralPath $firstPromptsTemplate) {
    $firstPromptsContent = Get-Content -Raw -LiteralPath $firstPromptsTemplate
} else {
    $firstPromptsContent = @"
# Subagent First Prompts

Add the first prompt for each configured owner before dispatching live work.
"@
}
Write-SeedFileIfMissing -RootDir $rootDir -Path (Resolve-ProjectPath -RootDir $rootDir -ProjectPath "docs/subagent_first_prompts.md" -Label "subagent first prompts doc") -Content $firstPromptsContent

$gitIgnoreTemplate = Resolve-HarnessEnginePath -RootDir $rootDir -ProjectPath "harness/configs/gitignore.template" -Label "gitignore template"
if (Test-Path -LiteralPath $gitIgnoreTemplate) {
    $gitIgnoreContent = Get-Content -Raw -LiteralPath $gitIgnoreTemplate
} else {
    $gitIgnoreContent = @"
harness/reports/logs/
harness/reports/test_results/
harness/reports/retry_prompts/
harness/reports/seed_plans/
harness/reports/dispatch_packets/
harness/reports/agent_runs/
harness/reports/git_workflow/
harness/reports/latest_report.md
harness/reports/preflight_report.md
harness/state/locks/
harness/state/worktrees/
harness/state/git_workflow/
harness/assignments/*/.queue/
.githooks/
"@
}
Merge-SeedRuleFile -RootDir $rootDir -Path (Join-Path $rootDir ".gitignore") -Content (Convert-HarnessLayoutText $rootDir $gitIgnoreContent) -SectionTitle "Harness runtime output (added by init_project_adapter.ps1)"

$gitAttributesTemplate = Resolve-HarnessEnginePath -RootDir $rootDir -ProjectPath "harness/configs/gitattributes.template" -Label "gitattributes template"
if (Test-Path -LiteralPath $gitAttributesTemplate) {
    $gitAttributesContent = Get-Content -Raw -LiteralPath $gitAttributesTemplate
} else {
    $gitAttributesContent = @"
* text=auto
*.sh text eol=lf
harness/githooks/* text eol=lf
*.ps1 text
*.json text
*.md text
"@
}
Merge-SeedRuleFile -RootDir $rootDir -Path (Join-Path $rootDir ".gitattributes") -Content (Convert-HarnessLayoutText $rootDir $gitAttributesContent) -SectionTitle "Harness (added by init_project_adapter.ps1)"

$generateProfileDocs = Join-Path $PSScriptRoot "generate_profile_docs.ps1"
if (Test-Path -LiteralPath $generateProfileDocs) {
    $generateProfileResult = Invoke-HarnessPowerShellFile -FilePath $generateProfileDocs -AllowFailure
    if (-not $generateProfileResult.Success) {
        throw "failed to generate profile docs"
    }
}

if ($RunPreflight) {
    $installHooksScript = Join-Path $PSScriptRoot "install_git_hooks.ps1"
    if (Test-Path -LiteralPath $installHooksScript) {
        $installHooksResult = Invoke-HarnessPowerShellFile -FilePath $installHooksScript -AllowFailure
        if (-not $installHooksResult.Success) {
            throw "failed to install git hooks"
        }
    }

    $preflightResult = Invoke-HarnessPowerShellFile -FilePath (Join-Path $PSScriptRoot "run_harness_preflight.ps1") -AllowFailure
    if (-not [string]::IsNullOrWhiteSpace($preflightResult.Output)) {
        Write-Output $preflightResult.Output
    }
    if (-not $preflightResult.Success) {
        throw "preflight failed"
    }
}

if (-not $SkipNextSteps) {
    Get-InitNextStepLines -RootDir $rootDir | ForEach-Object { Write-Output $_ }
}
