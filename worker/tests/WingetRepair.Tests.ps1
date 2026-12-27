#Requires -Version 5.1
BeforeAll {
    $script:Module = Join-Path (Split-Path $PSScriptRoot -Parent) 'UpdateDock.Common.psm1'
    Import-Module $script:Module -Force
    $script:WorkerRoot = Split-Path $PSScriptRoot -Parent
    $script:TempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("updatedock-winget-" + [guid]::NewGuid().ToString('n'))
    New-Item -ItemType Directory -Path $script:TempRoot -Force | Out-Null
}

AfterAll {
    if (Test-Path $script:TempRoot) {
        Remove-Item -LiteralPath $script:TempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'winget source agreements' {
    It 'passes --accept-source-agreements on every winget source and upgrade invocation' {
        $hardening = Get-Content -LiteralPath (Join-Path $script:WorkerRoot 'UpdateDock.Hardening.ps1') -Raw
        $hardening | Should -Match "source', 'update', '--accept-source-agreements'"
        $hardening | Should -Match "--accept-source-agreements"
        $hardening | Should -Match "--accept-package-agreements"
        $hardening | Should -Match "'upgrade',\s*'--id'"
    }
}

Describe 'winget repair helpers' {
    It 'treats a missing stamp as due and a fresh stamp as not due' {
        $root = Join-Path $script:TempRoot 'stamp'
        $null = Initialize-UpdateDockDirectories -Root $root
        Test-UpdateDockWingetRepairDue -Root $root | Should -BeTrue
        Set-UpdateDockWingetRepairStamp -Root $root -Result 'missing'
        Test-UpdateDockWingetRepairDue -Root $root | Should -BeFalse
    }

    It 'returns quickly and stays idempotent when winget cannot be repaired on this host' {
        $root = Join-Path $script:TempRoot 'repair'
        $null = Initialize-UpdateDockDirectories -Root $root
        $first = Repair-UpdateDockWinget -Root $root -TimeoutSec 30
        $second = Repair-UpdateDockWinget -Root $root -TimeoutSec 30
        if ($env:OS -ne 'Windows_NT') {
            $first | Should -BeNullOrEmpty
            $second | Should -BeNullOrEmpty
        }
        if ($first) { $second | Should -Be $first }
    }
}

Describe 'Worker check-status strings' {
    It 'keeps worker check-status strings ASCII so Windows PowerShell 5.1 cannot emit mojibake' {
        $files = @(
            Get-ChildItem -LiteralPath $script:WorkerRoot -File -Filter '*.ps1'
            Get-ChildItem -LiteralPath $script:WorkerRoot -File -Filter '*.psm1'
        )
        $files.Count | Should -BeGreaterThan 0
        foreach ($file in $files) {
            $text = [System.IO.File]::ReadAllText($file.FullName)
            $text | Should -Not -Match 'â€'
            $text | Should -Not -Match ([string][char]0x2026)
            $matches = [regex]::Matches($text, "Checking [^'\r\n]+")
            foreach ($m in $matches) {
                foreach ($ch in $m.Value.ToCharArray()) {
                    [int][char]$ch | Should -BeLessOrEqual 127
                }
            }
        }
        $worker = [System.IO.File]::ReadAllText((Join-Path $script:WorkerRoot 'UpdateDock.Worker.ps1'))
        $worker | Should -Match "Checking apps\.\.\."
        $worker | Should -Match "Checking Store\.\.\."
        $worker | Should -Match "Checking Office\.\.\."
        $worker | Should -Match "Checking Windows updates\.\.\."
        $worker | Should -Match "Checking drivers\.\.\."
        $worker | Should -Match "Checking for updates\.\.\."
    }
}
