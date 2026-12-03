#Requires -Version 5.1

<#
.SYNOPSIS
    Detects and optionally removes HP Security Update Service and HP Wolf Security.

.DESCRIPTION
    Searches the 32-bit and 64-bit Windows uninstall registry locations for:
      - HP Security Update Service
      - HP Wolf Security

    The script defaults to Report-Only mode. No applications are removed unless
    ReportOnly is explicitly set to 'false'.

    Intended for Datto RMM SYSTEM execution or manual administrative execution.

.PARAMETER ReportOnly
    Controls whether removal actions are performed.
    Default: true
    Set to false to enable removal.

.PARAMETER VerboseOutput
    Controls per-application informational output.
    Default: true

.NOTES
    Script Name : Remove-HPSecuritySoftware.ps1
    Version     : v1.0.0.001
    Author      : Josh Britton
    Company     : Databranch
    PowerShell  : 5.1+
    Run Context : Administrator / SYSTEM

    Exit Codes:
      0 = Success / nothing requiring removal
      1 = Runtime failure or one or more applications remain after removal
      2 = Fatal pre-flight failure

.CHANGELOG
    v1.0.0.001 - 2026-11-19 - Josh Britton
      - Initial release.
      - Detects HP Security Update Service and HP Wolf Security.
      - Supports MSI and EXE uninstall registrations.
      - Defaults to report-only mode.
      - Verifies removal after uninstall attempts.
      - Implements Databranch logging standards.
#>

[CmdletBinding()]
param (
    [Parameter(Mandatory = $false)]
    [string]$ReportOnly = $(if ($env:ReportOnly) { $env:ReportOnly } else { 'true' }),

    [Parameter(Mandatory = $false)]
    [string]$VerboseOutput = $(if ($env:VerboseOutput) { $env:VerboseOutput } else { 'true' })
)

function Remove-HPSecuritySoftware {

    [CmdletBinding()]
    param (
        [Parameter(Mandatory = $true)]
        [string]$ReportOnly,

        [Parameter(Mandatory = $true)]
        [string]$VerboseOutput
    )

    # =========================================================================
    # CONFIGURATION
    # =========================================================================

    $ScriptName    = 'Remove-HPSecuritySoftware'
    $ScriptVersion = '1.0.0.001'

    $ErrorActionPreference = 'Stop'

    $TargetApplications = @(
        'HP Security Update Service',
        'HP Wolf Security'
    )

    # Safe-by-default write gate.
    # Only the explicit value "false" enables uninstall operations.
    $IsReportOnly = ($ReportOnly.Trim().ToLower() -ne 'false')
    $IsVerbose    = ($VerboseOutput.Trim().ToLower() -eq 'true')

    $LogRoot   = 'C:\Databranch\ScriptLogs'
    $LogFolder = Join-Path -Path $LogRoot -ChildPath $ScriptName
    $LogFile   = Join-Path -Path $LogFolder -ChildPath (
        '{0}_{1}.log' -f $ScriptName, (Get-Date -Format 'yyyy-MM-dd')
    )

    # =========================================================================
    # LOGGING FUNCTIONS
    # =========================================================================

    function Initialize-Logging {

        try {
            if (-not (Test-Path -LiteralPath $LogFolder)) {
                New-Item -Path $LogFolder -ItemType Directory -Force | Out-Null
            }

            $LogFiles = @(
                Get-ChildItem -Path $LogFolder -Filter '*.log' -File -ErrorAction SilentlyContinue |
                    Sort-Object -Property LastWriteTime -Descending
            )

            if ($LogFiles.Count -gt 10) {
                $LogFiles |
                    Select-Object -Skip 10 |
                    Remove-Item -Force -ErrorAction SilentlyContinue
            }
        }
        catch {
            Write-Output "ERROR: Unable to initialize logging: $($_.Exception.Message)"
            exit 2
        }
    }

    function Write-Log {
        param (
            [Parameter(Mandatory = $true)]
            [AllowEmptyString()]
            [string]$Message,

            [Parameter(Mandatory = $false)]
            [ValidateSet('INFO', 'WARN', 'ERROR', 'SUCCESS', 'DEBUG')]
            [string]$Severity = 'INFO'
        )

        $Timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        $Line = '[{0}] [{1}] {2}' -f $Timestamp, $Severity, $Message

        try {
            Add-Content -Path $LogFile -Value $Line -ErrorAction Stop
        }
        catch {
            # Continue writing to stdout if file logging becomes unavailable.
        }

        switch ($Severity) {
            'WARN' {
                Write-Warning $Line
            }

            'ERROR' {
                Write-Output $Line
            }

            default {
                Write-Output $Line
            }
        }
    }

    function Write-Console {
        param (
            [Parameter(Mandatory = $true)]
            [AllowEmptyString()]
            [string]$Message,

            [Parameter(Mandatory = $false)]
            [ValidateSet('INFO', 'WARN', 'ERROR', 'SUCCESS', 'DEBUG', 'PLAIN')]
            [string]$Severity = 'INFO',

            [Parameter(Mandatory = $false)]
            [int]$Indent = 0
        )

        $Prefix = ' ' * $Indent

        $Color = switch ($Severity) {
            'INFO'    { 'Cyan' }
            'SUCCESS' { 'Green' }
            'WARN'    { 'Yellow' }
            'ERROR'   { 'Red' }
            'DEBUG'   { 'Magenta' }
            default   { 'Gray' }
        }

        Write-Host "$Prefix$Message" -ForegroundColor $Color
    }

    function Write-VerboseLog {
        param (
            [Parameter(Mandatory = $true)]
            [AllowEmptyString()]
            [string]$Message,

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

    # =========================================================================
    # APPLICATION DISCOVERY
    # =========================================================================

    function Get-TargetApplication {

        $RegistryPaths = @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
        )

        $FoundApplications = New-Object -TypeName 'System.Collections.Generic.List[PSObject]'

        foreach ($RegistryPath in $RegistryPaths) {

            $Applications = @(
                Get-ItemProperty -Path $RegistryPath -ErrorAction SilentlyContinue
            )

            foreach ($Application in $Applications) {

                if (:IsNullOrWhiteSpace($Application.DisplayName)) {
                    continue
                }

                foreach ($TargetName in $TargetApplications) {

                    if ($Application.DisplayName -like "$TargetName*") {

                        $Result = [PSCustomObject]@{
                            DisplayName          = $Application.DisplayName
                            DisplayVersion       = $Application.DisplayVersion
                            Publisher            = $Application.Publisher
                            UninstallString      = $Application.UninstallString
                            QuietUninstallString = $Application.QuietUninstallString
                            RegistryPath         = $Application.PSPath
                        }

                        $FoundApplications.Add($Result)

                        break
                    }
                }
            }
        }

        return @(
            $FoundApplications |
                Sort-Object -Property DisplayName, RegistryPath -Unique
        )
    }

    # =========================================================================
    # UNINSTALL COMMAND PARSING
    # =========================================================================

    function Get-UninstallCommand {

        param (
            [Parameter(Mandatory = $true)]
            [PSObject]$Application
        )

        $Command = $Application.QuietUninstallString

        if (:IsNullOrWhiteSpace($Command)) {
            $Command = $Application.UninstallString
        }

        if (:IsNullOrWhiteSpace($Command)) {
            return $null
        }

        $Command = $Command.Trim()

        # ---------------------------------------------------------------------
        # MSI packages
        # ---------------------------------------------------------------------

        if ($Command -match '(?i)msiexec(?:\.exe)?') {

            $ProductCodeMatch = :Match(
                $Command,
                '(?i)\{[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\}'
            )

            if (-not $ProductCodeMatch.Success) {
                throw "Unable to determine MSI product code for '$($Application.DisplayName)'."
            }

            return [PSCustomObject]@{
                FilePath  = "$env:SystemRoot\System32\msiexec.exe"
                Arguments = "/x $($ProductCodeMatch.Value) /qn /norestart"
            }
        }

        # ---------------------------------------------------------------------
        # EXE uninstallers
        # ---------------------------------------------------------------------

        $FilePath  = $null
        $Arguments = $null

        if ($Command.StartsWith('"')) {

            $Match = :Match(
                $Command,
                '^"([^"]+)"\s*(.*)$'
            )

            if ($Match.Success) {
                $FilePath  = $Match.Groups[1].Value
                $Arguments = $Match.Groups[2].Value
            }
        }
        else {

            $Match = :Match(
                $Command,
                '^(.+?\.exe)\s*(.*)$',
                [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
            )

            if ($Match.Success) {
                $FilePath  = $Match.Groups[1].Value
                $Arguments = $Match.Groups[2].Value
            }
        }

        if (:IsNullOrWhiteSpace($FilePath)) {
            throw "Unable to parse uninstall command for '$($Application.DisplayName)': $Command"
        }

        return [PSCustomObject]@{
            FilePath  = $FilePath
            Arguments = $Arguments
        }
    }

    # =========================================================================
    # APPLICATION REMOVAL
    # =========================================================================

    function Invoke-ApplicationRemoval {

        param (
            [Parameter(Mandatory = $true)]
            [PSObject]$Application
        )

        try {

            $UninstallCommand = Get-UninstallCommand -Application $Application

            if ($null -eq $UninstallCommand) {
                Write-Log `
                    -Message "No uninstall command is registered for '$($Application.DisplayName)'." `
                    -Severity 'ERROR'

                return $false
            }

            Write-VerboseLog `
                -Message "[REMOVE] Starting uninstall of '$($Application.DisplayName)' version '$($Application.DisplayVersion)'." `
                -Severity 'INFO'

            $StartProcessParams = @{
                FilePath     = $UninstallCommand.FilePath
                ArgumentList = $UninstallCommand.Arguments
                Wait         = $true
                PassThru     = $true
                ErrorAction  = 'Stop'
            }

            $Process = Start-Process @StartProcessParams

            # MSI and many Windows installers use:
            # 0    = Success
            # 1641 = Success, reboot initiated
            # 3010 = Success, reboot required

            $SuccessfulExitCodes = @(0, 1641, 3010)

            if ($Process.ExitCode -notin $SuccessfulExitCodes) {

                Write-Log `
                    -Message "Uninstall of '$($Application.DisplayName)' returned exit code $($Process.ExitCode)." `
                    -Severity 'ERROR'

                return $false
            }

            if ($Process.ExitCode -eq 3010) {
                Write-Log `
                    -Message "Uninstall of '$($Application.DisplayName)' succeeded but requires a reboot (3010)." `
                    -Severity 'WARN'
            }
            elseif ($Process.ExitCode -eq 1641) {
                Write-Log `
                    -Message "Uninstall of '$($Application.DisplayName)' succeeded and initiated a reboot request (1641)." `
                    -Severity 'WARN'
            }
            else {
                Write-VerboseLog `
                    -Message "[WROTE] Successfully executed uninstall for '$($Application.DisplayName)'." `
                    -Severity 'SUCCESS'
            }

            return $true
        }
        catch {

            Write-Log `
                -Message "Failed to uninstall '$($Application.DisplayName)': $($_.Exception.Message)" `
                -Severity 'ERROR'

            return $false
        }
    }

    # =========================================================================
    # PRE-FLIGHT
    # =========================================================================

    try {

        Initialize-Logging

        $CurrentIdentity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $Principal = New-Object Security.Principal.WindowsPrincipal($CurrentIdentity)

        $IsAdministrator = $Principal.IsInRole(
            [Security.Principal.WindowsBuiltInRole]::Administrator
        )

        if (-not $IsAdministrator -and -not $IsReportOnly) {

            Write-Log `
                -Message 'Administrative or SYSTEM privileges are required for removal.' `
                -Severity 'ERROR'

            return 2
        }
    }
    catch {

        Write-Output "Fatal pre-flight failure: $($_.Exception.Message)"
        return 2
    }

    # =========================================================================
    # HEADER
    # =========================================================================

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

    $ModeDisplay = if ($IsReportOnly) {
        'REPORT-ONLY (no changes made)'
    }
    else {
        'WRITE MODE (removal enabled)'
    }

    Write-Log -Message "===== $ScriptName v$ScriptVersion ====="
    Write-Log -Message "Site     : $SiteName"
    Write-Log -Message "Hostname : $Hostname"
    Write-Log -Message "Run As   : $($CurrentIdentity.Name)"
    Write-Log -Message "Mode     : $ModeDisplay"
    Write-Log -Message "Log File : $LogFile"

    # =========================================================================
    # DISCOVERY
    # =========================================================================

    try {

        Write-Log -Message 'Scanning installed applications for targeted HP security software.'

        $DetectedApplications = @(Get-TargetApplication)

        if ($DetectedApplications.Count -eq 0) {

            Write-Log `
                -Message 'No targeted HP security applications were detected.' `
                -Severity 'SUCCESS'

            Write-Log -Message 'Detected : 0'
            Write-Log -Message 'Removed  : 0'
            Write-Log -Message 'Failed   : 0'

            return 0
        }

        Write-Log `
            -Message "Detected $($DetectedApplications.Count) targeted HP security application(s)." `
            -Severity 'INFO'

        # =====================================================================
        # REPORT / REMOVE
        # =====================================================================

        $AttemptedCount = 0
        $RemovalErrors  = 0

        foreach ($Application in $DetectedApplications) {

            $VersionDisplay = if ($Application.DisplayVersion) {
                $Application.DisplayVersion
            }
            else {
                'Unknown'
            }

            if ($IsReportOnly) {

                Write-VerboseLog `
                    -Message "[SKIPPED-REPORT] Would remove '$($Application.DisplayName)' version '$VersionDisplay'." `
                    -Severity 'INFO'

                continue
            }

            $AttemptedCount++

            $RemovalResult = Invoke-ApplicationRemoval -Application $Application

            if (-not $RemovalResult) {
                $RemovalErrors++
            }
        }

        # =====================================================================
        # VERIFICATION
        # =====================================================================

        if (-not $IsReportOnly) {

            # Give uninstall registration a moment to settle before verifying.
            Start-Sleep -Seconds 3

            $RemainingApplications = @(Get-TargetApplication)

            foreach ($Application in $RemainingApplications) {

                Write-Log `
                    -Message "Application remains installed after removal attempt: '$($Application.DisplayName)'." `
                    -Severity 'ERROR'
            }

            $RemainingCount = $RemainingApplications.Count
            $RemovedCount   = $DetectedApplications.Count - $RemainingCount

            # =================================================================
            # SUMMARY
            # =================================================================

            Write-Log -Message '===== SUMMARY ====='
            Write-Log -Message "Mode      : $ModeDisplay"
            Write-Log -Message "Detected  : $($DetectedApplications.Count)"
            Write-Log -Message "Attempted : $AttemptedCount"
            Write-Log -Message "Removed   : $RemovedCount"
            Write-Log -Message "Remaining : $RemainingCount"
            Write-Log -Message "Errors    : $RemovalErrors"

            if (($RemovalErrors -gt 0) -or ($RemainingCount -gt 0)) {

                Write-Log `
                    -Message 'WARNING: One or more HP security applications could not be removed - review log.' `
                    -Severity 'WARN'

                return 1
            }

            Write-Log `
                -Message 'All targeted HP security applications were successfully removed.' `
                -Severity 'SUCCESS'

            return 0
        }

        # =====================================================================
        # REPORT-ONLY SUMMARY
        # =====================================================================

        Write-Log -Message '===== SUMMARY ====='
        Write-Log -Message "Mode     : $ModeDisplay"
        Write-Log -Message "Detected : $($DetectedApplications.Count)"
        Write-Log -Message 'Removed  : 0'

        Write-Log `
            -Message 'Report-only scan completed. No changes were made.' `
            -Severity 'SUCCESS'

        return 0
    }
    catch {

        Write-Log `
            -Message "Runtime failure: $($_.Exception.Message)" `
            -Severity 'ERROR'

        return 1
    }
}

# =============================================================================
# ENTRY POINT
# =============================================================================

$Params = @{
    ReportOnly    = $ReportOnly
    VerboseOutput = $VerboseOutput
}

$ExitCode = Remove-HPSecuritySoftware @Params
exit $ExitCode