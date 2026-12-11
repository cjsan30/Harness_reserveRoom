# Loaded by dispatch_seed_plan.ps1. Seed plan location and parsing: assignment blocks and their sections.
# Functions that need run settings take -Run, the context built by New-SeedRunContext (seed_run.ps1).
function Resolve-SeedPlanPath {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [string]$RequestedPlanFile
    )

    if (-not [string]::IsNullOrWhiteSpace($RequestedPlanFile)) {
        return Resolve-ProjectPath -RootDir $Run.RootDir -ProjectPath $RequestedPlanFile -Label "seed.plan_file"
    }

    $latestPlan = Get-ChildItem -LiteralPath $Run.SeedPlansDir -File -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -ne ".gitkeep" } |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 1
    if ($null -eq $latestPlan) {
        return ""
    }

    return $latestPlan.FullName
}

function Get-MarkdownSectionText {
    param(
        [Parameter(Mandatory = $true)]
        $Lines,
        [Parameter(Mandatory = $true)]
        [string]$SectionName
    )

    $normalizedLines = @($Lines | ForEach-Object { [string]$_ })

    $sectionHeader = "### $SectionName"
    $startIndex = -1
    for ($i = 0; $i -lt $normalizedLines.Count; $i++) {
        if ($normalizedLines[$i].Trim() -eq $sectionHeader) {
            $startIndex = $i + 1
            break
        }
    }

    if ($startIndex -lt 0 -or $startIndex -ge $normalizedLines.Count) {
        return ""
    }

    $endIndex = $normalizedLines.Count
    for ($i = $startIndex; $i -lt $normalizedLines.Count; $i++) {
        $trimmed = $normalizedLines[$i].Trim()
        if ($trimmed.StartsWith("### ") -or $trimmed.StartsWith("## ")) {
            $endIndex = $i
            break
        }
    }

    if ($endIndex -le $startIndex) {
        return ""
    }

    return (@($normalizedLines[$startIndex..($endIndex - 1)]) -join [Environment]::NewLine).Trim()
}

function Get-SeedAssignmentBlocks {
    param(
        [Parameter(Mandatory = $true)]
        $Content
    )

    $normalizedContent = @($Content | ForEach-Object { [string]$_ })

    $blocks = @()
    $currentLines = @()
    $insideAssignment = $false
    $blockIndex = 0

    foreach ($line in $normalizedContent) {
        $trimmed = $line.Trim()
        if ($trimmed -eq "## Assignment") {
            if ($insideAssignment) {
                $blockIndex += 1
                $blocks += [pscustomobject]@{
                    Index = $blockIndex
                    Lines = @($currentLines)
                }
                $currentLines = @()
            }
            $insideAssignment = $true
            continue
        }

        if (-not $insideAssignment) {
            continue
        }

        if ($trimmed.StartsWith("## ") -and $trimmed -ne "## Assignment") {
            $blockIndex += 1
            $blocks += [pscustomobject]@{
                Index = $blockIndex
                Lines = @($currentLines)
            }
            $currentLines = @()
            $insideAssignment = $false
            continue
        }

        $currentLines += $line
    }

    if ($insideAssignment) {
        $blockIndex += 1
        $blocks += [pscustomobject]@{
            Index = $blockIndex
            Lines = @($currentLines)
        }
    }

    return $blocks
}

function Get-SeedAssignmentDefinition {
    param(
        [Parameter(Mandatory = $true)]
        $Block
    )

    $lines = @($Block.Lines)
    $taskText = Get-MarkdownSectionText -Lines $lines -SectionName "Task"
    $acceptanceText = Get-MarkdownSectionText -Lines $lines -SectionName "Acceptance"
    $notesText = Get-MarkdownSectionText -Lines $lines -SectionName "Notes"

    return [pscustomobject]@{
        Index = [int]$Block.Index
        Owner = Get-MarkdownValue -Content $lines -Key "owner"
        Title = Get-MarkdownValue -Content $lines -Key "title"
        Validation = Get-MarkdownValue -Content $lines -Key "validation"
        WorkArea = Get-MarkdownValue -Content $lines -Key "work_area"
        Task = $taskText
        Acceptance = $acceptanceText
        Notes = $notesText
    }
}

# Reads the plan to dispatch: its id, serial dispatch mode, summary and assignment blocks.
# Returns $null when no plan exists.
function Read-SeedPlan {
    param(
        [Parameter(Mandatory = $true)]
        $Run,
        [string]$PlanFile
    )

    $planPath = Resolve-SeedPlanPath -Run $Run -RequestedPlanFile $PlanFile
    if ([string]::IsNullOrWhiteSpace($planPath)) {
        return $null
    }

    $planContent = Get-Content -LiteralPath $planPath
    $planId = Get-MarkdownValue -Content $planContent -Key "plan_id"
    if ([string]::IsNullOrWhiteSpace($planId)) {
        $planId = [System.IO.Path]::GetFileNameWithoutExtension($planPath)
    }
    $planId = Get-GitSafeBranchToken -Value $planId
    $dispatchMode = Get-MarkdownValue -Content $planContent -Key "dispatch_mode"
    if ([string]::IsNullOrWhiteSpace($dispatchMode)) {
        $dispatchMode = "serial"
    }
    if ($dispatchMode -ne "serial") {
        throw "unsupported dispatch_mode '$dispatchMode'; only 'serial' is currently supported"
    }
    $assignmentBlocks = Get-SeedAssignmentBlocks -Content $planContent
    if ($assignmentBlocks.Count -eq 0) {
        throw "seed plan does not contain any '## Assignment' blocks: $planPath"
    }

    return [pscustomobject]@{
        Path = $planPath
        RelativePath = Get-RelativeProjectPath -RootDir $Run.RootDir -AbsolutePath $planPath
        Id = $planId
        DispatchMode = $dispatchMode
        Summary = Get-MarkdownValue -Content $planContent -Key "summary"
        Blocks = $assignmentBlocks
        SummaryFile = Join-Path $Run.SeedPlansDir ($planId + "__dispatch_summary.md")
    }
}
