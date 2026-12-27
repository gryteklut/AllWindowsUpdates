#Requires -Version 5.1
<#
.SYNOPSIS
    MSI deferred SYSTEM custom action. Creates ProgramData, ACLs, upgrade-safe config,
    a unified SYSTEM scheduled task, and optional tray autostart.
#>
[CmdletBinding()]
param(
    [string]$InstallRoot = $(if ($env:ProgramFiles) { Join-Path $env:ProgramFiles 'UpdateDock' } else { 'C:\Program Files\UpdateDock' }),
    [string]$DataRoot = 'C:\ProgramData\UpdateDock',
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
    [switch]$Uninstall,
    [switch]$SkipTask
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$tempRoot = [System.IO.Path]::GetTempPath()
if ($env:SystemRoot) { $tempRoot = Join-Path $env:SystemRoot 'Temp' }
$initLog = Join-Path $tempRoot 'UpdateDock-init.log'
function Write-InitLog {
    param([string]$Message)
    try {
        Add-Content -LiteralPath $initLog -Value ("[{0}] {1}" -f [datetime]::UtcNow.ToString('s'), $Message) -Encoding UTF8
    } catch {}
}

trap {
    try {
        Add-Content -LiteralPath $initLog -Value ("[{0}] {1}" -f [datetime]::UtcNow.ToString('s'), $_.Exception.Message) -Encoding UTF8
    } catch {}
    break
}

$propsFile = Join-Path $tempRoot 'UpdateDock-install.json'
if (-not $Uninstall -and (Test-Path -LiteralPath $propsFile)) {
    try {
        $msiProps = Get-Content -LiteralPath $propsFile -Raw -Encoding UTF8 | ConvertFrom-Json
        if (-not $PSBoundParameters.ContainsKey('AppEngine') -and $msiProps.AppEngine) { $AppEngine = [string]$msiProps.AppEngine }
        if (-not $PSBoundParameters.ContainsKey('CheckFrequency') -and $msiProps.CheckFrequency) { $CheckFrequency = [string]$msiProps.CheckFrequency }
        if (-not $PSBoundParameters.ContainsKey('QuietHours') -and $msiProps.QuietHours) { $QuietHours = [string]$msiProps.QuietHours }
        if (-not $PSBoundParameters.ContainsKey('RestartMode') -and $msiProps.RestartMode) { $RestartMode = [string]$msiProps.RestartMode }
        if (-not $PSBoundParameters.ContainsKey('AutoStart') -and $msiProps.AutoStart) { $AutoStart = [string]$msiProps.AutoStart }
        if (-not $PSBoundParameters.ContainsKey('UpdateStore') -and $msiProps.UpdateStore) { $UpdateStore = [string]$msiProps.UpdateStore }
        if (-not $PSBoundParameters.ContainsKey('UpdateOffice') -and $msiProps.UpdateOffice) { $UpdateOffice = [string]$msiProps.UpdateOffice }
        if (-not $PSBoundParameters.ContainsKey('UpdateDrivers') -and $msiProps.UpdateDrivers) { $UpdateDrivers = [string]$msiProps.UpdateDrivers }
        Write-InitLog "Loaded MSI properties CheckFrequency=$CheckFrequency QuietHours=$QuietHours RestartMode=$RestartMode"
    } catch {
        Write-InitLog "Could not read MSI properties: $($_.Exception.Message)"
    }
}

if ((Split-Path $PSScriptRoot -Leaf) -eq 'worker' -and -not $PSBoundParameters.ContainsKey('InstallRoot')) {
    $InstallRoot = Split-Path $PSScriptRoot -Parent
}
if ($InstallRoot) {
    $InstallRoot = $InstallRoot.TrimEnd('\')
    if ($InstallRoot.EndsWith('\.') -or $InstallRoot.EndsWith('.')) {
        $InstallRoot = $InstallRoot.TrimEnd('.').TrimEnd('\')
    }
}
Write-InitLog "InstallRoot=$InstallRoot Uninstall=$Uninstall"

$modulePath = Join-Path $PSScriptRoot 'UpdateDock.Common.psm1'
if (-not (Test-Path -LiteralPath $modulePath)) {
    $modulePath = Join-Path (Join-Path $InstallRoot 'worker') 'UpdateDock.Common.psm1'
}
Import-Module $modulePath -Force

$taskName = 'UpdateDock-Worker'
$uiTask = 'UpdateDock-Tray'
$userTask = 'UpdateDock-UserWorker'

function Set-UpdateDockAcl {
    param(
        [Parameter(Mandatory)][string]$Path,
        [switch]$UsersWrite
    )
    if (-not (Test-Path -LiteralPath $Path)) { return }
    try {
        $acl = New-Object System.Security.AccessControl.DirectorySecurity
        $acl.SetAccessRuleProtection($true, $false)
        $system = New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-18'
        $admins = New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-32-544'
        $users  = New-Object System.Security.Principal.SecurityIdentifier 'S-1-5-32-545'
        $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
        $prop = [System.Security.AccessControl.PropagationFlags]::None
        $allow = [System.Security.AccessControl.AccessControlType]::Allow
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($system, 'FullControl', $inherit, $prop, $allow)))
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($admins, 'FullControl', $inherit, $prop, $allow)))
        if ($UsersWrite) {
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($users, 'Modify', $inherit, $prop, $allow)))
        } else {
            $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($users, 'ReadAndExecute', $inherit, $prop, $allow)))
        }
        Set-Acl -LiteralPath $Path -AclObject $acl
    } catch {
        # Tests on non-Windows or restricted hosts skip ACL changes.
    }
}

$runKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'
$runName = 'UpdateDock'

if ($Uninstall) {
    foreach ($name in @($taskName, $uiTask, $userTask)) {
        try {
            Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
        } catch {}
    }
    try {
        if (Test-Path -LiteralPath $runKey) {
            Remove-ItemProperty -LiteralPath $runKey -Name $runName -ErrorAction SilentlyContinue
        }
    } catch {}
    if (Test-Path -LiteralPath $DataRoot) {
        Remove-Item -LiteralPath $DataRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
    exit 0
}

$paths = Initialize-UpdateDockDirectories -Root $DataRoot
$webviewRoot = Join-Path $paths.Root 'WebView2'
if (-not (Test-Path -LiteralPath $webviewRoot)) {
    New-Item -ItemType Directory -Path $webviewRoot -Force | Out-Null
}
Set-UpdateDockAcl -Path $paths.Root
Set-UpdateDockAcl -Path $paths.Logs
Set-UpdateDockAcl -Path $paths.Signals -UsersWrite
Set-UpdateDockAcl -Path $webviewRoot -UsersWrite

$configDest = $paths.Config
if (-not (Test-Path -LiteralPath $configDest)) {
    $cfg = Get-UpdateDockDefaultConfig
    $quietStart = '08:00'
    $quietEnd = '18:00'
    $quietEnabled = $true
    if ($QuietHours -eq '07:00-22:00') { $quietStart = '07:00'; $quietEnd = '22:00' }
    if ($QuietHours -eq 'AlwaysAsk') { $quietEnabled = $false }
    $interval = 24
    if ($CheckFrequency -eq 'Weekly') { $interval = 168 }
    if ($CheckFrequency -eq 'Manual') { $interval = 168 }
    $storeOn = ($UpdateStore -eq '1')
    $officeOn = ($UpdateOffice -eq '1')
    $driversOn = ($UpdateDrivers -eq '1')
    $cfg | Add-Member -NotePropertyName settings -NotePropertyValue ([pscustomobject]@{
        appsSchedule       = 'Automatic'
        checkFrequency     = $CheckFrequency
        quietHours         = $QuietHours
        restartMode        = $RestartMode
        deferUpdates       = 'Off'
        appEngine          = $AppEngine
        autoStart          = ($AutoStart -eq '1')
        includeStoreOffice = $(if ($storeOn -and $officeOn) { 'On' } else { 'Off' })
        driversFirmware    = $(if ($driversOn) { 'Automatic' } else { 'Off' })
        updateStore        = $storeOn
        updateOffice       = $officeOn
        updateDrivers      = $driversOn
    }) -Force
    if ($cfg.schedule) {
        $cfg.schedule.intervalHours = $interval
        $cfg.schedule.quietHours.enabled = $quietEnabled
        $cfg.schedule.quietHours.start = $quietStart
        $cfg.schedule.quietHours.end = $quietEnd
        $cfg.schedule.runAtStartup = ($AutoStart -eq '1')
    }
    Write-UpdateDockAtomicJson -Path $configDest -Object $cfg
} else {
    $existing = Get-UpdateDockConfig -Root $DataRoot
    $existing = Merge-UpdateDockUserSettings -Config $existing -Root $DataRoot
    Write-UpdateDockAtomicJson -Path $configDest -Object $existing
}

try {
    $winget = Repair-UpdateDockWinget -Root $DataRoot
    if ($winget) {
        Write-InitLog "winget ready: $winget"
    } else {
        Write-InitLog 'winget.exe is not available yet; the worker will retry later.'
    }
} catch {
    Write-InitLog "winget repair skipped: $($_.Exception.Message)"
}

if (-not $SkipTask) {
    $pwsh = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $worker = Join-Path $InstallRoot 'worker\UpdateDock.Worker.ps1'
    if (-not (Test-Path -LiteralPath $worker)) {
        $worker = Join-Path $PSScriptRoot 'UpdateDock.Worker.ps1'
    }
    $arg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$worker`""
    $action = New-ScheduledTaskAction -Execute $pwsh -Argument $arg
    $startup = New-ScheduledTaskTrigger -AtStartup
    $hours = 24
    if ($CheckFrequency -eq 'Weekly') { $hours = 168 }
    # Omit RepetitionDuration so the task repeats indefinitely. TimeSpan.MaxValue becomes
    # Duration:P99999999DT23H59M59S, which Task Scheduler rejects as out of range.
    $repeat = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(15) -RepetitionInterval (New-TimeSpan -Hours $hours)
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $taskSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 2)
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger @($startup, $repeat) -Principal $principal -Settings $taskSettings -Force | Out-Null
    try {
        $taskService = New-Object -ComObject 'Schedule.Service'
        $taskService.Connect()
        $registered = $taskService.GetFolder('\').GetTask($taskName)
        # Allow the signed-in user to start a check from the tray without elevation.
        $registered.SetSecurityDescriptor('D:(A;;FA;;;BA)(A;;FA;;;SY)(A;;GRGX;;;AU)', 0)
    } catch {
        Write-InitLog "Could not grant Users run access on ${taskName}: $($_.Exception.Message)"
    }

    $userWorker = Join-Path $InstallRoot 'worker\UpdateDock.UserWorker.ps1'
    if (-not (Test-Path -LiteralPath $userWorker)) {
        $userWorker = Join-Path $PSScriptRoot 'UpdateDock.UserWorker.ps1'
    }
    if (Test-Path -LiteralPath $userWorker) {
        $userArg = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$userWorker`""
        $userAction = New-ScheduledTaskAction -Execute $pwsh -Argument $userArg
        $userTrigger = New-ScheduledTaskTrigger -AtLogOn
        $userPrincipal = New-ScheduledTaskPrincipal -GroupId 'Users' -RunLevel Limited
        $userSettings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 2)
        Register-ScheduledTask -TaskName $userTask -Action $userAction -Trigger $userTrigger -Principal $userPrincipal -Settings $userSettings -Force | Out-Null
    }

    # HKLM Run is the single tray autostart path. A second UpdateDock-Tray logon
    # task used to launch another process and produced duplicate tray icons.
    try {
        Unregister-ScheduledTask -TaskName $uiTask -Confirm:$false -ErrorAction SilentlyContinue
    } catch {}

    if ($AutoStart -eq '1') {
        $desktopExe = Join-Path $InstallRoot 'UpdateDock.exe'
        if (-not (Test-Path -LiteralPath $desktopExe)) {
            $desktopExe = Join-Path $InstallRoot 'updatedock.exe'
        }
        if (Test-Path -LiteralPath $desktopExe) {
            try {
                if (-not (Test-Path -LiteralPath $runKey)) {
                    New-Item -Path $runKey -Force | Out-Null
                }
                New-ItemProperty -LiteralPath $runKey -Name $runName -Value ('"' + $desktopExe + '"') -PropertyType String -Force | Out-Null
            } catch {}
        }
    } else {
        try {
            if (Test-Path -LiteralPath $runKey) {
                Remove-ItemProperty -LiteralPath $runKey -Name $runName -ErrorAction SilentlyContinue
            }
        } catch {}
    }
}

exit 0
