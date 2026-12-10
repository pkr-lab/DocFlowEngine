$Script:UpdateManifestFileName = 'update-manifest.json'
$Script:UpdateFolders = @('scripts', 'config')

function Get-DocFlowUpdateFiles {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Root
    )

    $files = foreach ($folder in $Script:UpdateFolders) {
        $folderPath = Join-Path $Root $folder
        if (Test-Path -LiteralPath $folderPath -PathType Container) {
            Get-ChildItem -LiteralPath $folderPath -File -Recurse
        }
    }

    return @($files | Sort-Object FullName)
}

function New-DocFlowUpdateManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$Root
    )

    $resolvedRoot = (Resolve-Path -LiteralPath $Root -ErrorAction Stop).ProviderPath
    $entries = foreach ($file in (Get-DocFlowUpdateFiles -Root $resolvedRoot)) {
        [ordered]@{
            path = (Get-DocFlowRelativePath -BasePath $resolvedRoot -FullPath $file.FullName).Replace('\', '/')
            sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
    }

    $manifest = [ordered]@{
        createdAt = (Get-Date).ToString('o')
        files = @($entries)
    }

    $manifestPath = Join-Path $resolvedRoot $Script:UpdateManifestFileName
    $manifest | ConvertTo-Json -Depth 4 | Set-Content -Path $manifestPath -Encoding UTF8
    return $manifestPath
}

function Test-DocFlowUpdateEntryPath {
    [CmdletBinding()]
    param(
        [AllowNull()] [AllowEmptyString()] [string]$Path
    )

    if (-not $Path) {
        return $false
    }

    $segments = $Path -split '[\\/]'
    if ($segments -contains '..' -or $segments -contains '' -or $Path -match '^[A-Za-z]:' -or $Path.Contains(':')) {
        return $false
    }

    return $Script:UpdateFolders -contains $segments[0]
}

function Update-DocFlowInstallation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string]$SourcePath,
        [Parameter(Mandatory)] [string]$InstallRoot
    )

    $result = [PSCustomObject]@{ Updated = $false; Changed = 0 }

    $sourceRoot = Resolve-DocFlowSingleDirectory -PathValue $SourcePath -Purpose 'Auto-Update-Quelle (autoUpdate.source)'
    if (-not $sourceRoot) {
        return $result
    }

    $installRootFull = [System.IO.Path]::GetFullPath($InstallRoot).TrimEnd('\', '/')
    if ([System.IO.Path]::GetFullPath($sourceRoot).TrimEnd('\', '/') -eq $installRootFull) {
        return $result
    }

    $manifestPath = Join-Path $sourceRoot $Script:UpdateManifestFileName
    if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
        Write-Log -Level Warning -Message "Auto-Update: '$manifestPath' fehlt. Update übersprungen."
        return $result
    }

    try {
        $manifest = (Read-DocFlowTextLines -Path $manifestPath) -join "`n" | ConvertFrom-Json
    } catch {
        Write-Log -Level Warning -Message "Auto-Update: '$manifestPath' ist nicht lesbar ($($_.Exception.Message)). Update übersprungen."
        return $result
    }

    $entries = @($manifest.files | Where-Object { $_ })
    if ($entries.Count -eq 0) {
        Write-Log -Level Warning -Message "Auto-Update: '$manifestPath' enthält keine Dateien. Update übersprungen."
        return $result
    }

    $changed = New-Object System.Collections.Generic.List[object]
    foreach ($entry in $entries) {
        if (-not (Test-DocFlowUpdateEntryPath -Path $entry.path)) {
            Write-Log -Level Warning -Message "Auto-Update: ungültiger Pfad '$($entry.path)' im Manifest. Update übersprungen."
            return $result
        }

        $relativePath = $entry.path.Replace('/', [System.IO.Path]::DirectorySeparatorChar)
        $sourceFile = Join-Path $sourceRoot $relativePath
        try {
            $sourceHash = (Get-FileHash -LiteralPath $sourceFile -Algorithm SHA256 -ErrorAction Stop).Hash
        } catch {
            Write-Log -Level Warning -Message "Auto-Update: '$($entry.path)' ist in der Quelle nicht lesbar (noch nicht synchronisiert?). Update übersprungen."
            return $result
        }

        if ($sourceHash -ne $entry.sha256) {
            Write-Log -Level Warning -Message "Auto-Update: '$($entry.path)' passt nicht zum Manifest (Quelle noch nicht vollständig synchronisiert oder Manifest veraltet). Update übersprungen."
            return $result
        }

        $targetFile = Join-Path $installRootFull $relativePath
        $targetHash = $null
        if (Test-Path -LiteralPath $targetFile -PathType Leaf) {
            $targetHash = (Get-FileHash -LiteralPath $targetFile -Algorithm SHA256).Hash
        }

        if ($targetHash -ne $sourceHash) {
            $changed.Add([PSCustomObject]@{ Path = $entry.path; Source = $sourceFile; Target = $targetFile; Hash = $sourceHash })
        }
    }

    if ($changed.Count -eq 0) {
        return $result
    }

    if ($Script:DryRun) {
        Write-Log -Level Info -Message "[DryRun] Auto-Update: $($changed.Count) Datei(en) würden aus '$sourceRoot' aktualisiert: $(($changed | ForEach-Object { $_.Path }) -join ', ')"
        return $result
    }

    $staging = Join-Path ([System.IO.Path]::GetTempPath()) "DocFlowEngine-Update-$([guid]::NewGuid().ToString('N'))"
    try {
        foreach ($file in $changed) {
            $stagedFile = Join-Path $staging ($file.Path.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
            New-Item -ItemType Directory -Path (Split-Path -Path $stagedFile -Parent) -Force | Out-Null
            Copy-Item -LiteralPath $file.Source -Destination $stagedFile -Force -ErrorAction Stop
            if ((Get-FileHash -LiteralPath $stagedFile -Algorithm SHA256).Hash -ne $file.Hash) {
                Write-Log -Level Warning -Message "Auto-Update: '$($file.Path)' hat sich während des Kopierens geändert. Update übersprungen."
                return $result
            }
        }

        foreach ($file in $changed) {
            $stagedFile = Join-Path $staging ($file.Path.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
            New-Item -ItemType Directory -Path (Split-Path -Path $file.Target -Parent) -Force | Out-Null
            Copy-Item -LiteralPath $stagedFile -Destination $file.Target -Force -ErrorAction Stop
        }
    } catch {
        Write-Log -Level Error -Message "Auto-Update: Kopieren fehlgeschlagen ($($_.Exception.Message)). Der nächste Lauf versucht es erneut."
        return $result
    } finally {
        Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
    }

    $result.Updated = $true
    $result.Changed = $changed.Count
    Write-Log -Level Info -Message "Auto-Update: $($changed.Count) Datei(en) aus '$sourceRoot' aktualisiert (Manifest vom $($manifest.createdAt)): $(($changed | ForEach-Object { $_.Path }) -join ', ')"
    return $result
}

function Invoke-DocFlowAutoUpdate {
    [CmdletBinding()]
    param(
        [string]$ConfigPath = '.\config\docflow-config.psd1',
        [Parameter(Mandatory)] [string]$InstallRoot,
        [switch]$DryRun
    )

    $Script:DryRun = $DryRun
    try {
        $config = Import-DocFlowConfig -Path $ConfigPath
        Initialize-DocFlowLog -Config $config -DryRun:$DryRun
    } catch {
        Write-Warning "Auto-Update: Konfiguration konnte nicht geladen werden ($($_.Exception.Message)). Update übersprungen."
        return [PSCustomObject]@{ Updated = $false; Changed = 0 }
    }

    if (-not ($config.autoUpdate -and $config.autoUpdate.source)) {
        Write-Log -Level Warning -Message "Auto-Update ist eingeschaltet, aber 'autoUpdate.source' fehlt in der Konfiguration."
        return [PSCustomObject]@{ Updated = $false; Changed = 0 }
    }

    try {
        return Update-DocFlowInstallation -SourcePath $config.autoUpdate.source -InstallRoot $InstallRoot
    } catch {
        Write-Log -Level Error -Message "Auto-Update fehlgeschlagen ($($_.Exception.Message)). Es läuft die vorhandene Version."
        return [PSCustomObject]@{ Updated = $false; Changed = 0 }
    }
}
