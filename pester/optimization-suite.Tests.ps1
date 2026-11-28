BeforeAll {
    $script:repoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..")).Path
    . (Join-Path $script:repoRoot "functions\public\Invoke-WinUtilOptimization.ps1")
    . (Join-Path $script:repoRoot "functions\private\Format-WinUtilOptimizationReport.ps1")
}

Describe "Optimization report formatting" {
    It "renders startup entries as readable details instead of raw JSON" {
        $entries = @(
            [pscustomobject]@{
                Name = "ExampleApp"
                Scope = "CurrentUser"
                Kind = "Registry"
                Command = '"C:\Apps\ExampleApp.exe" --startup'
                Source = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
            }
        )

        $report = Format-WinUtilOptimizationReport -Button "WPFOptStartupRefresh" -Result $entries

        $report | Should -Match "Startup entries: 1"
        $report | Should -Match "ExampleApp"
        $report | Should -Match "Command:"
        $report | Should -Not -Match '"Name"\s*:'
    }

    It "reports an empty startup inventory clearly" {
        $report = Format-WinUtilOptimizationReport -Button "WPFOptStartupRefresh" -Result @()

        $report | Should -Match "Startup entries: 0"
        $report | Should -Match "No Run/RunOnce or Startup-folder entries were found"
    }

    It "renders resource metrics and disk information" {
        $snapshot = [pscustomobject]@{
            ComputerName = "TEST-PC"
            CapturedAt = Get-Date
            CpuLoadPercent = 17
            Memory = [pscustomobject]@{ UsedGB = 4; TotalGB = 8; UsedPercent = 50; FreeGB = 4 }
            Disks = @([pscustomobject]@{ DeviceID = "C:"; FreeGB = 120; SizeGB = 240; FreePercent = 50 })
            TopProcesses = @([pscustomobject]@{ Name = "explorer"; Id = 123; MemoryMB = 100; CpuTimeSeconds = 4 })
        }

        $report = Format-WinUtilOptimizationReport -Button "WPFOptResourcesRefresh" -Result $snapshot

        $report | Should -Match "CPU load: 17%"
        $report | Should -Match "Memory:"
        $report | Should -Match "C:"
        $report | Should -Match "explorer"
    }
}

Describe "Optimization WhatIf and elevation gates" {
    BeforeEach {
        Mock Test-WinUtilAdministrator { $false }
    }

    It "previews DISM without requiring Administrator or starting a process" {
        $result = Invoke-WinUtilSystemRepair -Operation DISMRestoreHealth -WhatIf

        $result.PreviewOnly | Should -BeTrue
        $result.Executed | Should -BeFalse
        $result.ChangesSystemFiles | Should -BeTrue
        Should -Invoke Test-WinUtilAdministrator -Times 0 -Exactly
    }

    It "requires Administrator before running a real system repair" {
        { Invoke-WinUtilSystemRepair -Operation DISMRestoreHealth -Confirm:$false } | Should -Throw "*elevated PowerShell session*"
        Should -Invoke Test-WinUtilAdministrator -Times 1 -Exactly
    }

    It "previews network reset without requiring Administrator or running a command" {
        $result = Invoke-WinUtilNetworkRepair -Operation ResetTCPIP -WhatIf

        $result.PreviewOnly | Should -BeTrue
        $result.Executed | Should -BeFalse
        $result.RebootRecommended | Should -BeTrue
        Should -Invoke Test-WinUtilAdministrator -Times 0 -Exactly
    }

    It "requires Administrator before running a real network reset" {
        { Invoke-WinUtilNetworkRepair -Operation ResetWinsock -Confirm:$false } | Should -Throw "*elevated PowerShell session*"
        Should -Invoke Test-WinUtilAdministrator -Times 1 -Exactly
    }
}

Describe "Windows experience backup and restore safety" {
    It "previews registry changes without writing a backup or registry values" {
        Mock Set-Content { }
        Mock New-Item { }
        Mock New-ItemProperty { }

        $result = Set-WinUtilExperience -Setting AdvertisingId -State Disable -WhatIf

        $result.PreviewOnly | Should -BeTrue
        $result.ChangesApplied | Should -BeFalse
        $result.BackupCreated | Should -BeFalse
        @($result.Changes).Count | Should -Be 1
        Should -Invoke Set-Content -Times 0 -Exactly
        Should -Invoke New-Item -Times 0 -Exactly
        Should -Invoke New-ItemProperty -Times 0 -Exactly
    }

    It "validates and previews a restore without writing registry values" {
        $backupPath = Join-Path $TestDrive "experience-valid.json"
        [pscustomobject]@{
            Setting = "ExplorerThisPC"
            StateBeforeChange = @(
                [pscustomobject]@{
                    Path = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
                    Name = "LaunchTo"
                    Existed = $true
                    OldValue = 1
                    NewValue = 2
                    Type = "DWord"
                }
            )
            CreatedAt = Get-Date
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $backupPath -Encoding UTF8

        Mock New-Item { }
        Mock New-ItemProperty { }
        Mock Remove-ItemProperty { }

        $result = Restore-WinUtilExperienceBackup -Path $backupPath -WhatIf

        $result.PreviewOnly | Should -BeTrue
        $result.Restored | Should -BeFalse
        @($result.Changes).Count | Should -Be 1
        Should -Invoke New-Item -Times 0 -Exactly
        Should -Invoke New-ItemProperty -Times 0 -Exactly
        Should -Invoke Remove-ItemProperty -Times 0 -Exactly
    }

    It "rejects backups that target registry paths outside the allow-list" {
        $backupPath = Join-Path $TestDrive "experience-invalid.json"
        [pscustomobject]@{
            Setting = "AdvertisingId"
            StateBeforeChange = @(
                [pscustomobject]@{
                    Path = "HKLM:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo"
                    Name = "Enabled"
                    Existed = $true
                    OldValue = 1
                    NewValue = 0
                    Type = "DWord"
                }
            )
        } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $backupPath -Encoding UTF8

        { Restore-WinUtilExperienceBackup -Path $backupPath -WhatIf } | Should -Throw "*unsupported or duplicate registry value*"
    }
}
