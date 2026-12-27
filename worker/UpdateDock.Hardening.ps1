#Requires -Version 5.1
<#
.SYNOPSIS
    Reliability, security, and Windows 11 edge-case helpers for the standalone worker.
.NOTES
    Windows PowerShell 5.1 compatible. Dot-sourced by UpdateDock.Common.psm1.
#>

$script:UpdateDockPackageIdPattern = '^[A-Za-z0-9][A-Za-z0-9._+-]{0,127}$'
$script:UpdateDockPolicyTokenPattern = '^[A-Za-z0-9*][A-Za-z0-9._+*?-]{0,127}$'
$script:UpdateDockUserScopeIds = @(
    'SlackTechnologies.Slack',
    'Discord.Discord',
    'Spotify.Spotify'
)

function Test-UpdateDockPackageId {
    [CmdletBinding()]
    param([string]$PackageId)
    if ([string]::IsNullOrWhiteSpace($PackageId)) { return $false }
    $id = $PackageId.Trim()
    if ($id.Contains('..')) { return $false }
    return [bool]($id -match $script:UpdateDockPackageIdPattern)
}

function Test-UpdateDockPolicyToken {
    [CmdletBinding()]
    param([string]$Token)
    if ([string]::IsNullOrWhiteSpace($Token)) { return $false }
    $value = $Token.Trim()
    if ($value.Contains('..')) { return $false }
    return [bool]($value -match $script:UpdateDockPolicyTokenPattern)
}

function Protect-UpdateDockPolicyList {
    [CmdletBinding()]
    param($List)
    $out = @()
    foreach ($item in @($List)) {
        if ($null -eq $item) { continue }
        $token = ([string]$item).Trim()
        if (Test-UpdateDockPolicyToken -Token $token) { $out += $token }
    }
    return $out
}

function Test-UpdateDockHttpsUrl {
    [CmdletBinding()]
    param([string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url)) { return $false }
    try {
        $uri = [uri]$Url.Trim()
        if (-not $uri.IsAbsoluteUri) { return $false }
        return ($uri.Scheme -eq 'https')
    } catch {
        return $false
    }
}

function Get-UpdateDockSafeFileToken {
    [CmdletBinding()]
    param([string]$Value)
    $raw = [string]$Value
    if (Test-UpdateDockPackageId -PackageId $raw) { return $raw.Trim() }
    $safe = ($raw -replace '[^A-Za-z0-9._+-]', '_')
    $safe = $safe.Trim('._-')
    if ([string]::IsNullOrWhiteSpace($safe)) { return 'package' }
    if ($safe.Length -gt 128) { $safe = $safe.Substring(0, 128) }
    if ($safe -match '^\.+$') { return 'package' }
    return $safe
}

function Test-UpdateDockPathInside {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Parent,
        [Parameter(Mandatory)][string]$Child
    )
    try {
        $parentFull = [System.IO.Path]::GetFullPath($Parent)
        $childFull = [System.IO.Path]::GetFullPath($Child)
        $sep = [string][System.IO.Path]::DirectorySeparatorChar
        if (-not $parentFull.EndsWith($sep)) { $parentFull = $parentFull + $sep }
        return $childFull.StartsWith($parentFull, [System.StringComparison]::OrdinalIgnoreCase)
    } catch {
        return $false
    }
}

function ConvertTo-UpdateDockSignedExitCode {
    [CmdletBinding()]
    param($ExitCode)
    if ($null -eq $ExitCode -or "$ExitCode" -eq '') { return 1 }
    try {
        $n = [int64]$ExitCode
    } catch {
        return 1
    }
    if ($n -gt 2147483647) { $n = $n - 4294967296 }
    if ($n -lt -2147483648) { $n = -2147483648 }
    return [int]$n
}

function Get-UpdateDockExitClass {
    [CmdletBinding()]
    param($ExitCode)
    $code = ConvertTo-UpdateDockSignedExitCode -ExitCode $ExitCode
    switch ($code) {
        0 { return 'success' }
        3010 { return 'reboot' }
        1641 { return 'reboot' }
        1618 { return 'retry' }
        -1978335189 { return 'skipped' }
        -1978335212 { return 'skipped' }
        -1978334967 { return 'reboot' }
        -1978334966 { return 'reboot' }
        -1978334965 { return 'reboot' }
        default { return 'failed' }
    }
}

function Test-UpdateDockWingetSourceError {
    [CmdletBinding()]
    param(
        [string]$Text,
        $ExitCode
    )
    $code = ConvertTo-UpdateDockSignedExitCode -ExitCode $ExitCode
    # Access denied is a scope/permission failure, not a stale source.
    if ($code -eq -2147024891) { return $false }
    # 0x8A15000F source open failed, 0x8A150010 source agreement, 0x8A15003A source not found-ish
    if ($code -in @(-1978335217, -1978335216, -1978335174)) { return $true }
    $blob = [string]$Text
    if ([string]::IsNullOrWhiteSpace($blob)) { return $false }
    if ($blob -match '(?i)0x80070005|access is denied') { return $false }
    if ($blob -match '(?i)failed when searching source|failed to open (the )?source|source data is (invalid|corrupt)|0x8a15000f|0x8a150010|please update the source|reset the source|sources? (are|is) stale') {
        return $true
    }
    return $false
}

function Test-UpdateDockWingetUnsupportedArgument {
    [CmdletBinding()]
    param(
        [string]$Text,
        $ExitCode
    )
    $blob = [string]$Text
    if ($blob -match '(?i)argument name was not recognized|unknown option|unrecognized command|invalid option') {
        return $true
    }
    $code = ConvertTo-UpdateDockSignedExitCode -ExitCode $ExitCode
    if ($code -eq -1978335230 -and $blob -match '(?i)--output|--include-unknown') { return $true }
    return $false
}

function Test-UpdateDockWingetScopeDenied {
    [CmdletBinding()]
    param(
        [string]$Text,
        $ExitCode
    )
    $code = ConvertTo-UpdateDockSignedExitCode -ExitCode $ExitCode
    if ($code -eq -2147024891) { return $true }
    $blob = [string]$Text
    if ($blob -match '(?i)0x80070005|access is denied') { return $true }
    return $false
}

function Set-UpdateDockUtf8Encoding {
    [CmdletBinding()]
    param()
    try {
        $utf8 = New-Object System.Text.UTF8Encoding $false
        [Console]::OutputEncoding = $utf8
        $global:OutputEncoding = $utf8
    } catch {
        # Non-console hosts can reject OutputEncoding changes.
    }
}

function ConvertTo-UpdateDockArgumentString {
    [CmdletBinding()]
    param([string[]]$Arguments)
    $parts = @()
    foreach ($a in @($Arguments)) {
        if ($null -eq $a) { continue }
        $s = [string]$a
        if ($s -match '[\s"]') {
            $parts += '"' + ($s.Replace('"', '\"')) + '"'
        } else {
            $parts += $s
        }
    }
    return ($parts -join ' ')
}

function Get-UpdateDockChildProcessIds {
    [CmdletBinding()]
    param([int]$ParentId)
    $found = New-Object System.Collections.Generic.List[int]
    if ($ParentId -le 0) { return @() }
    if (Test-Path -LiteralPath '/proc') {
        foreach ($dir in @(Get-ChildItem -LiteralPath '/proc' -Directory -ErrorAction SilentlyContinue)) {
            $pidNum = 0
            if (-not [int]::TryParse($dir.Name, [ref]$pidNum)) { continue }
            $statPath = Join-Path $dir.FullName 'stat'
            try {
                $stat = Get-Content -LiteralPath $statPath -Raw -ErrorAction Stop
                if ($stat -match '^\d+\s+\(.*\)\s+\S+\s+(\d+)') {
                    if ([int]$Matches[1] -eq $ParentId) { $found.Add($pidNum) }
                }
            } catch {}
        }
        return @($found)
    }
    try {
        $kids = @(Get-CimInstance -ClassName Win32_Process -Filter "ParentProcessId=$ParentId" -ErrorAction Stop)
        foreach ($k in $kids) {
            if ($k.ProcessId) { $found.Add([int]$k.ProcessId) }
        }
    } catch {}
    return @($found)
}

function Stop-UpdateDockProcessTree {
    [CmdletBinding()]
    param([int]$ProcessId)
    if ($ProcessId -le 0) { return }
    foreach ($child in @(Get-UpdateDockChildProcessIds -ParentId $ProcessId)) {
        Stop-UpdateDockProcessTree -ProcessId $child
    }
    if ($env:OS -eq 'Windows_NT') {
        try {
            $taskkill = Join-Path $env:SystemRoot 'System32\taskkill.exe'
            if (Test-Path -LiteralPath $taskkill) {
                & $taskkill /PID $ProcessId /T /F 2>$null | Out-Null
            }
        } catch {}
    }
    try { Stop-Process -Id $ProcessId -Force -ErrorAction SilentlyContinue } catch {}
}

function Invoke-UpdateDockProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int]$TimeoutSec = 900,
        [string]$WorkingDirectory
    )
    if ($TimeoutSec -lt 1) { $TimeoutSec = 1 }
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = ConvertTo-UpdateDockArgumentString -Arguments $ArgumentList
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    try {
        $utf8 = New-Object System.Text.UTF8Encoding $false
        $psi.StandardOutputEncoding = $utf8
        $psi.StandardErrorEncoding = $utf8
    } catch {}
    if ($WorkingDirectory) { $psi.WorkingDirectory = $WorkingDirectory }

    $proc = New-Object System.Diagnostics.Process
    $proc.StartInfo = $psi
    $timedOut = $false
    $exitCode = 1
    $output = ''
    try {
        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()
        $waitMs = $TimeoutSec * 1000
        if (-not $proc.WaitForExit($waitMs)) {
            $timedOut = $true
            Stop-UpdateDockProcessTree -ProcessId $proc.Id
            try { [void]$proc.WaitForExit(8000) } catch {}
        }
        try { $output = [string]$outTask.Result } catch { $output = '' }
        try { $output = $output + [string]$errTask.Result } catch {}
        if ($timedOut) {
            $exitCode = 258
        } else {
            try { $exitCode = [int]$proc.ExitCode } catch { $exitCode = 1 }
        }
    } catch {
        $output = [string]$_.Exception.Message
        $exitCode = 1
        try {
            if ($proc -and -not $proc.HasExited) { Stop-UpdateDockProcessTree -ProcessId $proc.Id }
        } catch {}
    } finally {
        try { $proc.Dispose() } catch {}
    }
    return [pscustomobject]@{
        ExitCode = $exitCode
        Output   = $output
        TimedOut = $timedOut
    }
}

function Update-UpdateDockWingetSources {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WingetPath,
        [int]$TimeoutSec = 120
    )
    return Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList @('source', 'update', '--accept-source-agreements', '--disable-interactivity') -TimeoutSec $TimeoutSec
}

function Find-UpdateDockHeaderIndex {
    param(
        [string]$Header,
        [string[]]$Tokens
    )
    if ([string]::IsNullOrWhiteSpace($Header)) { return -1 }
    foreach ($token in @($Tokens)) {
        if (-not $token) { continue }
        $pattern = '(?i)(?<!\S)' + [regex]::Escape($token) + '(?!\S)'
        $m = [regex]::Match($Header, $pattern)
        if ($m.Success) { return $m.Index }
        $idx = $Header.IndexOf($token, [System.StringComparison]::OrdinalIgnoreCase)
        if ($idx -ge 0) { return $idx }
    }
    return -1
}

function Test-UpdateDockWingetNoiseLine {
    param([string]$Line)
    if ([string]::IsNullOrWhiteSpace($Line)) { return $true }
    $trim = $Line.Trim()
    if ($trim -match '^[-\\|/]+$') { return $true }
    foreach ($code in 0x2588, 0x2592, 0x2591, 0x2593) {
        if ($trim.IndexOf([char]$code) -ge 0) { return $true }
    }
    if ($trim -match '(?i)^\d+(\.\d+)?\s*(KB|MB|GB|B)\s*/') { return $true }
    if ($trim -match '(?i)upgrades? available|oppgraderinger|aktualisierungen|mises à jour|actualizaciones') { return $true }
    if ($trim -match '(?i)^no applicable|^ingen |^keine ') { return $true }
    return $false
}

function ConvertTo-UpdateDockWingetText {
    <#
    .SYNOPSIS
        Turn redirected winget console output into parseable lines.
        Windows winget writes spinner frames with CR on the same line as the table header.
    #>
    [CmdletBinding()]
    param([string]$Text)
    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $normalized = $Text -replace "`0", '' -replace "`b", ''
    $normalized = $normalized -replace "`r`n", "`n"
    $normalized = $normalized -replace "`r", "`n"
    $normalized = $normalized -replace [char]0x1B + '\[[0-9;?]*[A-Za-z]', ''
    return $normalized
}

function ConvertFrom-UpdateDockWingetTable {
    <#
    .SYNOPSIS
        Parse `winget upgrade` tabular output, including localized headers and truncated IDs.
    #>
    [CmdletBinding()]
    param([string]$Text)
    $results = @()
    if ([string]::IsNullOrWhiteSpace($Text)) { return $results }

    $rawLines = (ConvertTo-UpdateDockWingetText -Text $Text) -split "`n"
    $lines = @()
    foreach ($raw in $rawLines) {
        $clean = ([string]$raw).TrimEnd()
        $lines += $clean
    }

    $headerIdx = -1
    $sepIdx = -1
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '-{5,}') {
            $sepIdx = $i
            for ($h = $i - 1; $h -ge 0; $h--) {
                if (-not [string]::IsNullOrWhiteSpace($lines[$h]) -and -not (Test-UpdateDockWingetNoiseLine -Line $lines[$h])) {
                    $headerIdx = $h
                    break
                }
            }
            break
        }
    }
    if ($headerIdx -lt 0) {
        for ($i = 0; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '(?i)\b(Id|ID)\b' -and $lines[$i] -match '(?i)Version|Versjon|Versie') {
                $headerIdx = $i
                $sepIdx = $i
                break
            }
        }
    }
    if ($headerIdx -lt 0) { return $results }

    $header = $lines[$headerIdx]
    $idStart = Find-UpdateDockHeaderIndex -Header $header -Tokens @('Id', 'ID', 'Identifikator')
    $verStart = Find-UpdateDockHeaderIndex -Header $header -Tokens @('Version', 'Versjon', 'Versie', 'Versión', 'Versio')
    $availStart = Find-UpdateDockHeaderIndex -Header $header -Tokens @('Available', 'Tilgjengelig', 'Verfügbar', 'Verfugbar', 'Disponible', 'Beschikbaar', 'Tillgänglig', 'Tilgaengelig')
    $srcStart = Find-UpdateDockHeaderIndex -Header $header -Tokens @('Source', 'Kilde', 'Quelle', 'Fuente', 'Bron', 'Källa', 'Kilde')

    if ($idStart -lt 0 -or $verStart -lt 0 -or $availStart -lt 0) {
        $parts = [regex]::Split($header.Trim(), '\s{2,}')
        if ($parts.Count -ge 4) {
            $idStart = $header.IndexOf($parts[1])
            $verStart = $header.IndexOf($parts[2])
            $availStart = $header.IndexOf($parts[3])
            if ($parts.Count -ge 5) { $srcStart = $header.IndexOf($parts[4]) }
        }
    }
    if ($idStart -lt 0 -or $verStart -lt 0 -or $availStart -lt 0) { return $results }

    $startRow = $sepIdx + 1
    if ($startRow -le $headerIdx) { $startRow = $headerIdx + 1 }

    for ($i = $startRow; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        if (Test-UpdateDockWingetNoiseLine -Line $line) { continue }
        if ($line.Length -le $idStart) { continue }
        $name = ''
        if ($idStart -gt 0) {
            $name = $line.Substring(0, [Math]::Min($idStart, $line.Length)).Trim()
        }
        $id = ''
        $ver = ''
        $avail = ''
        if ($line.Length -gt $idStart) {
            $idLen = [Math]::Max(0, [Math]::Min($verStart, $line.Length) - $idStart)
            $id = $line.Substring($idStart, $idLen).Trim()
        }
        if ($line.Length -gt $verStart) {
            $verLen = [Math]::Max(0, [Math]::Min($availStart, $line.Length) - $verStart)
            $ver = $line.Substring($verStart, $verLen).Trim()
        }
        if ($line.Length -gt $availStart) {
            $end = $line.Length
            if ($srcStart -gt $availStart -and $line.Length -gt $srcStart) { $end = $srcStart }
            $avail = $line.Substring($availStart, [Math]::Max(0, $end - $availStart)).Trim()
        }
        if (-not $id) { continue }
        if ($id.EndsWith('...') -or $id.Contains([string][char]0x2026)) { continue }
        if (-not (Test-UpdateDockPackageId -PackageId $id)) { continue }
        if (-not $avail) { continue }
        if (-not $ver) { $ver = 'Unknown' }
        $results += [pscustomobject]@{
            Name             = $name
            Id               = $id
            Version          = $ver
            AvailableVersion = $avail
        }
    }
    return $results
}

function ConvertFrom-UpdateDockWingetJson {
    [CmdletBinding()]
    param([string]$Text)
    $items = @()
    if ([string]::IsNullOrWhiteSpace($Text)) { return $items }
    $trim = (ConvertTo-UpdateDockWingetText -Text $Text).Trim()
    if ($trim -notmatch '^[\{\[]') {
        $jsonStart = $trim.IndexOf('{')
        $arrayStart = $trim.IndexOf('[')
        $start = -1
        if ($jsonStart -ge 0) { $start = $jsonStart }
        if ($arrayStart -ge 0 -and ($start -lt 0 -or $arrayStart -lt $start)) { $start = $arrayStart }
        if ($start -lt 0) { return $items }
        $trim = $trim.Substring($start).Trim()
    }
    if ($trim -notmatch '^[\{\[]') { return $items }
    try {
        $parsed = $trim | ConvertFrom-Json
    } catch {
        return $items
    }
    $candidates = @()
    if ($parsed -is [System.Array]) {
        $candidates = @($parsed)
    } elseif ($parsed) {
        foreach ($propName in @('Packages', 'Upgrades', 'Sources', 'Data')) {
            $prop = $parsed.PSObject.Properties[$propName]
            if ($prop -and $prop.Value) {
                if ($propName -eq 'Sources') {
                    foreach ($src in @($prop.Value)) {
                        if ($src.Packages) { $candidates += @($src.Packages) }
                    }
                } else {
                    $candidates += @($prop.Value)
                }
            }
        }
    }
    foreach ($c in $candidates) {
        if (-not $c) { continue }
        $id = $null
        $name = $null
        $ver = $null
        $avail = $null
        foreach ($pair in @(
            @{ Target = 'id'; Names = @('PackageIdentifier', 'Id', 'PackageId') },
            @{ Target = 'name'; Names = @('PackageName', 'Name') },
            @{ Target = 'ver'; Names = @('InstalledVersion', 'Version') },
            @{ Target = 'avail'; Names = @('AvailableVersion', 'Available', 'AvailableVersions') }
        )) {
            $value = $null
            foreach ($n in $pair.Names) {
                $p = $c.PSObject.Properties[$n]
                if ($p -and $null -ne $p.Value -and "$($p.Value)" -ne '') { $value = $p.Value; break }
            }
            if ($pair.Target -eq 'id') { $id = $value }
            elseif ($pair.Target -eq 'name') { $name = $value }
            elseif ($pair.Target -eq 'ver') { $ver = $value }
            else { $avail = $value }
        }
        if ($avail -is [System.Array]) {
            $availList = @($avail)
            if ($availList.Count -gt 0) { $avail = $availList[$availList.Count - 1] }
        }
        $idText = [string]$id
        $availText = [string]$avail
        if (-not (Test-UpdateDockPackageId -PackageId $idText)) { continue }
        if ([string]::IsNullOrWhiteSpace($availText)) { continue }
        $verText = [string]$ver
        if ([string]::IsNullOrWhiteSpace($verText)) { $verText = 'Unknown' }
        $items += [pscustomobject]@{
            Name             = [string]$name
            Id               = $idText
            Version          = $verText
            AvailableVersion = $availText
        }
    }
    return $items
}

function Get-UpdateDockWinGetClientUpgrades {
    [CmdletBinding()]
    param()
    try {
        $mod = Get-Module -ListAvailable -Name 'Microsoft.WinGet.Client' -ErrorAction SilentlyContinue
        if (-not $mod) { return $null }
        Import-Module -Name 'Microsoft.WinGet.Client' -ErrorAction Stop
        $pkgs = @(Get-WinGetPackage -ErrorAction Stop)
        $items = @()
        foreach ($p in $pkgs) {
            if (-not $p) { continue }
            $update = $false
            $flag = $p.PSObject.Properties['IsUpdateAvailable']
            if ($flag -and $flag.Value) { $update = [bool]$flag.Value }
            if (-not $update) { continue }
            $id = $null
            foreach ($n in @('Id', 'PackageIdentifier')) {
                $prop = $p.PSObject.Properties[$n]
                if ($prop -and $prop.Value) { $id = [string]$prop.Value; break }
            }
            if (-not (Test-UpdateDockPackageId -PackageId $id)) { continue }
            $name = ''
            $nameProp = $p.PSObject.Properties['Name']
            if ($nameProp) { $name = [string]$nameProp.Value }
            $ver = 'Unknown'
            $verProp = $p.PSObject.Properties['InstalledVersion']
            if ($verProp -and $verProp.Value) { $ver = [string]$verProp.Value }
            $avail = $null
            foreach ($n in @('AvailableVersion', 'AvailableVersions')) {
                $prop = $p.PSObject.Properties[$n]
                if ($prop -and $prop.Value) { $avail = $prop.Value; break }
            }
            if ($avail -is [System.Array]) {
                $list = @($avail)
                if ($list.Count -gt 0) { $avail = $list[$list.Count - 1] }
            }
            if (-not $avail) { continue }
            $scope = $null
            $scopeProp = $p.PSObject.Properties['Scope']
            if (-not $scopeProp) { $scopeProp = $p.PSObject.Properties['InstalledScope'] }
            if ($scopeProp -and $scopeProp.Value) { $scope = [string]$scopeProp.Value }
            $items += [pscustomobject]@{
                Name             = $name
                Id               = $id
                Version          = $ver
                AvailableVersion = [string]$avail
                Scope            = $scope
            }
        }
        return $items
    } catch {
        return $null
    }
}

function Get-UpdateDockAvailableUpgrades {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WingetPath,
        [string]$Source,
        [ValidateSet('', 'machine', 'user')]
        [string]$Scope = ''
    )
    Set-UpdateDockUtf8Encoding

    if (-not $Source -and -not $Scope) {
        $client = Get-UpdateDockWinGetClientUpgrades
        if ($null -ne $client) { return @($client) }
    }

    $jsonArgs = @('upgrade', '--output', 'json', '--include-unknown', '--accept-source-agreements', '--disable-interactivity')
    if ($Source) { $jsonArgs += @('--source', $Source) }
    if ($Scope) { $jsonArgs += @('--scope', $Scope) }
    $jsonRun = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $jsonArgs -TimeoutSec 180
    $jsonUnsupported = Test-UpdateDockWingetUnsupportedArgument -Text $jsonRun.Output -ExitCode $jsonRun.ExitCode
    if (-not $jsonUnsupported -and $jsonRun.Output -match '(?i)unknown|unrecognized|invalid' -and $jsonRun.ExitCode -ne 0) {
        $jsonArgs = @('upgrade', '--output', 'json', '--accept-source-agreements', '--disable-interactivity')
        if ($Source) { $jsonArgs += @('--source', $Source) }
        if ($Scope) { $jsonArgs += @('--scope', $Scope) }
        $jsonRun = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $jsonArgs -TimeoutSec 180
        $jsonUnsupported = Test-UpdateDockWingetUnsupportedArgument -Text $jsonRun.Output -ExitCode $jsonRun.ExitCode
    }
    if (-not $jsonUnsupported -and (Test-UpdateDockWingetSourceError -Text $jsonRun.Output -ExitCode $jsonRun.ExitCode)) {
        $null = Update-UpdateDockWingetSources -WingetPath $WingetPath
        $jsonRun = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $jsonArgs -TimeoutSec 180
    }
    if (-not $jsonUnsupported) {
        $jsonItems = @(ConvertFrom-UpdateDockWingetJson -Text $jsonRun.Output)
        if ($jsonItems.Count -gt 0) { return $jsonItems }
    }

    $tableArgs = @('upgrade', '--include-unknown', '--accept-source-agreements', '--disable-interactivity')
    if ($Source) { $tableArgs += @('--source', $Source) }
    if ($Scope) { $tableArgs += @('--scope', $Scope) }
    $tableRun = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $tableArgs -TimeoutSec 180
    if ((Test-UpdateDockWingetUnsupportedArgument -Text $tableRun.Output -ExitCode $tableRun.ExitCode) -or ($tableRun.Output -match '(?i)unknown|unrecognized|invalid' -and $tableRun.ExitCode -ne 0)) {
        $tableArgs = @('upgrade', '--accept-source-agreements', '--disable-interactivity')
        if ($Source) { $tableArgs += @('--source', $Source) }
        if ($Scope) { $tableArgs += @('--scope', $Scope) }
        $tableRun = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $tableArgs -TimeoutSec 180
    }
    if ((Test-UpdateDockWingetSourceError -Text $tableRun.Output -ExitCode $tableRun.ExitCode)) {
        $null = Update-UpdateDockWingetSources -WingetPath $WingetPath
        $tableRun = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $tableArgs -TimeoutSec 180
    }
    $tableItems = @(ConvertFrom-UpdateDockWingetTable -Text $tableRun.Output)
    if ($tableItems.Count -gt 0) { return $tableItems }

    if ($Scope -and ((Test-UpdateDockWingetScopeDenied -Text $tableRun.Output -ExitCode $tableRun.ExitCode) -or $tableRun.ExitCode -ne 0)) {
        $fallbackArgs = @('upgrade', '--include-unknown', '--accept-source-agreements', '--disable-interactivity')
        if ($Source) { $fallbackArgs += @('--source', $Source) }
        $fallbackRun = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $fallbackArgs -TimeoutSec 180
        $fallbackItems = @(ConvertFrom-UpdateDockWingetTable -Text $fallbackRun.Output)
        if ($fallbackItems.Count -gt 0) { return $fallbackItems }
        $listArgs = @('list', '--upgrade-available', '--accept-source-agreements', '--disable-interactivity')
        if ($Source) { $listArgs += @('--source', $Source) }
        $listRun = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $listArgs -TimeoutSec 180
        return @(ConvertFrom-UpdateDockWingetTable -Text $listRun.Output)
    }

    if ($tableItems.Count -eq 0) {
        $listArgs = @('list', '--upgrade-available', '--include-unknown', '--accept-source-agreements', '--disable-interactivity')
        if ($Source) { $listArgs += @('--source', $Source) }
        if ($Scope) { $listArgs += @('--scope', $Scope) }
        $listRun = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $listArgs -TimeoutSec 180
        if ((Test-UpdateDockWingetUnsupportedArgument -Text $listRun.Output -ExitCode $listRun.ExitCode)) {
            $listArgs = @('list', '--upgrade-available', '--accept-source-agreements', '--disable-interactivity')
            if ($Source) { $listArgs += @('--source', $Source) }
            if ($Scope) { $listArgs += @('--scope', $Scope) }
            $listRun = Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $listArgs -TimeoutSec 180
        }
        $listItems = @(ConvertFrom-UpdateDockWingetTable -Text $listRun.Output)
        if ($listItems.Count -gt 0) { return $listItems }
    }

    return @($tableItems)
}

function Invoke-UpdateDockRetryableAction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][scriptblock]$Action,
        [int]$MaxRetries = 3,
        [int]$RetryDelayMs = 2000
    )
    $attempt = 0
    $delay = $RetryDelayMs
    if ($delay -lt 1) { $delay = 1 }
    $result = $null
    while ($true) {
        $attempt++
        $result = & $Action
        if (-not $result) {
            $result = [pscustomobject]@{ ExitCode = 1; Output = ''; TimedOut = $false }
        }
        if ($result.PSObject.Properties['TimedOut'] -and $result.TimedOut) { break }
        $class = Get-UpdateDockExitClass -ExitCode $result.ExitCode
        if ($class -ne 'retry' -or $attempt -gt $MaxRetries) { break }
        Start-Sleep -Milliseconds $delay
        $delay = $delay * 2
    }
    return $result
}

function Invoke-UpdateDockWingetUpgrade {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WingetPath,
        [Parameter(Mandatory)][string]$PackageId,
        [string]$Source,
        [ValidateSet('', 'machine', 'user')]
        [string]$Scope = '',
        [int]$TimeoutSec = 900,
        [int]$RetryDelayMs = 2000,
        [int]$MaxRetries = 3
    )
    if (-not (Test-UpdateDockPackageId -PackageId $PackageId)) {
        return [pscustomobject]@{
            ExitCode = 1
            Output   = 'Rejected package id.'
            TimedOut = $false
            Class    = 'failed'
        }
    }
    $argList = @(
        'upgrade',
        '--id', $PackageId,
        '--exact',
        '--silent',
        '--disable-interactivity',
        '--accept-package-agreements',
        '--accept-source-agreements'
    )
    if ($Source) { $argList += @('--source', $Source) }
    if ($Scope) { $argList += @('--scope', $Scope) }

    $delay = $RetryDelayMs
    if ($delay -lt 1) { $delay = 1 }
    $result = Invoke-UpdateDockRetryableAction -MaxRetries $MaxRetries -RetryDelayMs $delay -Action {
        Invoke-UpdateDockProcess -FilePath $WingetPath -ArgumentList $argList -TimeoutSec $TimeoutSec
    }
    $finalClass = 'failed'
    if ($result.TimedOut) { $finalClass = 'failed' }
    else { $finalClass = Get-UpdateDockExitClass -ExitCode $result.ExitCode }
    return [pscustomobject]@{
        ExitCode = $result.ExitCode
        Output   = $result.Output
        TimedOut = [bool]$result.TimedOut
        Class    = $finalClass
    }
}

function Enter-UpdateDockWorkerMutex {
    [CmdletBinding()]
    param([int]$TimeoutMs = 0)
    $name = 'Global\AllWindowsUpdatesWorkerMutex'
    $mutex = $null
    $owned = $false
    try {
        $created = $false
        $mutex = New-Object System.Threading.Mutex($false, $name, [ref]$created)
        try {
            $owned = $mutex.WaitOne($TimeoutMs)
        } catch [System.Threading.AbandonedMutexException] {
            $owned = $true
        } catch {
            if ($_.Exception -and $_.Exception.InnerException -is [System.Threading.AbandonedMutexException]) {
                $owned = $true
            } else {
                $owned = $false
            }
        }
    } catch {
        $owned = $false
        $mutex = $null
    }
    return [pscustomobject]@{
        Mutex = $mutex
        Owned = [bool]$owned
        Name  = $name
    }
}

function Exit-UpdateDockWorkerMutex {
    [CmdletBinding()]
    param($Gate)
    if (-not $Gate) { return }
    try {
        if ($Gate.Owned -and $Gate.Mutex) {
            $Gate.Mutex.ReleaseMutex() | Out-Null
        }
    } catch {}
    try {
        if ($Gate.Mutex) { $Gate.Mutex.Dispose() }
    } catch {}
}

function Test-UpdateDockMeteredNetwork {
    [CmdletBinding()]
    param()
    if ($env:OS -ne 'Windows_NT') { return $false }
    try {
        $null = [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime]
        $profile = [Windows.Networking.Connectivity.NetworkInformation]::GetInternetConnectionProfile()
        if (-not $profile) { return $false }
        $cost = $profile.GetConnectionCost()
        if (-not $cost) { return $false }
        $kind = [string]$cost.NetworkCostType
        if ($kind -and $kind -ne 'Unrestricted' -and $kind -ne 'Unknown') { return $true }
        if ($cost.Roaming -or $cost.OverDataLimit) { return $true }
    } catch {}
    return $false
}

function Get-UpdateDockBatteryStatus {
    [CmdletBinding()]
    param()
    $status = [pscustomobject]@{ OnBattery = $false; Percent = 100 }
    if ($env:OS -ne 'Windows_NT') { return $status }
    try {
        $batteries = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction Stop)
        if ($batteries.Count -eq 0) { return $status }
        $b = $batteries[0]
        $percent = 100
        if ($null -ne $b.EstimatedChargeRemaining) { $percent = [int]$b.EstimatedChargeRemaining }
        $onBattery = $false
        if ($null -ne $b.BatteryStatus -and [int]$b.BatteryStatus -eq 1) { $onBattery = $true }
        return [pscustomobject]@{ OnBattery = $onBattery; Percent = $percent }
    } catch {
        return $status
    }
}

function Get-UpdateDockPreflight {
    [CmdletBinding()]
    param(
        [switch]$Force,
        $Metered,
        $BatteryPercent,
        $OnBattery,
        [int]$BatterySkipBelow = 20
    )
    $isMetered = $false
    if ($null -ne $Metered) { $isMetered = [bool]$Metered }
    else { $isMetered = Test-UpdateDockMeteredNetwork }

    $battery = $null
    if ($null -eq $BatteryPercent -or $null -eq $OnBattery) {
        $battery = Get-UpdateDockBatteryStatus
    }
    $percent = 100
    $onBatt = $false
    if ($null -ne $BatteryPercent) { $percent = [int]$BatteryPercent }
    elseif ($battery) { $percent = [int]$battery.Percent }
    if ($null -ne $OnBattery) { $onBatt = [bool]$OnBattery }
    elseif ($battery) { $onBatt = [bool]$battery.OnBattery }

    $allowDownloads = $true
    $reason = $null
    if ($isMetered -and -not $Force) {
        $allowDownloads = $false
        $reason = 'metered'
    }
    $allowHeavy = $allowDownloads
    if ($allowHeavy -and $onBatt -and $percent -lt $BatterySkipBelow) {
        $allowHeavy = $false
        $reason = 'battery'
    }
    return [pscustomobject]@{
        AllowDownloads = $allowDownloads
        AllowHeavy     = $allowHeavy
        Metered        = $isMetered
        OnBattery      = $onBatt
        BatteryPercent = $percent
        Reason         = $reason
        Forced         = [bool]$Force
    }
}

function Invoke-UpdateDockLogHygiene {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$LogsDir,
        [int]$MaxBytes = 1048576,
        [int]$KeepDays = 30
    )
    if (-not (Test-Path -LiteralPath $LogsDir)) { return }
    $cutoff = [datetime]::UtcNow.AddDays(-1 * $KeepDays)
    $files = @(Get-ChildItem -LiteralPath $LogsDir -File -ErrorAction SilentlyContinue)
    foreach ($file in $files) {
        try {
            if ($file.LastWriteTimeUtc -lt $cutoff) {
                Remove-Item -LiteralPath $file.FullName -Force -ErrorAction SilentlyContinue
                continue
            }
            if ($file.Length -gt $MaxBytes) {
                $bytes = [System.IO.File]::ReadAllBytes($file.FullName)
                $start = $bytes.Length - $MaxBytes
                if ($start -lt 0) { $start = 0 }
                $tail = New-Object byte[] ($bytes.Length - $start)
                [Array]::Copy($bytes, $start, $tail, 0, $tail.Length)
                [System.IO.File]::WriteAllBytes($file.FullName, $tail)
            }
        } catch {}
    }
}

function Get-UpdateDockCircuitPath {
    [CmdletBinding()]
    param([string]$Root)
    $p = Get-UpdateDockPaths -Root $Root
    return (Join-Path $p.Root 'circuit-breaker.json')
}

function Read-UpdateDockCircuitState {
    param([string]$Root)
    $path = Get-UpdateDockCircuitPath -Root $Root
    if (-not (Test-Path -LiteralPath $path)) { return [pscustomobject]@{} }
    try {
        $doc = Read-UpdateDockJson -Path $path
        if ($doc) { return $doc }
    } catch {}
    return [pscustomobject]@{}
}

function Test-UpdateDockCircuitOpen {
    [CmdletBinding()]
    param(
        [string]$Root,
        [Parameter(Mandatory)][string]$PackageId
    )
    if (-not (Test-UpdateDockPackageId -PackageId $PackageId)) { return $true }
    $doc = Read-UpdateDockCircuitState -Root $Root
    $prop = $doc.PSObject.Properties[$PackageId]
    if (-not $prop -or -not $prop.Value) { return $false }
    $entry = $prop.Value
    $untilProp = $entry.PSObject.Properties['until']
    if (-not $untilProp -or -not $untilProp.Value) { return $false }
    try {
        return (([datetime]$untilProp.Value).ToUniversalTime() -gt [datetime]::UtcNow)
    } catch {
        return $false
    }
}

function Register-UpdateDockPackageResult {
    [CmdletBinding()]
    param(
        [string]$Root,
        [Parameter(Mandatory)][string]$PackageId,
        [Parameter(Mandatory)][string]$Class,
        $ExitCode = 0,
        [int]$FailureLimit = 3,
        [int]$CooldownHours = 24
    )
    if (-not (Test-UpdateDockPackageId -PackageId $PackageId)) { return }
    $path = Get-UpdateDockCircuitPath -Root $Root
    $doc = Read-UpdateDockCircuitState -Root $Root
    if ($Class -in @('success', 'reboot')) {
        if ($doc.PSObject.Properties[$PackageId]) {
            $doc.PSObject.Properties.Remove($PackageId)
            Write-UpdateDockAtomicJson -Path $path -Object $doc
        }
        return
    }
    if ($Class -eq 'skipped') {
        $until = [datetime]::UtcNow.AddHours($CooldownHours).ToString('o')
        $entry = [pscustomobject]@{
            failures  = 0
            until     = $until
            lastExit  = (ConvertTo-UpdateDockSignedExitCode -ExitCode $ExitCode)
            updatedAt = [datetime]::UtcNow.ToString('o')
            skipped   = $true
        }
        $doc | Add-Member -NotePropertyName $PackageId -NotePropertyValue $entry -Force
        Write-UpdateDockAtomicJson -Path $path -Object $doc
        return
    }

    $failures = 1
    $prop = $doc.PSObject.Properties[$PackageId]
    if ($prop -and $prop.Value -and $null -ne $prop.Value.failures) {
        $failures = [int]$prop.Value.failures + 1
    }
    $until = $null
    if ($failures -ge $FailureLimit) {
        $until = [datetime]::UtcNow.AddHours($CooldownHours).ToString('o')
    }
    $entry = [pscustomobject]@{
        failures = $failures
        until    = $until
        lastExit = (ConvertTo-UpdateDockSignedExitCode -ExitCode $ExitCode)
        updatedAt = [datetime]::UtcNow.ToString('o')
    }
    $doc | Add-Member -NotePropertyName $PackageId -NotePropertyValue $entry -Force
    Write-UpdateDockAtomicJson -Path $path -Object $doc
}

function Get-UpdateDockPowerShellHost {
    try {
        $path = (Get-Process -Id $PID).Path
        if ($path) { return $path }
    } catch {}
    if ($env:OS -eq 'Windows_NT') {
        return (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
    }
    return 'pwsh'
}

function Invoke-UpdateDockModHook {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackageId,
        [ValidateSet('preinstall', 'installed')]
        [string]$Phase = 'preinstall',
        [string[]]$ModsDirs,
        [int]$TimeoutSec = 60
    )
    $idle = [pscustomobject]@{ Ran = $false; Ok = $true; TimedOut = $false; Output = ''; Path = $null }
    if (-not (Test-UpdateDockPackageId -PackageId $PackageId)) { return $idle }
    foreach ($dir in @($ModsDirs)) {
        if (-not $dir) { continue }
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        $file = Join-Path $dir ($PackageId + '-' + $Phase + '.ps1')
        if (-not (Test-UpdateDockPathInside -Parent $dir -Child $file)) { continue }
        if (-not (Test-Path -LiteralPath $file)) { continue }
        $hostExe = Get-UpdateDockPowerShellHost
        $run = Invoke-UpdateDockProcess -FilePath $hostExe -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $file
        ) -TimeoutSec $TimeoutSec
        $ok = (-not $run.TimedOut) -and ((Get-UpdateDockExitClass -ExitCode $run.ExitCode) -in @('success', 'reboot', 'skipped'))
        if ($run.ExitCode -eq 0) { $ok = $true }
        return [pscustomobject]@{
            Ran      = $true
            Ok       = [bool]$ok
            TimedOut = [bool]$run.TimedOut
            Output   = [string]$run.Output
            Path     = $file
        }
    }
    return $idle
}

function Get-UpdateDockPackageScope {
    [CmdletBinding()]
    param(
        [string]$PackageId,
        [string]$DiscoveredScope
    )
    $scope = [string]$DiscoveredScope
    if ($scope -match '(?i)user') { return 'user' }
    if ($scope -match '(?i)machine|system') { return 'machine' }
    if ($PackageId -and ($script:UpdateDockUserScopeIds -contains $PackageId)) { return 'user' }
    return 'machine'
}

function Set-UpdateDockRestartTonight {
    [CmdletBinding()]
    param([string]$Root)
    $p = Get-UpdateDockPaths -Root $Root
    $path = Join-Path $p.Root 'windows-state.json'
    $deferredUntil = $null
    if (Test-Path -LiteralPath $path) {
        try {
            $existing = Read-UpdateDockJson -Path $path
            if ($existing -and $existing.PSObject.Properties['deferredUntil'] -and $existing.deferredUntil) {
                $deferredUntil = [string]$existing.deferredUntil
            }
        } catch {}
    }
    $state = [pscustomobject]@{
        status         = 'restart_tonight'
        title          = 'Windows'
        progress       = 100
        phase          = 'restart'
        restartPending = $true
        deferredUntil  = $deferredUntil
        lastCheckAt    = [datetime]::UtcNow.ToString('o')
        failed         = $false
        failureLog     = $null
    }
    Write-UpdateDockAtomicJson -Path $path -Object $state
}

function ConvertFrom-UpdateDockIdListText {
    param([string]$Text)
    $ids = @()
    if ([string]::IsNullOrWhiteSpace($Text)) { return $ids }
    foreach ($line in ($Text -split "`r?`n")) {
        $trim = $line.Trim()
        if (-not $trim -or $trim.StartsWith('#')) { continue }
        if (Test-UpdateDockPackageId -PackageId $trim) { $ids += $trim }
    }
    return $ids
}

function Get-UpdateDockRemoteListIds {
    [CmdletBinding()]
    param(
        [string]$Url,
        [string]$CachePath,
        [string]$LocalPath
    )
    $cacheFile = $CachePath
    if ($Url -and $Url.Trim().StartsWith('http://', [System.StringComparison]::OrdinalIgnoreCase)) {
        if ($cacheFile -and (Test-Path -LiteralPath $cacheFile)) {
            return @(ConvertFrom-UpdateDockIdListText -Text (Get-Content -LiteralPath $cacheFile -Raw -Encoding UTF8))
        }
        if ($LocalPath -and (Test-Path -LiteralPath $LocalPath)) {
            return @(ConvertFrom-UpdateDockIdListText -Text (Get-Content -LiteralPath $LocalPath -Raw -Encoding UTF8))
        }
        return @()
    }
    if ($Url -and (Test-UpdateDockHttpsUrl -Url $Url)) {
        try {
            $resp = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 20
            $text = [string]$resp.Content
            if ($cacheFile) {
                $dir = Split-Path -Parent $cacheFile
                if ($dir -and -not (Test-Path -LiteralPath $dir)) {
                    New-Item -ItemType Directory -Path $dir -Force | Out-Null
                }
                $utf8 = New-Object System.Text.UTF8Encoding $false
                [System.IO.File]::WriteAllText($cacheFile, $text, $utf8)
            }
            return @(ConvertFrom-UpdateDockIdListText -Text $text)
        } catch {
            if ($cacheFile -and (Test-Path -LiteralPath $cacheFile)) {
                return @(ConvertFrom-UpdateDockIdListText -Text (Get-Content -LiteralPath $cacheFile -Raw -Encoding UTF8))
            }
        }
    }
    if ($LocalPath -and (Test-Path -LiteralPath $LocalPath)) {
        return @(ConvertFrom-UpdateDockIdListText -Text (Get-Content -LiteralPath $LocalPath -Raw -Encoding UTF8))
    }
    if ($cacheFile -and (Test-Path -LiteralPath $cacheFile)) {
        return @(ConvertFrom-UpdateDockIdListText -Text (Get-Content -LiteralPath $cacheFile -Raw -Encoding UTF8))
    }
    return @()
}

function Get-UpdateDockRegistryListPath {
    if ($env:OS -ne 'Windows_NT') { return $null }
    foreach ($key in @(
        'HKLM:\SOFTWARE\Policies\Romanitho\Winget-AutoUpdate',
        'HKLM:\SOFTWARE\Romanitho\Winget-AutoUpdate'
    )) {
        try {
            if (Test-Path -LiteralPath $key) {
                $item = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
                if ($item -and $item.PSObject.Properties['WAU_ListPath'] -and $item.WAU_ListPath) {
                    return [string]$item.WAU_ListPath
                }
            }
        } catch {}
    }
    return $null
}

function Sync-UpdateDockListPath {
    [CmdletBinding()]
    param([string]$Root)
    $p = Initialize-UpdateDockDirectories -Root $Root
    $listPath = Get-UpdateDockRegistryListPath
    $cacheDir = Join-Path $p.Root 'list-cache'
    $result = [pscustomobject]@{
        excluded = @()
        included = @()
        source   = 'none'
    }
    if (-not $listPath) { return $result }

    $excludedCache = Join-Path $cacheDir 'excluded_apps.txt'
    $includedCache = Join-Path $cacheDir 'included_apps.txt'
    $localRoot = $null
    $remoteBase = $null
    $trimmed = $listPath.Trim()
    if ($trimmed.StartsWith('http://', [System.StringComparison]::OrdinalIgnoreCase)) {
        $result.source = 'rejected-http'
    } elseif (Test-UpdateDockHttpsUrl -Url $trimmed) {
        $remoteBase = $trimmed.TrimEnd('/')
        $result.source = 'https'
    } else {
        try {
            if (Test-Path -LiteralPath $trimmed) {
                if (Test-Path -LiteralPath $trimmed -PathType Container) { $localRoot = $trimmed }
                else { $localRoot = Split-Path -Parent $trimmed }
                $result.source = 'local'
            }
        } catch {}
    }

    $excludedLocal = $null
    $includedLocal = $null
    if ($localRoot) {
        $excludedLocal = Join-Path $localRoot 'excluded_apps.txt'
        $includedLocal = Join-Path $localRoot 'included_apps.txt'
    }
    $excludedUrl = $null
    $includedUrl = $null
    if ($remoteBase) {
        $excludedUrl = $remoteBase + '/excluded_apps.txt'
        $includedUrl = $remoteBase + '/included_apps.txt'
    } elseif ($result.source -eq 'rejected-http') {
        $excludedUrl = $trimmed
    }

    $result.excluded = @(Get-UpdateDockRemoteListIds -Url $excludedUrl -CachePath $excludedCache -LocalPath $excludedLocal)
    $result.included = @(Get-UpdateDockRemoteListIds -Url $includedUrl -CachePath $includedCache -LocalPath $includedLocal)
    return $result
}

function Get-UpdateDockCentralConfig {
    [CmdletBinding()]
    param(
        [string]$Url,
        [string]$Root
    )
    $p = Get-UpdateDockPaths -Root $Root
    $cache = Join-Path $p.Root 'central-config-cache.json'
    if ($Url -and $Url.Trim().StartsWith('http://', [System.StringComparison]::OrdinalIgnoreCase)) {
        if (Test-Path -LiteralPath $cache) { return Read-UpdateDockJson -Path $cache }
        return $null
    }
    if (-not (Test-UpdateDockHttpsUrl -Url $Url)) {
        if (Test-Path -LiteralPath $cache) { return Read-UpdateDockJson -Path $cache }
        return $null
    }
    try {
        $remote = Invoke-RestMethod -Uri $Url -TimeoutSec 15
        if ($remote) {
            Write-UpdateDockAtomicJson -Path $cache -Object $remote
            return $remote
        }
    } catch {
        if (Test-Path -LiteralPath $cache) {
            try { return Read-UpdateDockJson -Path $cache } catch { return $null }
        }
    }
    return $null
}

function Start-UpdateDockUserWorker {
    [CmdletBinding()]
    param()
    if ($env:OS -ne 'Windows_NT') { return $false }
    try {
        Start-ScheduledTask -TaskName 'UpdateDock-UserWorker' -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

function Merge-UpdateDockUserScopeState {
    [CmdletBinding()]
    param(
        [array]$Queue,
        [string]$Root
    )
    $p = Get-UpdateDockPaths -Root $Root
    $path = Join-Path $p.Root 'user-scope-state.json'
    if (-not (Test-Path -LiteralPath $path)) { return @($Queue) }
    try {
        $extra = Read-UpdateDockJson -Path $path
        $seen = @{}
        $out = @()
        foreach ($item in @($Queue)) {
            if ($item -and $item.packageId) { $seen[[string]$item.packageId] = $true }
            $out += $item
        }
        if ($extra -and $extra.queue) {
            foreach ($item in @($extra.queue)) {
                if (-not $item -or -not $item.packageId) { continue }
                if ($item.status -in @('failed', 'waiting_for_close', 'completed')) { continue }
                if ($seen.ContainsKey([string]$item.packageId)) { continue }
                $out += $item
            }
        }
        return $out
    } catch {
        return @($Queue)
    }
}

function Get-UpdateDockWingetRepairStampPath {
    [CmdletBinding()]
    param([string]$Root)
    $p = Get-UpdateDockPaths -Root $Root
    return (Join-Path $p.Root 'winget-repair.json')
}

function Test-UpdateDockWingetRepairDue {
    [CmdletBinding()]
    param(
        [string]$Root,
        [int]$Hours = 24
    )
    if ($Hours -lt 1) { $Hours = 24 }
    $path = Get-UpdateDockWingetRepairStampPath -Root $Root
    if (-not (Test-Path -LiteralPath $path)) { return $true }
    try {
        $doc = Read-UpdateDockJson -Path $path
        if (-not $doc -or -not $doc.lastAttemptAt) { return $true }
        $when = ([datetime]$doc.lastAttemptAt).ToUniversalTime()
        return (([datetime]::UtcNow - $when).TotalHours -ge $Hours)
    } catch {
        return $true
    }
}

function Set-UpdateDockWingetRepairStamp {
    [CmdletBinding()]
    param(
        [string]$Root,
        [string]$Result
    )
    $path = Get-UpdateDockWingetRepairStampPath -Root $Root
    $doc = [pscustomobject]@{
        lastAttemptAt = [datetime]::UtcNow.ToString('o')
        result        = $(if ($Result) { $Result } else { 'unknown' })
    }
    Write-UpdateDockAtomicJson -Path $path -Object $doc
}

function Write-UpdateDockWingetRepairLog {
    [CmdletBinding()]
    param(
        [string]$Root,
        [Parameter(Mandatory)][string]$Message
    )
    try {
        $p = Get-UpdateDockPaths -Root $Root
        if (-not (Test-Path -LiteralPath $p.Logs)) {
            New-Item -ItemType Directory -Path $p.Logs -Force | Out-Null
        }
        $logPath = Join-Path $p.Logs 'winget-repair.log'
        $stamp = [datetime]::UtcNow.ToString('s') + 'Z'
        Add-Content -LiteralPath $logPath -Value "[$stamp] $Message" -Encoding UTF8
    } catch {}
}

function Register-UpdateDockDesktopAppInstaller {
    [CmdletBinding()]
    param([string]$Root)
    $folders = @(Get-UpdateDockDesktopAppInstallerFolders)
    foreach ($folder in $folders) {
        if (-not $folder) { continue }
        $manifest = Join-Path $folder.FullName 'AppxManifest.xml'
        if (-not (Test-Path -LiteralPath $manifest -ErrorAction SilentlyContinue)) { continue }
        try {
            Add-AppxPackage -DisableDevelopmentMode -Register $manifest -ErrorAction Stop
            Write-UpdateDockWingetRepairLog -Root $Root -Message 'Registered Desktop App Installer from disk.'
        } catch {
            Write-UpdateDockWingetRepairLog -Root $Root -Message ('Register skipped: ' + $_.Exception.Message)
        }
        try {
            $null = Add-AppxProvisionedPackage -Online -PackagePath $folder.FullName -SkipLicense -ErrorAction Stop
            Write-UpdateDockWingetRepairLog -Root $Root -Message 'Provisioned Desktop App Installer for all users.'
        } catch {
            Write-UpdateDockWingetRepairLog -Root $Root -Message ('Provision skipped: ' + $_.Exception.Message)
        }
    }
}

function Invoke-UpdateDockWinGetPackageRepair {
    [CmdletBinding()]
    param(
        [string]$Root,
        [int]$TimeoutSec = 180
    )
    if ($TimeoutSec -lt 30) { $TimeoutSec = 30 }
    $hostExe = Get-UpdateDockPowerShellHost
    $command = @'
$ErrorActionPreference = "Stop"
$ConfirmPreference = "SilentlyContinue"
$ProgressPreference = "SilentlyContinue"
try {
    $nuget = Get-PackageProvider -Name NuGet -ErrorAction SilentlyContinue
    if (-not $nuget) {
        Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force | Out-Null
    }
} catch {}
try {
    $mod = Get-Module -ListAvailable -Name "Microsoft.WinGet.Client" -ErrorAction SilentlyContinue
    if (-not $mod) {
        try {
            Install-Module -Name Microsoft.WinGet.Client -Force -AllowClobber -Scope AllUsers -AcceptLicense -ErrorAction Stop
        } catch {
            Install-Module -Name Microsoft.WinGet.Client -Force -AllowClobber -Scope CurrentUser -AcceptLicense -ErrorAction Stop
        }
    }
} catch {}
Import-Module -Name Microsoft.WinGet.Client -ErrorAction Stop
Repair-WinGetPackageManager -AllUsers -Force -Latest
'@
    Write-UpdateDockWingetRepairLog -Root $Root -Message 'Attempting Repair-WinGetPackageManager with a bounded timeout.'
    $run = Invoke-UpdateDockProcess -FilePath $hostExe -ArgumentList @(
        '-NoProfile', '-ExecutionPolicy', 'Bypass', '-NonInteractive', '-Command', $command
    ) -TimeoutSec $TimeoutSec
    if ($run.TimedOut) {
        Write-UpdateDockWingetRepairLog -Root $Root -Message 'WinGet package manager repair timed out.'
        return $false
    }
    if ($run.ExitCode -ne 0) {
        Write-UpdateDockWingetRepairLog -Root $Root -Message ('WinGet package manager repair exited ' + $run.ExitCode)
        return $false
    }
    Write-UpdateDockWingetRepairLog -Root $Root -Message 'WinGet package manager repair completed.'
    return $true
}

function Repair-UpdateDockWinget {
    <#
    .SYNOPSIS
        Idempotent SYSTEM-safe repair for a missing winget.exe.
        Registers Desktop App Installer when it is already on disk, then tries
        Repair-WinGetPackageManager. Network or module failures stay in the log
        and never fail the caller.
    #>
    [CmdletBinding()]
    param(
        [string]$Root,
        [int]$TimeoutSec = 180
    )
    $existing = Find-UpdateDockWinget
    if ($existing) { return $existing }
    if ($env:OS -ne 'Windows_NT') {
        Write-UpdateDockWingetRepairLog -Root $Root -Message 'winget repair skipped on this host.'
        return $null
    }

    Write-UpdateDockWingetRepairLog -Root $Root -Message 'winget.exe was not found; starting repair.'
    try {
        Register-UpdateDockDesktopAppInstaller -Root $Root
    } catch {
        Write-UpdateDockWingetRepairLog -Root $Root -Message ('Desktop App Installer register failed: ' + $_.Exception.Message)
    }

    $found = Find-UpdateDockWinget
    if ($found) {
        Write-UpdateDockWingetRepairLog -Root $Root -Message 'winget.exe is available after package registration.'
        return $found
    }

    try {
        $null = Invoke-UpdateDockWinGetPackageRepair -Root $Root -TimeoutSec $TimeoutSec
    } catch {
        Write-UpdateDockWingetRepairLog -Root $Root -Message ('WinGet repair failed: ' + $_.Exception.Message)
    }

    $found = Find-UpdateDockWinget
    if ($found) {
        Write-UpdateDockWingetRepairLog -Root $Root -Message 'winget.exe is available after package manager repair.'
        return $found
    }
    Write-UpdateDockWingetRepairLog -Root $Root -Message 'winget.exe is still unavailable after repair.'
    return $null
}
