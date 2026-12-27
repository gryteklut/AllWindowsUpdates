#Requires -Version 5.1
BeforeAll {
    $script:Module = Join-Path (Split-Path $PSScriptRoot -Parent) 'UpdateDock.Common.psm1'
    Import-Module $script:Module -Force
    $script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("updatedock-test-" + [guid]::NewGuid().ToString('n'))
}

AfterAll {
    if (Test-Path $script:TempRoot) {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Policy allowlist / blocklist' {
    It 'allows packages that are not on the blocklist' {
        $policy = [pscustomobject]@{
            mode = 'blocklist'
            allowlist = @()
            blocklist = @('Microsoft.WindowsStore')
        }
        Test-UpdateDockPackageAllowed -PackageId 'Mozilla.Firefox' -Policy $policy | Should -BeTrue
        Test-UpdateDockPackageAllowed -PackageId 'Microsoft.WindowsStore' -Policy $policy | Should -BeFalse
    }

    It 'honours allowlist mode' {
        $policy = [pscustomobject]@{
            mode = 'allowlist'
            allowlist = @('Mozilla.Firefox', 'Google.Chrome')
            blocklist = @()
        }
        Test-UpdateDockPackageAllowed -PackageId 'Mozilla.Firefox' -Policy $policy | Should -BeTrue
        Test-UpdateDockPackageAllowed -PackageId 'VideoLAN.VLC' -Policy $policy | Should -BeFalse
    }
}

Describe 'Process map' {
    It 'maps Chrome and Firefox to known process names' {
        (Get-UpdateDockProcessNames -PackageId 'Google.Chrome') -contains 'chrome' | Should -BeTrue
        (Get-UpdateDockProcessNames -PackageId 'Mozilla.Firefox') -contains 'firefox' | Should -BeTrue
    }
}

Describe 'Winget table parser' {
    It 'parses a standard winget upgrade table' {
        $text = @"
Name                 Id                           Version      Available    Source
---------------------------------------------------------------------------------
Mozilla Firefox      Mozilla.Firefox              133.0        134.0        winget
Google Chrome        Google.Chrome                131.0.6778.86 132.0.6834.84 winget
2 upgrades available.
"@
        $rows = @(ConvertFrom-UpdateDockWingetTable -Text $text)
        $rows.Count | Should -Be 2
        $rows[0].Id | Should -Be 'Mozilla.Firefox'
        $rows[0].AvailableVersion | Should -Be '134.0'
        $rows[1].Id | Should -Be 'Google.Chrome'
    }
}

Describe 'Atomic state write' {
    It 'writes readable JSON without leaving a temp file' {
        $paths = Initialize-UpdateDockDirectories -Root $script:TempRoot
        $state = New-UpdateDockState -OverallStatus 'up_to_date' -WingetPath 'C:\winget.exe'
        Write-UpdateDockAtomicJson -Path $paths.State -Object $state
        Test-Path $paths.State | Should -BeTrue
        $read = Read-UpdateDockJson -Path $paths.State
        $read.overallStatus | Should -Be 'up_to_date'
        $read.schemaVersion | Should -Be 1
        @(Get-ChildItem $paths.Root -Filter '*.tmp').Count | Should -Be 0
    }
}

Describe 'Overall status' {
    It 'reports updating when the queue is active' {
        $q = @([pscustomobject]@{ status = 'downloading' })
        Get-UpdateDockOverallStatus -Queue $q -Waiting @() -History @() | Should -Be 'updating'
    }
    It 'keeps updating while a completed row is still on screen' {
        $q = @([pscustomobject]@{ status = 'completed' })
        Get-UpdateDockOverallStatus -Queue $q -Waiting @() -History @() | Should -Be 'updating'
    }
    It 'keeps a quiet status when apps are open' {
        $w = @([pscustomobject]@{ packageId = 'Google.Chrome' })
        Get-UpdateDockOverallStatus -Queue @() -Waiting $w -History @() | Should -Be 'up_to_date'
    }
    It 'never reports a user-facing failure' {
        $q = @([pscustomobject]@{ status = 'failed' })
        Get-UpdateDockOverallStatus -Queue $q -Waiting @() -History @() | Should -Be 'up_to_date'
        Get-UpdateDockUserFacingStatus -Status 'error' | Should -Be 'up_to_date'
    }
    It 'reports up_to_date when idle' {
        Get-UpdateDockOverallStatus -Queue @() -Waiting @() -History @() | Should -Be 'up_to_date'
    }
}

Describe 'Hidden deferral default' {
    It 'treats missing hiddenDeferral as enabled' {
        $paths = Initialize-UpdateDockDirectories -Root $script:TempRoot
        $cfg = Get-UpdateDockDefaultConfig
        $cfg.policy.PSObject.Properties.Remove('hiddenDeferral')
        Write-UpdateDockAtomicJson -Path $paths.Config -Object $cfg
        $loaded = Get-UpdateDockConfig -Root $paths.Root
        $loaded.policy.hiddenDeferral | Should -BeTrue
    }

    It 'hides automatic waiting items from visible status' {
        $waiting = @(
            [pscustomobject]@{ packageId = 'Google.Chrome'; hidden = $true }
            [pscustomobject]@{ packageId = 'Mozilla.Firefox'; hidden = $false }
        )
        $visible = @(Get-UpdateDockVisibleWaiting -Waiting $waiting)
        $visible.Count | Should -Be 1
        $visible[0].packageId | Should -Be 'Mozilla.Firefox'
        Get-UpdateDockOverallStatus -Queue @() -Waiting @(Get-UpdateDockVisibleWaiting -Waiting @($waiting[0])) -History @() | Should -Be 'up_to_date'
    }
}

Describe 'Device vendor and friendly names' {
    It 'maps Dell, Lenovo, and HP and ignores virtual machines' {
        Get-UpdateDockDeviceVendor -Manufacturer 'Dell Inc.' | Should -Be 'dell'
        Get-UpdateDockDeviceVendor -Manufacturer 'LENOVO' | Should -Be 'lenovo'
        Get-UpdateDockDeviceVendor -Manufacturer 'HP' | Should -Be 'hp'
        Get-UpdateDockDeviceVendor -Manufacturer 'Hewlett-Packard' | Should -Be 'hp'
        Get-UpdateDockDeviceVendor -Manufacturer 'VMware, Inc.' | Should -Be 'none'
        Get-UpdateDockDeviceVendor -Manufacturer 'innotek GmbH' | Should -Be 'none'
        Get-UpdateDockDeviceVendor -Manufacturer 'QEMU' | Should -Be 'none'
        Get-UpdateDockDeviceVendor -Manufacturer 'Microsoft Corporation' | Should -Be 'none'
    }

    It 'translates driver and firmware titles into everyday names' {
        ConvertTo-UpdateDockDeviceName -RawName 'Dell Dock Firmware Update' | Should -Be 'Dock firmware'
        ConvertTo-UpdateDockDeviceName -RawName 'Intel Wi-Fi 6 AX201 Driver' | Should -Be 'Wi-Fi driver'
        ConvertTo-UpdateDockDeviceName -RawName 'System BIOS Update' | Should -Be 'System firmware'
        ConvertTo-UpdateDockDeviceName -RawName 'Unknown package' | Should -Be 'Device update'
    }
}

Describe 'Microsoft 365 update arguments' {
    It 'never asks Office to shut down open apps' {
        $args = @(Get-UpdateDockOfficeUpdateArgs)
        $args | Should -Contain '/update'
        $args | Should -Contain 'user'
        $args | Should -Contain 'displaylevel=false'
        $args | Should -Contain 'forceappshutdown=false'
        $args | Should -Not -Contain 'forceappshutdown=true'
    }
}

Describe 'Store catalog source' {
    It 'passes the Microsoft Store source through winget helpers' {
        $module = Get-Content -LiteralPath $script:Module -Raw
        $hardening = Get-Content -LiteralPath (Join-Path (Split-Path $PSScriptRoot -Parent) 'UpdateDock.Hardening.ps1') -Raw
        ($module + $hardening) | Should -Match '--source'
        $store = Get-Content -LiteralPath (Join-Path (Split-Path $PSScriptRoot -Parent) 'StoreOffice.ps1') -Raw
        $store | Should -Match "Source 'msstore'"
        $store | Should -Match 'Microsoft 365'
        $store | Should -Match 'forceappshutdown=false|Get-UpdateDockOfficeUpdateArgs'
    }
}

Describe 'Check status text' {
    It 'writes a live checking phrase into state.json' {
        $root = Join-Path $script:TempRoot 'check-status'
        $paths = Initialize-UpdateDockDirectories -Root $root
        Set-UpdateDockCheckStatus -Root $paths.Root -Phase 'apps' -Text 'Checking apps...'
        $state = Read-UpdateDockJson -Path $paths.State
        $state.overallStatus | Should -Be 'checking'
        $state.checkPhase | Should -Be 'apps'
        $state.checkStatusText | Should -Be 'Checking apps...'
    }
}

Describe 'User settings persistence' {
    It 'merges signals/user-settings.json on top of config.json' {
        $root = Join-Path $script:TempRoot 'user-settings'
        $paths = Initialize-UpdateDockDirectories -Root $root
        $cfg = Get-UpdateDockDefaultConfig
        $cfg.settings.restartMode = 'Tonight'
        Write-UpdateDockAtomicJson -Path $paths.Config -Object $cfg
        $saved = [pscustomobject]@{
            restartMode = 'AskMe'
            appsSchedule = 'Manual'
            checkFrequency = 'Weekly'
            quietHours = '07:00-22:00'
            deferUpdates = '1day'
        }
        Write-UpdateDockAtomicJson -Path (Join-Path $paths.Signals 'user-settings.json') -Object $saved
        $loaded = Get-UpdateDockConfig -Root $paths.Root
        $loaded.settings.restartMode | Should -Be 'AskMe'
        $loaded.settings.appsSchedule | Should -Be 'Manual'
        $loaded.settings.checkFrequency | Should -Be 'Weekly'
        $loaded.schedule.intervalHours | Should -Be 168
        $loaded.schedule.quietHours.start | Should -Be '07:00'
        $loaded.settings.deferUpdates | Should -Be '1day'
    }
}

Describe 'killRunningApps is forced off' {
    It 'never honours a tampered kill flag' {
        $paths = Initialize-UpdateDockDirectories -Root $script:TempRoot
        $cfg = Get-UpdateDockDefaultConfig
        $cfg.policy.killRunningApps = $true
        Write-UpdateDockAtomicJson -Path $paths.Config -Object $cfg
        $loaded = Get-UpdateDockConfig -Root $paths.Root
        $loaded.policy.killRunningApps | Should -BeFalse
    }
}
