#requires -Version 5.1
<#
.SYNOPSIS
    Safe diagnostic and maintenance commands for the MOBOROTS optimization suite.
.DESCRIPTION
    Read-only reports are the default. Changes and repair operations are explicit,
    support ShouldProcess/WhatIf where applicable, and never disable security or
    Windows Update services.
#>

function Get-WinUtilStartupEntries {
    [CmdletBinding()]
    param()

    $items = New-Object System.Collections.Generic.List[object]
    $runKeys = @(
        @{ Scope = "CurrentUser"; Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run" },
        @{ Scope = "CurrentUser"; Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce" },
        @{ Scope = "LocalMachine"; Path = "HKLM:\Software\Microsoft\Windows\CurrentVersion\Run" },
        @{ Scope = "LocalMachine"; Path = "HKLM:\Software\Microsoft\Windows\CurrentVersion\RunOnce" },
        @{ Scope = "LocalMachine"; Path = "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run" }
    )

    foreach ($key in $runKeys) {
        if (Test-Path -LiteralPath $key.Path) {
            $properties = Get-ItemProperty -LiteralPath $key.Path -ErrorAction SilentlyContinue
            if ($properties) {
                foreach ($property in $properties.PSObject.Properties) {
                    if ($property.Name -notlike "PS*") {
                        $items.Add([pscustomobject]@{
                            Name = $property.Name; Command = [string]$property.Value
                            Scope = $key.Scope; Source = $key.Path; Kind = "Registry"
                        })
                    }
                }
            }
        }
    }

    $startupFolders = @(
        @{ Scope = "CurrentUser"; Path = [Environment]::GetFolderPath("Startup") },
        @{ Scope = "AllUsers"; Path = [Environment]::GetFolderPath("CommonStartup") }
    )
    foreach ($folder in $startupFolders) {
        if ($folder.Path -and (Test-Path -LiteralPath $folder.Path)) {
            Get-ChildItem -LiteralPath $folder.Path -File -ErrorAction SilentlyContinue | ForEach-Object {
                $items.Add([pscustomobject]@{
                    Name = $_.BaseName; Command = $_.FullName; Scope = $folder.Scope
                    Source = $folder.Path; Kind = "StartupFolder"
                })
            }
        }
    }
    $items | Sort-Object Scope, Name
}

function Get-WinUtilResourceSnapshot {
    [CmdletBinding()]
    param([ValidateRange(1, 30)][int]$Top = 10)

    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction SilentlyContinue |
        Measure-Object -Property LoadPercentage -Average
    $totalMemoryGB = [math]::Round(([double]$os.TotalVisibleMemorySize / 1MB), 2)
    $freeMemoryGB = [math]::Round(([double]$os.FreePhysicalMemory / 1MB), 2)
    $usedMemoryGB = [math]::Round(($totalMemoryGB - $freeMemoryGB), 2)
    $memoryPercent = 0
    if ($totalMemoryGB -gt 0) { $memoryPercent = [math]::Round(($usedMemoryGB / $totalMemoryGB) * 100, 1) }

    $disks = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DriveType=3" -ErrorAction SilentlyContinue |
        Select-Object DeviceID,
            @{Name="SizeGB";Expression={[math]::Round($_.Size / 1GB, 2)}},
            @{Name="FreeGB";Expression={[math]::Round($_.FreeSpace / 1GB, 2)}},
            @{Name="FreePercent";Expression={if ($_.Size) {[math]::Round(($_.FreeSpace / $_.Size) * 100, 1)} else {0}}}
    $processes = Get-Process -ErrorAction SilentlyContinue |
        Sort-Object WorkingSet64 -Descending | Select-Object -First $Top Name, Id,
            @{Name="MemoryMB";Expression={[math]::Round($_.WorkingSet64 / 1MB, 1)}},
            @{Name="CpuTimeSeconds";Expression={if ($_.CPU -ne $null) {[math]::Round($_.CPU, 1)} else {$null}}}

    [pscustomobject]@{
        ComputerName = $env:COMPUTERNAME; CapturedAt = Get-Date
        CpuLoadPercent = [math]::Round([double]$cpu.Average, 0)
        Memory = [pscustomobject]@{
            TotalGB = $totalMemoryGB; UsedGB = $usedMemoryGB
            FreeGB = $freeMemoryGB; UsedPercent = $memoryPercent
        }
        Disks = @($disks); TopProcesses = @($processes)
    }
}

function Get-WinUtilNetworkDiagnostics {
    [CmdletBinding()]
    param()

    $adapters = Get-NetAdapter -ErrorAction SilentlyContinue |
        Select-Object Name, InterfaceDescription, Status, LinkSpeed, MacAddress
    $ipConfig = Get-NetIPConfiguration -ErrorAction SilentlyContinue |
        Select-Object InterfaceAlias, IPv4Address, IPv4DefaultGateway, DNSServer
    $dns = @()
    foreach ($name in @("www.microsoft.com", "www.github.com")) {
        try {
            $answer = Resolve-DnsName -Name $name -Type A -ErrorAction Stop |
                Select-Object -First 2 Name, IPAddress
            $dns += [pscustomobject]@{ Host = $name; Success = $true; Answers = @($answer); Error = $null }
        } catch {
            $dns += [pscustomobject]@{ Host = $name; Success = $false; Answers = @(); Error = $_.Exception.Message }
        }
    }
    $connectivity = @()
    foreach ($target in @("1.1.1.1", "8.8.8.8")) {
        $connectivity += [pscustomobject]@{
            Target = $target
            Reachable = [bool](Test-Connection -ComputerName $target -Count 1 -Quiet -ErrorAction SilentlyContinue)
        }
    }
    [pscustomobject]@{
        CapturedAt = Get-Date; Adapters = @($adapters); IPConfiguration = @($ipConfig)
        DNSChecks = @($dns); ConnectivityChecks = @($connectivity)
    }
}

function Test-WinUtilAdministrator {
    [CmdletBinding()]
    param()
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-WinUtilSystemRepair {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "High")]
    param(
        [Parameter(Mandatory)]
        [ValidateSet("DISMCheckHealth", "DISMScanHealth", "DISMRestoreHealth", "SFCScan")]
        [string]$Operation
    )

    $exe = Join-Path $env:SystemRoot "System32\dism.exe"
    $arguments = switch ($Operation) {
        "DISMCheckHealth" { @("/Online", "/Cleanup-Image", "/CheckHealth") }
        "DISMScanHealth" { @("/Online", "/Cleanup-Image", "/ScanHealth") }
        "DISMRestoreHealth" { @("/Online", "/Cleanup-Image", "/RestoreHealth") }
        "SFCScan" { $exe = Join-Path $env:SystemRoot "System32\sfc.exe"; @("/scannow") }
    }
    $readOnly = $Operation -in @("DISMCheckHealth", "DISMScanHealth")
    $action = if ($readOnly) { "Run read-only $Operation health check" } else { "Run system repair $Operation" }

    if (-not $PSCmdlet.ShouldProcess($env:COMPUTERNAME, $action)) {
        if ($WhatIfPreference) {
            return [pscustomobject]@{
                Operation = $Operation
                Executable = $exe
                Arguments = @($arguments)
                PreviewOnly = $true
                Executed = $false
                ChangesSystemFiles = -not $readOnly
                Message = "Preview only: no DISM or SFC process was started."
            }
        }
        return
    }

    if (-not (Test-WinUtilAdministrator)) {
        throw "Run this operation from an elevated PowerShell session."
    }

    Write-Host "Running $Operation. This may take several minutes..." -ForegroundColor Cyan
    & $exe @arguments
    $exitCode = $LASTEXITCODE
    $result = [pscustomobject]@{
        Operation = $Operation
        Executable = $exe
        Arguments = @($arguments)
        ExitCode = $exitCode
        Success = ($exitCode -eq 0)
        ChangesSystemFiles = -not $readOnly
        CompletedAt = Get-Date
    }
    if ($exitCode -ne 0) {
        Write-Warning "$Operation returned exit code $exitCode. Review the Windows servicing or SFC logs."
    }
    $result
}

function Set-WinUtilExperience {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "Medium")]
    param(
        [Parameter(Mandatory)]
        [ValidateSet("ExplorerThisPC", "ExplorerRecent", "AdvertisingId", "ConsumerSuggestions")]
        [string]$Setting,
        [Parameter(Mandatory)]
        [ValidateSet("Enable", "Disable")]
        [string]$State,
        [string]$BackupPath
    )

    $definitions = @{
        ExplorerThisPC = @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"; Name = "LaunchTo"; EnableValue = 1; DisableValue = 2 }
        )
        ExplorerRecent = @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer"; Name = "ShowRecent"; EnableValue = 1; DisableValue = 0 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer"; Name = "ShowFrequent"; EnableValue = 1; DisableValue = 0 }
        )
        AdvertisingId = @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo"; Name = "Enabled"; EnableValue = 1; DisableValue = 0 }
        )
        ConsumerSuggestions = @(
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SubscribedContent-338393Enabled"; EnableValue = 1; DisableValue = 0 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SubscribedContent-353694Enabled"; EnableValue = 1; DisableValue = 0 },
            @{ Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager"; Name = "SubscribedContent-353696Enabled"; EnableValue = 1; DisableValue = 0 }
        )
    }

    $changes = @()
    foreach ($entry in $definitions[$Setting]) {
        $exists = $false
        $oldValue = $null
        if (Test-Path -LiteralPath $entry.Path) {
            $current = Get-ItemProperty -LiteralPath $entry.Path -Name $entry.Name -ErrorAction SilentlyContinue
            if ($null -ne $current) {
                $oldValue = $current.($entry.Name)
                $exists = $true
            }
        }
        $newValue = $entry.DisableValue
        if ($State -eq "Enable") { $newValue = $entry.EnableValue }
        $changes += [pscustomobject]@{
            Path = $entry.Path
            Name = $entry.Name
            Existed = $exists
            OldValue = $oldValue
            NewValue = $newValue
            Type = "DWord"
        }
    }

    if ([string]::IsNullOrWhiteSpace($BackupPath)) {
        $folder = Join-Path $env:LOCALAPPDATA "winutil\backups"
        $BackupPath = Join-Path $folder ("experience-{0}.json" -f (Get-Date -Format "yyyyMMdd-HHmmss-fff"))
    }

    $action = "Set per-user Windows experience preference to $State; save backup to $BackupPath"
    if (-not $PSCmdlet.ShouldProcess($Setting, $action)) {
        if ($WhatIfPreference) {
            return [pscustomobject]@{
                Setting = $Setting
                State = $State
                PreviewOnly = $true
                ChangesApplied = $false
                BackupCreated = $false
                BackupPath = $BackupPath
                Changes = @($changes)
                Message = "Preview only: no registry values were changed and no backup was written."
            }
        }
        return
    }

    if (Test-Path -LiteralPath $BackupPath) {
        throw "Backup file already exists. Choose a different backup path to avoid overwriting an earlier restore point."
    }
    $folder = Split-Path -Parent $BackupPath
    if ($folder -and -not (Test-Path -LiteralPath $folder)) {
        New-Item -Path $folder -ItemType Directory -Force -ErrorAction Stop | Out-Null
    }

    [pscustomobject]@{
        Setting = $Setting
        StateBeforeChange = $changes
        CreatedAt = Get-Date
    } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $BackupPath -Encoding UTF8 -ErrorAction Stop

    foreach ($change in $changes) {
        if (-not (Test-Path -LiteralPath $change.Path)) {
            New-Item -Path $change.Path -Force -ErrorAction Stop | Out-Null
        }
        New-ItemProperty -LiteralPath $change.Path -Name $change.Name -Value $change.NewValue -PropertyType DWord -Force -ErrorAction Stop | Out-Null
    }

    [pscustomobject]@{
        Setting = $Setting
        State = $State
        BackupPath = $BackupPath
        Changes = @($changes)
        RestartExplorerRecommended = $true
        Applied = $true
        CompletedAt = Get-Date
    }
}

function Restore-WinUtilExperienceBackup {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "Medium")]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
        [string]$Path
    )

    $backup = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -ErrorAction Stop
    $allowedValues = @{
        ExplorerThisPC = @{
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced|LaunchTo" = @(1, 2)
        }
        ExplorerRecent = @{
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer|ShowRecent" = @(0, 1)
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer|ShowFrequent" = @(0, 1)
        }
        AdvertisingId = @{
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo|Enabled" = @(0, 1)
        }
        ConsumerSuggestions = @{
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager|SubscribedContent-338393Enabled" = @(0, 1)
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager|SubscribedContent-353694Enabled" = @(0, 1)
            "HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager|SubscribedContent-353696Enabled" = @(0, 1)
        }
    }

    $setting = [string]$backup.Setting
    if (-not $allowedValues.ContainsKey($setting) -or $null -eq $backup.StateBeforeChange) {
        throw "The selected file is not a valid MOBOROTS Windows experience backup."
    }

    $expected = $allowedValues[$setting]
    $backupItems = @($backup.StateBeforeChange)
    if ($backupItems.Count -ne $expected.Count) {
        throw "The backup does not contain the complete set of values for $setting. No values were restored."
    }

    $seen = @{}
    $restoreActions = @()
    foreach ($item in $backupItems) {
        if ($null -eq $item -or $item.Path -isnot [string] -or $item.Name -isnot [string]) {
            throw "The backup contains an invalid registry entry. No values were restored."
        }

        $key = "$($item.Path)|$($item.Name)"
        if (-not $expected.ContainsKey($key) -or $seen.ContainsKey($key)) {
            throw "The backup contains an unsupported or duplicate registry value. No values were restored."
        }
        if ($item.Type -ne "DWord" -or $item.Existed -isnot [bool]) {
            throw "The backup contains an unsupported registry value type or state. No values were restored."
        }

        $validValues = @($expected[$key])
        if ($item.NewValue -is [bool] -or $item.NewValue -isnot [System.ValueType] -or [double]$item.NewValue -notin $validValues) {
            throw "The backup contains an invalid target value. No values were restored."
        }
        if ($item.Existed) {
            if ($item.OldValue -is [bool] -or $item.OldValue -isnot [System.ValueType] -or [double]$item.OldValue -notin $validValues) {
                throw "The backup contains an invalid previous value. No values were restored."
            }
        } elseif ($null -ne $item.OldValue) {
            throw "The backup contains an unexpected previous value. No values were restored."
        }

        $seen[$key] = $true
        $restoreActions += [pscustomobject]@{
            Path = $item.Path
            Name = $item.Name
            Existed = [bool]$item.Existed
            OldValue = $item.OldValue
            Type = "DWord"
            Action = if ($item.Existed) { "Restore value" } else { "Remove value (it did not exist before the change)" }
        }
    }

    if ($seen.Count -ne $expected.Count) {
        throw "The backup is incomplete. No values were restored."
    }

    if (-not $PSCmdlet.ShouldProcess($Path, "Restore the previous $setting registry values")) {
        if ($WhatIfPreference) {
            return [pscustomobject]@{
                Setting = $setting
                BackupPath = $Path
                PreviewOnly = $true
                Restored = $false
                Changes = @($restoreActions)
                Message = "Preview only: the backup was validated, but no registry values were changed."
            }
        }
        return
    }

    foreach ($item in $restoreActions) {
        if ($item.Existed) {
            if (-not (Test-Path -LiteralPath $item.Path)) {
                New-Item -Path $item.Path -Force -ErrorAction Stop | Out-Null
            }
            New-ItemProperty -LiteralPath $item.Path -Name $item.Name -Value ([int]$item.OldValue) -PropertyType DWord -Force -ErrorAction Stop | Out-Null
        } else {
            if (Test-Path -LiteralPath $item.Path) {
                $current = Get-ItemProperty -LiteralPath $item.Path -Name $item.Name -ErrorAction SilentlyContinue
                if ($null -ne $current) {
                    Remove-ItemProperty -LiteralPath $item.Path -Name $item.Name -ErrorAction Stop
                }
            }
        }
    }

    [pscustomobject]@{
        Setting = $setting
        BackupPath = $Path
        Restored = $true
        PreviewOnly = $false
        Changes = @($restoreActions)
        CompletedAt = Get-Date
        Message = "The validated previous registry values were restored."
    }
}

function Invoke-WinUtilNetworkRepair {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = "High")]
    param(
        [Parameter(Mandatory)]
        [ValidateSet("FlushDNS", "ResetWinsock", "ResetTCPIP")]
        [string]$Operation
    )

    $command = switch ($Operation) {
        "FlushDNS" { @{ File = (Join-Path $env:SystemRoot "System32\ipconfig.exe"); Args = @("/flushdns"); Reboot = $false } }
        "ResetWinsock" { @{ File = (Join-Path $env:SystemRoot "System32\netsh.exe"); Args = @("winsock", "reset"); Reboot = $true } }
        "ResetTCPIP" { @{ File = (Join-Path $env:SystemRoot "System32\netsh.exe"); Args = @("int", "ip", "reset"); Reboot = $true } }
    }

    if (-not $PSCmdlet.ShouldProcess($env:COMPUTERNAME, $Operation)) {
        if ($WhatIfPreference) {
            return [pscustomobject]@{
                Operation = $Operation
                Executable = $command.File
                Arguments = @($command.Args)
                PreviewOnly = $true
                Executed = $false
                RebootRecommended = $command.Reboot
                Message = "Preview only: no network command was executed."
            }
        }
        return
    }

    if (-not (Test-WinUtilAdministrator)) {
        throw "Run this network repair operation from an elevated PowerShell session."
    }

    $arguments = $command.Args
    & $command.File @arguments
    $exitCode = $LASTEXITCODE
    $result = [pscustomobject]@{
        Operation = $Operation
        Executable = $command.File
        Arguments = @($arguments)
        ExitCode = $exitCode
        Success = ($exitCode -eq 0)
        RebootRecommended = $command.Reboot
        CompletedAt = Get-Date
    }
    if ($exitCode -ne 0) {
        Write-Warning "$Operation returned exit code $exitCode. Review the command output and Windows network configuration."
    }
    $result
}
