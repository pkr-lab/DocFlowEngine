#Requires -Version 5.1

param(
    [string]$Root = (Split-Path -Path $PSScriptRoot -Parent)
)

$modulePath = Join-Path $PSScriptRoot 'DocFlowEngine.psm1'
if (-not (Test-Path $modulePath)) {
    throw "Moduldatei '$modulePath' wurde nicht gefunden."
}

Import-Module -Name $modulePath -Force
$manifestPath = New-DocFlowUpdateManifest -Root $Root
Write-Host "Update-Manifest geschrieben: $manifestPath"
