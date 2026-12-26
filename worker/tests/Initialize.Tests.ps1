#Requires -Version 5.1
BeforeAll {
    $script:WorkerRoot = Split-Path $PSScriptRoot -Parent
    $script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("updatedock-init-" + [guid]::NewGuid().ToString('n'))
}

AfterAll {
    if (Test-Path $script:TempRoot) {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Initialize-UpdateDock' {
    It 'creates ProgramData layout and an upgrade-safe config' {
        $data = Join-Path $script:TempRoot 'data'
        $install = Join-Path $script:TempRoot 'app'
        New-Item -ItemType Directory -Path $install -Force | Out-Null
        & (Join-Path $script:WorkerRoot 'Initialize-UpdateDock.ps1') -InstallRoot $install -DataRoot $data -SkipTask -AppEngine 'Standalone' -CheckFrequency 'Weekly' -QuietHours '07:00-22:00' -RestartMode 'Tonight' -AutoStart '1'
        Test-Path (Join-Path $data 'config.json') | Should -BeTrue
        Test-Path (Join-Path $data 'logs') | Should -BeTrue
        $cfg = Get-Content (Join-Path $data 'config.json') -Raw | ConvertFrom-Json
        $cfg.settings.appEngine | Should -Be 'Standalone'
        $cfg.settings.checkFrequency | Should -Be 'Weekly'
        $cfg.settings.restartMode | Should -Be 'Tonight'
        $cfg.settings.updateStore | Should -BeTrue
        $cfg.settings.updateOffice | Should -BeTrue
        $cfg.settings.updateDrivers | Should -BeTrue
        $cfg.settings.includeStoreOffice | Should -Be 'On'
        $cfg.settings.driversFirmware | Should -Be 'Automatic'

        $cfg | Add-Member -NotePropertyName kept -NotePropertyValue $true -Force
        ($cfg | ConvertTo-Json -Depth 8) | Set-Content (Join-Path $data 'config.json')
        & (Join-Path $script:WorkerRoot 'Initialize-UpdateDock.ps1') -InstallRoot $install -DataRoot $data -SkipTask
        (Get-Content (Join-Path $data 'config.json') -Raw) | Should -Match 'kept'
        $upgraded = Get-Content (Join-Path $data 'config.json') -Raw | ConvertFrom-Json
        $upgraded.settings.updateStore | Should -BeTrue
        $upgraded.settings.driversFirmware | Should -Be 'Automatic'
    }

    It 'honours MSI Store, Office, and driver properties' {
        $data = Join-Path $script:TempRoot 'flags'
        $install = Join-Path $script:TempRoot 'app-flags'
        New-Item -ItemType Directory -Path $install -Force | Out-Null
        & (Join-Path $script:WorkerRoot 'Initialize-UpdateDock.ps1') -InstallRoot $install -DataRoot $data -SkipTask -UpdateStore '0' -UpdateOffice '0' -UpdateDrivers '0'
        $cfg = Get-Content (Join-Path $data 'config.json') -Raw | ConvertFrom-Json
        $cfg.settings.updateStore | Should -BeFalse
        $cfg.settings.updateOffice | Should -BeFalse
        $cfg.settings.updateDrivers | Should -BeFalse
        $cfg.settings.includeStoreOffice | Should -Be 'Off'
        $cfg.settings.driversFirmware | Should -Be 'Off'
    }

    It 'cleans ProgramData on uninstall' {
        $data = Join-Path $script:TempRoot 'gone'
        New-Item -ItemType Directory -Path $data -Force | Out-Null
        Set-Content (Join-Path $data 'config.json') '{}'
        & (Join-Path $script:WorkerRoot 'Initialize-UpdateDock.ps1') -DataRoot $data -Uninstall -SkipTask
        Test-Path $data | Should -BeFalse
    }
}

Describe 'Windows Update helpers' {
    It 'writes a quiet state file when the agent is unavailable or a live scan finds work' {
        $data = Join-Path $script:TempRoot 'wu'
        & (Join-Path $script:WorkerRoot 'WindowsUpdate.ps1') -Root $data
        $statePath = Join-Path $data 'windows-state.json'
        Test-Path $statePath | Should -BeTrue
        $state = Get-Content $statePath -Raw | ConvertFrom-Json
        $allowed = @('up_to_date', 'updating', 'restart_tonight', 'deferred')
        $allowed | Should -Contain $state.status
        if ($env:OS -ne 'Windows_NT') {
            $state.status | Should -Be 'up_to_date'
        }
        $log = Join-Path $data 'logs\windows-update.log'
        if ($state.failed) {
            Test-Path $log | Should -BeTrue
            $state.status | Should -Be 'up_to_date'
        }
    }
}

Describe 'Device and Store/Office quiet no-op' {
    It 'writes an idle Device state on a virtual machine' {
        $data = Join-Path $script:TempRoot 'device-vm'
        & (Join-Path $script:WorkerRoot 'DeviceUpdate.ps1') -Root $data -Manufacturer 'VMware, Inc.'
        $state = Get-Content (Join-Path $data 'device-state.json') -Raw | ConvertFrom-Json
        $state.status | Should -Be 'idle'
        @($state.queue).Count | Should -Be 0
        $state.failed | Should -BeFalse
    }

    It 'writes an idle Device state for Dell when the tool is missing' {
        $data = Join-Path $script:TempRoot 'device-dell'
        & (Join-Path $script:WorkerRoot 'DeviceUpdate.ps1') -Root $data -Manufacturer 'Dell Inc.' -Install
        $state = Get-Content (Join-Path $data 'device-state.json') -Raw | ConvertFrom-Json
        $state.vendor | Should -Be 'dell'
        $state.status | Should -Be 'idle'
        @($state.queue).Count | Should -Be 0
    }

    It 'writes an idle Device state for Lenovo when the module is missing' {
        $data = Join-Path $script:TempRoot 'device-lenovo'
        & (Join-Path $script:WorkerRoot 'DeviceUpdate.ps1') -Root $data -Manufacturer 'LENOVO' -Install
        $state = Get-Content (Join-Path $data 'device-state.json') -Raw | ConvertFrom-Json
        $state.vendor | Should -Be 'lenovo'
        @($state.queue).Count | Should -Be 0
    }

    It 'writes an idle Device state for HP when the tool is missing' {
        $data = Join-Path $script:TempRoot 'device-hp'
        & (Join-Path $script:WorkerRoot 'DeviceUpdate.ps1') -Root $data -Manufacturer 'HP' -Install
        $state = Get-Content (Join-Path $data 'device-state.json') -Raw | ConvertFrom-Json
        $state.vendor | Should -Be 'hp'
        @($state.queue).Count | Should -Be 0
    }

    It 'writes a quiet Store and Office state when tools are unavailable' {
        $data = Join-Path $script:TempRoot 'store-office'
        & (Join-Path $script:WorkerRoot 'StoreOffice.ps1') -Root $data
        $state = Get-Content (Join-Path $data 'store-office-state.json') -Raw | ConvertFrom-Json
        @($state.queue).Count | Should -Be 0
        $state.failed | Should -BeFalse
    }
}
