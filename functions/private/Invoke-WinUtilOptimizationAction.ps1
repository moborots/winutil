function Invoke-WinUtilOptimizationAction {
    <#
    .SYNOPSIS
        Executes one Optimization-tab action from a WinUtil worker job.
    .DESCRIPTION
        UI controls are read on the interface thread and passed in as values. This function
        never reads or writes WPF controls directly from the worker runspace.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Button,
        [string]$Setting,
        [string]$State,
        [string]$BackupPath,
        [switch]$PreviewOnly
    )

    $operationName = $Button -replace "^WPFOpt", ""
    $status = "Running $operationName..."
    $result = $null
    $backupResult = $null

    Invoke-WPFUIThread -Async -Parameters @{ Status = $status } -ScriptBlock {
        param($Status)
        if ($sync.WPFOptStatus) { $sync.WPFOptStatus.Text = $Status }
        if ($sync.WPFOptProgress) {
            $sync.WPFOptProgress.Visibility = [Windows.Visibility]::Visible
            $sync.WPFOptProgress.IsIndeterminate = $true
            $sync.WPFOptProgress.Value = 0
        }
    }
    Step-WinUtilJob -Status $status -State "Indeterminate"

    try {
        switch ($Button) {
            "WPFOptStartupRefresh" {
                $status = "Reading startup entries..."
                Step-WinUtilJob -Status $status -Percent 15
                $result = @(Get-WinUtilStartupEntries)
            }
            "WPFOptResourcesRefresh" {
                $status = "Collecting CPU, memory, disk and process data..."
                Step-WinUtilJob -Status $status -Percent 15
                $result = Get-WinUtilResourceSnapshot
            }
            "WPFOptNetworkRefresh" {
                $status = "Checking adapters, DNS and connectivity..."
                Step-WinUtilJob -Status $status -Percent 15
                $result = Get-WinUtilNetworkDiagnostics
            }
            { $_ -in "WPFOptRepairDISMCheckHealth", "WPFOptRepairDISMScanHealth", "WPFOptRepairDISMRestoreHealth", "WPFOptRepairSFCScan" } {
                $operation = switch ($Button) {
                    "WPFOptRepairDISMCheckHealth" { "DISMCheckHealth" }
                    "WPFOptRepairDISMScanHealth" { "DISMScanHealth" }
                    "WPFOptRepairDISMRestoreHealth" { "DISMRestoreHealth" }
                    "WPFOptRepairSFCScan" { "SFCScan" }
                }
                $status = "Running $operation. This may take several minutes..."
                Step-WinUtilJob -Status $status -State "Indeterminate"
                $result = Invoke-WinUtilSystemRepair -Operation $operation -Confirm:$false -WhatIf:$PreviewOnly
            }
            "WPFOptExperienceApply" {
                if ([string]::IsNullOrWhiteSpace($Setting) -or [string]::IsNullOrWhiteSpace($State)) {
                    throw "Choose a Windows experience setting and state first."
                }
                $status = if ($PreviewOnly) { "Previewing $Setting..." } else { "Applying $Setting..." }
                Step-WinUtilJob -Status $status -State "Indeterminate"
                $result = Set-WinUtilExperience -Setting $Setting -State $State -BackupPath $BackupPath -Confirm:$false -WhatIf:$PreviewOnly
                if (-not $PreviewOnly -and $result) {
                    $backupResult = $result.BackupPath
                }
            }
            "WPFOptExperienceRestore" {
                if ([string]::IsNullOrWhiteSpace($BackupPath)) {
                    throw "Select a JSON backup file before restoring."
                }
                $status = if ($PreviewOnly) { "Previewing the selected backup..." } else { "Restoring Windows experience settings..." }
                Step-WinUtilJob -Status $status -State "Indeterminate"
                $result = Restore-WinUtilExperienceBackup -Path $BackupPath -Confirm:$false -WhatIf:$PreviewOnly
            }
            "WPFOptNetworkFlushDNS" {
                $status = if ($PreviewOnly) { "Previewing DNS cache operation..." } else { "Flushing the DNS resolver cache..." }
                Step-WinUtilJob -Status $status -State "Indeterminate"
                $result = Invoke-WinUtilNetworkRepair -Operation "FlushDNS" -Confirm:$false -WhatIf:$PreviewOnly
            }
            "WPFOptNetworkResetWinsock" {
                $status = if ($PreviewOnly) { "Previewing Winsock reset..." } else { "Resetting Winsock. A restart may be required..." }
                Step-WinUtilJob -Status $status -State "Indeterminate"
                $result = Invoke-WinUtilNetworkRepair -Operation "ResetWinsock" -Confirm:$false -WhatIf:$PreviewOnly
            }
            "WPFOptNetworkResetTCPIP" {
                $status = if ($PreviewOnly) { "Previewing TCP/IP reset..." } else { "Resetting TCP/IP. A restart may be required..." }
                Step-WinUtilJob -Status $status -State "Indeterminate"
                $result = Invoke-WinUtilNetworkRepair -Operation "ResetTCPIP" -Confirm:$false -WhatIf:$PreviewOnly
            }
            default {
                throw "Unknown Optimization action: $Button"
            }
        }

        $output = Format-WinUtilOptimizationReport -Button $Button -Result $result
        if ($null -ne $result -and $result.PSObject.Properties.Name -contains "Success" -and -not $result.Success) {
            throw "$operationName returned exit code $($result.ExitCode). Review the report and Windows logs."
        }

        $status = if ($PreviewOnly) {
            "Preview completed. No changes were made."
        } else {
            "Completed: $operationName"
        }

        Step-WinUtilJob -Status $status -Percent 100 -State "Normal" -Overlay "checkmark"
        Invoke-WPFUIThread -Async -Parameters @{
            Text = $output
            Status = $status
            BackupPath = $backupResult
        } -ScriptBlock {
            param($Text, $Status, $BackupPath)
            if ($sync.WPFOptOutput) { $sync.WPFOptOutput.Text = $Text }
            if ($sync.WPFOptStatus) { $sync.WPFOptStatus.Text = $Status }
            if (-not [string]::IsNullOrWhiteSpace($BackupPath) -and $sync.WPFOptBackupPath) {
                $sync.WPFOptBackupPath.Text = $BackupPath
            }
            if ($sync.WPFOptProgress) {
                $sync.WPFOptProgress.IsIndeterminate = $false
                $sync.WPFOptProgress.Value = 100
            }
        }
    } catch {
        $errorText = $_.Exception.Message
        if ($null -ne $result) {
            $report = Format-WinUtilOptimizationReport -Button $Button -Result $result
            if (-not [string]::IsNullOrWhiteSpace($report)) {
                $errorText += [Environment]::NewLine + [Environment]::NewLine + $report
            }
        }
        $status = "Failed: $($_.Exception.Message)"
        Step-WinUtilJob -Status $status -State "Error" -Overlay "warning"
        Invoke-WPFUIThread -Async -Parameters @{
            Text = $errorText
            Status = $status
        } -ScriptBlock {
            param($Text, $Status)
            if ($sync.WPFOptOutput) { $sync.WPFOptOutput.Text = $Text }
            if ($sync.WPFOptStatus) { $sync.WPFOptStatus.Text = $Status }
            if ($sync.WPFOptProgress) {
                $sync.WPFOptProgress.IsIndeterminate = $false
                $sync.WPFOptProgress.Value = 0
            }
        }
        throw
    }
}