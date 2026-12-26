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

function Invoke-Care {
    param([string[]]$Arguments)
    # Windows PowerShell 5.1 can turn native stderr (for example powercfg on a
    # machine without a battery) into a terminating error when redirected, so
    # keep stderr out of the pipeline and rely on the exit code plus stdout.
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $shell -NoProfile -ExecutionPolicy Bypass -File $resolved @Arguments 2>$null | Out-String
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    return [pscustomobject]@{ Output = $output; ExitCode = $code }
}

# 2. startup command runs and prints expected header.
$result = Invoke-Care -Arguments @('startup')
if ($result.ExitCode -ne 0) { throw ("startup exited with code {0}" -f $result.ExitCode) }
if ($result.Output -notmatch 'Registered startup programs') { throw 'startup output is missing its header' }
Write-Host 'OK: startup'

# 3. clean -DryRun never deletes anything and exits cleanly.
$result = Invoke-Care -Arguments @('clean', '-DryRun')
if ($result.ExitCode -ne 0) { throw ("clean -DryRun exited with code {0}" -f $result.ExitCode) }
if ($result.Output -notmatch 'DRY RUN') { throw 'clean -DryRun output is missing the dry-run banner' }
if ($result.Output -notmatch 'Would free about') { throw 'clean -DryRun output is missing the estimate line' }
Write-Host 'OK: clean -DryRun'

# 4. report runs and prints expected header.
$result = Invoke-Care -Arguments @('report')
if ($result.ExitCode -ne 0) { throw ("report exited with code {0}" -f $result.ExitCode) }
if ($result.Output -notmatch 'LaptopCare - laptop health report') { throw 'report output is missing its header' }
if ($result.Output -notmatch 'CACHES AND JUNK') { throw 'report output is missing the caches section' }
Write-Host 'OK: report'

Write-Host 'All smoke tests passed.'
