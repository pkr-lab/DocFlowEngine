function Get-DocFlowLockConflictCopies {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$LockPath
    )

    $lockDir = Split-Path -Path $LockPath -Parent
    if (-not $lockDir -or -not (Test-Path -LiteralPath $lockDir)) {
        return @()
    }

    $leaf = Split-Path -Path $LockPath -Leaf
    $stem = [System.IO.Path]::GetFileNameWithoutExtension($leaf)
    $extension = [System.IO.Path]::GetExtension($leaf)

    return @(Get-ChildItem -LiteralPath $lockDir -File -Force -ErrorAction SilentlyContinue | Where-Object {
        $_.Name -ne $leaf -and ($_.Name -like "$leaf-*" -or ($stem -and $_.Name -like "$stem-*$extension"))
    })
}

function Test-DocFlowLockFresh {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$LockPath,
        [Parameter(Mandatory)] [int]$TimeoutMinutes
    )

    $candidates = @(Get-DocFlowLockConflictCopies -LockPath $LockPath)
    if (Test-Path -LiteralPath $LockPath) {
        $candidates += Get-Item -LiteralPath $LockPath -Force
    }

    foreach ($candidate in $candidates) {
        $age = (Get-Date) - $candidate.LastWriteTime
        if ($age.TotalMinutes -lt $TimeoutMinutes) {
            return $true
        }
    }

    return $false
}

function Lock-DocFlowRun {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$LockPath,
        [int]$TimeoutMinutes = 15,
        [int]$VerifySeconds = 0
    )

    $lockDir = Split-Path -Path $LockPath -Parent
    if ($lockDir -and -not (Test-Path $lockDir)) {
        New-Item -ItemType Directory -Path $lockDir -Force | Out-Null
    }

    if (Test-DocFlowLockFresh -LockPath $LockPath -TimeoutMinutes $TimeoutMinutes) {
        $existing = Get-Content -LiteralPath $LockPath -Raw -ErrorAction SilentlyContinue
        $conflictNames = (Get-DocFlowLockConflictCopies -LockPath $LockPath | ForEach-Object { $_.Name }) -join ', '
        Write-Log -Level Warning -Message "Lauf abgebrochen: aktive Lock-Datei '$LockPath' gefunden ($existing)$(if ($conflictNames) { "; Konfliktkopien: $conflictNames" })."
        return $false
    }

    foreach ($staleCopy in (Get-DocFlowLockConflictCopies -LockPath $LockPath)) {
        Remove-Item -LiteralPath $staleCopy.FullName -Force -ErrorAction SilentlyContinue
    }

    $token = "$([System.Environment]::MachineName)|$PID|$((Get-Date).ToString('o'))|$([guid]::NewGuid().ToString('N'))"
    Set-Content -Path $LockPath -Value $token -Encoding UTF8
    $Script:DocFlowLockToken = $token

    if ($VerifySeconds -gt 0) {
        Start-Sleep -Seconds $VerifySeconds
        $current = Get-Content -LiteralPath $LockPath -Raw -ErrorAction SilentlyContinue
        if ($current) {
            $current = $current.Trim()
        }
        $conflicts = @(Get-DocFlowLockConflictCopies -LockPath $LockPath)
        if ($current -ne $token -or $conflicts.Count -gt 0) {
            Write-Log -Level Warning -Message "Lauf abgebrochen: Lock-Datei '$LockPath' wurde gleichzeitig von einer anderen Instanz gesetzt ($(if ($current -ne $token) { $current } else { ($conflicts | ForEach-Object { $_.Name }) -join ', ' }))."
            if ($current -eq $token) {
                Remove-Item -LiteralPath $LockPath -Force -ErrorAction SilentlyContinue
            }
            $Script:DocFlowLockToken = $null
            return $false
        }
    }

    return $true
}

function Unlock-DocFlowRun {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$LockPath
    )

    if (-not (Test-Path -LiteralPath $LockPath)) {
        $Script:DocFlowLockToken = $null
        return
    }

    $current = Get-Content -LiteralPath $LockPath -Raw -ErrorAction SilentlyContinue
    if ($current) {
        $current = $current.Trim()
    }

    if ($Script:DocFlowLockToken -and $current -and $current -ne $Script:DocFlowLockToken) {
        Write-Log -Level Warning -Message "Lock-Datei '$LockPath' gehört inzwischen einer anderen Instanz ($current) und wird nicht entfernt."
    } else {
        Remove-Item -LiteralPath $LockPath -Force -ErrorAction SilentlyContinue
    }

    $Script:DocFlowLockToken = $null
}
