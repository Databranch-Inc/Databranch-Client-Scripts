#Requires -Version 5.1

<#
.SYNOPSIS
    Finds and optionally removes locally hosted printer queues using a specified driver.

.DESCRIPTION
    Inspects installed printer queues and identifies printers that meet both of the
    following conditions:

      1. The printer queue is hosted by the local computer.
      2. The printer is using the specified printer driver.

    By default, the script operates in report-only mode and does not remove printers.
    Set ReportOnly to "false" to enable printer removal.

    The driver comparison can be performed as an exact match or wildcard match.

    The script supports:
      - Datto RMM component environment variables
      - Manual PowerShell execution
      - PowerShell 5.1
      - SYSTEM execution
      - Structured logging
      - Report-only operation
      - WhatIf support during write mode
      - Post-removal verification

.PARAMETER DriverName
    Printer driver name to match.

    Datto RMM environment variable:
        DriverName

    Example:
        HP Universal Printing PCL 6

.PARAMETER MatchType
    Determines how DriverName is compared.

    Valid values:
        Exact
        Wildcard

    Exact performs a case-insensitive equality comparison.

    Wildcard uses PowerShell -like matching. If no wildcard characters are supplied,
    the driver value is automatically wrapped in asterisks.

    Default:
        Exact

.PARAMETER ReportOnly
    Controls whether matching printers are removed.

    Set to "true" to report matches without making changes.
    Set to "false" to remove matching printers.

    Any value other than the explicit string "false" remains in report-only mode.

    Default:
        true

.PARAMETER VerboseOutput
    Controls detailed per-printer logging.

    Set to "true" to log each printer evaluated.
    Set to "false" to suppress normal per-printer detail.

    Warnings, errors, matched printers, and summary information are always logged.

    Default:
        true

.PARAMETER SiteName
    Datto RMM site name. Automatically populated from CS_PROFILE_NAME.

.PARAMETER Hostname
    Datto RMM device hostname. Automatically populated from CS_HOSTNAME.

.EXAMPLE
    .\Remove-LocalPrinterByDriver.ps1 `
        -DriverName "HP Universal Printing PCL 6"

    Reports locally hosted printers using the exact specified driver.
    No printers are removed.

.EXAMPLE
    .\Remove-LocalPrinterByDriver.ps1 `
        -DriverName "HP Universal Printing PCL 6" `
        -ReportOnly "false"

    Removes locally hosted printers using the exact specified driver.

.EXAMPLE
    .\Remove-LocalPrinterByDriver.ps1 `
        -DriverName "*Universal*PCL*" `
        -MatchType "Wildcard" `
        -ReportOnly "false"

    Removes locally hosted printers whose driver names match the wildcard pattern.

.EXAMPLE
    .\Remove-LocalPrinterByDriver.ps1 `
        -DriverName "Microsoft Print To PDF" `
        -ReportOnly "false" `
        -WhatIf

    Shows what would be removed through PowerShell's WhatIf functionality while
    retaining write-mode discovery and validation.

.NOTES
    File Name      : Remove-LocalPrinterByDriver.ps1
    Version        : 1.0.0.0
    Author         : Josh Britton
    Contributors   :
    Company        : Databranch
    Created        : 2026-11-05
    Last Modified  : 2026-11-05
    Modified By    : Josh Britton
    Requires       : PowerShell 5.1+
    Run Context    : SYSTEM or Local Administrator
    DattoRMM       : Compatible - supports environment variable input
    Client Scope   : All clients

    Requirements:
        - Windows Print Spooler service must be installed.
        - The PrintManagement module must be available.
        - Write mode requires administrative rights.

    Exit Codes:
        0 - Success, including no matching printers
        1 - Runtime failure
        2 - Fatal pre-flight validation failure

    Output Design:
        Write-Log     - Structured output written to the log file and stdout.
        Write-Console - Human-friendly colored output for interactive runs.

    Log Location:
        C:\Databranch\ScriptLogs\Remove-LocalPrinterByDriver\
        Remove-LocalPrinterByDriver_yyyy-MM-dd.log

.CHANGELOG
    v1.0.0.0 - 2026-11-05 - Josh Britton
        - Initial release.
        - Added local print-server validation.
        - Added exact and wildcard driver matching.
        - Added report-only safety mode.
        - Added WhatIf support.
        - Added post-removal verification.
        - Added Datto RMM parameter fallback.
        - Added structured logging and log rotation.
#>

[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param (
    [Parameter(Mandatory = $false)]
    [ValidateNotNullOrEmpty()]
    [string]$DriverName = $(if ($env:DriverName) {
        $env:DriverName
    }
    else {
        ''
    }),

    [Parameter(Mandatory = $false)]
    [ValidateSet('Exact', 'Wildcard')]
    [string]$MatchType = $(if ($env:MatchType) {
        $env:MatchType
    }
    else {
        'Exact'
    }),

    [Parameter(Mandatory = $false)]
    [string]$ReportOnly = $(if ($env:ReportOnly) {
        $env:ReportOnly
    }
    else {
        'true'
    }),

    [Parameter(Mandatory = $false)]
    [string]$VerboseOutput = $(if ($env:VerboseOutput) {
        $env:VerboseOutput
    }
    else {
        'true'
    }),

    [Parameter(Mandatory = $false)]
    [string]$SiteName = $(if ($env:CS_PROFILE_NAME) {
        $env:CS_PROFILE_NAME
    }
    else {
        'UnknownSite'
    }),

    [Parameter(Mandatory = $false)]
    [string]$Hostname = $(if ($env:CS_HOSTNAME) {
        $env:CS_HOSTNAME
    }
    else {
        $env:COMPUTERNAME
    })
)

function Remove-LocalPrinterByDriver {
    <#
    .SYNOPSIS
        Internal master function. See script-level help for full documentation.
    #>

    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param (
        [string]$DriverName,
        [ValidateSet('Exact', 'Wildcard')]
        [string]$MatchType,
        [string]$ReportOnly,
        [string]$VerboseOutput,
        [string]$SiteName,
        [string]$Hostname
    )

    # ==========================================================================
    # CONFIGURATION
    # ==========================================================================

    $ScriptName    = 'Remove-LocalPrinterByDriver'
    $ScriptVersion = '1.0.0.0'
    $LogRoot       = 'C:\Databranch\ScriptLogs'
    $LogFolder     = Join-Path -Path $LogRoot -ChildPath $ScriptName
    $LogDate       = Get-Date -Format 'yyyy-MM-dd'
    $LogFile       = Join-Path -Path $LogFolder -ChildPath "$($ScriptName)_$($LogDate).log"
    $MaxLogFiles   = 10

    # Datto RMM Boolean-style inputs are strings. Only the explicit value
    # "false" enables writes. All other values remain safely report-only.
    $IsReportOnly = ($ReportOnly.Trim().ToLower() -ne 'false')
    $IsVerbose    = ($VerboseOutput.Trim().ToLower() -eq 'true')

    $ModeDisplay = if ($IsReportOnly) {
        'REPORT-ONLY (no changes made)'
    }
    else {
        'WRITE MODE (printer removal enabled)'
    }

    # ==========================================================================
    # LOGGING FUNCTIONS
    # ==========================================================================

    function Initialize-Logging {
        try {
            if (-not (Test-Path -LiteralPath $LogFolder)) {
                New-Item -ItemType Directory -Path $LogFolder -Force | Out-Null
            }

            $ExistingLogs = @(
                Get-ChildItem -LiteralPath $LogFolder -Filter "$($ScriptName)_*.log" -File |
                    Sort-Object -Property LastWriteTime -Descending
            )

            if ($ExistingLogs.Count -ge $MaxLogFiles) {
                $ExistingLogs |
                    Select-Object -Skip ($MaxLogFiles - 1) |
                    ForEach-Object {
                        Remove-Item -LiteralPath $_.FullName -Force
                    }
            }
        }
        catch {
            Write-Warning "Could not initialize logging at '$LogFolder': $($_.Exception.Message)"
        }
    }

    function Write-Log {
        param (
            [Parameter(Mandatory = $false)]
            [AllowEmptyString()]
            [string]$Message = '',

            [Parameter(Mandatory = $false)]
            [ValidateSet('INFO', 'WARN', 'ERROR', 'SUCCESS', 'DEBUG')]
            [string]$Severity = 'INFO'
        )

        $Timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        $LogEntry  = "[$Timestamp] [$Severity] $Message"

        switch ($Severity) {
            'INFO' {
                Write-Output $LogEntry
            }

            'WARN' {
                Write-Warning $LogEntry
            }

            'ERROR' {
                Write-Error $LogEntry -ErrorAction Continue
            }

            'SUCCESS' {
                Write-Output $LogEntry
            }

            'DEBUG' {
                Write-Output $LogEntry
            }
        }

        try {
            Add-Content -LiteralPath $LogFile -Value $LogEntry -Encoding UTF8
        }
        catch {
            Write-Warning "[$Timestamp] [WARN] Could not write to log file: $($_.Exception.Message)"
        }
    }

    function Write-Console {
        param (
            [Parameter(Mandatory = $false)]
            [AllowEmptyString()]
            [string]$Message = '',

            [Parameter(Mandatory = $false)]
            [ValidateSet('INFO', 'WARN', 'ERROR', 'SUCCESS', 'DEBUG', 'PLAIN')]
            [string]$Severity = 'PLAIN',

            [Parameter(Mandatory = $false)]
            [int]$Indent = 0
        )

        $Prefix = '  ' * $Indent

        $SeverityColors = @{
            INFO    = 'Cyan'
            SUCCESS = 'Green'
            WARN    = 'Yellow'
            ERROR   = 'Red'
            DEBUG   = 'Magenta'
            PLAIN   = 'Gray'
        }

        $Color = $SeverityColors[$Severity]

        if ($Severity -eq 'PLAIN') {
            Write-Host "$Prefix$Message" -ForegroundColor $Color
        }
        else {
            Write-Host $Prefix -NoNewline
            Write-Host "[$Severity]" -ForegroundColor $Color -NoNewline
            Write-Host " $Message" -ForegroundColor White
        }
    }

    function Write-VerboseLog {
        param (
            [Parameter(Mandatory = $false)]
            [AllowEmptyString()]
            [string]$Message = '',

            [Parameter(Mandatory = $false)]
            [ValidateSet('INFO', 'WARN', 'ERROR', 'SUCCESS', 'DEBUG')]
            [string]$Severity = 'INFO',

            [Parameter(Mandatory = $false)]
            [int]$Indent = 0
        )

        if (-not $IsVerbose) {
            return
        }

        Write-Log -Message $Message -Severity $Severity
        Write-Console -Message $Message -Severity $Severity -Indent $Indent
    }

    function Write-Banner {
        param (
            [Parameter(Mandatory = $true)]
            [string]$Title,

            [Parameter(Mandatory = $false)]
            [string]$Color = 'Cyan'
        )

        $Line = '=' * 60

        Write-Host ''
        Write-Host $Line -ForegroundColor $Color
        Write-Host "  $Title" -ForegroundColor White
        Write-Host $Line -ForegroundColor $Color
        Write-Host ''
    }

    function Write-Section {
        param (
            [Parameter(Mandatory = $true)]
            [string]$Title,

            [Parameter(Mandatory = $false)]
            [string]$Color = 'Cyan'
        )

        $TitleString = "---- $Title "
        $Padding = '-' * [Math]::Max(0, (60 - $TitleString.Length))

        Write-Host ''
        Write-Host "$TitleString$Padding" -ForegroundColor $Color
    }

    # ==========================================================================
    # PRINTER HELPER FUNCTIONS
    # ==========================================================================

    function Test-LocalPrinterQueue {
        param (
            [Parameter(Mandatory = $true)]
            [Microsoft.Management.Infrastructure.CimInstance]$Printer
        )

        $LocalNames = @(
            $env:COMPUTERNAME
            "\\$($env:COMPUTERNAME)"
            'localhost'
            '\\localhost'
            '.'
        )

        # Win32_Printer.Local is the primary indicator. SystemName provides
        # an additional check against printers hosted on a remote print server.
        if ($Printer.Local -eq $true) {
            return $true
        }

        if ([string]::IsNullOrWhiteSpace([string]$Printer.SystemName)) {
            return $true
        }

        foreach ($LocalName in $LocalNames) {
            if ([string]$Printer.SystemName -ieq $LocalName) {
                return $true
            }
        }

        return $false
    }

    function Test-DriverMatch {
        param (
            [Parameter(Mandatory = $true)]
            [AllowEmptyString()]
            [string]$InstalledDriver,

            [Parameter(Mandatory = $true)]
            [string]$RequestedDriver,

            [Parameter(Mandatory = $true)]
            [ValidateSet('Exact', 'Wildcard')]
            [string]$ComparisonType
        )

        if ([string]::IsNullOrWhiteSpace($InstalledDriver)) {
            return $false
        }

        if ($ComparisonType -eq 'Exact') {
            return ($InstalledDriver.Trim() -ieq $RequestedDriver.Trim())
        }

        $Pattern = $RequestedDriver.Trim()

        if (($Pattern -notmatch '\*') -and ($Pattern -notmatch '\?')) {
            $Pattern = "*$Pattern*"
        }

        return ($InstalledDriver -like $Pattern)
    }

    # ==========================================================================
    # MAIN EXECUTION
    # ==========================================================================

    $ErrorActionPreference = 'Stop'
    Initialize-Logging

    $RunAs = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name

    Write-Log -Message "===== $ScriptName v$ScriptVersion =====" -Severity INFO
    Write-Log -Message "Site       : $SiteName" -Severity INFO
    Write-Log -Message "Hostname   : $Hostname" -Severity INFO
    Write-Log -Message "Run As     : $RunAs" -Severity INFO
    Write-Log -Message "Mode       : $ModeDisplay" -Severity INFO
    Write-Log -Message "Driver     : $DriverName" -Severity INFO
    Write-Log -Message "Match Type : $MatchType" -Severity INFO
    Write-Log -Message "Log File   : $LogFile" -Severity INFO

    Write-Banner -Title "$($ScriptName.ToUpper()) v$ScriptVersion"
    Write-Console -Message "Site       : $SiteName" -Severity PLAIN
    Write-Console -Message "Hostname   : $Hostname" -Severity PLAIN
    Write-Console -Message "Run As     : $RunAs" -Severity PLAIN
    Write-Console -Message "Mode       : $ModeDisplay" -Severity PLAIN
    Write-Console -Message "Driver     : $DriverName" -Severity PLAIN
    Write-Console -Message "Match Type : $MatchType" -Severity PLAIN
    Write-Console -Message "Log File   : $LogFile" -Severity PLAIN

    try {
        # ======================================================================
        # PRE-FLIGHT VALIDATION
        # ======================================================================

        Write-Section -Title 'Pre-flight validation'
        Write-Log -Message 'Performing pre-flight validation.' -Severity INFO

        $PreflightFailures = New-Object -TypeName 'System.Collections.Generic.List[string]'

        if ([string]::IsNullOrWhiteSpace($DriverName)) {
            $PreflightFailures.Add(
                'DriverName is required. Provide it as a parameter or Datto RMM component variable.'
            )
        }

        $PrintManagementModule = Get-Module -ListAvailable -Name 'PrintManagement' |
            Select-Object -First 1

        if ($null -eq $PrintManagementModule) {
            $PreflightFailures.Add(
                'The PrintManagement PowerShell module is not installed or available.'
            )
        }

        $SpoolerService = Get-Service -Name 'Spooler' -ErrorAction SilentlyContinue

        if ($null -eq $SpoolerService) {
            $PreflightFailures.Add(
                'The Print Spooler service is not installed on this computer.'
            )
        }

        if ($PreflightFailures.Count -gt 0) {
            foreach ($Failure in $PreflightFailures) {
                Write-Log -Message $Failure -Severity ERROR
                Write-Console -Message $Failure -Severity ERROR
            }

            Write-Banner -Title 'FATAL PRE-FLIGHT FAILURE' -Color 'Red'
            exit 2
        }

        Import-Module -Name 'PrintManagement' -ErrorAction Stop

        Write-Log -Message 'Pre-flight validation completed successfully.' -Severity SUCCESS
        Write-Console -Message 'Pre-flight validation completed successfully.' -Severity SUCCESS

        if ($SpoolerService.Status -ne 'Running') {
            Write-Log -Message (
                "Print Spooler status is '$($SpoolerService.Status)'. " +
                'Printer enumeration or removal may fail.'
            ) -Severity WARN

            Write-Console -Message (
                "Print Spooler status is '$($SpoolerService.Status)'."
            ) -Severity WARN
        }

        # ======================================================================
        # DISCOVERY
        # ======================================================================

        Write-Section -Title 'Discovering printers'
        Write-Log -Message 'Enumerating installed printer queues.' -Severity INFO

        $AllPrinters = @(
            Get-CimInstance -ClassName 'Win32_Printer' -ErrorAction Stop
        )

        Write-Log -Message "Installed printer queues discovered: $($AllPrinters.Count)" -Severity INFO
        Write-Console -Message "Installed printer queues: $($AllPrinters.Count)" -Severity INFO

        $LocalPrinters  = New-Object -TypeName 'System.Collections.Generic.List[PSObject]'
        $MatchedPrinters = New-Object -TypeName 'System.Collections.Generic.List[PSObject]'

        foreach ($Printer in $AllPrinters) {
            $IsLocalQueue = Test-LocalPrinterQueue -Printer $Printer

            if (-not $IsLocalQueue) {
                Write-VerboseLog -Message (
                    "[SKIPPED-NO-MATCH] Printer '$($Printer.Name)' is hosted by " +
                    "'$($Printer.SystemName)' and is not a local queue."
                ) -Severity INFO -Indent 1

                continue
            }

            $LocalPrinters.Add($Printer)

            $IsDriverMatch = Test-DriverMatch `
                -InstalledDriver ([string]$Printer.DriverName) `
                -RequestedDriver $DriverName `
                -ComparisonType $MatchType

            if (-not $IsDriverMatch) {
                Write-VerboseLog -Message (
                    "[SKIPPED-NO-MATCH] Local printer '$($Printer.Name)' uses driver " +
                    "'$($Printer.DriverName)'."
                ) -Severity INFO -Indent 1

                continue
            }

            $MatchedPrinters.Add($Printer)

            Write-Log -Message (
                "[MATCHED] Printer='$($Printer.Name)' | " +
                "Driver='$($Printer.DriverName)' | " +
                "Port='$($Printer.PortName)' | " +
                "Server='$($Printer.SystemName)'"
            ) -Severity INFO

            Write-Console -Message (
                "Matched printer: $($Printer.Name)"
            ) -Severity WARN -Indent 1
        }

        # ======================================================================
        # REMOVAL
        # ======================================================================

        $RemovedCount  = 0
        $ReportedCount = 0
        $FailedCount   = 0

        Write-Section -Title 'Processing matches'

        if ($MatchedPrinters.Count -eq 0) {
            Write-Log -Message (
                "No locally hosted printers matched driver '$DriverName' " +
                "using match type '$MatchType'."
            ) -Severity SUCCESS

            Write-Console -Message 'No matching printers were found.' -Severity SUCCESS
        }
        else {
            Write-Log -Message (
                "Matching locally hosted printers: $($MatchedPrinters.Count)"
            ) -Severity INFO

            foreach ($Printer in $MatchedPrinters) {
                if ($IsReportOnly) {
                    $ReportedCount++

                    Write-VerboseLog -Message (
                        "[SKIPPED-REPORT] Would remove printer '$($Printer.Name)' " +
                        "using driver '$($Printer.DriverName)'."
                    ) -Severity INFO -Indent 1

                    continue
                }

                try {
                    if ($PSCmdlet.ShouldProcess(
                        $Printer.Name,
                        "Remove local printer using driver '$($Printer.DriverName)'"
                    )) {
                        $RemovePrinterParams = @{
                            Name        = $Printer.Name
                            ErrorAction = 'Stop'
                            Confirm     = $false
                        }

                        Remove-Printer @RemovePrinterParams

                        # Verify that the specific printer queue no longer exists.
                        $RemainingPrinter = Get-Printer `
                            -Name $Printer.Name `
                            -ErrorAction SilentlyContinue

                        if ($null -ne $RemainingPrinter) {
                            throw "Printer queue still exists after Remove-Printer completed."
                        }

                        $RemovedCount++

                        Write-Log -Message (
                            "[WROTE] Removed printer '$($Printer.Name)' using driver " +
                            "'$($Printer.DriverName)'."
                        ) -Severity SUCCESS

                        Write-Console -Message (
                            "Removed printer: $($Printer.Name)"
                        ) -Severity SUCCESS -Indent 1
                    }
                    else {
                        $ReportedCount++

                        Write-VerboseLog -Message (
                            "[SKIPPED-REPORT] WhatIf or confirmation prevented removal of " +
                            "printer '$($Printer.Name)'."
                        ) -Severity INFO -Indent 1
                    }
                }
                catch {
                    $FailedCount++

                    Write-Log -Message (
                        "Failed to remove printer '$($Printer.Name)': " +
                        "$($_.Exception.Message)"
                    ) -Severity ERROR

                    Write-Console -Message (
                        "Failed to remove printer '$($Printer.Name)': " +
                        "$($_.Exception.Message)"
                    ) -Severity ERROR -Indent 1
                }
            }
        }

        # ======================================================================
        # SUMMARY
        # ======================================================================

        Write-Section -Title 'Summary'

        Write-Log -Message "Mode                       : $ModeDisplay" -Severity INFO
        Write-Log -Message "Installed printers found   : $($AllPrinters.Count)" -Severity INFO
        Write-Log -Message "Locally hosted printers    : $($LocalPrinters.Count)" -Severity INFO
        Write-Log -Message "Driver matches             : $($MatchedPrinters.Count)" -Severity INFO
        Write-Log -Message "Printers removed           : $RemovedCount" -Severity INFO
        Write-Log -Message "Report-only/WhatIf skipped : $ReportedCount" -Severity INFO
        Write-Log -Message "Removal failures           : $FailedCount" -Severity INFO

        Write-Console -Message "Mode                       : $ModeDisplay" -Severity PLAIN
        Write-Console -Message "Installed printers found   : $($AllPrinters.Count)" -Severity PLAIN
        Write-Console -Message "Locally hosted printers    : $($LocalPrinters.Count)" -Severity PLAIN
        Write-Console -Message "Driver matches             : $($MatchedPrinters.Count)" -Severity PLAIN
        Write-Console -Message "Printers removed           : $RemovedCount" -Severity PLAIN
        Write-Console -Message "Report-only/WhatIf skipped : $ReportedCount" -Severity PLAIN
        Write-Console -Message "Removal failures           : $FailedCount" -Severity PLAIN

        if ($FailedCount -gt 0) {
            Write-Log -Message (
                "WARNING: One or more matching printers could not be removed. Review the log."
            ) -Severity WARN

            Write-Banner -Title 'COMPLETED WITH WARNINGS' -Color 'Yellow'
            exit 1
        }

        if ($IsReportOnly -and ($MatchedPrinters.Count -gt 0)) {
            Write-Log -Message (
                'Report-only run completed. Matching printers were found, but no changes were made.'
            ) -Severity SUCCESS
        }
        else {
            Write-Log -Message 'Script completed successfully.' -Severity SUCCESS
        }

        Write-Banner -Title 'COMPLETED SUCCESSFULLY' -Color 'Green'
        exit 0
    }
    catch {
        Write-Log -Message "Unhandled exception: $($_.Exception.Message)" -Severity ERROR
        Write-Log -Message "Stack trace: $($_.ScriptStackTrace)" -Severity ERROR

        Write-Console -Message "Error: $($_.Exception.Message)" -Severity ERROR
        Write-Banner -Title 'SCRIPT FAILED' -Color 'Red'

        exit 1
    }
}

# ==============================================================================
# ENTRY POINT
# ==============================================================================

$ScriptParams = @{
    DriverName    = $DriverName
    MatchType     = $MatchType
    ReportOnly    = $ReportOnly
    VerboseOutput = $VerboseOutput
    SiteName      = $SiteName
    Hostname      = $Hostname
    WhatIf        = $WhatIfPreference
    Confirm       = $false
}

Remove-LocalPrinterByDriver @ScriptParams