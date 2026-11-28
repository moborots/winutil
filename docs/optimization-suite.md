# MOBOROTS Optimization Suite

The Optimization tab is integrated into the existing WinUtil WPF window. It uses the
repository's named-control routing, Start-WinUtilJob worker queue, and
Invoke-WPFUIThread dispatcher.

## WPF sections

| Section | Behavior |
|---|---|
| Startup Manager | Read-only Run/RunOnce registry and Startup-folder inventory. It never disables or removes entries. |
| Resource Snapshot | CPU load, memory use, logical disk capacity, and top memory-consuming processes. |
| Network Diagnostics | Network adapters, IP/DNS configuration, DNS resolution, and basic connectivity. |
| Windows Health Check | DISM CheckHealth and ScanHealth are read-only diagnostics. They require Administrator privileges but do not repair system files. |
| Windows Repair | DISM RestoreHealth and SFC may modify Windows system files. Each actual run requires foreground confirmation and Administrator privileges. Preview only displays the planned command and does not start either process. |
| Windows Experience | Reversible per-user Explorer and recommendation preferences. Apply and restore require confirmation; a JSON backup is written before apply. Preview only is available for both apply and restore. These HKCU preferences do not require elevation. |
| Network Repair | Flush DNS, reset Winsock, and reset TCP/IP. Actual operations require confirmation and Administrator privileges. Preview only displays the planned command without running it. |

Reset TCP/IP can affect manually configured static IP settings. Winsock and TCP/IP
resets may require a restart.

Reports are formatted as readable summaries and detail lists rather than raw JSON. The
status area shows the current operation, completion or failure, and progress. DISM/SFC
and network commands use an indeterminate progress indicator because their native tools
do not expose reliable per-operation percentage progress through this integration.

## PowerShell commands

| Command | Behavior |
|---|---|
| Get-WinUtilStartupEntries | Read-only startup inventory |
| Get-WinUtilResourceSnapshot | CPU, memory, disks, and top processes |
| Get-WinUtilNetworkDiagnostics | Adapter, IP, DNS, and connectivity diagnostics |
| Invoke-WinUtilSystemRepair -Operation ... | DISM CheckHealth/ScanHealth/RestoreHealth or SFC |
| Set-WinUtilExperience -Setting ... -State ... | Reversible per-user Windows experience preference |
| Restore-WinUtilExperienceBackup -Path ... | Validates and restores a MOBOROTS JSON backup |
| Invoke-WinUtilNetworkRepair -Operation ... | Flush DNS, reset Winsock, or reset TCP/IP |

## Examples

    Get-WinUtilStartupEntries | Format-Table -AutoSize
    Get-WinUtilResourceSnapshot | Format-List
    Get-WinUtilNetworkDiagnostics | ConvertTo-Json -Depth 8

    # Preview only: no registry values are changed and no backup is written
    Set-WinUtilExperience -Setting AdvertisingId -State Disable -WhatIf

    # Preview a registry restore; no registry values are written
    Restore-WinUtilExperienceBackup -Path .\experience-backup.json -WhatIf

    # Preview repair and network commands without requiring elevation
    Invoke-WinUtilSystemRepair -Operation DISMRestoreHealth -WhatIf
    Invoke-WinUtilNetworkRepair -Operation ResetTCPIP -WhatIf

    # Apply; the result includes the backup path
    Set-WinUtilExperience -Setting AdvertisingId -State Disable

    # Repairs and network resets require an elevated shell
    Invoke-WinUtilSystemRepair -Operation DISMScanHealth
    Invoke-WinUtilSystemRepair -Operation DISMRestoreHealth
    Invoke-WinUtilSystemRepair -Operation SFCScan
    Invoke-WinUtilNetworkRepair -Operation FlushDNS

## Safety boundaries

- No operation runs automatically when WinUtil starts.
- Startup, resource, network diagnostics, DISM CheckHealth, and DISM ScanHealth are read-only.
- DISM RestoreHealth, SFC, DNS cache flush, Winsock reset, and TCP/IP reset require an explicit UI confirmation and an elevated session.
- Windows Experience changes are limited to the current user's HKCU preferences and require UI confirmation. A JSON backup is saved before writes.
- Apply and restore previews use PowerShell WhatIf; no registry writes, backup writes, or native repair/network commands occur in preview mode.
- Restore accepts only the exact registry paths, names, DWORD types, and value ranges emitted by this feature's backup format. Unknown, duplicate, incomplete, or malformed entries are rejected before any write.
- Existing backup files are never overwritten by an apply operation.
- No Windows Defender, Windows Update, Firewall, VBS, Memory Integrity, SysMain, Search, or Pagefile settings are disabled.
- No startup entry is automatically disabled or removed.
- WPF controls are accessed only on the interface thread; longer operations run through WinUtil's existing job queue.

## Validation

Run from the repository root on Windows:

    .\tests\Validate-Optimization.ps1
    Import-Module Pester -RequiredVersion 5.8.0 -Force
    Invoke-Pester -Path 'pester/*.Tests.ps1' -Output Detailed -CI

The static validation checks PowerShell parser errors, XAML well-formedness, tab ordering,
required named controls, action routing, preview routing, human-readable report integration,
and recursive function bundling. Pester tests cover report formatting, WhatIf behavior,
administrator gates, backup validation, and the seventh Optimization tab. Actual WPF
launch and DISM/SFC/registry/network operations still need runtime testing on Windows 10/11.
