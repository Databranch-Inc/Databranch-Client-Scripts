#Requires -Version 5.1

<#
.SYNOPSIS
    Deploys an attached PowerShell script and creates a hardware-attachment
    event-triggered scheduled task.

.DESCRIPTION
    Intended for use as a Datto RMM component.

    The target PowerShell script must be attached to the Datto RMM component.
    The component copies the attached script to:

        C:\Databranch\Client Scripts

    It then creates a scheduled task that runs the deployed script when Windows
    records DriverFrameworks-UserMode Event ID 2003, indicating that a
    user-mode device driver was loaded for attached hardware.

    The scheduled task runs as NT AUTHORITY\SYSTEM with highest privileges.

.PARAMETER SourceScriptName
    Exact file name of the PowerShell script attached to the Datto RMM
    component.

.PARAMETER DestinationScriptName
    Optional destination file name. When blank, SourceScriptName is used.

.PARAMETER DestinationFolder
    Folder where the persistent drive-letter script will be stored.

.PARAMETER TaskName
    Name assigned to the Windows scheduled task.

.PARAMETER EventDelaySeconds
    Number of seconds the task waits after receiving the hardware attachment
    event. This allows Windows time to enumerate the disk and assign an initial
    drive letter before the embedded script runs.

.PARAMETER RunImmediately
    When true, starts the scheduled task after registration for testing.

.PARAMETER ReportOnly
    Defaults to true. Set to false in Datto RMM to deploy the script and task.

.NOTES
    File Name    : Install-HardwareAttachmentScheduledTask.ps1
    Version      : 1.1.0.002
    Author       : Josh Britton
    Company      : Databranch
    PowerShell   : 5.1
    Run Context  : SYSTEM / Local Administrator

    Exit Codes:
      0 = Success
      1 = Runtime failure
      2 = Fatal pre-flight validation failure

.CHANGELOG
    1.1.0.002 - 2026-10-21 - Josh Britton
      - Replaced startup trigger with a hardware attachment event trigger.
      - Added DriverFrameworks-UserMode Operational log enablement.
      - Added configurable post-event delay.
      - Changed scheduled task registration to Task Scheduler XML.
      - Corrected PowerShell 5.1 syntax and validation handling.

    1.0.0.001 - 2026-10-21 - Josh Britton
      - Initial release.
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $false)]
    [string]$SourceScriptName = $(if ($env:SourceScriptName) {
        $env:SourceScriptName
    }
    else {
        ''
    }),

    [Parameter(Mandatory = $false)]
    [string]$DestinationScriptName = $(if ($env:DestinationScriptName) {
        $env:DestinationScriptName
    }
    else {
        ''
    }),

    [Parameter(Mandatory = $false)]
    [string]$DestinationFolder = $(if ($env:DestinationFolder) {
        $env:DestinationFolder
    }
    else {
        'C:\Databranch\Client Scripts'
    }),

    [Parameter(Mandatory = $false)]
    [string]$TaskName = $(if ($env:TaskName) {
        $env:TaskName
    }
    else {
        'Databranch - Drive Letter Update'
    }),

    [Parameter(Mandatory = $false)]
    [string]$EventDelaySeconds = $(if ($env:EventDelaySeconds) {
        $env:EventDelaySeconds
    }
    else {
        '10'
    }),

    [Parameter(Mandatory = $false)]
    [string]$RunImmediately = $(if ($env:RunImmediately) {
        $env:RunImmediately
    }
    else {
        'false'
    }),

    [Parameter(Mandatory = $false)]
    [string]$ReportOnly = $(if ($env:ReportOnly) {
        $env:ReportOnly
    }
    else {
        'true'
    })
)

function Install-HardwareAttachmentScheduledTask {
    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [string]$SourceScriptName,

        [Parameter(Mandatory = $false)]
        [string]$DestinationScriptName,

        [Parameter(Mandatory = $true)]
        [string]$DestinationFolder,

        [Parameter(Mandatory = $true)]
        [string]$TaskName,

        [Parameter(Mandatory = $true)]
        [string]$EventDelaySeconds,

        [Parameter(Mandatory = $true)]
        [string]$RunImmediately,

        [Parameter(Mandatory = $true)]
        [string]$ReportOnly
    )

    $ErrorActionPreference = 'Stop'

    $ScriptName = 'Install-HardwareAttachmentScheduledTask'
    $ScriptVersion = '1.1.0.002'

    $EventLogName = 'Microsoft-Windows-DriverFrameworks-UserMode/Operational'
    $EventProvider = 'Microsoft-Windows-DriverFrameworks-UserMode'
    $EventId = 2003

    $IsReportOnly = (
        $ReportOnly.Trim().ToLower() -ne 'false'
    )

    $ShouldRunImmediately = (
        $RunImmediately.Trim().ToLower() -eq 'true'
    )

    $SiteName = if ($env:CS_PROFILE_NAME) {
        $env:CS_PROFILE_NAME
    }
    else {
        'UnknownSite'
    }

    $Hostname = if ($env:CS_HOSTNAME) {
        $env:CS_HOSTNAME
    }
    else {
        $env:COMPUTERNAME
    }

    $LogRoot = 'C:\Databranch\ScriptLogs'
    $LogFolder = Join-Path -Path $LogRoot -ChildPath $ScriptName
    $LogFileName = '{0}_{1}.log' -f $ScriptName, (Get-Date -Format 'yyyy-MM-dd')
    $LogFile = Join-Path -Path $LogFolder -ChildPath $LogFileName

    function Initialize-Logging {
        if (-not (Test-Path -LiteralPath $LogFolder -PathType Container)) {
            New-Item `
                -Path $LogFolder `
                -ItemType Directory `
                -Force |
                Out-Null
        }

        Get-ChildItem `
            -LiteralPath $LogFolder `
            -Filter "$ScriptName`_*.log" `
            -File `
            -ErrorAction SilentlyContinue |
            Sort-Object -Property LastWriteTime -Descending |
            Select-Object -Skip 10 |
            Remove-Item -Force -ErrorAction SilentlyContinue
    }

    function Write-Log {
        param (
            [Parameter(Mandatory = $true)]
            [string]$Message,

            [Parameter(Mandatory = $false)]
            [ValidateSet('INFO', 'SUCCESS', 'DEBUG', 'WARN', 'ERROR')]
            [string]$Severity = 'INFO'
        )

        $LogLine = '{0} [{1}] {2}' -f
            (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),
            $Severity,
            $Message

        Add-Content `
            -LiteralPath $LogFile `
            -Value $LogLine `
            -Encoding UTF8

        switch ($Severity) {
            'WARN' {
                Write-Warning -Message $LogLine
            }

            default {
                Write-Output $LogLine
            }
        }
    }

    function Write-Console {
        param (
            [Parameter(Mandatory = $true)]
            [string]$Message,

            [Parameter(Mandatory = $false)]
            [ValidateSet('INFO', 'SUCCESS', 'DEBUG', 'WARN', 'ERROR')]
            [string]$Severity = 'INFO'
        )

        $Color = switch ($Severity) {
            'INFO'    { 'Cyan' }
            'SUCCESS' { 'Green' }
            'DEBUG'   { 'Magenta' }
            'WARN'    { 'Yellow' }
            'ERROR'   { 'Red' }
        }

        Write-Host "[$Severity] $Message" -ForegroundColor $Color
    }

    function ConvertTo-XmlEncodedValue {
        param (
            [Parameter(Mandatory = $true)]
            [AllowEmptyString()]
            [string]$Value
        )

        return [System.Security.SecurityElement]::Escape($Value)
    }

    try {
        Initialize-Logging
    }
    catch {
        Write-Output "ERROR: Unable to initialize logging: $($_.Exception.Message)"
        return 2
    }

    $ModeDisplay = if ($IsReportOnly) {
        'REPORT-ONLY (no changes made)'
    }
    else {
        'WRITE MODE (changes committed)'
    }

    Write-Log -Message "===== $ScriptName v$ScriptVersion ====="
    Write-Log -Message "Site     : $SiteName"
    Write-Log -Message "Hostname : $Hostname"
    Write-Log -Message (
        "Run As   : $([Security.Principal.WindowsIdentity]::GetCurrent().Name)"
    )
    Write-Log -Message "Mode     : $ModeDisplay"
    Write-Log -Message "Log File : $LogFile"

    Write-Console -Message "$ScriptName v$ScriptVersion"
    Write-Console -Message "Mode: $ModeDisplay"

    # =========================================================================
    # Pre-flight validation
    # =========================================================================

    try {
        if ([string]::IsNullOrWhiteSpace($DestinationScriptName)) {
            throw 'SourceScriptName was not provided.'
        }

        $SourceScriptName = [System.IO.Path]::GetFileName(
            $SourceScriptName.Trim()
        )

        if ([System.IO.Path]::GetExtension($SourceScriptName) -ne '.ps1') {
            throw 'SourceScriptName must reference a .ps1 file.'
        }

        if ([string]::IsNullOrWhiteSpace($DestinationFolder)) {
            $DestinationScriptName = $SourceScriptName
        }
        else {
            $DestinationScriptName = [System.IO.Path]::GetFileName(
                $DestinationScriptName.Trim()
            )
        }

        if ([System.IO.Path]::GetExtension($DestinationScriptName) -ne '.ps1') {
            throw 'DestinationScriptName must use the .ps1 extension.'
        }

        if ([string]::IsNullOrWhiteSpace($DestinationFolder)) {
            throw 'DestinationFolder may not be blank.'
        }

        if ([string]::IsNullOrWhiteSpace($TaskName)) {
            throw 'TaskName may not be blank.'
        }

        $DelaySeconds = 0
        $DelayValid = [int]::TryParse(
            $EventDelaySeconds.Trim(),
            [ref]$DelaySeconds
        )

        if (-not $DelayValid) {
            throw 'EventDelaySeconds must be a whole number.'
        }

        if ($DelaySeconds -lt 0 -or $DelaySeconds -gt 3600) {
            throw 'EventDelaySeconds must be between 0 and 3600.'
        }

        $SourcePath = Join-Path `
            -Path (Get-Location).Path `
            -ChildPath $SourceScriptName

        $DestinationPath = Join-Path `
            -Path $DestinationFolder `
            -ChildPath $DestinationScriptName

        if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
            throw "Attached script was not found: $SourcePath"
        }

        Write-Log -Message "Source script validated: $SourcePath"
        Write-Log -Message "Destination path: $DestinationPath"
        Write-Log -Message "Scheduled task name: $TaskName"
        Write-Log -Message "Event log: $EventLogName"
        Write-Log -Message "Hardware event ID: $EventId"
        Write-Log -Message "Event delay: $DelaySeconds second(s)"
    }
    catch {
        Write-Log `
            -Message "Pre-flight validation failed: $($_.Exception.Message)" `
            -Severity 'ERROR'

        Write-Console `
            -Message $_.Exception.Message `
            -Severity 'ERROR'

        return 2
    }

    # =========================================================================
    # Report-only output
    # =========================================================================

    if ($IsReportOnly) {
        Write-Log -Message (
            "[SKIPPED-REPORT] Would enable event log: $EventLogName"
        )

        Write-Log -Message (
            "[SKIPPED-REPORT] Would create folder: $DestinationFolder"
        )

        Write-Log -Message (
            "[SKIPPED-REPORT] Would deploy script: $DestinationPath"
        )

        Write-Log -Message (
            "[SKIPPED-REPORT] Would register hardware-triggered task: $TaskName"
        )

        Write-Log -Message (
            "[SKIPPED-REPORT] Trigger would monitor Event ID $EventId."
        )

        if ($ShouldRunImmediately) {
            Write-Log -Message (
                '[SKIPPED-REPORT] Would start the task immediately.'
            )
        }

        Write-Log `
            -Message 'Report-only evaluation completed successfully.' `
            -Severity 'SUCCESS'

        Write-Console `
            -Message 'Report-only evaluation completed.' `
            -Severity 'SUCCESS'

        return 0
    }

    # =========================================================================
    # Deployment
    # =========================================================================

    try {
        # The DriverFrameworks-UserMode Operational log may be disabled by
        # default. Enable it so the task's event subscription can receive
        # hardware attachment events.
        $WevtutilResult = & wevtutil.exe set-log $EventLogName /enabled:true 2>&1

        if ($LASTEXITCODE -ne 0) {
            throw (
                "Unable to enable event log '$EventLogName'. " +
                "wevtutil exit code: $LASTEXITCODE. " +
                "Output: $($WevtutilResult -join ' ')"
            )
        }

        Write-Log `
            -Message "Enabled event log: $EventLogName" `
            -Severity 'SUCCESS'

        if (-not (Test-Path -LiteralPath $DestinationFolder -PathType Container)) {
            New-Item `
                -Path $DestinationFolder `
                -ItemType Directory `
                -Force |
                Out-Null

            Write-Log -Message "Created destination folder: $DestinationFolder"
        }
        else {
            Write-Log -Message 'Destination folder already exists.'
        }

        $SourceHash = (
            Get-FileHash `
                -LiteralPath $SourcePath `
                -Algorithm SHA256
        ).Hash

        $CopyRequired = $true

        if (Test-Path -LiteralPath $DestinationPath -PathType Leaf) {
            $DestinationHash = (
                Get-FileHash `
                    -LiteralPath $DestinationPath `
                    -Algorithm SHA256
            ).Hash

            if ($SourceHash -eq $DestinationHash) {
                $CopyRequired = $false

                Write-Log -Message (
                    '[SKIPPED-CURRENT] Destination script already matches ' +
                    'the attached script.'
                )
            }
        }

        if ($CopyRequired) {
            Copy-Item `
                -LiteralPath $SourcePath `
                -Destination $DestinationPath `
                -Force

            Write-Log `
                -Message "[WROTE] Deployed script: $DestinationPath" `
                -Severity 'SUCCESS'
        }

        Unblock-File `
            -LiteralPath $DestinationPath `
            -ErrorAction SilentlyContinue

        # Task Scheduler uses ISO 8601 duration format:
        # PT10S = 10 seconds
        # PT0S  = no delay
        $DelayXml = 'PT{0}S' -f $DelaySeconds

        $EncodedTaskName = ConvertTo-XmlEncodedValue -Value $TaskName
        $EncodedScriptPath = ConvertTo-XmlEncodedValue -Value $DestinationPath

        $EventSubscription = @"
<QueryList>
  <Query Id="0" Path="$EventLogName">
    <Select Path="$EventLogName">
      *[System[
        Provider[@Name='$EventProvider']
        and EventID=$EventId
      ]]
    </Select>
  </Query>
</QueryList>
"@

        $EncodedSubscription = ConvertTo-XmlEncodedValue `
            -Value $EventSubscription

        $TaskXml = @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.4" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Runs $EncodedScriptPath when Windows detects attached hardware.</Description>
    <Author>Databranch</Author>
    <URI>\$EncodedTaskName</URI>
  </RegistrationInfo>
  <Triggers>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Subscription>$EncodedSubscription</Subscription>
      <Delay>$DelayXml</Delay>
    </EventTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>S-1-5-18</UserId>
      <LogonType>ServiceAccount</LogonType>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <DisallowStartOnRemoteAppSession>false</DisallowStartOnRemoteAppSession>
    <UseUnifiedSchedulingEngine>true</UseUnifiedSchedulingEngine>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT1H</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>PowerShell.exe</Command>
      <Arguments>-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "$EncodedScriptPath"</Arguments>
      <WorkingDirectory>$(
          ConvertTo-XmlEncodedValue -Value $DestinationFolder
      )</WorkingDirectory>
    </Exec>
  </Actions>
</Task>
"@

        # Register-ScheduledTask accepts the complete task XML and replaces an
        # existing task with the same name when -Force is used.
        Register-ScheduledTask `
            -TaskName $TaskName `
            -Xml $TaskXml `
            -Force |
            Out-Null

        Write-Log `
            -Message "[WROTE] Scheduled task registered: $TaskName" `
            -Severity 'SUCCESS'

        Write-Log -Message (
            "Task trigger: $EventLogName, Event ID $EventId"
        )

        if ($ShouldRunImmediately) {
            Start-ScheduledTask -TaskName $TaskName

            Write-Log `
                -Message 'Scheduled task started immediately.' `
                -Severity 'SUCCESS'
        }

        $RegisteredTask = Get-ScheduledTask `
            -TaskName $TaskName `
            -ErrorAction Stop

        if ($null -eq $RegisteredTask) {
            throw 'Scheduled task verification failed.'
        }

        $RegisteredTaskInfo = Get-ScheduledTaskInfo `
            -TaskName $TaskName `
            -ErrorAction Stop

        Write-Log -Message "Task state: $($RegisteredTask.State)"
        Write-Log -Message (
            "Last task result: $($RegisteredTaskInfo.LastTaskResult)"
        )

        Write-Log `
            -Message 'Hardware attachment task deployment completed.' `
            -Severity 'SUCCESS'

        Write-Console `
            -Message 'Hardware attachment task deployment completed.' `
            -Severity 'SUCCESS'

        return 0
    }
    catch {
        Write-Log `
            -Message "Deployment failed: $($_.Exception.Message)" `
            -Severity 'ERROR'

        Write-Console `
            -Message $_.Exception.Message `
            -Severity 'ERROR'

        return 1
    }
}

$Params = @{
    SourceScriptName      = $SourceScriptName
    DestinationScriptName = $DestinationScriptName
    DestinationFolder    = $DestinationFolder
    TaskName              = $TaskName
    EventDelaySeconds     = $EventDelaySeconds
    RunImmediately        = $RunImmediately
    ReportOnly            = $ReportOnly
}

$ExitCode = Install-HardwareAttachmentScheduledTask @Params
exit $ExitCode