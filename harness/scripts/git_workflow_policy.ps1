# Loaded by git_workflow_common.ps1. Branch policy source (target profile or engine self workflow), gate commands, resolved paths and branch roles.
$script:HarnessSelfWorkflowRelativePath = ".harness/self_workflow.json"

# The engine repository itself has no target profile. Its own Git policy lives in
# .harness/self_workflow.json and applies only when there is no project profile and
# the engine sits at the repository root. A ported copy (harness/ nested) never uses it.
function Get-HarnessSelfWorkflow {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    if ($null -ne (Get-ProjectProfilePath -RootDir $RootDir)) {
        return $null
    }

    $root = [System.IO.Path]::GetFullPath($RootDir)
    if (-not [string]::Equals((Get-HarnessEngineRoot $root), $root, (Get-HarnessPathComparison))) {
        return $null
    }

    $path = Join-Path $root $script:HarnessSelfWorkflowRelativePath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $null
    }

    try {
        return (Get-Content -Raw -Encoding UTF8 -LiteralPath $path | ConvertFrom-Json)
    } catch {
        throw "invalid engine self workflow file: $path"
    }
}

# Profile when present, otherwise the engine self workflow, otherwise $null.
function Get-GitWorkflowPolicySource {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $profile = Get-ProjectProfile -RootDir $RootDir
    if ($null -ne $profile) {
        return $profile
    }

    return Get-HarnessSelfWorkflow -RootDir $RootDir
}

function Get-GitWorkflowOwnerNames {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $owners = Get-ProjectObjectProperty -Object (Get-GitWorkflowPolicySource -RootDir $RootDir) -Name "owners"
    if ($null -eq $owners) {
        return @()
    }

    return @($owners.PSObject.Properties.Name)
}

# Gate commands come only from configuration. There is no make/pwsh fallback:
# a missing command fails closed with the key that must be configured.
function Get-GitGateCommand {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [ValidateSet("bootstrap", "feature", "integration", "final")]
        [string]$Stage,
        [string]$Owner = ""
    )

    $source = Get-GitWorkflowPolicySource -RootDir $RootDir
    if ($Stage -eq "feature") {
        $ownerConfig = Get-ProjectObjectProperty -Object (Get-ProjectObjectProperty -Object $source -Name "owners") -Name $Owner
        $value = Get-ProjectObjectProperty -Object $ownerConfig -Name "validation"
        $key = "owners.$Owner.validation"
    } else {
        $commandName = if ($Stage -eq "integration") { "integration" } else { "full_cycle" }
        $value = Get-ProjectObjectProperty -Object (Get-ProjectObjectProperty -Object $source -Name "commands") -Name $commandName
        $key = "commands.$commandName"
    }

    if ([string]::IsNullOrWhiteSpace($value)) {
        throw "no command is configured for git gate stage '$Stage'; set $key in the project profile or $($script:HarnessSelfWorkflowRelativePath)"
    }

    if ($Stage -ne "feature" -and $Stage -ne "integration") {
        return (Convert-HarnessLayoutText $RootDir ([string]$value))
    }

    return [string]$value
}

function Get-GitWorkflowConfig {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    $config = Get-ProjectObjectProperty -Object (Get-GitWorkflowPolicySource -RootDir $RootDir) -Name "git_workflow"

    $hooksPath = Get-ProjectObjectProperty -Object $config -Name "hooks_path"
    if ([string]::IsNullOrWhiteSpace($hooksPath)) {
        $hooksPath = ".githooks"
    }

    $stateFile = Get-ProjectObjectProperty -Object $config -Name "state_file"
    if ([string]::IsNullOrWhiteSpace($stateFile)) {
        $stateFile = "harness/state/git_workflow/state.json"
    }

    $reportsDir = Get-ProjectObjectProperty -Object $config -Name "reports_dir"
    if ([string]::IsNullOrWhiteSpace($reportsDir)) {
        $reportsDir = "harness/reports/git_workflow"
    }

    $bootstrapBranch = Get-ProjectObjectProperty -Object $config -Name "bootstrap_branch"
    if ([string]::IsNullOrWhiteSpace($bootstrapBranch)) {
        $bootstrapBranch = "main"
    }

    $mainBranch = Get-ProjectObjectProperty -Object $config -Name "main_branch"
    if ([string]::IsNullOrWhiteSpace($mainBranch)) {
        $mainBranch = "main"
    }

    $devBranch = Get-ProjectObjectProperty -Object $config -Name "dev_branch"
    if ([string]::IsNullOrWhiteSpace($devBranch)) {
        $devBranch = "dev"
    }

    # Feature branches are <owner>/<task> by default; an empty prefix is valid.
    $featurePrefix = Get-ProjectObjectProperty -Object $config -Name "feature_branch_prefix"
    if ([string]::IsNullOrWhiteSpace($featurePrefix)) {
        $featurePrefix = ""
    }

    $testPrefix = Get-ProjectObjectProperty -Object $config -Name "test_branch_prefix"
    if ([string]::IsNullOrWhiteSpace($testPrefix)) {
        $testPrefix = "test/"
    }

    return [pscustomobject]@{
        HooksPath = [string]$hooksPath
        StateFile = [string]$stateFile
        ReportsDir = [string]$reportsDir
        BootstrapBranch = [string]$bootstrapBranch
        MainBranch = [string]$mainBranch
        DevBranch = [string]$devBranch
        FeatureBranchPrefix = [string]$featurePrefix
        TestBranchPrefix = [string]$testPrefix
    }
}

function Get-GitWorkflowResolvedPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [ValidateSet("hooks_path", "state_file", "reports_dir")]
        [string]$Name
    )

    $config = Get-GitWorkflowConfig -RootDir $RootDir
    switch ($Name) {
        "hooks_path" {
            return Resolve-ProjectPath -RootDir $RootDir -ProjectPath $config.HooksPath -Label "git_workflow.hooks_path"
        }
        "state_file" {
            return Resolve-HarnessEnginePath -RootDir $RootDir -ProjectPath $config.StateFile -Label "git_workflow.state_file"
        }
        "reports_dir" {
            return Resolve-HarnessEnginePath -RootDir $RootDir -ProjectPath $config.ReportsDir -Label "git_workflow.reports_dir"
        }
    }
}

function Get-GitBranchDescriptor {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [string]$BranchName = ""
    )

    $ownerNames = @(Get-GitWorkflowOwnerNames -RootDir $RootDir)
    $config = Get-GitWorkflowConfig -RootDir $RootDir
    if ([string]::IsNullOrWhiteSpace($BranchName)) {
        $BranchName = Get-GitCurrentBranch -RootDir $RootDir
    }

    $kind = "unknown"
    $owner = ""
    $isProtected = $false

    if ($BranchName -eq $config.MainBranch) {
        $kind = "main"
        $isProtected = $true
    } elseif ($BranchName -eq $config.DevBranch) {
        $kind = "dev"
        $isProtected = $true
    } elseif ($BranchName.StartsWith($config.TestBranchPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $kind = "test"
        $isProtected = $true
    } elseif ($BranchName.StartsWith($config.FeatureBranchPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $remainder = $BranchName.Substring($config.FeatureBranchPrefix.Length)
        $segments = @($remainder -split "/" | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
        if ($segments.Count -ge 2 -and $ownerNames -contains $segments[0]) {
            $kind = "feature"
            $owner = $segments[0]
        }
    }

    return [pscustomobject]@{
        Name = $BranchName
        Kind = $kind
        Owner = $owner
        IsProtected = $isProtected
        SupportsBootstrap = ($BranchName -eq $config.BootstrapBranch)
    }
}
