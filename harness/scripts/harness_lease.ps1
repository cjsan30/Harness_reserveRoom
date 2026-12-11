# Loaded by harness_common.ps1. Lock leases: acquire, release, refresh and liveness checks.
if ($null -eq ('PortableHarness.LockLease' -as [type])) {
    Add-Type -TypeDefinition @'
namespace PortableHarness {
    public sealed class LockLease {
        public string Path { get; private set; }
        public string OwnerId { get; private set; }
        public LockLease(string path, string ownerId) { Path = path; OwnerId = ownerId; }
        public override string ToString() { return Path; }
    }
}
'@
}
if ($null -eq (Get-Variable HarnessOwnedLocks -Scope Script -ErrorAction SilentlyContinue)) {
    $script:HarnessOwnedLocks = New-Object 'System.Collections.Generic.Dictionary[string,object]' ([StringComparer]::Ordinal)
}

function Get-HarnessLockRoot {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDir
    )

    return Resolve-HarnessEnginePath -RootDir $RootDir -ProjectPath "harness/state/locks" -Label "harness.state_locks"
}

function Acquire-HarnessLock {
    param(
        [Parameter(Mandatory = $true)]
        [string]$LockRoot,
        [Parameter(Mandatory = $true)]
        [string]$LockName,
        [int]$MaxAgeSeconds = 900
    )

    $safeName = Assert-SafePathToken -Token $LockName -Label 'lock name'
    Ensure-HarnessDirectory -Path $LockRoot
    $lockPath = [IO.Path]::GetFullPath((Join-Path $LockRoot $safeName))
    $leasePath = Join-Path $lockPath 'lease'
    # Old directories have no trustworthy process ownership. Never steal them by age.
    if ((Test-Path -LiteralPath $lockPath) -and -not (Test-Path -LiteralPath $leasePath)) { return $null }
    Ensure-HarnessDirectory $lockPath
    $lease = $null
    try {
        $lease = [IO.File]::Open($leasePath, [IO.FileMode]::OpenOrCreate, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch [IO.IOException] {
        return $null
    }
    try {
        $metadata = [ordered]@{
            version = 2
            owner_id = [Guid]::NewGuid().ToString('N')
            pid = $PID
            host = [Environment]::MachineName
            process_started_at = (Get-Process -Id $PID).StartTime.ToUniversalTime().ToString('o')
            acquired_at = [DateTime]::UtcNow.ToString('o')
            heartbeat_at = [DateTime]::UtcNow.ToString('o')
        }
        Write-Utf8File (Join-Path $lockPath 'lock.meta') ($metadata | ConvertTo-Json)
        $script:HarnessOwnedLocks.Add($lockPath, @{ Handle = $lease; Metadata = $metadata })
        return (New-Object PortableHarness.LockLease($lockPath, $metadata.owner_id))
    } catch { $lease.Dispose(); throw }
}

function Release-HarnessLock {
    param(
        [Parameter(Mandatory = $true)]
        $LockPath
    )

    $key = [IO.Path]::GetFullPath($LockPath)
    if (-not $script:HarnessOwnedLocks.ContainsKey($key)) { throw 'cannot release a lock owned by another execution' }
    $owned = $script:HarnessOwnedLocks[$key]
    if ($LockPath -isnot [PortableHarness.LockLease] -or $LockPath.OwnerId -cne $owned.Metadata.owner_id) { throw 'lock lease belongs to a different execution' }
    try {
        $owned.Metadata['released_at'] = [DateTime]::UtcNow.ToString('o')
        Write-Utf8File (Join-Path $key 'lock.meta') ($owned.Metadata | ConvertTo-Json)
    } finally {
        $owned.Handle.Dispose()
        $script:HarnessOwnedLocks.Remove($key) | Out-Null
    }
    # Keep the lease inode/path stable: deleting it permits competing Unix file locks.
}

function Update-HarnessLock {
    param([Parameter(Mandatory = $true)]$LockPath)
    $key = [IO.Path]::GetFullPath($LockPath)
    if (-not $script:HarnessOwnedLocks.ContainsKey($key)) { throw 'cannot update a lock owned by another execution' }
    $owned = $script:HarnessOwnedLocks[$key]
    if ($LockPath -isnot [PortableHarness.LockLease] -or $LockPath.OwnerId -cne $owned.Metadata.owner_id) { throw 'lock lease belongs to a different execution' }
    $owned.Metadata.heartbeat_at = [DateTime]::UtcNow.ToString('o')
    Write-Utf8File (Join-Path $key 'lock.meta') ($owned.Metadata | ConvertTo-Json)
}

function Get-HarnessLockAgeSeconds {
    param(
        [Parameter(Mandatory = $true)]
        [string]$LockPath
    )

    if (-not (Test-Path -LiteralPath $LockPath)) {
        return $null
    }

    $metaPath = Join-Path $LockPath "lock.meta"
    if (Test-Path -LiteralPath $metaPath) {
        $timestamp = (Get-Item -LiteralPath $metaPath).LastWriteTimeUtc
    } else {
        $timestamp = (Get-Item -LiteralPath $LockPath).LastWriteTimeUtc
    }

    return ((Get-Date).ToUniversalTime() - $timestamp).TotalSeconds
}

function Test-HarnessLockActive {
    param(
        [Parameter(Mandatory = $true)]
        [string]$LockPath,
        [int]$MaxAgeSeconds = 900,
        [switch]$CleanStale
    )

    if (-not (Test-Path -LiteralPath $LockPath)) {
        return $false
    }

    $leasePath = Join-Path $LockPath 'lease'
    if (-not (Test-Path -LiteralPath $leasePath)) { return $true }
    # OS ownership, not timestamp age, is the liveness authority. The OS releases
    # the handle on process termination. Permission errors fail closed.
    try {
        $probe = [IO.File]::Open($leasePath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    } catch { return $true }
    $probe.Dispose()
    return $false
}
