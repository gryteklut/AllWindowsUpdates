#Requires -Version 5.1
<#
.SYNOPSIS
    Live Windows MSI and worker smoke test for GitHub Actions windows-latest.
.PARAMETER MsiPath
    Path to the built UpdateDock MSI.
.PARAMETER LogDir
    Directory for msiexec logs and copied worker logs.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$MsiPath,
    [string]$LogDir = (Get-Location).Path
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Write-Smoke {
    param([string]$Message)
    Write-Host "[smoke] $Message"
}

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw $Message }
    Write-Smoke "OK: $Message"
}

function Test-IsAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-MsiSuccess {
    param([int]$Code)
    return ($Code -eq 0 -or $Code -eq 3010)
}

function Invoke-MsiexecLogged {
    param(
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [Parameter(Mandatory)][string]$LogPath
    )
    $quoted = @()
    foreach ($arg in $ArgumentList) {
        if ($arg -match '\s') { $quoted += ('"' + $arg + '"') } else { $quoted += $arg }
    }
    $quoted += @('/l*v', ('"' + $LogPath + '"'))
    Write-Smoke ("msiexec " + ($quoted -join ' '))
    $proc = Start-Process -FilePath 'msiexec.exe' -ArgumentList $quoted -Wait -PassThru -NoNewWindow
    return [int]$proc.ExitCode
}

function Get-UpdateDockInstallRoot {
    $candidates = @()
    if (${env:ProgramFiles}) { $candidates += (Join-Path ${env:ProgramFiles} 'UpdateDock') }
    $candidates += 'C:\Program Files\UpdateDock'
    foreach ($root in $candidates) {
        if ($root -and (Test-Path -LiteralPath $root)) { return $root }
    }
    return $null
}

function Get-SidAce {
    param($Acl, [string]$Sid)
    return @($Acl.Access | Where-Object {
        try { $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq $Sid } catch { $false }
    })
}

function Assert-DirectoryAcl {
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$UsersWrite
    )
    Assert-True (Test-Path -LiteralPath $Path) "ACL path exists: $Path"
    $acl = Get-Acl -LiteralPath $Path
    $system = @(Get-SidAce -Acl $acl -Sid 'S-1-5-18')
    $admins = @(Get-SidAce -Acl $acl -Sid 'S-1-5-32-544')
    $users = @(Get-SidAce -Acl $acl -Sid 'S-1-5-32-545')
    Assert-True ($system.Count -gt 0) "SYSTEM ACE present on $Path"
    Assert-True ($admins.Count -gt 0) "Administrators ACE present on $Path"
    Assert-True ($users.Count -gt 0) "Users ACE present on $Path"
    $systemOk = @($system | Where-Object { $_.FileSystemRights.ToString() -match 'FullControl' -and $_.AccessControlType -eq 'Allow' })
    $adminOk = @($admins | Where-Object { $_.FileSystemRights.ToString() -match 'FullControl' -and $_.AccessControlType -eq 'Allow' })
    Assert-True ($systemOk.Count -gt 0) "SYSTEM has FullControl on $Path"
    Assert-True ($adminOk.Count -gt 0) "Administrators have FullControl on $Path"
    if ($UsersWrite) {
        $userOk = @($users | Where-Object { $_.FileSystemRights.ToString() -match 'Modify|FullControl|Write' -and $_.AccessControlType -eq 'Allow' })
        Assert-True ($userOk.Count -gt 0) "Users can write $Path"
    } else {
        $userRead = @($users | Where-Object { $_.FileSystemRights.ToString() -match 'ReadAndExecute|Read|FullControl' -and $_.AccessControlType -eq 'Allow' })
        Assert-True ($userRead.Count -gt 0) "Users can read $Path"
    }
}

function Show-MsiLogTail {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return }
    Write-Smoke "---- $Path (tail) ----"
    $raw = [System.IO.File]::ReadAllBytes($Path)
    $text = $null
    if ($raw.Length -ge 2 -and $raw[0] -eq 0xFF -and $raw[1] -eq 0xFE) {
        $text = [System.Text.Encoding]::Unicode.GetString($raw, 2, $raw.Length - 2)
    } else {
        $text = [System.Text.Encoding]::UTF8.GetString($raw)
    }
    $lines = $text -split "`r?`n"
    $start = [Math]::Max(0, $lines.Count - 80)
    for ($i = $start; $i -lt $lines.Count; $i++) { Write-Host $lines[$i] }
    $interesting = @($lines | Where-Object { $_ -match 'Error 1722|Return value 3|CustomAction|InitializeUpdateDock|CleanupUpdateDock|1603' })
    foreach ($line in $interesting) { Write-Host $line }
}

function Copy-SmokeLogs {
    param([string]$Destination)
    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    }
    $dataLogs = 'C:\ProgramData\UpdateDock\logs'
    if (Test-Path -LiteralPath $dataLogs) {
        Copy-Item -Path (Join-Path $dataLogs '*') -Destination $Destination -Force -ErrorAction SilentlyContinue
    }
    foreach ($extra in @(
        (Join-Path $env:SystemRoot 'Temp\UpdateDock-init.log'),
        (Join-Path $env:SystemRoot 'Temp\UpdateDock-install.json'),
        (Join-Path ([System.IO.Path]::GetTempPath()) 'UpdateDock-init.log')
    )) {
        if (Test-Path -LiteralPath $extra) {
            Copy-Item -LiteralPath $extra -Destination $Destination -Force -ErrorAction SilentlyContinue
        }
    }
}

function Stop-UpdateDockTasks {
    foreach ($name in @('UpdateDock-Worker', 'UpdateDock-UserWorker', 'UpdateDock-Tray')) {
        try { Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue } catch {}
        try { Disable-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue | Out-Null } catch {}
    }
}

if (-not (Test-Path -LiteralPath $MsiPath)) { throw "MSI not found: $MsiPath" }
if (-not (Test-Path -LiteralPath $LogDir)) { New-Item -ItemType Directory -Path $LogDir -Force | Out-Null }
Assert-True (Test-IsAdministrator) 'Smoke test is running as Administrator'

$installLog = Join-Path $LogDir 'msi-install.log'
$reinstallLog = Join-Path $LogDir 'msi-reinstall.log'
$uninstallLog = Join-Path $LogDir 'msi-uninstall.log'
$dataRoot = 'C:\ProgramData\UpdateDock'
$configPath = Join-Path $dataRoot 'config.json'
$statePath = Join-Path $dataRoot 'state.json'
$runKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
$repoRoot = Split-Path $PSScriptRoot -Parent
$installProps = @(
    'CHECKFREQUENCY=Weekly',
    'QUIETHOURS=07:00-22:00',
    'RESTARTMODE=Tonight',
    'AUTOSTART=1',
    'UPDATEDRIVERS=1',
    'UPDATEOFFICE=1',
    'UPDATESTORE=1'
)

try {
    Write-Smoke 'Step 1: silent MSI install with custom properties'
    $installCode = Invoke-MsiexecLogged -LogPath $installLog -ArgumentList (@('/i', $MsiPath, '/qn', '/norestart') + $installProps)
    if (-not (Test-MsiSuccess $installCode)) {
        Show-MsiLogTail -Path $installLog
        $initLog = Join-Path $env:SystemRoot 'Temp\UpdateDock-init.log'
        if (-not (Test-Path -LiteralPath $initLog)) {
            $initLog = Join-Path ([System.IO.Path]::GetTempPath()) 'UpdateDock-init.log'
        }
        if (Test-Path -LiteralPath $initLog) {
            Write-Smoke '---- UpdateDock-init.log ----'
            Get-Content -LiteralPath $initLog | ForEach-Object { Write-Host $_ }
        }
    }
    Assert-True (Test-MsiSuccess $installCode) "msiexec install succeeded (got $installCode)"

    Write-Smoke 'Step 2: verify installed Windows artifacts'
    $installRoot = Get-UpdateDockInstallRoot
    Assert-True ([bool]$installRoot) 'Install root exists under Program Files'
    $exe = Join-Path $installRoot 'UpdateDock.exe'
    if (-not (Test-Path -LiteralPath $exe)) { $exe = Join-Path $installRoot 'updatedock.exe' }
    Assert-True (Test-Path -LiteralPath $exe) "Tray executable exists: $exe"

    $workerDir = Join-Path $installRoot 'worker'
    foreach ($name in @(
        'UpdateDock.Worker.ps1',
        'UpdateDock.UserWorker.ps1',
        'UpdateDock.Common.psm1',
        'UpdateDock.Hardening.ps1',
        'Initialize-UpdateDock.ps1',
        'WindowsUpdate.ps1',
        'DeviceUpdate.ps1',
        'StoreOffice.ps1'
    )) {
        Assert-True (Test-Path -LiteralPath (Join-Path $workerDir $name)) "Installed worker script $name"
    }

    Assert-True (Test-Path -LiteralPath $configPath) 'ProgramData config.json exists'
    $cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($cfg.settings.checkFrequency -eq 'Weekly') 'config.json checkFrequency is Weekly'
    Assert-True ($cfg.settings.quietHours -eq '07:00-22:00') 'config.json quietHours is 07:00-22:00'
    Assert-True ($cfg.settings.restartMode -eq 'Tonight') 'config.json restartMode is Tonight'
    Assert-True ([bool]$cfg.settings.updateStore) 'config.json updateStore is on'
    Assert-True ([bool]$cfg.settings.updateOffice) 'config.json updateOffice is on'
    Assert-True ([bool]$cfg.settings.updateDrivers) 'config.json updateDrivers is on'

    Assert-DirectoryAcl -Path $dataRoot
    Assert-DirectoryAcl -Path (Join-Path $dataRoot 'logs')
    Assert-DirectoryAcl -Path (Join-Path $dataRoot 'signals') -UsersWrite

    $task = Get-ScheduledTask -TaskName 'UpdateDock-Worker' -ErrorAction SilentlyContinue
    Assert-True ([bool]$task) 'SYSTEM scheduled task UpdateDock-Worker is registered'
    Assert-True ($task.State -ne 'Disabled') 'SYSTEM scheduled task is enabled'
    $taskUser = [string]$task.Principal.UserId
    Assert-True ($taskUser -match 'SYSTEM|S-1-5-18') "Scheduled task principal is SYSTEM (got $taskUser)"

    $runValue = $null
    try { $runValue = (Get-ItemProperty -LiteralPath $runKey -Name 'UpdateDock' -ErrorAction Stop).UpdateDock } catch { $runValue = $null }
    Assert-True (-not [string]::IsNullOrWhiteSpace([string]$runValue)) 'HKLM Run autostart entry UpdateDock exists'
    Assert-True ([string]$runValue -match 'UpdateDock\.exe|updatedock\.exe') 'HKLM Run autostart points at the tray executable'
    $trayTask = Get-ScheduledTask -TaskName 'UpdateDock-Tray' -ErrorAction SilentlyContinue
    Assert-True (-not $trayTask) 'UpdateDock-Tray logon task is absent so autostart cannot spawn a second tray icon'

    Write-Smoke 'Step 3: run the installed worker live'
    Stop-UpdateDockTasks

    $worker = Join-Path $workerDir 'UpdateDock.Worker.ps1'
    $workerOut = Join-Path $LogDir 'worker-live.log'
    $workerErr = Join-Path $LogDir 'worker-live.err.log'
    $pwsh = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    # Start-Process does not quote array arguments, so "C:\Program Files\..." would be split at the space.
    $workerArgs = '-NoProfile -ExecutionPolicy Bypass -File "{0}"' -f $worker
    $workerProc = Start-Process -FilePath $pwsh -ArgumentList $workerArgs -PassThru -NoNewWindow -RedirectStandardOutput $workerOut -RedirectStandardError $workerErr
    $finished = $workerProc.WaitForExit(50 * 60 * 1000)
    if (-not $finished) {
        try { Stop-Process -Id $workerProc.Id -Force -ErrorAction SilentlyContinue } catch {}
        throw 'Installed worker timed out after 50 minutes.'
    }
    $workerCode = [int]$workerProc.ExitCode
    if (Test-Path -LiteralPath $workerOut) { Get-Content -LiteralPath $workerOut | ForEach-Object { Write-Host $_ } }
    $errText = ''
    if (Test-Path -LiteralPath $workerErr) {
        $rawErr = Get-Content -LiteralPath $workerErr -Raw
        if ($null -ne $rawErr) { $errText = [string]$rawErr }
        if ($errText) { Write-Host $errText }
    }
    Assert-True ($workerCode -eq 0) "Installed worker exit code is 0 (got $workerCode)"
    Assert-True (-not ($errText -match '(?i)exception|parsererror|is not recognized')) 'Worker stderr has no unhandled exceptions'
    Assert-True (Test-Path -LiteralPath $statePath) 'Worker wrote state.json'
    $tmpLeft = @(Get-ChildItem -LiteralPath $dataRoot -Filter '*.tmp' -ErrorAction SilentlyContinue)
    Assert-True ($tmpLeft.Count -eq 0) 'Atomic state write left no temp files'

    $schemaScript = Join-Path $repoRoot 'scripts\validate-schemas.mjs'
    & node $schemaScript $statePath
    Assert-True ($LASTEXITCODE -eq 0) 'Live state.json matches state.schema.json'

    $windowsState = Join-Path $dataRoot 'windows-state.json'
    $deviceState = Join-Path $dataRoot 'device-state.json'
    Assert-True (Test-Path -LiteralPath $windowsState) 'Windows Update pass wrote windows-state.json'
    Assert-True (Test-Path -LiteralPath $deviceState) 'Device pass wrote device-state.json'
    $windows = Get-Content -LiteralPath $windowsState -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True (-not [string]::IsNullOrWhiteSpace([string]$windows.status)) 'Windows Update pass wrote a status'
    $device = Get-Content -LiteralPath $deviceState -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($device.vendor -eq 'none') 'OEM device pass no-ops on this runner'
    Assert-True ($device.status -eq 'idle') 'OEM device pass stays idle'
    Assert-True (@($device.queue).Count -eq 0) 'OEM device pass leaves an empty queue'
    Assert-True (-not [bool]$device.failed) 'OEM device pass did not fail'

    Write-Smoke 'Step 4: upgrade-safe config preservation'
    $cfg = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $cfg.settings.checkFrequency = 'Manual'
    $utf8 = New-Object System.Text.UTF8Encoding $false
    [System.IO.File]::WriteAllText($configPath, ($cfg | ConvertTo-Json -Depth 8), $utf8)

    $reinstallCode = Invoke-MsiexecLogged -LogPath $reinstallLog -ArgumentList (@('/i', $MsiPath, '/qn', '/norestart') + $installProps)
    if ($reinstallCode -eq 1638) {
        Write-Smoke 'Same-version msiexec /i returned 1638; forcing REINSTALL=ALL so Initialize runs again'
        $reinstallCode = Invoke-MsiexecLogged -LogPath $reinstallLog -ArgumentList (@(
            '/i', $MsiPath, '/qn', '/norestart', 'REINSTALL=ALL', 'REINSTALLMODE=amus'
        ) + $installProps)
    }
    if (-not (Test-MsiSuccess $reinstallCode)) { Show-MsiLogTail -Path $reinstallLog }
    Assert-True (Test-MsiSuccess $reinstallCode) "msiexec reinstall succeeded (got $reinstallCode)"
    $kept = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($kept.settings.checkFrequency -eq 'Manual') 'Upgrade kept Manual checkFrequency and did not overwrite config.json'

    Write-Smoke 'Step 5: clean uninstall'
    Copy-SmokeLogs -Destination (Join-Path $LogDir 'programdata-logs')
    $uninstallCode = Invoke-MsiexecLogged -LogPath $uninstallLog -ArgumentList @(
        '/x', $MsiPath, '/qn', '/norestart'
    )
    if (-not (Test-MsiSuccess $uninstallCode)) { Show-MsiLogTail -Path $uninstallLog }
    Assert-True (Test-MsiSuccess $uninstallCode) "msiexec uninstall succeeded (got $uninstallCode)"
    $goneTask = Get-ScheduledTask -TaskName 'UpdateDock-Worker' -ErrorAction SilentlyContinue
    Assert-True (-not $goneTask) 'Scheduled task UpdateDock-Worker was removed'
    $runAfter = $null
    try { $runAfter = (Get-ItemProperty -LiteralPath $runKey -Name 'UpdateDock' -ErrorAction Stop).UpdateDock } catch { $runAfter = $null }
    Assert-True ([string]::IsNullOrWhiteSpace([string]$runAfter)) 'HKLM Run autostart entry was removed'

    Write-Smoke 'Live MSI and worker smoke test passed'
    exit 0
} catch {
    Write-Smoke "FAILED: $($_.Exception.Message)"
    Copy-SmokeLogs -Destination (Join-Path $LogDir 'programdata-logs')
    if (Test-Path -LiteralPath $installLog) { Write-Smoke "Install log: $installLog" }
    throw
}
