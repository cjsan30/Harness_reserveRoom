$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot 'secret_redaction.ps1')
. (Join-Path $PSScriptRoot 'assignment_state.ps1')
. (Join-Path $PSScriptRoot 'harness_layout.ps1')
. (Join-Path $PSScriptRoot 'provider_codex.ps1')
. (Join-Path $PSScriptRoot 'provider_claude.ps1')
. (Join-Path $PSScriptRoot 'validation_command.ps1')
. (Join-Path $PSScriptRoot 'provider_contract.ps1')
. (Join-Path $PSScriptRoot 'execution_usage.ps1')
. (Join-Path $PSScriptRoot 'assignment_evidence.ps1')
. (Join-Path $PSScriptRoot 'failure_policy.ps1')
. (Join-Path $PSScriptRoot 'environment_repair.ps1')
. (Join-Path $PSScriptRoot 'notification_channels.ps1')
$script:HarnessProjectProfileCache = @{}
$script:HarnessUtf8NoBom = New-Object System.Text.UTF8Encoding($false)
$script:HarnessScratchDirectory = $null
$script:HarnessPowerShellExecutable = ""
# Split by responsibility (R2). Load order: leases, files, processes, profile, queue.
. (Join-Path $PSScriptRoot 'harness_lease.ps1')
. (Join-Path $PSScriptRoot 'harness_files.ps1')
. (Join-Path $PSScriptRoot 'harness_process.ps1')
. (Join-Path $PSScriptRoot 'harness_profile.ps1')
. (Join-Path $PSScriptRoot 'assignment_queue.ps1')
