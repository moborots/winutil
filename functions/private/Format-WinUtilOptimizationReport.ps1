function Format-WinUtilOptimizationReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Button,
        [AllowNull()]
        [object]$Result
    )

    if ($null -eq $Result -and $Button -ne "WPFOptStartupRefresh") {
        return "No report data was returned."
    }

    $lines = New-Object System.Collections.Generic.List[string]
    switch -Exact ($Button) {
        "WPFOptStartupRefresh" {
            $entries = if ($null -eq $Result) { @() } else { @($Result) }
            $lines.Add("Startup entries: $($entries.Count)")
            if ($entries.Count -eq 0) {
                $lines.Add("No Run/RunOnce or Startup-folder entries were found.")
            }
            foreach ($entry in $entries) {
                $lines.Add("")
                $lines.Add(("{0} [{1} / {2}]" -f $entry.Name, $entry.Scope, $entry.Kind))
                $lines.Add(("  Command: {0}" -f $entry.Command))
                $lines.Add(("  Source:  {0}" -f $entry.Source))
            }
        }
        "WPFOptResourcesRefresh" {
            $lines.Add("Computer: $($Result.ComputerName)")
            $lines.Add("Captured: $($Result.CapturedAt)")
            $lines.Add(("CPU load: {0}%" -f $Result.CpuLoadPercent))
            if ($Result.Memory) {
                $lines.Add(("Memory: {0} GB used / {1} GB ({2}%); {3} GB free" -f $Result.Memory.UsedGB, $Result.Memory.TotalGB, $Result.Memory.UsedPercent, $Result.Memory.FreeGB))
            }
            $lines.Add("")
            $lines.Add("Local disks:")
            $disks = @($Result.Disks)
            if ($disks.Count -eq 0) { $lines.Add("  No local fixed disks were reported.") }
            foreach ($disk in $disks) {
                $lines.Add(("  {0}: {1} GB free / {2} GB ({3}% free)" -f $disk.DeviceID, $disk.FreeGB, $disk.SizeGB, $disk.FreePercent))
            }
            $lines.Add("")
            $lines.Add("Top memory-consuming processes:")
            $processes = @($Result.TopProcesses)
            if ($processes.Count -eq 0) { $lines.Add("  No process data was returned.") }
            foreach ($process in $processes) {
                $lines.Add(("  {0} (PID {1}) - {2} MB RAM; CPU time {3}s" -f $process.Name, $process.Id, $process.MemoryMB, $process.CpuTimeSeconds))
            }
        }
        "WPFOptNetworkRefresh" {
            $lines.Add("Captured: $($Result.CapturedAt)")
            $lines.Add("")
            $lines.Add("Network adapters:")
            $adapters = @($Result.Adapters)
            if ($adapters.Count -eq 0) { $lines.Add("  No adapter data was returned.") }
            foreach ($adapter in $adapters) {
                $lines.Add(("  {0} - {1}; {2}; MAC {3}" -f $adapter.Name, $adapter.Status, $adapter.LinkSpeed, $adapter.MacAddress))
                if ($adapter.InterfaceDescription) { $lines.Add(("    {0}" -f $adapter.InterfaceDescription)) }
            }
            $lines.Add("")
            $lines.Add("IP configuration:")
            $configurations = @($Result.IPConfiguration)
            if ($configurations.Count -eq 0) { $lines.Add("  No IP configuration was returned.") }
            foreach ($configuration in $configurations) {
                $addresses = @($configuration.IPv4Address | ForEach-Object { if ($_.IPAddress) { $_.IPAddress } else { [string]$_ } }) -join ", "
                $gateways = @($configuration.IPv4DefaultGateway | ForEach-Object { if ($_.NextHop) { $_.NextHop } else { [string]$_ } }) -join ", "
                $dnsServers = @($configuration.DNSServer.ServerAddresses) -join ", "
                $lines.Add(("  {0}: IPv4 [{1}] | Gateway [{2}] | DNS [{3}]" -f $configuration.InterfaceAlias, $addresses, $gateways, $dnsServers))
            }
            $lines.Add("")
            $lines.Add("DNS resolution:")
            foreach ($check in @($Result.DNSChecks)) {
                $state = if ($check.Success) { "OK" } else { "FAILED" }
                $answers = @($check.Answers | ForEach-Object { $_.IPAddress }) -join ", "
                $detail = if ($answers) { " - $answers" } elseif ($check.Error) { " - $($check.Error)" } else { "" }
                $lines.Add(("  {0}: {1}{2}" -f $check.Host, $state, $detail))
            }
            $lines.Add("")
            $lines.Add("Connectivity:")
            foreach ($check in @($Result.ConnectivityChecks)) {
                $state = if ($check.Reachable) { "Reachable" } else { "Not reachable" }
                $lines.Add(("  {0}: {1}" -f $check.Target, $state))
            }
        }
        { $_ -in "WPFOptRepairDISMCheckHealth", "WPFOptRepairDISMScanHealth", "WPFOptRepairDISMRestoreHealth", "WPFOptRepairSFCScan" } {
            $lines.Add("Operation: $($Result.Operation)")
            if ($Result.PreviewOnly) {
                $lines.Add("Mode: Preview only")
                $lines.Add(("Command: {0} {1}" -f $Result.Executable, (@($Result.Arguments) -join " ")))
                $lines.Add("No DISM or SFC process was executed.")
            } else {
                $lines.Add(("Executable: {0}" -f $Result.Executable))
                $lines.Add(("Arguments: {0}" -f (@($Result.Arguments) -join " ")))
                $lines.Add(("Exit code: {0}" -f $Result.ExitCode))
                $lines.Add(("Result: {0}" -f $(if ($Result.Success) { "Success" } else { "Failed" })))
                $lines.Add(("Changes system files: {0}" -f $Result.ChangesSystemFiles))
                $lines.Add("Completed: $($Result.CompletedAt)")
            }
        }
        "WPFOptExperienceApply" {
            $lines.Add("Setting: $($Result.Setting)")
            $state = if ($Result.State) { $Result.State } else { $Result.RequestedState }
            $lines.Add("State: $state")
            if ($Result.PreviewOnly) {
                $lines.Add("Mode: Preview only")
                $lines.Add("No registry values were changed and no backup was written.")
                $lines.Add("Planned backup: $($Result.BackupPath)")
            } else {
                $lines.Add("Applied: $($Result.Applied)")
                $lines.Add("Backup: $($Result.BackupPath)")
                $lines.Add("Explorer restart recommended: $($Result.RestartExplorerRecommended)")
                $lines.Add("Completed: $($Result.CompletedAt)")
            }
            foreach ($change in @($Result.Changes)) {
                $lines.Add(("  {0}\{1}: {2} -> {3}" -f $change.Path, $change.Name, $change.OldValue, $change.NewValue))
            }
        }
        "WPFOptExperienceRestore" {
            $lines.Add("Setting: $($Result.Setting)")
            $lines.Add("Backup: $($Result.BackupPath)")
            if ($Result.PreviewOnly) {
                $lines.Add("Mode: Preview only")
                $lines.Add("The backup was validated; no registry values were changed.")
            } else {
                $lines.Add("Restored: $($Result.Restored)")
                $lines.Add("Completed: $($Result.CompletedAt)")
            }
            foreach ($change in @($Result.Changes)) {
                $lines.Add(("  {0}\{1}: {2}" -f $change.Path, $change.Name, $change.Action))
            }
        }
        { $_ -in "WPFOptNetworkFlushDNS", "WPFOptNetworkResetWinsock", "WPFOptNetworkResetTCPIP" } {
            $lines.Add("Operation: $($Result.Operation)")
            if ($Result.PreviewOnly) {
                $lines.Add("Mode: Preview only")
                $lines.Add(("Command: {0} {1}" -f $Result.Executable, (@($Result.Arguments) -join " ")))
                $lines.Add("No network command was executed.")
            } else {
                $lines.Add(("Executable: {0}" -f $Result.Executable))
                $lines.Add(("Arguments: {0}" -f (@($Result.Arguments) -join " ")))
                $lines.Add(("Exit code: {0}" -f $Result.ExitCode))
                $lines.Add(("Result: {0}" -f $(if ($Result.Success) { "Success" } else { "Failed" })))
                $lines.Add(("Restart recommended: {0}" -f $Result.RebootRecommended))
                $lines.Add("Completed: $($Result.CompletedAt)")
            }
        }
        default {
            return (ConvertTo-Json -InputObject $Result -Depth 8)
        }
    }

    return ($lines -join [Environment]::NewLine)
}
