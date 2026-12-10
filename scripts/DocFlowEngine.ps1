#Requires -Version 5.1

param(
    [string]$ConfigPath = ".\config\docflow-config.psd1",
    [switch]$DryRun
)

$modulePath = Join-Path $PSScriptRoot 'DocFlowEngine.psm1'
if (-not (Test-Path $modulePath)) {
    throw "Moduldatei '$modulePath' wurde nicht gefunden."
}

Import-Module -Name $modulePath -Force

if ($env:DOCFLOW_AUTOUPDATE -in @('1', 'true')) {
    $update = Invoke-DocFlowAutoUpdate -ConfigPath $ConfigPath -InstallRoot (Split-Path -Path $PSScriptRoot -Parent) -DryRun:$DryRun
    if ($update.Updated) {
        Import-Module -Name $modulePath -Force
    }
}

Invoke-DocFlowEngine -ConfigPath $ConfigPath -DryRun:$DryRun
