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

        $cfg | Add-Member -NotePropertyName kept -NotePropertyValue $true -Force
        ($cfg | ConvertTo-Json -Depth 8) | Set-Content (Join-Path $data 'config.json')
        & (Join-Path $script:WorkerRoot 'Initialize-UpdateDock.ps1') -InstallRoot $install -DataRoot $data -SkipTask
        (Get-Content (Join-Path $data 'config.json') -Raw) | Should -Match 'kept'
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
    It 'writes a quiet state file when the agent is unavailable' {
        $data = Join-Path $script:TempRoot 'wu'
        & (Join-Path $script:WorkerRoot 'WindowsUpdate.ps1') -Root $data
        $statePath = Join-Path $data 'windows-state.json'
        Test-Path $statePath | Should -BeTrue
        $state = Get-Content $statePath -Raw | ConvertFrom-Json
        $state.status | Should -Be 'up_to_date'
        $log = Join-Path $data 'logs\windows-update.log'
        if ($state.failed) {
            Test-Path $log | Should -BeTrue
        }
    }
}
