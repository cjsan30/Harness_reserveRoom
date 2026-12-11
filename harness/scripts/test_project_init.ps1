param([string]$OutputDirectory = "")

# Project initialization regressions: intake template, intake review, the full
# intake start flow and every language preset of init_project_adapter.ps1.
# Isolated Git fixtures only; no AI provider, network, or installed hook is used.

$ErrorActionPreference = 'Stop'
# Tests never send real notifications: drop the operator's notification secrets (F-26).
foreach ($harnessNotifySecret in @('HARNESS_TELEGRAM_BOT_TOKEN', 'HARNESS_TELEGRAM_CHAT_ID', 'HARNESS_DISCORD_WEBHOOK_URL', 'HARNESS_NOTIFY_PROVIDER')) { [Environment]::SetEnvironmentVariable($harnessNotifySecret, $null, 'Process') }
. (Join-Path $PSScriptRoot 'harness_common.ps1')
$engineRoot = Split-Path -Parent $PSScriptRoot
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $engineRoot '.test-output' }
$testRoot = Join-Path ([IO.Path]::GetFullPath($OutputDirectory)) ([Guid]::NewGuid().ToString('N'))
Ensure-HarnessDirectory $testRoot
$results = New-Object 'System.Collections.Generic.List[object]'
function Assert-True($Condition, [string]$Message) { if (-not $Condition) { throw $Message } }
function Test-Case([string]$Name, [scriptblock]$Body) {
    try { & $Body; $results.Add(@{ name = $Name; passed = $true }); Write-Output "PASS $Name" }
    catch {
        $results.Add(@{ name = $Name; passed = $false; error = $_.Exception.Message })
        Write-Output "FAIL $Name : $($_.Exception.Message)"
    }
}
function New-InitFixture([string]$Name) {
    $root = Join-Path $testRoot $Name
    $engine = Join-Path $root 'harness'
    Ensure-HarnessDirectory $engine
    foreach ($directory in @('scripts', 'configs', 'docs', 'project', 'githooks')) {
        Copy-Item -LiteralPath (Join-Path $engineRoot $directory) -Destination (Join-Path $engine $directory) -Recurse
    }
    Ensure-HarnessDirectory (Join-Path $engine 'reports')
    foreach ($template in @(Get-ChildItem -LiteralPath (Join-Path $engineRoot 'reports') -Filter '*_template.md' -File)) {
        Copy-Item -LiteralPath $template.FullName -Destination (Join-Path $engine 'reports')
    }
    Invoke-HarnessProcess git @('init', '-q', '-b', 'main', $root) | Out-Null
    return $root
}
function Invoke-FixtureScript([string]$Root, [string]$Script, [object[]]$Arguments = @()) {
    return Invoke-HarnessPowerShellFile -FilePath (Join-Path $Root "harness/scripts/$Script") -Arguments $Arguments -AllowFailure
}
function Read-FixtureText([string]$Root, [string]$RelativePath) {
    return [IO.File]::ReadAllText((Join-Path $Root $RelativePath))
}
function Read-FixtureProfile([string]$Root) {
    return Get-Content -Raw -Encoding UTF8 -LiteralPath (Join-Path $Root 'harness/project/configs/project_profile.json') | ConvertFrom-Json
}
function New-FilledIntake([switch]$WithoutSeed) {
    $seed = @"
## Seed Assignment

- owner: backend_owner
- title: Add the health endpoint
- work_area: src
- validation: python -m pytest tests/unit

### Task

Add a health endpoint that reports the service version.

### Acceptance

- the endpoint returns the version

### Notes

none
"@
    if ($WithoutSeed) { $seed = '' }
    return @"
# Project Intake

## Project

- project_name: init-fixture
- summary: A fixture service for initialization tests.
- language: python
- runtime:
- framework: none
- ide:
- application_type: backend

## Start Policy

- clarification_mode: resolve_before_start

## Commands

- build_command:
- unit_command: python -m pytest -q tests/unit
- integration_command:
- benchmark_smoke_command:
- release_command:

## Requirements

Build an HTTP service that stores study room reservations in a local file.
Users list rooms, reserve a free time slot, and cancel their own reservation.

## Success Criteria

- build passes
- unit tests pass
- integration tests pass

## Constraints

- no known constraints

## Assumptions

- none

## Prepared Data

- none

## External Dependencies

- none

## Secrets And Access

- SERVICE_API_KEY

## Source Links

- https://example.invalid/spec

## Seed Plan

- plan_id: init-fixture-plan
- dispatch_mode: serial

$seed
"@
}

$previousRoot = $env:CODEX_HARNESS_ROOT
$previousWorkspace = $env:CODEX_GIT_WORKSPACE_ROOT
$env:CODEX_HARNESS_ROOT = $null
$env:CODEX_GIT_WORKSPACE_ROOT = $null
try {
    $blank = New-InitFixture 'blank intake'
    Test-Case 'the intake template is written and the operator is asked to fill it' {
        $r = Invoke-FixtureScript $blank 'start_from_intake.ps1' @('-CreateTemplate')
        Assert-True $r.Success $r.Output
        Assert-True ($r.Output -match 'wrote intake template' -and $r.Output -match 'fill the intake file') $r.Output
        $expected = [IO.File]::ReadAllText((Join-Path $engineRoot 'docs/project_intake.template.md'))
        Assert-True ((Read-FixtureText $blank 'docs/project_intake.md') -eq $expected) 'intake template content changed'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $blank 'harness/project/configs/project_profile.json'))) 'template creation initialized a profile'
    }
    Test-Case 'an unfilled intake is blocked and initializes nothing' {
        $review = Invoke-FixtureScript $blank 'review_project_intake.ps1'
        Assert-True ($review.ExitCode -eq 2) "review exit code: $($review.ExitCode) $($review.Output)"
        Assert-True ($review.Output -match 'intake review status: blocked') $review.Output
        Assert-True (Test-Path -LiteralPath (Join-Path $blank 'docs/project_intake_questions.md')) 'questions file missing'
        $start = Invoke-FixtureScript $blank 'start_from_intake.ps1' @('-Force')
        Assert-True (-not $start.Success) 'start accepted an unfilled intake'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $blank 'harness/project/configs/project_profile.json'))) 'unfilled intake initialized a profile'
    }

    $filled = New-InitFixture 'filled intake'
    Write-Utf8File (Join-Path $filled 'docs/project_intake.md') (New-FilledIntake)
    Test-Case 'review of a filled intake passes and reports the missing first commit' {
        $review = Invoke-FixtureScript $filled 'review_project_intake.ps1' @('-RequireSeedPlan')
        Assert-True $review.Success $review.Output
        Assert-True ($review.Output -match 'intake review status: pass') $review.Output
        Assert-True ($review.Output -match 'git baseline status: needed_before_live') $review.Output
    }
    Test-Case 'a filled intake initializes the profile, documents, env manifest and seed plan' {
        $r = Invoke-FixtureScript $filled 'start_from_intake.ps1' @('-Force')
        Assert-True $r.Success $r.Output
        Assert-True ($r.Output -match 'intake_start: complete') $r.Output
        $profile = Read-FixtureProfile $filled
        Assert-True ($profile.project.name -eq 'init-fixture' -and $profile.project.language -eq 'python') 'project identity not taken from intake'
        Assert-True ($profile.project.summary -eq 'A fixture service for initialization tests.') 'summary not taken from intake'
        Assert-True ($profile.commands.unit -eq 'python -m pytest -q tests/unit') 'intake command did not override the preset'
        Assert-True ($profile.commands.build -eq 'python -m compileall .') 'blank intake command did not keep the preset'
        Assert-True (@($profile.requirements.success_criteria).Count -eq 3) 'success criteria not taken from intake'
        $requirements = Read-FixtureText $filled 'docs/requirements.md'
        Assert-True ($requirements.Contains('# Summary') -and $requirements.Contains('study room reservations')) "requirements doc: $requirements"
        Assert-True ((Read-FixtureText $filled 'docs/requirements_raw_links.md').Contains('https://example.invalid/spec')) 'source links doc missing'
        Assert-True ((Read-FixtureText $filled '.env.example').Contains('SERVICE_API_KEY=')) 'env example missing the variable name'
        Assert-True (Test-Path -LiteralPath (Join-Path $filled 'docs/env_manifest.md')) 'env manifest missing'
        Assert-True ($r.Output -match 'generated profile docs: ') 'profile docs were not regenerated'
        $plan = Read-FixtureText $filled 'harness/reports/seed_plans/init-fixture-plan.md'
        Assert-True ($plan.Contains('- owner: backend_owner') -and $plan.Contains('- title: Add the health endpoint') -and $plan.Contains('- dispatch_mode: serial')) "seed plan: $plan"
        $hints = @([regex]::Matches($r.Output, 'next step: no Git commit exists yet')).Count
        Assert-True ($hints -eq 1 -and $r.Output.IndexOf('next step:') -gt $r.Output.IndexOf('intake_start: complete')) "first commit hint should appear once at the end: $($r.Output)"
    }

    $noSeed = New-InitFixture 'intake without seed'
    Write-Utf8File (Join-Path $noSeed 'docs/project_intake.md') (New-FilledIntake -WithoutSeed)
    Test-Case 'a required seed plan without a seed block stops the start' {
        $start = Invoke-FixtureScript $noSeed 'start_from_intake.ps1' @('-Force')
        Assert-True (-not $start.Success) 'start without a seed block passed while a seed plan was required'
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $noSeed 'harness/project/configs/project_profile.json'))) 'stopped start initialized a profile'
        $skip = Invoke-FixtureScript $noSeed 'start_from_intake.ps1' @('-Force', '-SkipSeedPlan')
        Assert-True $skip.Success $skip.Output
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $noSeed 'harness/reports/seed_plans/init-fixture-plan.md'))) 'seed plan written without a seed block'
    }

    $presets = New-InitFixture 'presets'
    $isWindowsHost = Test-HarnessIsWindows
    $presetCases = @(
        @{
            Language = 'c11'
            Framework = 'none'
            Runtime = 'native executable'
            Build = 'make'
            Unit = 'make unit'
            Release = 'make release'
        },
        @{
            Language = 'cpp'
            Framework = 'cmake'
            Runtime = 'native executable'
            Build = 'cmake --build build'
            Unit = 'ctest --test-dir build'
            Release = 'cmake --build build --config Release'
        },
        @{
            Language = 'typescript'
            Framework = 'next'
            Runtime = 'Node.js'
            Build = 'npm run build'
            Unit = 'npm test'
            Release = 'npm run build'
        },
        @{
            Language = 'javascript'
            Framework = 'express'
            Runtime = 'Node.js'
            Build = 'npm run build'
            Unit = 'npm test'
            Release = 'npm run build'
        },
        @{
            Language = 'python'
            Framework = 'none'
            Runtime = 'Python'
            Build = 'python -m compileall .'
            Unit = 'python -m pytest tests/unit'
            Release = 'python -m build'
        },
        @{
            Language = 'java'
            Framework = 'gradle'
            Runtime = 'JVM'
            Build = 'gradle build -x test'
            Unit = 'gradle test'
            Release = 'gradle assemble'
        },
        @{
            Language = 'kotlin'
            Framework = 'maven'
            Runtime = 'JVM'
            Build = 'mvn package -DskipTests'
            Unit = 'mvn test'
            Release = 'mvn package'
        },
        @{
            Language = 'csharp'
            Framework = 'none'
            Runtime = '.NET'
            Build = 'dotnet build'
            Unit = 'dotnet test'
            Release = 'dotnet publish -c Release'
        },
        @{
            Language = 'go'
            Framework = 'none'
            Runtime = 'Go'
            Build = 'go build ./...'
            Unit = 'go test ./...'
            Release = 'go build ./...'
        },
        @{
            Language = 'rust'
            Framework = 'none'
            Runtime = 'Rust'
            Build = 'cargo build'
            Unit = 'cargo test'
            Release = 'cargo build --release'
        }
    )
    Test-Case 'every language preset sets its runtime, commands and owners' {
        $ownerSets = @{}
        foreach ($case in $presetCases) {
            $r = Invoke-FixtureScript $presets 'init_project_adapter.ps1' @('-ProjectName', 'preset-fixture', '-Language', $case.Language, '-Framework', $case.Framework, '-Force')
            Assert-True $r.Success "$($case.Language): $($r.Output)"
            $profile = Read-FixtureProfile $presets
            $label = "$($case.Language)/$($case.Framework)"
            Assert-True ($profile.project.runtime -eq $case.Runtime) "$label runtime: $($profile.project.runtime)"
            Assert-True ($profile.commands.build -eq $case.Build -and $profile.commands.unit -eq $case.Unit -and $profile.commands.release -eq $case.Release) "$label commands: $($profile.commands | ConvertTo-Json -Compress)"
            $ownerNames = @($profile.owners.PSObject.Properties.Name)
            Assert-True ($ownerNames.Count -gt 0) "$label has no owners"
            $ownerSets[$label] = ($ownerNames -join ',')
        }
        Assert-True ($ownerSets['typescript/next'] -ne $ownerSets['javascript/express']) 'backend Node frameworks reuse the frontend owners'
    }
    Test-Case 'a checked-in Maven wrapper replaces the global command' {
        Write-Utf8File (Join-Path $presets 'mvnw') "#!/bin/sh`n"
        $r = Invoke-FixtureScript $presets 'init_project_adapter.ps1' @('-ProjectName', 'preset-fixture', '-Language', 'java', '-Framework', 'maven', '-Force')
        Assert-True $r.Success $r.Output
        $maven = $(if ($isWindowsHost) { '.\mvnw.cmd' } else { './mvnw' })
        Assert-True ((Read-FixtureProfile $presets).commands.build -eq "$maven package -DskipTests") 'maven wrapper not used'
    }
    Test-Case 'adapter init points to the first commit only while none exists' {
        $r = Invoke-FixtureScript $presets 'init_project_adapter.ps1' @('-ProjectName', 'preset-fixture', '-Language', 'go', '-Force')
        Assert-True ($r.Success -and $r.Output.Contains('next step: no Git commit exists yet') -and $r.Output.Contains('harness/scripts/bootstrap_initial_commit.ps1 -DryRun')) $r.Output
        $committed = New-InitFixture 'committed'
        Invoke-HarnessProcess git @('-C', $committed, '-c', 'user.name=fixture', '-c', 'user.email=fixture@example.invalid', 'commit', '-q', '--allow-empty', '-m', 'baseline') | Out-Null
        $r = Invoke-FixtureScript $committed 'init_project_adapter.ps1' @('-ProjectName', 'committed-fixture', '-Language', 'go', '-Force')
        Assert-True ($r.Success -and -not $r.Output.Contains('next step:')) $r.Output
    }
    Test-Case 'harness init runs the intake review and the intake start' {
        $cli = New-InitFixture 'cli intake'
        Write-Utf8File (Join-Path $cli 'docs/project_intake.md') (New-FilledIntake)
        $review = Invoke-FixtureScript $cli 'harness.ps1' @('init', '-Root', $cli, '-IntakeFile', 'docs/project_intake.md', '-ReviewOnly')
        Assert-True ($review.Success -and $review.Output.Contains('intake review status: pass')) $review.Output
        Assert-True (-not (Test-Path -LiteralPath (Join-Path $cli 'harness/project/configs/project_profile.json'))) 'review initialized a profile'
        $start = Invoke-FixtureScript $cli 'harness.ps1' @('init', '-Root', $cli, '-IntakeFile', 'docs/project_intake.md', '-Force')
        Assert-True ($start.Success -and $start.Output.Contains('intake_start: complete')) $start.Output
        Assert-True ((Read-FixtureProfile $cli).project.name -eq 'init-fixture') 'CLI intake start did not initialize the profile'
        Assert-True ((Read-FixtureText $cli 'harness/reports/seed_plans/init-fixture-plan.md').Contains('seed plan generated from docs/project_intake.md')) 'seed plan records a changed intake path'
    }
    Test-Case 'the preset list names every supported language' {
        $r = Invoke-FixtureScript $presets 'init_project_adapter.ps1' @('-ListPresets')
        Assert-True $r.Success $r.Output
        foreach ($name in @('C/C++', 'Node/JavaScript/TypeScript', 'Python', 'Java/Kotlin', '.NET/C#', 'Go', 'Rust')) {
            Assert-True ($r.Output.Contains("- ${name}:")) "preset list misses $name"
        }
    }
} finally {
    $env:CODEX_HARNESS_ROOT = $previousRoot
    $env:CODEX_GIT_WORKSPACE_ROOT = $previousWorkspace
}

Write-Utf8File (Join-Path $testRoot 'results.json') ($results.ToArray() | ConvertTo-Json -Depth 5)
$failed = @($results | Where-Object { -not $_.passed }).Count
Write-Output "Init results: $($results.Count - $failed)/$($results.Count) passed; artifacts: $testRoot"
if ($failed -gt 0) { exit 1 }
exit 0
