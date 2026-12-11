#Requires -Version 5.1
<#
.SYNOPSIS
    Read-only AppLocker discovery and deployment readiness inventory.
.DESCRIPTION
    Inventories OS support, AppIDSvc, GP-based local/effective AppLocker policies,
    possible CSP management, PowerShell installations and recent AppLocker events.
    Never starts services, changes policy, or enables enforcement. File logging only.
.PARAMETER EventLookbackDays
    Days of AppLocker events to inspect. Default 7. Datto env override: EventLookbackDays.
.PARAMETER MaxEventsPerLog
    Maximum events sampled per log. Default 250. Datto env override: MaxEventsPerLog.
.PARAMETER VerboseOutput
    Emit individual executable and rule details. Default true. Datto env override.
.EXAMPLE
    .\Get-AppLockerReadiness.ps1 -EventLookbackDays 3
.NOTES
    File Name     : Get-AppLockerReadiness.ps1
    Version       : 1.0.0.001
    Author        : Josh Britton
    Company       : Databranch
    Created       : 2026-12-09
    Last Modified : 2026-12-09
    Modified By   : Josh Britton
    Requires      : PowerShell 5.1; Windows; administrator or SYSTEM recommended
    Run Context   : SYSTEM (Datto RMM) or elevated administrator
    DattoRMM      : Compatible
    Client Scope  : All clients
    Exit Codes    : 0 = inventory completed (review warnings); 1 = runtime failure;
                    2 = fatal preflight failure
    IMPORTANT     : Get-AppLockerPolicy cannot report AppLocker CSP/MDM policy.
                    Readiness is an assessment, not proof of effective enforcement.
.CHANGELOG
    v1.0.0.001 - 2026-12-09 - Josh Britton
        - Initial read-only discovery component.
#>
[CmdletBinding()]
param (
    [int]$EventLookbackDays = 7,
    [int]$MaxEventsPerLog = 250,
    [string]$VerboseOutput = 'true'
)

function Get-AppLockerReadiness {
    [CmdletBinding()]
    param (
        [int]$EventLookbackDays,
        [int]$MaxEventsPerLog,
        [string]$VerboseOutput
    )
    $ErrorActionPreference = 'Stop'
    $ScriptVersion = '1.0.0.001'
    $ScriptName = 'Get-AppLockerReadiness'
    $script:LogFile = $null
    $script:Warnings = New-Object 'System.Collections.Generic.List[string]'
    $script:VerboseEnabled = ($VerboseOutput.Trim().ToLowerInvariant() -eq 'true')

    function Write-Log {
        param([string]$Message, [ValidateSet('INFO','WARN','ERROR','SUCCESS','DEBUG')][string]$Severity = 'INFO')
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Severity, $Message
        Write-Output $line
        if ($script:LogFile) {
            try { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 -ErrorAction Stop }
            catch { Write-Output ('LOG WRITE FAILED: ' + $_.Exception.Message) }
        }
    }
    function Write-Console {
        param([string]$Message, [string]$Severity = 'INFO')
        if (-not [Console]::IsOutputRedirected -and $Host.Name -eq 'ConsoleHost') {
            $color = switch ($Severity) { 'WARN' {'Yellow'} 'ERROR' {'Red'} 'SUCCESS' {'Green'} 'DEBUG' {'Magenta'} default {'Cyan'} }
            Write-Host $Message -ForegroundColor $color
        }
    }
    function Add-Finding {
        param([string]$Message)
        $script:Warnings.Add($Message)
        Write-Log -Message ('WARNING: ' + $Message) -Severity WARN
    }
    function Get-EnvOrParameter {
        param([string]$Name, [object]$Current)
        $value = [Environment]::GetEnvironmentVariable($Name, 'Process')
        if (-not [string]::IsNullOrWhiteSpace($value)) { return $value.Trim() }
        return $Current
    }
    function Get-PolicySummary {
        param([string]$Scope)
        try {
            $xmlText = if ($Scope -eq 'Local') { Get-AppLockerPolicy -Local -Xml -ErrorAction Stop } else { Get-AppLockerPolicy -Effective -Xml -ErrorAction Stop }
            if ([string]::IsNullOrWhiteSpace([string]$xmlText)) { throw 'Policy XML was empty.' }
            [xml]$policy = $xmlText
            $total = 0
            foreach ($collection in @($policy.AppLockerPolicy.RuleCollection)) {
                if ($null -eq $collection) { continue }
                $rules = @($collection.ChildNodes | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element })
                $count = $rules.Count
                $total += $count
                $mode = [string]$collection.EnforcementMode
                if ([string]::IsNullOrWhiteSpace($mode)) { $mode = 'NotConfigured' }
                Write-Log -Message ("POLICY {0}: Collection={1}; Mode={2}; Rules={3}" -f $Scope,$collection.Type,$mode,$count)
                if ($script:VerboseEnabled) {
                    foreach ($rule in $rules) {
                        Write-Log -Message ("RULE {0}: Collection={1}; Action={2}; UserOrGroupSid={3}; Name={4}" -f $Scope,$collection.Type,$rule.Action,$rule.UserOrGroupSid,$rule.Name) -Severity DEBUG
                    }
                }
            }
            Write-Log -Message ("POLICY {0}: TotalRules={1}" -f $Scope,$total)
            return $total
        } catch {
            Add-Finding -Message ("Could not read {0} GP AppLocker policy: {1}" -f $Scope,$_.Exception.Message)
            return $null
        }
    }

    try {
        $EventLookbackDays = [int](Get-EnvOrParameter -Name 'EventLookbackDays' -Current $EventLookbackDays)
        $MaxEventsPerLog = [int](Get-EnvOrParameter -Name 'MaxEventsPerLog' -Current $MaxEventsPerLog)
        $VerboseOutput = [string](Get-EnvOrParameter -Name 'VerboseOutput' -Current $VerboseOutput)
        $script:VerboseEnabled = ($VerboseOutput.Trim().ToLowerInvariant() -eq 'true')
        if ($EventLookbackDays -lt 1 -or $EventLookbackDays -gt 90 -or $MaxEventsPerLog -lt 1 -or $MaxEventsPerLog -gt 5000) {
            Write-Output 'PREFLIGHT ERROR: EventLookbackDays must be 1..90 and MaxEventsPerLog must be 1..5000.'
            return 2
        }
        if (-not [Environment]::OSVersion.Platform.Equals([PlatformID]::Win32NT)) {
            Write-Output 'PREFLIGHT ERROR: Windows is required.'
            return 2
        }
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            Write-Output 'PREFLIGHT ERROR: Run elevated as Administrator or SYSTEM for reliable policy discovery.'
            return 2
        }
        $logDir = Join-Path -Path 'C:\Databranch\ScriptLogs' -ChildPath $ScriptName
        New-Item -ItemType Directory -Path $logDir -Force -ErrorAction Stop | Out-Null
        $script:LogFile = Join-Path -Path $logDir -ChildPath ('{0}_{1}.log' -f $ScriptName,(Get-Date -Format 'yyyy-MM-dd'))
        Get-ChildItem -LiteralPath $logDir -Filter '*.log' -File | Sort-Object LastWriteTime -Descending | Select-Object -Skip 10 | Remove-Item -Force -ErrorAction Stop
        $site = if ($env:CS_PROFILE_NAME) { $env:CS_PROFILE_NAME } else { 'UnknownSite' }
        $hostname = if ($env:CS_HOSTNAME) { $env:CS_HOSTNAME } else { $env:COMPUTERNAME }
        Write-Log -Message ("===== {0} v{1} =====" -f $ScriptName,$ScriptVersion)
        Write-Log -Message "Site     : $site"
        Write-Log -Message "Hostname : $hostname"
        Write-Log -Message "Run As   : $($identity.Name)"
        Write-Log -Message 'Mode     : READ-ONLY INVENTORY (no policy or service changes)'
        Write-Log -Message "Params   : EventLookbackDays=$EventLookbackDays; MaxEventsPerLog=$MaxEventsPerLog; VerboseOutput=$VerboseOutput"
        Write-Log -Message "Log File : $script:LogFile"

        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $build = [int]$os.BuildNumber
        $product = [string]$os.Caption
        $release = if ($cv.DisplayVersion) { $cv.DisplayVersion } else { $cv.ReleaseId }
        Write-Log -Message "OS: $product; Version=$($os.Version); Build=$build; DisplayVersion=$release; Architecture=$($os.OSArchitecture)"
        $supported = $false
        if ($product -match 'Windows 11') { $supported = $true }
        elseif ($product -match 'Windows 10' -and $build -ge 19041) { $supported = $true }
        elseif ($product -match 'Windows Server (2016|2019|2022|2025)') { $supported = $true }
        Write-Log -Message "OS baseline: SupportedCandidate=$supported (Windows 10 2004+ requires applicable servicing updates; verify actual enforcement in pilot)"
        if (-not $supported) { Add-Finding -Message 'OS is outside the modern supported baseline or could not be classified.' }
        if ($product -match 'Windows 10' -and $build -ge 19041) { Add-Finding -Message 'Confirm KB5024351-era AppLocker enforcement servicing prerequisites and patch level for Windows 10.' }
        $computer = Get-CimInstance -ClassName Win32_ComputerSystem
        Write-Log -Message "Domain: PartOfDomain=$($computer.PartOfDomain); Domain=$($computer.Domain)"

        $svc = Get-CimInstance -ClassName Win32_Service -Filter "Name='AppIDSvc'" -ErrorAction SilentlyContinue
        if ($svc) {
            Write-Log -Message "AppIDSvc: State=$($svc.State); StartMode=$($svc.StartMode)"
            if ($svc.State -ne 'Running') { Add-Finding -Message 'Application Identity service is not running; enforcement prerequisites need review.' }
        } else { Add-Finding -Message 'Application Identity service was not found.' }

        $command = Get-Command -Name Get-AppLockerPolicy -ErrorAction SilentlyContinue
        if ($command) {
            Write-Log -Message 'AppLocker PowerShell cmdlet: Available' -Severity SUCCESS
            $localCount = Get-PolicySummary -Scope 'Local'
            $effectiveCount = Get-PolicySummary -Scope 'Effective'
            if ($null -ne $effectiveCount -and $effectiveCount -gt 0) { Add-Finding -Message 'Existing effective GP-based AppLocker rules detected. Review before any deployment.' }
        } else { Add-Finding -Message 'Get-AppLockerPolicy cmdlet unavailable; GP policy could not be inventoried.' }

        # A CSP footprint is a hint, not a complete enumeration of MDM policies.
        $cspPath = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\AppLocker'
        if (Test-Path -LiteralPath $cspPath) { Add-Finding -Message 'Possible AppLocker MDM/CSP policy footprint found. GP cmdlet cannot evaluate CSP policy.' }
        Write-Log -Message 'Policy source caveat: Effective GP policy excludes MDM/CSP. A domain join does not prove an AppLocker GPO is applied.'

        $paths = New-Object 'System.Collections.Generic.List[string]'
        foreach ($root in @($env:WINDIR, $env:ProgramFiles, ${env:ProgramFiles(x86)}, 'C:\Program Files\PowerShell')) {
            if ([string]::IsNullOrWhiteSpace($root)) { continue }
            foreach ($relative in @('System32\WindowsPowerShell\v1.0\powershell.exe','SysWOW64\WindowsPowerShell\v1.0\powershell.exe','System32\WindowsPowerShell\v1.0\powershell_ise.exe','SysWOW64\WindowsPowerShell\v1.0\powershell_ise.exe')) {
                if ($root -eq $env:WINDIR) { $candidate = Join-Path -Path $root -ChildPath $relative; if (Test-Path -LiteralPath $candidate -PathType Leaf) { $paths.Add($candidate) } }
            }
        }
        foreach ($base in @($env:ProgramFiles, ${env:ProgramFiles(x86)})) {
            if (-not $base) { continue }
            $psBase = Join-Path -Path $base -ChildPath 'PowerShell'
            if (Test-Path -LiteralPath $psBase) {
                Get-ChildItem -LiteralPath $psBase -Filter 'pwsh.exe' -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object { $paths.Add($_.FullName) }
            }
        }
        foreach ($path in @($paths | Select-Object -Unique)) {
            $version = (Get-Item -LiteralPath $path).VersionInfo.ProductVersion
            Write-Log -Message "POWERSHELL: Path=$path; ProductVersion=$version"
        }
        Write-Log -Message "POWERSHELL: KnownExecutableCount=$(@($paths | Select-Object -Unique).Count); arbitrary copied/portable executables are not exhaustively discoverable."

        $since = (Get-Date).AddDays(-$EventLookbackDays)
        foreach ($logName in @('Microsoft-Windows-AppLocker/EXE and DLL','Microsoft-Windows-AppLocker/MSI and Script','Microsoft-Windows-AppLocker/Packaged app-Execution')) {
            try {
                $events = @(Get-WinEvent -FilterHashtable @{ LogName=$logName; StartTime=$since; Id=@(8000,8001,8003,8004,8006,8007,8008,8021,8022,8024,8025,8027) } -MaxEvents $MaxEventsPerLog -ErrorAction Stop)
                $groups = $events | Group-Object -Property Id
                foreach ($group in $groups) { Write-Log -Message ("EVENTS: Log={0}; EventId={1}; SampleCount={2}" -f $logName,$group.Name,$group.Count) }
                Write-Log -Message "EVENTS: Log=$logName; Sampled=$($events.Count); LookbackDays=$EventLookbackDays; SampleLimit=$MaxEventsPerLog"
                if ($events.Count -ge $MaxEventsPerLog) { Add-Finding -Message "Event sample limit reached for $logName; counts are incomplete." }
            } catch {
                if ($_.Exception.Message -match 'No events were found') { Write-Log -Message "EVENTS: Log=$logName; MatchingEvents=0" }
                else { Add-Finding -Message "Unable to query $logName : $($_.Exception.Message)" }
            }
        }
        Write-Log -Message "SUMMARY: SupportedCandidate=$supported; Findings=$($script:Warnings.Count); ExistingPolicyNeedsReview=$($null -ne $effectiveCount -and $effectiveCount -gt 0)"
        if ($script:Warnings.Count -gt 0) { Write-Log -Message 'WARNING: Review discovery findings before policy design or enforcement.' -Severity WARN }
        else { Write-Log -Message 'Discovery completed without detected warnings; pilot validation is still required.' -Severity SUCCESS }
        return 0
    } catch {
        Write-Log -Message ('Runtime failure: ' + $_.Exception.Message) -Severity ERROR
        return 1
    }
}
$Params = @{ EventLookbackDays=$EventLookbackDays; MaxEventsPerLog=$MaxEventsPerLog; VerboseOutput=$VerboseOutput }
$ExitCode = Get-AppLockerReadiness @Params
exit $ExitCode
