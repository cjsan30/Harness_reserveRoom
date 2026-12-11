# Split by responsibility (R3). Load order follows dependency direction: query, hook inputs, policy, state, worktree, audit.
. (Join-Path $PSScriptRoot 'git_query.ps1')
. (Join-Path $PSScriptRoot 'git_hook_inputs.ps1')
. (Join-Path $PSScriptRoot 'git_workflow_policy.ps1')
. (Join-Path $PSScriptRoot 'git_workflow_state.ps1')
. (Join-Path $PSScriptRoot 'git_worktree.ps1')
. (Join-Path $PSScriptRoot 'git_branch_audit.ps1')
