# Loaded by dispatch_seed_plan.ps1 (dispatch_retry_prompt.ps1 uses Format-AssignmentPacketHandoff). Seed assignment lookup in the queue and dispatch log entries.
# Functions that need run settings take -Run, the context built by New-SeedRunContext (seed_run.ps1).
function Get-ExistingSeedAssignmentState {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        [string]$PlanId,
        [Parameter(Mandatory = $true)]
        [string]$TaskKey
    )

    if (-not (Test-Path -LiteralPath $Run.AssignmentsRoot)) {
        return [pscustomobject]@{
            Pending = $null
            Passed = $null
            Failed = $null
        }
    }

    $pending = $null
    $passed = $null
    $failed = $null
    $matches = Get-ChildItem -LiteralPath $Run.AssignmentsRoot -Recurse -Filter '*.md' -File -ErrorAction SilentlyContinue |
        Sort-Object LastWriteTime -Descending
    foreach ($file in $matches) {
        $content = Get-Content -LiteralPath $file.FullName
        if ((Get-MarkdownValue -Content $content -Key "source_plan_id") -ne $PlanId) {
            continue
        }
        if ((Get-MarkdownValue -Content $content -Key "seed_task_key") -ne $TaskKey) {
            continue
        }

        if ((Split-Path -Leaf $file.DirectoryName) -ne "done") {
            if ($null -eq $pending) {
                $pending = $file
            }
            continue
        }

        $result = Get-MarkdownValue -Content $content -Key "result"
        if ($result -eq "pass" -and $null -eq $passed) {
            $evidenceOwner = Split-Path -Leaf (Split-Path -Parent $file.DirectoryName)
            $evidenceId = $file.BaseName -replace '__pass$', ''
            Assert-AssignmentCompletionEvidence $Run.RootDir $evidenceOwner $evidenceId ([IO.File]::ReadAllText($file.FullName)) | Out-Null
            $passed = $file
        } elseif ($result -eq "fail" -and $null -eq $failed) {
            $failed = $file
        }
    }

    return [pscustomobject]@{
        Pending = $pending
        Passed = $passed
        Failed = $failed
    }
}

function Append-DispatchLogEntries {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        [AllowNull()]
        $Entry
    )

    $entryText = [string]$Entry
    if ([string]::IsNullOrWhiteSpace($entryText)) {
        return
    }

    Append-Utf8File -Path $Run.SeedDispatchLog -Content $entryText
    Append-Utf8File -Path $Run.DispatchLog -Content $entryText
}

function Get-AssignmentLifecycleRecord {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        [string]$Owner,
        [Parameter(Mandatory = $true)]
        [string]$AssignmentId
    )

    $ownerDirs = Get-AssignmentDirectories -RootDir $Run.RootDir -Owner $Owner
    $doneFile = Get-ChildItem -LiteralPath $ownerDirs.Done -File -ErrorAction SilentlyContinue |
        Where-Object { $_.BaseName -like ($AssignmentId + "__*") } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1

    if ($null -ne $doneFile) {
        $doneContent = Get-Content -Encoding UTF8 -LiteralPath $doneFile.FullName
        if ((Get-MarkdownValue $doneContent 'result') -eq 'pass') {
            Assert-AssignmentCompletionEvidence $Run.RootDir $Owner $AssignmentId ([IO.File]::ReadAllText($doneFile.FullName)) | Out-Null
        }
        return [pscustomobject]@{
            State = "done"
            Result = Get-MarkdownValue -Content $doneContent -Key "result"
            File = $doneFile.FullName
            Content = $doneContent
        }
    }

    $inProgressFile = Get-ChildItem -LiteralPath $ownerDirs.InProgress -File -ErrorAction SilentlyContinue |
        Where-Object { $_.BaseName -eq $AssignmentId } |
        Select-Object -First 1
    if ($null -ne $inProgressFile) {
        return [pscustomobject]@{
            State = "in_progress"
            Result = "pending"
            File = $inProgressFile.FullName
            Content = Get-Content -LiteralPath $inProgressFile.FullName
        }
    }

    $inboxFile = Get-ChildItem -LiteralPath $ownerDirs.Inbox -File -ErrorAction SilentlyContinue |
        Where-Object { $_.BaseName -eq $AssignmentId } |
        Select-Object -First 1
    if ($null -ne $inboxFile) {
        return [pscustomobject]@{
            State = "inbox"
            Result = "pending"
            File = $inboxFile.FullName
            Content = Get-Content -LiteralPath $inboxFile.FullName
        }
    }

    return [pscustomobject]@{
        State = "missing"
        Result = "unknown"
        File = ""
        Content = @()
    }
}

# Identity and paths of an assignment that an earlier run already created for this plan block.
function Get-PendingSeedAssignmentTarget {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Definition,
        [Parameter(Mandatory = $true)]
        $PendingFile
    )

    $existingContent = Get-Content -LiteralPath $PendingFile.FullName
    $assignmentId = Get-MarkdownValue -Content $existingContent -Key "assignment_id"
    if ([string]::IsNullOrWhiteSpace($assignmentId)) {
        $assignmentId = $PendingFile.BaseName
    }
    $featureBranch = Get-MarkdownValue -Content $existingContent -Key "feature_branch"
    if ([string]::IsNullOrWhiteSpace($featureBranch)) {
        $featureBranch = Get-GitExpectedAssignmentBranch -RootDir $Run.RootDir -Owner $Definition.Owner -AssignmentId $assignmentId
    }
    $packetFile = $null
    $candidatePacket = Join-Path $Run.DispatchPackets ($assignmentId + ".md")
    if (Test-Path -LiteralPath $candidatePacket) {
        $packetFile = $candidatePacket
    }

    return [pscustomobject]@{
        AssignmentId = $assignmentId
        AssignmentFile = $PendingFile.FullName
        PacketFile = $packetFile
        FeatureBranch = $featureBranch
    }
}

# Identity and paths for a new assignment: <plan id>__<index>__<title token> in the owner's inbox.
function Get-NewSeedAssignmentTarget {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Plan,
        [Parameter(Mandatory = $true)]
        $Definition
    )

    $ownerDirs = Get-AssignmentDirectories -RootDir $Run.RootDir -Owner $Definition.Owner
    $titleToken = Get-GitSafeBranchToken -Value $Definition.Title
    $assignmentId = ("{0}__{1:d2}__{2}" -f $Plan.Id, $Definition.Index, $titleToken)
    return [pscustomobject]@{
        AssignmentId = $assignmentId
        AssignmentFile = Join-Path $ownerDirs.Inbox ($assignmentId + ".md")
        PacketFile = Join-Path $Run.DispatchPackets ($assignmentId + ".md")
        FeatureBranch = Get-GitExpectedAssignmentBranch -RootDir $Run.RootDir -Owner $Definition.Owner -AssignmentId $assignmentId
    }
}

# Packet sections every dispatcher shares: the Git rules, the worker instruction and the live invocation command.
function Format-AssignmentPacketHandoff {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        [string]$Owner,
        [Parameter(Mandatory = $true)]
        [string]$AssignmentId,
        [string]$WorkArea,
        [string]$Validation,
        [Parameter(Mandatory = $true)]
        [string]$FeatureBranch,
        # Dispatcher-specific notes appended to the Git Context section.
        [string[]]$ExtraGitContextLines = @()
    )

    $invokeCommand = (Convert-HarnessLayoutText $RootDir "pwsh -NoProfile -File harness/scripts/invoke_assignment_codex.ps1 -Agent $Owner -AssignmentId $AssignmentId")
    $gitContextLines = @(
        "- feature_branch: $FeatureBranch"
        "- rule: live execution must happen on the assignment feature branch, not on main, dev, or test branches"
        "- worktree_mode: each live assignment runs in its own isolated git worktree under harness/state/worktrees"
    ) + @($ExtraGitContextLines)

    return @"
## Git Context

$($gitContextLines -join [Environment]::NewLine)

## Send This To The Subagent

Read the listed docs first. Then claim assignment $AssignmentId, work only in $WorkArea unless interface updates are required, validate with $Validation, and complete assignment $AssignmentId with the correct result.

## Live Codex Invocation

- command: $invokeCommand
- note: run this from the repository root to hand the assignment to a live Codex worker; the runner will create or reuse an isolated worktree for $FeatureBranch
"@
}

# Writes the assignment file, its dispatch packet and the dispatch log entry.
function New-SeedAssignment {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [Parameter(Mandatory = $true)]
        $Plan,
        [Parameter(Mandatory = $true)]
        $Settings,
        [Parameter(Mandatory = $true)]
        $Target
    )

    $definition = $Settings.Definition
    $handoffContext = $Settings.HandoffContext
    $workArea = $Settings.WorkArea
    $validation = $Settings.Validation
    $assignmentId = $Target.AssignmentId
    $assignmentFile = $Target.AssignmentFile
    $packetFile = $Target.PacketFile
    $featureBranch = $Target.FeatureBranch
    $taskText = $definition.Task.Trim()
    $acceptanceText = $definition.Acceptance.Trim()
    if ([string]::IsNullOrWhiteSpace($acceptanceText)) {
        $acceptanceText = "- none"
    }
    $notesText = $definition.Notes.Trim()
    if ([string]::IsNullOrWhiteSpace($notesText)) {
        $notesText = "none"
    }
    $readFirstList = (($handoffContext.Read | ForEach-Object { "- $_" }) -join [Environment]::NewLine)
    $packetHandoff = Format-AssignmentPacketHandoff -RootDir $Run.RootDir -Owner $definition.Owner -AssignmentId $assignmentId -WorkArea $workArea -Validation $validation -FeatureBranch $featureBranch `
        -ExtraGitContextLines @("- serial_dispatch_note: seed handoff currently dispatches one assignment at a time even though worker execution is isolated")
    $relativeAssignmentFile = Get-RelativeProjectPath -RootDir $Run.RootDir -AbsolutePath $assignmentFile
    $relativePacketFile = Get-RelativeProjectPath -RootDir $Run.RootDir -AbsolutePath $packetFile

    $relativePlanPath = $Plan.RelativePath
    $planId = $Plan.Id
    $taskKey = $Settings.TaskKey
    $dispatchMode = $Plan.DispatchMode

    $assignmentBody = @"
# Assignment

## Meta

- assignment_id: $assignmentId
- source_plan: $relativePlanPath
- source_plan_id: $planId
- seed_task_key: $taskKey
- seed_index: $($definition.Index)
- owner: $($definition.Owner)
- status: inbox
- feature_branch: $featureBranch
- validation: $validation
- result: pending
- retry_attempt: 0

## Scope

- title: $($definition.Title)
- work_area: $workArea
- dispatch_mode: $dispatchMode

## Task

$taskText

## Acceptance

$acceptanceText

## Notes

$notesText

## Handoff Packet

- read: $($handoffContext.Read -join ", ")
"@
    Write-Utf8File -Path $assignmentFile -Content $assignmentBody
    if (-not (Test-Path -LiteralPath $assignmentFile)) {
        throw "failed to create seed assignment file: $assignmentFile"
    }
    Write-Output "created seed assignment: $assignmentFile"

    $packetBody = @"
# Dispatch Packet

## Target

- owner: $($definition.Owner)
- assignment_id: $assignmentId
- title: $($definition.Title)
- work_area: $workArea
- feature_branch: $featureBranch
- assignment_file: $relativeAssignmentFile
- source_plan: $relativePlanPath

## Read First

$readFirstList

## Task

$taskText

## Acceptance

$acceptanceText

## Validation

- validation: $validation

$packetHandoff
"@
    Write-Utf8File -Path $packetFile -Content $packetBody
    if (-not (Test-Path -LiteralPath $packetFile)) {
        throw "failed to create seed dispatch packet: $packetFile"
    }
    Write-Output "created seed packet: $packetFile"

    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $entry = @"
- time: $timestamp
  - source: seed_plan
  - plan: $relativePlanPath
  - plan_id: $planId
  - owner: $($definition.Owner)
  - title: $($definition.Title)
  - action: created
  - assignment_id: $assignmentId
  - assignment: $relativeAssignmentFile
  - packet: $relativePacketFile
"@
    Append-DispatchLogEntries -Run $Run -Entry $entry
}
