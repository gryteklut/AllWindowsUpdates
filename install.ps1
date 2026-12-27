#Requires -Version 5.1
<#
.SYNOPSIS
    Download, verify, and silently install or uninstall the latest UpdateDock MSI.
.DESCRIPTION
    Works when piped from the web:
      irm https://raw.githubusercontent.com/gryteklut/AllWindowsUpdates/main/install.ps1 | iex
    or when invoked directly with parameters.
.PARAMETER AppEngine
    Auto, WAU, or Standalone. Default Auto.
.PARAMETER CheckFrequency
    Daily, Weekly, or Manual. Default Daily.
.PARAMETER QuietHours
    08:00-18:00, 07:00-22:00, or AlwaysAsk. Default 08:00-18:00.
.PARAMETER RestartMode
    Tonight, AskMe, or Automatic. Default Tonight.
.PARAMETER AutoStart
    1 or 0. Default 1.
.PARAMETER UpdateStore
    1 or 0. Default 1.
.PARAMETER UpdateOffice
    1 or 0. Default 1.
.PARAMETER UpdateDrivers
    1 or 0. Default 1.
.PARAMETER Uninstall
    Remove UpdateDock instead of installing it.
#>
[CmdletBinding()]
param(
    [ValidateSet('Auto', 'WAU', 'Standalone')]
    [string]$AppEngine = 'Auto',
    [ValidateSet('Daily', 'Weekly', 'Manual')]
    [string]$CheckFrequency = 'Daily',
    [ValidateSet('08:00-18:00', '07:00-22:00', 'AlwaysAsk')]
    [string]$QuietHours = '08:00-18:00',
    [ValidateSet('Tonight', 'AskMe', 'Automatic')]
    [string]$RestartMode = 'Tonight',
    [ValidateSet('1', '0')]
    [string]$AutoStart = '1',
    [ValidateSet('1', '0')]
    [string]$UpdateStore = '1',
    [ValidateSet('1', '0')]
    [string]$UpdateOffice = '1',
    [ValidateSet('1', '0')]
    [string]$UpdateDrivers = '1',
    [switch]$Uninstall
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Test-UpdateDockAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-UpdateDockSha256FromSums {
    param([Parameter(Mandatory)][string]$SumsPath)
    $lines = @(Get-Content -LiteralPath $SumsPath -ErrorAction Stop)
    foreach ($line in $lines) {
        $trimmed = [string]$line
        if ([string]::IsNullOrWhiteSpace($trimmed)) { continue }
        $parts = @($trimmed.Trim() -split '\s+')
        if ($parts.Count -lt 1) { continue }
        $hash = $parts[0].Trim().ToLowerInvariant()
        if ($hash -match '^[0-9a-f]{64}$') {
            if ($parts.Count -eq 1) { return $hash }
            $name = $parts[$parts.Count - 1].TrimStart('*')
            if ($name -eq 'UpdateDock.msi' -or $parts.Count -eq 2) { return $hash }
        }
    }
    throw 'SHA256SUMS.txt did not contain a SHA-256 hash for UpdateDock.msi.'
}

if (-not (Test-UpdateDockAdministrator)) {
    throw 'UpdateDock setup requires an elevated PowerShell prompt. Right-click PowerShell, choose Run as administrator, and try again.'
}

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
}

$releaseBase = 'https://github.com/gryteklut/AllWindowsUpdates/releases/download/latest'
$msiUrl = $releaseBase + '/UpdateDock.msi'
$sumsUrl = $releaseBase + '/SHA256SUMS.txt'
$workDir = Join-Path $env:TEMP ('UpdateDock-setup-' + [guid]::NewGuid().ToString('N'))
$msiPath = Join-Path $workDir 'UpdateDock.msi'
$sumsPath = Join-Path $workDir 'SHA256SUMS.txt'
if ($Uninstall) {
    $logPath = Join-Path $env:TEMP 'UpdateDock-uninstall.log'
} else {
    $logPath = Join-Path $env:TEMP 'UpdateDock-install.log'
}

New-Item -ItemType Directory -Path $workDir -Force | Out-Null

try {
    $previousProgress = $ProgressPreference
    $ProgressPreference = 'SilentlyContinue'
    try {
        Invoke-WebRequest -Uri $msiUrl -OutFile $msiPath -UseBasicParsing
        Invoke-WebRequest -Uri $sumsUrl -OutFile $sumsPath -UseBasicParsing
    } finally {
        $ProgressPreference = $previousProgress
    }

    if (-not (Test-Path -LiteralPath $msiPath)) {
        throw 'UpdateDock.msi could not be downloaded from the latest release.'
    }
    if (-not (Test-Path -LiteralPath $sumsPath)) {
        throw 'SHA256SUMS.txt could not be downloaded from the latest release.'
    }

    $expectedHash = Get-UpdateDockSha256FromSums -SumsPath $sumsPath
    $actualHash = (Get-FileHash -LiteralPath $msiPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($actualHash -ne $expectedHash) {
        throw ("UpdateDock.msi failed SHA-256 verification. Expected {0}, got {1}." -f $expectedHash, $actualHash)
    }

    $msiexec = Join-Path $env:SystemRoot 'System32\msiexec.exe'
    if ($Uninstall) {
        $msiArgs = @('/x', ('"' + $msiPath + '"'), '/qn', '/norestart', '/l*v', ('"' + $logPath + '"'))
    } else {
        $msiArgs = @(
            '/i', ('"' + $msiPath + '"'),
            '/qn',
            '/norestart',
            ('APPENGINE=' + $AppEngine),
            ('CHECKFREQUENCY=' + $CheckFrequency),
            ('QUIETHOURS=' + $QuietHours),
            ('RESTARTMODE=' + $RestartMode),
            ('AUTOSTART=' + $AutoStart),
            ('UPDATESTORE=' + $UpdateStore),
            ('UPDATEOFFICE=' + $UpdateOffice),
            ('UPDATEDRIVERS=' + $UpdateDrivers),
            '/l*v', ('"' + $logPath + '"')
        )
    }

    $proc = Start-Process -FilePath $msiexec -ArgumentList $msiArgs -Wait -PassThru -NoNewWindow
    $exitCode = [int]$proc.ExitCode
    if ($exitCode -ne 0 -and $exitCode -ne 3010) {
        throw ("msiexec.exe failed with exit code {0}. Log: {1}" -f $exitCode, $logPath)
    }

    if ($Uninstall) {
        Write-Host 'UpdateDock was removed.'
    } else {
        Write-Host 'UpdateDock was installed.'
    }
    if ($exitCode -eq 3010) {
        Write-Host 'A restart is required to finish setup.'
    }
    Write-Host ('Log: ' + $logPath)
} finally {
    foreach ($tempFile in @($msiPath, $sumsPath)) {
        if ($tempFile -and (Test-Path -LiteralPath $tempFile)) {
            Remove-Item -LiteralPath $tempFile -Force -ErrorAction SilentlyContinue
        }
    }
    if ($workDir -and (Test-Path -LiteralPath $workDir)) {
        Remove-Item -LiteralPath $workDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}
