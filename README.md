# LaptopCare

[![CI](https://github.com/bhar7av/laptop-care/actions/workflows/ci.yml/badge.svg)](https://github.com/bhar7av/laptop-care/actions/workflows/ci.yml)

A small Windows helper that shows a health report for this laptop and removes
safe-to-delete junk. It only reads system information, and only deletes from
the known-safe locations listed below.

## Usage

Double-click `laptop-care.cmd` for a health report, or run it from a terminal:

```powershell
cd C:\Users\bharg\laptop-care

.\laptop-care.cmd                        # health report
.\laptop-care.cmd report -Html           # also saves an HTML copy to Desktop\laptop-report.html
.\laptop-care.cmd startup                # list every registered startup program
.\laptop-care.cmd clean -DryRun          # preview cleanup, deletes nothing
.\laptop-care.cmd clean                  # remove safe junk
.\laptop-care.cmd clean -DevCaches -OldInstallers
```

## What the report shows

- System: model, CPU, memory, disk free space, uptime, active power plan, battery
  health (from `powercfg /batteryreport`).
- Health flags for low disk, low memory, weak battery, long uptime.
- Top memory-using apps (grouped by process name).
- Registered startup programs.
- Largest folders in your profile and in `AppData\Local`.
- Cache sizes: Temp, SquirrelTemp, CrashDumps, pip cache, npm cache,
  HuggingFace models (used by Saathi), Recycle Bin.

## What `clean` removes

Default (safe):
- Files/folders in `%LOCALAPPDATA%\Temp` older than 7 days (locked files skipped)
- Contents of `%LOCALAPPDATA%\SquirrelTemp`
- Crash dumps in `%LOCALAPPDATA%\CrashDumps` older than 7 days

Optional switches:
- `-DevCaches`: clears `%LOCALAPPDATA%\pip\cache` and `%LOCALAPPDATA%\npm-cache`
  (packages are re-downloaded when needed).
- `-OldInstallers`: deletes installer files (`.msi`, `.msix`, `.exe`, `.cab`, ...)
  larger than 50 MB and older than 1 day from the user Temp folder.
- `-RecycleBin`: empties the Recycle Bin.
- `-DryRun`: shows what would be freed without deleting anything.

It never touches documents, downloads, app data, OneDrive, models, or Saathi.

## Requirements

Windows 10/11 with Windows PowerShell 5.1 (built in). No installation needed.

## Tests

`tests/smoke.ps1` checks PowerShell syntax and runs `startup`, `clean -DryRun`,
and `report` to verify headers and exit codes. It runs in CI on `windows-latest`.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\smoke.ps1
```

## License

MIT - see [LICENSE](LICENSE).
