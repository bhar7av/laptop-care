#Requires -Version 5.1
<#
.SYNOPSIS
    LaptopCare - a small health report and safe cleanup helper for this Windows laptop.

.DESCRIPTION
    report   Show system, battery, startup, memory, disk and cache health in one place.
    startup  List every registered startup program with its command.
    clean    Delete only safe-to-remove junk: temp files older than 7 days,
             SquirrelTemp leftovers, and crash dumps older than 7 days.
             Optional switches add dev caches, leftover installers, or the Recycle Bin.

.PARAMETER Command
    report (default), startup, or clean.

.PARAMETER Html
    With report: also save an HTML copy to Desktop as laptop-report.html.

.PARAMETER DevCaches
    With clean: also clear the pip cache and npm cache (packages re-download on demand).

.PARAMETER OldInstallers
    With clean: also delete installer files larger than 50 MB that are older than 1 day
    from the user Temp folder (.msi, .msix, .exe, .cab, etc.).

.PARAMETER RecycleBin
    With clean: also empty the Recycle Bin.

.PARAMETER DryRun
    With clean: show what would be removed without deleting anything.

.EXAMPLE
    .\laptop-care.cmd
    .\laptop-care.cmd report -Html
    .\laptop-care.cmd clean -DryRun
    .\laptop-care.cmd clean -DevCaches -OldInstallers
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet('report', 'startup', 'clean')]
    [string]$Command = 'report',

    [switch]$Html,
    [switch]$DevCaches,
    [switch]$OldInstallers,
    [switch]$RecycleBin,
    [switch]$DryRun
)

$ErrorActionPreference = 'SilentlyContinue'
$script:ReportLines = New-Object System.Collections.Generic.List[string]

# ----------------------------------------------------------------- helpers

function Format-Size {
    param([double]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return ('{0:N0} B' -f $Bytes)
}

function Get-FolderBytes {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0.0 }
    $sum = (Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue |
        Measure-Object -Property Length -Sum).Sum
    if ($null -eq $sum) { return 0.0 }
    return [double]$sum
}

function Get-PathBytes {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path)) { return 0.0 }
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) { return 0.0 }
    if ($item.PSIsContainer) { return (Get-FolderBytes $Path) }
    return [double]$item.Length
}

function Write-Report {
    param([string]$Text = '')
    Write-Host $Text
    [void]$script:ReportLines.Add($Text)
}

# ----------------------------------------------------------------- data collection

function Get-PowerPlan {
    $out = (powercfg /getactivescheme 2>$null) -join ' '
    $m = [regex]::Match($out, '\(([^)]+)\)\s*$')
    if ($m.Success) { return $m.Groups[1].Value }
    return 'Unknown'
}

function Get-BatteryHealth {
    $tmp = Join-Path $env:TEMP ("laptopcare-battery-{0}.html" -f $PID)
    try {
        powercfg /batteryreport /output $tmp /duration 7 | Out-Null
        if (-not (Test-Path -LiteralPath $tmp)) { return $null }
        $html = Get-Content -LiteralPath $tmp -Raw -ErrorAction Stop
        $designText = [regex]::Match($html, 'DESIGN CAPACITY</span></td>\s*<td[^>]*>([^<]+)').Groups[1].Value
        $fullText = [regex]::Match($html, 'FULL CHARGE CAPACITY</span></td>\s*<td[^>]*>([^<]+)').Groups[1].Value
        $cycles = [regex]::Match($html, 'CYCLE COUNT</span></td>\s*<td[^>]*>([^<]+)').Groups[1].Value.Trim()
        $design = [double]($designText -replace '[^\d]', '')
        $full = [double]($fullText -replace '[^\d]', '')
        if ($design -le 0 -or $full -le 0) { return $null }
        $health = [math]::Round(($full / $design) * 100, 0)
        if (-not $cycles) { $cycles = 'n/a' }
        return [pscustomobject]@{
            Design = $design
            Full   = $full
            Health = $health
            Cycles = $cycles
        }
    } catch {
        return $null
    } finally {
        Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
}

function Get-SystemSnapshot {
    $os = Get-CimInstance Win32_OperatingSystem
    $cs = Get-CimInstance Win32_ComputerSystem
    $cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
    $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'"
    $totalRam = [double]$os.TotalVisibleMemorySize * 1KB
    $freeRam = [double]$os.FreePhysicalMemory * 1KB
    return [pscustomobject]@{
        OsName       = $os.Caption
        OsVersion    = $os.Version
        Manufacturer = $cs.Manufacturer
        Model        = $cs.Model
        Cpu          = ("$($cpu.Name)").Trim()
        Cores        = $cpu.NumberOfCores
        Threads      = $cpu.NumberOfLogicalProcessors
        RamTotal     = $totalRam
        RamUsed      = $totalRam - $freeRam
        RamFree      = $freeRam
        DiskTotal    = [double]$disk.Size
        DiskFree     = [double]$disk.FreeSpace
        Uptime       = (Get-Date) - $os.LastBootUpTime
    }
}

function Get-StartupEntries {
    $entries = @()
    foreach ($item in (Get-CimInstance Win32_StartupCommand | Sort-Object Name)) {
        $scope = if ($item.User -and $item.User -ne 'Public') { 'user' } else { 'machine' }
        $entries += [pscustomobject]@{
            Name    = $item.Name
            Scope   = $scope
            Command = $item.Command
        }
    }
    return $entries
}

function Get-ProfileFolders {
    $profileDir = $env:USERPROFILE
    $skip = @(
        'AppData', 'Application Data', 'Cookies', 'Local Settings', 'My Documents',
        'NetHood', 'PrintHood', 'Recent', 'SendTo', 'Start Menu', 'Templates',
        'NTUSER.DAT'
    )
    $results = @()
    foreach ($item in (Get-ChildItem -LiteralPath $profileDir -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($skip -contains $item.Name) { continue }
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        $bytes = Get-FolderBytes $item.FullName
        if ($bytes -ge 100MB) {
            $results += [pscustomobject]@{ Name = $item.Name; Bytes = $bytes }
        }
    }
    return ($results | Sort-Object Bytes -Descending)
}

function Get-LocalAppDataFolders {
    $results = @()
    foreach ($item in (Get-ChildItem -LiteralPath $env:LOCALAPPDATA -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
        $bytes = Get-FolderBytes $item.FullName
        if ($bytes -ge 500MB) {
            $results += [pscustomobject]@{ Name = $item.Name; Bytes = $bytes }
        }
    }
    return ($results | Sort-Object Bytes -Descending)
}

function Get-CacheItems {
    $items = @(
        [pscustomobject]@{ Name = 'Temp (user)'; Path = $env:TEMP; Note = 'installers/leftovers; clean removes files older than 7 days' },
        [pscustomobject]@{ Name = 'SquirrelTemp'; Path = (Join-Path $env:LOCALAPPDATA 'SquirrelTemp'); Note = 'app installer leftovers; safe to clear' },
        [pscustomobject]@{ Name = 'CrashDumps'; Path = (Join-Path $env:LOCALAPPDATA 'CrashDumps'); Note = 'app crash dumps' },
        [pscustomobject]@{ Name = 'pip cache'; Path = (Join-Path $env:LOCALAPPDATA 'pip\cache'); Note = 're-downloaded when needed' },
        [pscustomobject]@{ Name = 'npm cache'; Path = (Join-Path $env:LOCALAPPDATA 'npm-cache'); Note = 're-downloaded when needed' },
        [pscustomobject]@{ Name = 'HuggingFace models'; Path = (Join-Path $env:USERPROFILE '.cache\huggingface'); Note = 'used by Saathi/ML; keep' }
    )
    $results = @()
    foreach ($entry in $items) {
        $results += [pscustomobject]@{
            Name  = $entry.Name
            Bytes = (Get-FolderBytes $entry.Path)
            Note  = $entry.Note
        }
    }
    $results += [pscustomobject]@{
        Name  = 'Recycle Bin'
        Bytes = (Get-FolderBytes 'C:\$Recycle.Bin')
        Note  = 'use clean -RecycleBin to empty'
    }
    return $results
}

# ----------------------------------------------------------------- report

function Invoke-Report {
    $snap = Get-SystemSnapshot
    $battery = Get-BatteryHealth
    $powerPlan = Get-PowerPlan

    Write-Report '============================================================'
    Write-Report ' LaptopCare - laptop health report'
    Write-Report (" {0}" -f (Get-Date).ToString('yyyy-MM-dd HH:mm'))
    Write-Report '============================================================'
    Write-Report ''
    Write-Report 'SYSTEM'
    Write-Report ("  Model      : {0} {1}" -f $snap.Manufacturer, $snap.Model)
    Write-Report ("  OS         : {0} ({1})" -f $snap.OsName, $snap.OsVersion)
    Write-Report ("  CPU        : {0} ({1} cores / {2} threads)" -f $snap.Cpu, $snap.Cores, $snap.Threads)
    Write-Report ("  Memory     : {0} used of {1} ({2} free)" -f (Format-Size $snap.RamUsed), (Format-Size $snap.RamTotal), (Format-Size $snap.RamFree))
    Write-Report ("  Disk C:    : {0} free of {1}" -f (Format-Size $snap.DiskFree), (Format-Size $snap.DiskTotal))
    Write-Report ("  Uptime     : {0}d {1}h {2}m" -f $snap.Uptime.Days, $snap.Uptime.Hours, $snap.Uptime.Minutes)
    Write-Report ("  Power plan : {0}" -f $powerPlan)
    if ($battery) {
        Write-Report ("  Battery    : {0}% health ({1:N0} of {2:N0} mWh, {3} cycles)" -f $battery.Health, $battery.Full, $battery.Design, $battery.Cycles)
    } else {
        Write-Report '  Battery    : could not read battery report'
    }

    $warnings = @()
    $diskFreePct = if ($snap.DiskTotal -gt 0) { 100 * $snap.DiskFree / $snap.DiskTotal } else { 100 }
    $ramFreePct = if ($snap.RamTotal -gt 0) { 100 * $snap.RamFree / $snap.RamTotal } else { 100 }
    if ($diskFreePct -lt 15) {
        $warnings += ("Disk space is getting low ({0:N0}% free). Run 'clean' and review big folders." -f $diskFreePct)
    }
    if ($ramFreePct -lt 12) {
        $warnings += ("Memory is tight ({0:N0}% free). Close unused browser tabs or apps before heavy work." -f $ramFreePct)
    }
    if ($battery -and $battery.Health -lt 80) {
        $warnings += ("Battery health is {0}% of design capacity. Avoid heat and deep discharges; plan a replacement if runtime is short." -f $battery.Health)
    }
    if ($snap.Uptime.TotalDays -ge 7) {
        $warnings += 'The laptop has been running for over 7 days; a restart can help.'
    }

    Write-Report ''
    Write-Report 'HEALTH FLAGS'
    if ($warnings.Count -eq 0) {
        Write-Report '  Nothing urgent.'
    } else {
        foreach ($w in $warnings) { Write-Report ("  - " + $w) }
    }

    Write-Report ''
    Write-Report 'TOP MEMORY PROCESSES (grouped by app name)'
    $procs = Get-Process | Group-Object ProcessName | ForEach-Object {
        [pscustomobject]@{
            Name  = $_.Name
            Bytes = [double](($_.Group | Measure-Object -Property WorkingSet64 -Sum).Sum)
        }
    } | Sort-Object Bytes -Descending | Select-Object -First 8
    foreach ($p in $procs) {
        Write-Report ("  {0,-30} {1,10}" -f $p.Name, (Format-Size $p.Bytes))
    }

    Write-Report ''
    Write-Report 'STARTUP PROGRAMS (registered)'
    foreach ($entry in (Get-StartupEntries)) {
        $cmd = $entry.Command
        if ($cmd.Length -gt 95) { $cmd = $cmd.Substring(0, 92) + '...' }
        Write-Report ("  [{0,-7}] {1,-36} {2}" -f $entry.Scope, $entry.Name, $cmd)
    }
    Write-Report '  (Some may already be disabled. Manage them in Task Manager > Startup apps.)'

    Write-Report ''
    Write-Report 'LARGEST FOLDERS IN YOUR PROFILE'
    foreach ($f in (Get-ProfileFolders | Select-Object -First 8)) {
        Write-Report ("  {0,10}  {1}" -f (Format-Size $f.Bytes), $f.Name)
    }

    Write-Report ''
    Write-Report 'APPDATA\LOCAL - LARGEST FOLDERS'
    foreach ($f in (Get-LocalAppDataFolders | Select-Object -First 6)) {
        Write-Report ("  {0,10}  {1}" -f (Format-Size $f.Bytes), $f.Name)
    }

    Write-Report ''
    Write-Report 'CACHES AND JUNK'
    foreach ($c in (Get-CacheItems)) {
        Write-Report ("  {0,10}  {1,-22} ({2})" -f (Format-Size $c.Bytes), $c.Name, $c.Note)
    }

    Write-Report ''
    Write-Report 'NEXT STEPS'
    Write-Report '  Preview safe cleanup : .\laptop-care.cmd clean -DryRun'
    Write-Report '  Clean safely         : .\laptop-care.cmd clean'
    Write-Report '  Include dev caches   : .\laptop-care.cmd clean -DevCaches -OldInstallers'

    if ($Html) {
        $desktop = [Environment]::GetFolderPath('Desktop')
        $outFile = Join-Path $desktop 'laptop-report.html'
        $encoded = [System.Net.WebUtility]::HtmlEncode(($script:ReportLines -join "`n"))
        $generated = (Get-Date).ToString('yyyy-MM-dd HH:mm')
        $doc = @"
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>LaptopCare report</title>
<style>
  body { font-family: 'Segoe UI', system-ui, sans-serif; background: #f6f4ef; color: #1f2937; margin: 0; padding: 24px; }
  main { max-width: 900px; margin: 0 auto; background: #fff; border-radius: 14px; padding: 24px 28px; box-shadow: 0 4px 20px rgba(0,0,0,.08); }
  h1 { margin: 0 0 4px; font-size: 1.6rem; }
  .meta { margin: 0 0 16px; color: #6b7280; }
  pre { white-space: pre-wrap; word-break: break-word; font-family: Consolas, 'Courier New', monospace; font-size: 0.92rem; line-height: 1.45; margin: 0; }
</style>
</head>
<body>
<main>
<h1>LaptopCare report</h1>
<p class="meta">Generated $generated</p>
<pre>$encoded</pre>
</main>
</body>
</html>
"@
        Set-Content -LiteralPath $outFile -Value $doc -Encoding UTF8
        Write-Host ''
        Write-Host ("HTML report saved to: {0}" -f $outFile)
    }
}

# ----------------------------------------------------------------- startup

function Invoke-StartupList {
    Write-Host ''
    Write-Host 'Registered startup programs:'
    Write-Host ''
    foreach ($entry in (Get-StartupEntries)) {
        Write-Host ("  [{0,-7}] {1}" -f $entry.Scope, $entry.Name)
        Write-Host ("            {0}" -f $entry.Command)
    }
    Write-Host ''
    Write-Host 'Tip: press Win+X, open Task Manager, and use the Startup apps tab to toggle them.'
}

# ----------------------------------------------------------------- clean

function Remove-PathSafe {
    param([string]$Path, [switch]$Recurse)
    if ($DryRun) { return $true }
    try {
        if ($Recurse) {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
        } else {
            Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
        }
        return $true
    } catch {
        return $false
    }
}

function Clear-FolderSafe {
    param([string]$Path)
    $freed = 0.0
    if (-not (Test-Path -LiteralPath $Path)) { return 0.0 }
    foreach ($item in (Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue)) {
        $size = if ($item.PSIsContainer) { Get-FolderBytes $item.FullName } else { [double]$item.Length }
        if (Remove-PathSafe -Path $item.FullName -Recurse:$item.PSIsContainer) {
            $freed += $size
        }
    }
    return $freed
}

function Invoke-Clean {
    $mode = if ($DryRun) { 'DRY RUN - nothing will be deleted' } else { 'removing safe junk' }
    Write-Host ''
    Write-Host ("== LaptopCare clean ({0}) ==" -f $mode)
    Write-Host ''

    $freeBefore = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace
    $total = 0.0

    # 1. User Temp: items older than 7 days.
    $cutoff = (Get-Date).AddDays(-7)
    $freed = 0.0
    foreach ($item in (Get-ChildItem -LiteralPath $env:TEMP -Force -ErrorAction SilentlyContinue)) {
        if ($item.LastWriteTime -ge $cutoff) { continue }
        $size = if ($item.PSIsContainer) { Get-FolderBytes $item.FullName } else { [double]$item.Length }
        if (Remove-PathSafe -Path $item.FullName -Recurse:$item.PSIsContainer) {
            $freed += $size
        }
    }
    $total += $freed
    Write-Host ("  Temp (>7 days old)       : {0,10}" -f (Format-Size $freed))

    # 2. SquirrelTemp leftovers.
    $freed = Clear-FolderSafe -Path (Join-Path $env:LOCALAPPDATA 'SquirrelTemp')
    $total += $freed
    Write-Host ("  SquirrelTemp             : {0,10}" -f (Format-Size $freed))

    # 3. Crash dumps older than 7 days.
    $freed = 0.0
    $crashDir = Join-Path $env:LOCALAPPDATA 'CrashDumps'
    if (Test-Path -LiteralPath $crashDir) {
        foreach ($item in (Get-ChildItem -LiteralPath $crashDir -Force -File -ErrorAction SilentlyContinue)) {
            if ($item.LastWriteTime -ge $cutoff) { continue }
            if (Remove-PathSafe -Path $item.FullName) {
                $freed += [double]$item.Length
            }
        }
    }
    $total += $freed
    Write-Host ("  CrashDumps (>7 days old) : {0,10}" -f (Format-Size $freed))

    # 4. Optional: pip + npm caches.
    if ($DevCaches) {
        $freed = Clear-FolderSafe -Path (Join-Path $env:LOCALAPPDATA 'pip\cache')
        $total += $freed
        Write-Host ("  pip cache                : {0,10}" -f (Format-Size $freed))

        $freed = Clear-FolderSafe -Path (Join-Path $env:LOCALAPPDATA 'npm-cache')
        $total += $freed
        Write-Host ("  npm cache                : {0,10}" -f (Format-Size $freed))
    }

    # 5. Optional: leftover installer files in Temp (>50 MB, older than 1 day).
    if ($OldInstallers) {
        $freed = 0.0
        $cutoffInstallers = (Get-Date).AddDays(-1)
        $installerExt = @('.msi', '.msix', '.msixbundle', '.msixupload', '.appx', '.appxbundle', '.exe', '.cab')
        foreach ($item in (Get-ChildItem -LiteralPath $env:TEMP -Force -File -ErrorAction SilentlyContinue)) {
            if ($item.LastWriteTime -ge $cutoffInstallers) { continue }
            if ($item.Length -lt 50MB) { continue }
            if ($installerExt -notcontains $item.Extension.ToLowerInvariant()) { continue }
            if (Remove-PathSafe -Path $item.FullName) {
                $freed += [double]$item.Length
                if ($DryRun) { Write-Host ("    would remove: {0} ({1})" -f $item.Name, (Format-Size $item.Length)) }
            }
        }
        $total += $freed
        Write-Host ("  Old installers in Temp   : {0,10}" -f (Format-Size $freed))
    }

    # 6. Optional: Recycle Bin.
    if ($RecycleBin) {
        $binBytes = Get-FolderBytes 'C:\$Recycle.Bin'
        if (-not $DryRun) {
            try { Clear-RecycleBin -DriveLetter C -Force -Confirm:$false -ErrorAction Stop } catch { }
            $binBytes = Get-FolderBytes 'C:\$Recycle.Bin'
        }
        $total += $binBytes
        Write-Host ("  Recycle Bin              : {0,10}" -f (Format-Size $binBytes))
    }

    Write-Host ''
    if ($DryRun) {
        Write-Host ("  Would free about         : {0,10}" -f (Format-Size $total))
    } else {
        Start-Sleep -Seconds 1
        $freeAfter = (Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").FreeSpace
        Write-Host ("  Freed                    : {0,10}" -f (Format-Size $total))
        Write-Host ("  Disk C: free now         : {0} of {1}" -f (Format-Size $freeAfter), (Format-Size ((Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'").Size)))
        if ($freeAfter -lt $freeBefore) {
            Write-Host '  (Windows may still be releasing deleted files; re-check in a moment.)'
        }
    }
    Write-Host ''
    Write-Host '  Not touched: documents, downloads, app data, OneDrive, models, and Saathi.'
}

# ----------------------------------------------------------------- main

switch ($Command) {
    'report'  { Invoke-Report }
    'startup' { Invoke-StartupList }
    'clean'   { Invoke-Clean }
}
