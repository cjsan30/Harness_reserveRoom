# Loaded by git_workflow_common.ps1. Audit that protected branch commits carry matching validation and promotion records.
function Get-GitBranchAuditIssues {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir,
        [Parameter(Mandatory = $true)]
        $State,
        [Parameter(Mandatory = $true)]
        [string]$BranchName,
        [string]$Commit = ""
    )

    $issues = New-Object System.Collections.Generic.List[string]
    $config = Get-GitWorkflowConfig -RootDir $RootDir
    $branchInfo = Get-GitBranchDescriptor -RootDir $RootDir -BranchName $BranchName

    if ([string]::IsNullOrWhiteSpace($Commit)) {
        $Commit = Get-GitBranchCommit -RootDir $RootDir -BranchName $BranchName
    }

    if ([string]::IsNullOrWhiteSpace($Commit)) {
        return @()
    }

    $treeHash = Get-GitCommitTree -RootDir $RootDir -Commitish $Commit
    if ([string]::IsNullOrWhiteSpace($treeHash)) {
        $issues.Add("cannot resolve tree hash for branch '$BranchName' at commit $Commit") | Out-Null
        return @($issues)
    }

    switch ($branchInfo.Kind) {
        "feature" {
            $validation = Get-LatestGitValidation -State $State -Branch $BranchName -Stage "feature" -Status "pass" -TreeHash $treeHash
            if ($null -eq $validation) {
                $hint = Get-GitValidationHint -State $State -Stage "feature" -Status "pass" -TreeHash $treeHash -ExcludedBranch $BranchName
                if ([string]::IsNullOrWhiteSpace($hint)) {
                    $issues.Add("feature branch '$BranchName' head tree is missing a passing feature gate") | Out-Null
                } else {
                    $issues.Add("feature branch '$BranchName' head tree is missing a passing feature gate for this branch; $hint") | Out-Null
                }
            }
            break
        }
        "test" {
            $validation = Get-LatestGitValidation -State $State -Branch $BranchName -Stage "final" -Status "pass" -TreeHash $treeHash
            if ($null -eq $validation) {
                $hint = Get-GitValidationHint -State $State -Stage "final" -Status "pass" -TreeHash $treeHash -ExcludedBranch $BranchName
                if ([string]::IsNullOrWhiteSpace($hint)) {
                    $issues.Add("test branch '$BranchName' head tree is missing a passing final gate") | Out-Null
                } else {
                    $issues.Add("test branch '$BranchName' head tree is missing a passing final gate for this branch; $hint") | Out-Null
                }
            }
            break
        }
        "dev" {
            $parents = Get-GitCommitParents -RootDir $RootDir -Commit $Commit
            if ($parents.Count -lt 2) {
                $issues.Add("dev branch '$BranchName' head must be an authorized merge commit from a feature branch") | Out-Null
                break
            }

            $sourceHead = $parents[1]
            $promotion = Get-LatestGitPromotion -State $State -SourceHead $sourceHead -TargetBranch $config.DevBranch -Status "authorized"
            if ($null -eq $promotion) {
                $issues.Add("dev branch '$BranchName' head is missing an authorized promotion for source head $sourceHead") | Out-Null
            }
            break
        }
        "main" {
            $parents = Get-GitCommitParents -RootDir $RootDir -Commit $Commit
            if ($parents.Count -eq 0) {
                $bootstrapValidation = Get-LatestGitValidation -State $State -Branch $BranchName -Stage "bootstrap" -Status "pass" -TreeHash $treeHash
                if ($null -eq $bootstrapValidation) {
                    $issues.Add("main branch bootstrap head is missing a passing bootstrap gate") | Out-Null
                }

                $bootstrapApproval = Get-BoundGitApproval -State $State -RootDir $RootDir -SourceBranch $BranchName -SourceHead $Commit -TargetBranch $config.MainBranch -Stage 'bootstrap'
                if ($null -eq $bootstrapApproval) {
                    $issues.Add("main branch bootstrap head is missing an approved bootstrap approval") | Out-Null
                }
                break
            }

            if ($parents.Count -lt 2) {
                $legacyMainPromotions = @($State.promotions | Where-Object { $_.target_branch -eq $config.MainBranch })
                $legacyMainApprovals = @($State.approvals | Where-Object { $_.source_branch -eq $config.MainBranch })
                if ($legacyMainPromotions.Count -eq 0 -and $legacyMainApprovals.Count -eq 0 -and $BranchName -eq $config.BootstrapBranch) {
                    break
                }

                $issues.Add("main branch '$BranchName' head must be an authorized merge commit from a dedicated test branch") | Out-Null
                break
            }

            $sourceHead = $parents[1]
            $promotion = Get-LatestGitPromotion -State $State -SourceHead $sourceHead -TargetBranch $config.MainBranch -Status "authorized"
            if ($null -eq $promotion) {
                $issues.Add("main branch '$BranchName' head is missing an authorized promotion for source head $sourceHead") | Out-Null
                break
            }

            if ([string]::IsNullOrWhiteSpace($promotion.approval_id)) {
                $issues.Add("main branch '$BranchName' promotion record does not link to an approval id") | Out-Null
                break
            }

            $approval = Get-BoundGitApproval -State $State -RootDir $RootDir -ApprovalId $promotion.approval_id -SourceBranch $promotion.source_branch -SourceHead $sourceHead -TargetBranch $config.MainBranch
            if ($null -eq $approval) {
                $issues.Add("main branch '$BranchName' head is missing an approved main merge approval") | Out-Null
            }
            break
        }
    }

    return @($issues)
}
