$ErrorActionPreference = 'Stop'

$scriptPath = Join-Path $PSScriptRoot '..\LaptopCare.ps1'
$resolved = (Resolve-Path $scriptPath).Path

# 1. PowerShell parser check (catches syntax errors without running anything).
$tokens = $null
$parseErrors = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($resolved, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors -and $parseErrors.Count -gt 0) {
    $parseErrors | ForEach-Object { Write-Host $_ }
    throw ('PowerShell syntax errors found: {0}' -f $parseErrors.Count)
}
Write-Host 'OK: syntax'

$shell = 'powershell'
if (-not (Get-Command powershell -ErrorAction SilentlyContinue)) {
    $shell = 'pwsh'
}

# 2. startup command runs and prints expected header.
$out = & $shell -NoProfile -ExecutionPolicy Bypass -File $resolved startup 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw ("startup exited with code {0}" -f $LASTEXITCODE) }
if ($out -notmatch 'Registered startup programs') { throw 'startup output is missing its header' }
Write-Host 'OK: startup'

# 3. clean -DryRun never deletes anything and exits cleanly.
$out = & $shell -NoProfile -ExecutionPolicy Bypass -File $resolved clean -DryRun 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw ("clean -DryRun exited with code {0}" -f $LASTEXITCODE) }
if ($out -notmatch 'DRY RUN') { throw 'clean -DryRun output is missing the dry-run banner' }
if ($out -notmatch 'Would free about') { throw 'clean -DryRun output is missing the estimate line' }
Write-Host 'OK: clean -DryRun'

# 4. report runs and prints expected header.
$out = & $shell -NoProfile -ExecutionPolicy Bypass -File $resolved report 2>&1 | Out-String
if ($LASTEXITCODE -ne 0) { throw ("report exited with code {0}" -f $LASTEXITCODE) }
if ($out -notmatch 'LaptopCare - laptop health report') { throw 'report output is missing its header' }
if ($out -notmatch 'CACHES AND JUNK') { throw 'report output is missing the caches section' }
Write-Host 'OK: report'

Write-Host 'All smoke tests passed.'
