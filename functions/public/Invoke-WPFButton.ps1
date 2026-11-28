function Invoke-WPFButton {

    <#

    .SYNOPSIS
        Routes a button press, deciding whether it is interface work or a job

    .DESCRIPTION
        This is the one place that classifies a button. Anything that changes the system runs
        through Start-WinUtilJob, which means it gets the busy flag, the progress bar, the
        taskbar item, the console banner and the log lines without each workflow arranging that
        for itself. Anything that only changes what the interface is showing runs here and now,
        because pushing it onto a worker would just make it slower.

    .PARAMETER Button
        The name of the button that was clicked

    #>

    Param ([string]$Button)

    # Clear the progress left behind by the previous job, but never while one is running
    if (-not $sync.ActiveJob) {
        Step-WinUtilJob -Hide
    }

    # Switch-driven buttons that change the system. Anything in feature.json counts too. The
    # WPFPanel* entries are the exception only when they hand off to a Windows applet, which is
    # what a missing function means; the two that carry one change the system themselves and
    # would otherwise run their waits on the interface thread with nothing reporting them.
    #
    # This is a whitelist on purpose: window chrome and popup toggles also reach here, because
    # every Button in $sync gets wired to this function, and they must not become jobs.
    $workButtons = @(
        "WPFInstallUpgrade", "WPFAddUltPerf", "WPFRemoveUltPerf",
        "WPFUpdatesdefault", "WPFUpdatesdisable", "WPFUpdatessecurity",
        "WPFGetInstalledAppx",
        "WPFOptStartupRefresh", "WPFOptResourcesRefresh", "WPFOptNetworkRefresh",
        "WPFOptRepairDISMCheckHealth", "WPFOptRepairDISMScanHealth",
        "WPFOptRepairDISMRestoreHealth", "WPFOptRepairSFCScan",
        "WPFOptExperienceApply", "WPFOptExperienceRestore",
        "WPFOptNetworkFlushDNS", "WPFOptNetworkResetWinsock", "WPFOptNetworkResetTCPIP"
    )

    $featureEntry = $sync.configs.feature.$Button
    # Feature installation owns its selection validation and snapshots the selection before it
    # starts a job. Wrapping it here would turn its "nothing selected" return into job success.
    $isConfigWork = $featureEntry -and $Button -ne "WPFFeatureInstall" -and
        ($Button -notlike "WPFPanel*" -or $featureEntry.function)

    # Optimization actions that alter Windows require a clear, foreground confirmation.
    # Preview-only experience changes deliberately skip confirmation because they write nothing.
    $optimizationSetting = $null
    $optimizationState = $null
    $optimizationBackupPath = $null
    $optimizationPreviewOnly = $false
    $optimizationErrorHandler = $null
    if ($Button -like "WPFOpt*") {
        $optimizationErrorHandler = {
            param($ErrorRecord)
            $errorText = $ErrorRecord.Exception.Message
            if ([string]::IsNullOrWhiteSpace($errorText)) { $errorText = $ErrorRecord.ToString() }
            $status = "Failed: $errorText"
            Invoke-WPFUIThread -Async -Parameters @{ Text = $errorText; Status = $status } -ScriptBlock {
                param($Text, $Status)
                if ($sync.WPFOptOutput) { $sync.WPFOptOutput.Text = $Text }
                if ($sync.WPFOptStatus) { $sync.WPFOptStatus.Text = $Status }
                if ($sync.WPFOptProgress) {
                    $sync.WPFOptProgress.IsIndeterminate = $false
                    $sync.WPFOptProgress.Value = 0
                }
            }
        }
        switch -Exact ($Button) {
            "WPFOptExperienceApply" {
                $optimizationSetting = [string]$sync.WPFOptExperienceSetting.SelectedItem.Tag
                $optimizationState = [string]$sync.WPFOptExperienceState.SelectedItem.Tag
                # Apply always creates a fresh timestamped restore point.
                $optimizationBackupPath = $null
                $optimizationPreviewOnly = [bool]$sync.OptimizationPreviewOnly.IsChecked
            }
            "WPFOptExperienceRestore" {
                $optimizationBackupPath = [string]$sync.WPFOptBackupPath.Text
                $optimizationPreviewOnly = [bool]$sync.OptimizationPreviewOnly.IsChecked
            }
            { $_ -in "WPFOptRepairDISMRestoreHealth", "WPFOptRepairSFCScan" } {
                $optimizationPreviewOnly = [bool]$sync.WPFOptRepairPreviewOnly.IsChecked
            }
            { $_ -in "WPFOptNetworkFlushDNS", "WPFOptNetworkResetWinsock", "WPFOptNetworkResetTCPIP" } {
                $optimizationPreviewOnly = [bool]$sync.WPFOptNetworkPreviewOnly.IsChecked
            }
        }

        $confirmationText = switch -Exact ($Button) {
            { $_ -in "WPFOptRepairDISMRestoreHealth", "WPFOptRepairSFCScan" } {
                if (-not $optimizationPreviewOnly) {
                    "RestoreHealth and SFC can modify Windows system files and may take several minutes. Continue?"
                }
            }
            "WPFOptExperienceApply" {
                if (-not $optimizationPreviewOnly) {
                    "Apply '$optimizationState' to '$optimizationSetting'? A JSON backup will be saved before registry values are changed."
                }
            }
            "WPFOptExperienceRestore" {
                if (-not $optimizationPreviewOnly) {
                    "Restore Windows experience registry values from the selected backup file?"
                }
            }
            "WPFOptNetworkFlushDNS" {
                if (-not $optimizationPreviewOnly) { "Clear the local DNS resolver cache?" }
            }
            "WPFOptNetworkResetWinsock" {
                if (-not $optimizationPreviewOnly) {
                    "Reset the Winsock catalog? Some network applications may need restarting."
                }
            }
            "WPFOptNetworkResetTCPIP" {
                if (-not $optimizationPreviewOnly) {
                    "Reset TCP/IP settings? A restart may be required and static IP settings may be affected."
                }
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($confirmationText)) {
            $answer = [Windows.MessageBox]::Show(
                $sync.Form,
                $confirmationText,
                "MOBOROTS Optimization - Confirm",
                [Windows.MessageBoxButton]::YesNo,
                [Windows.MessageBoxImage]::Warning
            )
            if ($answer -ne [Windows.MessageBoxResult]::Yes) { return }
        }
    }

    if ($isConfigWork -or $workButtons -contains $Button) {
        $updatesDisableConfirmed = $false
        if ($Button -eq "WPFUpdatesdisable") {
            $updatesDisableConfirmed = Confirm-WPFUpdatesdisable
            if (-not $updatesDisableConfirmed) {
                return
            }
        }

        $jobParameters = @{
            Button = $Button
            UpdatesDisableConfirmed = $updatesDisableConfirmed
            OptimizationSetting = $optimizationSetting
            OptimizationState = $optimizationState
            OptimizationBackupPath = $optimizationBackupPath
            OptimizationPreviewOnly = $optimizationPreviewOnly
        }
        if ($Button -eq "WPFInstallUpgrade") {
            $jobParameters.ManagerPreference = $sync.preferences.packagemanager
        }
        Start-WinUtilJob -Name (Get-WinUtilButtonLabel -Button $Button) -QueueIfBusy -Parameters $jobParameters -OnError $optimizationErrorHandler -ScriptBlock {
            param($Button, $UpdatesDisableConfirmed, $ManagerPreference, $OptimizationSetting, $OptimizationState, $OptimizationBackupPath, $OptimizationPreviewOnly)

            Invoke-WPFButtonAction -Button $Button -UpdatesDisableConfirmed:$UpdatesDisableConfirmed -ManagerPreference $ManagerPreference -OptimizationSetting $OptimizationSetting -OptimizationState $OptimizationState -OptimizationBackupPath $OptimizationBackupPath -OptimizationPreviewOnly:$OptimizationPreviewOnly
        }
        return
    }

    # A handler that throws on the interface thread would otherwise reach the user as a bare
    # message with no indication of which control produced it
    try {
        Invoke-WPFButtonAction -Button $Button
    } catch {
        Write-WinUtilErrorRecord -ErrorRecord $_ -Component "UI" -Context "Button '$Button'"
    }
}

function Get-WinUtilButtonLabel {
    <#
    .SYNOPSIS
        Returns the name a button's job should be reported under.

    .DESCRIPTION
        Whatever the button says is what the progress bar, the banner and the log say, so the
        wording never drifts from the interface and there is no second list to maintain. Falls
        back to the button name when there is nothing to read.
    #>
    param([string]$Button)

    $content = $sync.configs.feature.$Button.Content
    if (-not [string]::IsNullOrWhiteSpace($content)) {
        return $content
    }

    $control = $sync.$Button
    if ($control -and $control.Content) {
        $text = if ($control.Content -is [string]) { $control.Content } else { $control.Content.Text }
        if (-not [string]::IsNullOrWhiteSpace($text)) {
            return ([string]$text).Trim()
        }
    }

    $fallback = ($Button -replace '^WPF', '')
    if ([string]::IsNullOrWhiteSpace($fallback)) {
        return "WinUtil"
    }
    return $fallback
}

function Invoke-WPFButtonAction {

    <#

    .SYNOPSIS
        Invokes the function associated with the clicked button

    .DESCRIPTION
        The work itself. Called by Invoke-WPFButton, either directly or from inside a job, so it
        must not concern itself with progress, busy state or banners.

    .PARAMETER Button
        The name of the button that was clicked

    #>

    Param (
        [string]$Button,
        [switch]$UpdatesDisableConfirmed,
        [string]$ManagerPreference = $sync.preferences.packagemanager,
        [string]$OptimizationSetting,
        [string]$OptimizationState,
        [string]$OptimizationBackupPath,
        [switch]$OptimizationPreviewOnly
    )

    # Check if button is defined in feature config with function or InvokeScript
    if ($sync.configs.feature.$Button) {
        $buttonConfig = $sync.configs.feature.$Button

        # If button has a function defined, call it
        if ($buttonConfig.function) {
            $functionName = $buttonConfig.function
            if (Get-Command $functionName -ErrorAction SilentlyContinue) {
                & $functionName
                return
            }
        }

        # If button has InvokeScript defined, execute the scripts
        if ($buttonConfig.InvokeScript -and $buttonConfig.InvokeScript.Count -gt 0) {
            foreach ($script in $buttonConfig.InvokeScript) {
                if (-not [string]::IsNullOrWhiteSpace($script)) {
                    Invoke-Command -ScriptBlock ([scriptblock]::Create($script)) -ErrorAction Stop
                }
            }
            return
        }
    }

    # Fallback to hard-coded switch for buttons not in feature.json
    Switch -Wildcard ($Button) {
        "WPFTab?BT" {Invoke-WPFTab $Button}
        "WPFInstall" {Invoke-WPFInstall}
        "WPFUninstall" {Invoke-WPFUnInstall}
        "WPFInstallUpgrade" {Invoke-WPFInstallUpgrade -ManagerPreference $ManagerPreference}
        "WPFCollapseAllCategories" {Invoke-WPFToggleAllCategories -Action "Collapse"}
        "WPFExpandAllCategories" {Invoke-WPFToggleAllCategories -Action "Expand"}
        "WPFStandard" {Invoke-WPFPresets "Standard" -checkboxfilterpattern "WPFTweak*"}
        "WPFMinimal" {Invoke-WPFPresets "Minimal" -checkboxfilterpattern "WPFTweak*"}
        "WPFAdvanced" {Invoke-WPFPresets "Advanced" -checkboxfilterpattern "WPFTweak*"}
        "WPFClearTweaksSelection" {Invoke-WPFPresets -imported $true -checkboxfilterpattern "WPFTweak*"}
        "WPFClearInstallSelection" {Invoke-WPFPresets -imported $true -checkboxfilterpattern "WPFInstall*"}
        "WPFtweaksbutton" {Invoke-WPFtweaksbutton}
        "WPFOOSUbutton" {Invoke-WPFOOSU}
        "WPFAddUltPerf" {Invoke-WPFUltimatePerformance -Enable}
        "WPFRemoveUltPerf" {Invoke-WPFUltimatePerformance}
        "WPFundoall" {Invoke-WPFundoall}
        "WPFUpdatesdefault" {Invoke-WPFUpdatesdefault}
        "WPFUpdatesdisable" {Invoke-WPFUpdatesdisable -Confirmed:$UpdatesDisableConfirmed}
        "WPFUpdatessecurity" {Invoke-WPFUpdatessecurity}
        "WPFGetInstalled" {Invoke-WPFGetInstalled -CheckBox "winget"}
        "WPFGetInstalledTweaks" {Invoke-WPFGetInstalled -CheckBox "tweaks"}
        "WPFAppxRemoval" {Invoke-WPFTab "WPFTab6BT"}
        "WPFBackToTweaks" {Invoke-WPFTab "WPFTab2BT"}
        "WPFInstallSelectedAppx" {Invoke-WPFAppxInstall}
        "WPFRemoveSelectedAppx" {Invoke-WPFAppxRemoval}
        "WPFDefaultAppxSelection" {Invoke-WPFPresets "AppxDefault" -checkboxfilterpattern "WPFAppx*"}
        "WPFSelectAllAppx" {
            $sync.configs.appxHashtable.Keys | ForEach-Object {$sync.$_.IsChecked = $true}
        }
        "WPFClearAppxSelection" {
            $sync.configs.appxHashtable.Keys | ForEach-Object {$sync.$_.IsChecked = $false}
        }
        "WPFGetInstalledAppx" {
            $installedAppxPackages = Get-WinUtilInstalledAPPX
            Invoke-WPFUIThread -Parameters @{ Installed = $installedAppxPackages } -ScriptBlock {
                param($Installed)
                foreach ($appx in $sync.configs.appxHashtable.GetEnumerator()) {
                    if ($appx.Value.PackageId -in $Installed) {
                        $sync.$($appx.Key).IsChecked = $true
                    }
                }
            }
        }
        "WPFOptBrowseBackup" {
            $dialog = New-Object Microsoft.Win32.OpenFileDialog
            $dialog.Title = "Select a WinUtil experience backup"
            $dialog.Filter = "JSON backup (*.json)|*.json|All files (*.*)|*.*"
            $dialog.CheckFileExists = $true
            if ($dialog.ShowDialog($sync.Form)) {
                $sync.WPFOptBackupPath.Text = $dialog.FileName
            }
            break
        }
        "WPFOpt*" {
            Invoke-WinUtilOptimizationAction -Button $Button -Setting $OptimizationSetting -State $OptimizationState -BackupPath $OptimizationBackupPath -PreviewOnly:$OptimizationPreviewOnly
        }
        # Closing may be declined, or leave a job running that outlives the window, so the
        # goodbye belongs at the point the process actually ends rather than here
        "WPFCloseButton" {$sync.Form.Close()}
        "WPFMinimizeButton" {[Windows.SystemCommands]::MinimizeWindow($sync.Form)}
        "WPFMaximizeButton" {
            if ($sync.Form.WindowState -eq [Windows.WindowState]::Normal) {
                [Windows.SystemCommands]::MaximizeWindow($sync.Form)
            } else {
                [Windows.SystemCommands]::RestoreWindow($sync.Form)
            }
        }
        "WPFselectedAppsButton" {$sync.selectedAppsPopup.IsOpen = -not $sync.selectedAppsPopup.IsOpen}
    }
}
