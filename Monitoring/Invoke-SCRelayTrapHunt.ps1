#Requires -Version 5.1
<#
.SYNOPSIS
    Read-only ScreenConnect RelayTrap IOC monitor for Datto RMM.
.DESCRIPTION
    Inspects ScreenConnect services, persistence, files, TCP connections and DNS cache.
    No remediation is performed. Run as SYSTEM using 64-bit Windows PowerShell 5.1.
    Indicators originate from the November 11, 2026 campaign and require periodic review.
.PARAMETER KnownThumbprints
    Comma/semicolon-separated approved ScreenConnect client identifiers.
.PARAMETER KnownRelayHosts
    Comma/semicolon-separated approved ScreenConnect relay hostnames.
.PARAMETER VerboseOutput
    String true/false. Enables per-item informational logging; default false.
.NOTES
    Version: v2.1.0.001
    Author: Josh Britton (original script supplied by Josh Britton)
    Contributors: Josh Britton
    Modified By: Josh Britton
    Exit 0: Scan completed, no hard IOC (REVIEW may still be present).
    Exit 1: Scan incomplete due to runtime errors.
    Exit 2: Fatal pre-flight failure.
    Exit 3: One or more hard IOCs detected.
    Datto RMM stdout post-conditions: "SC_MONITOR_STATUS=IOC_HIT" (critical),
    "SC_MONITOR_STATUS=REVIEW" (warning), "SC_MONITOR_STATUS=INCOMPLETE" (warning).
    Configure Datto RMM monitoring component post-conditions to match these exact strings.
    Never investigate a suspected host via an interactive ScreenConnect session.
.CHANGELOG
    v2.1.0.001 - 2026-12-03 - Josh Britton
    - Removed NinjaOne custom field integration; added Datto RMM environment inputs and status tokens.
    - Added structured daily logs, 10-file rotation, dual console/log output and explicit exit codes.
    - Distinguished review-only artifacts from hard indicators; incomplete scans never report CLEAN.
    - Corrected service relay parsing, normalized allowlists and isolated individual check failures.
#>
[CmdletBinding()]
param(
    [string[]]$KnownThumbprints = @(),
    [string[]]$KnownRelayHosts = @(),
    [string]$VerboseOutput = 'false'
)

function Invoke-SCRelayTrapHunt {
    [CmdletBinding()]
    param([string[]]$KnownThumbprints, [string[]]$KnownRelayHosts, [string]$VerboseOutput)

    $ScriptVersion = 'v2.1.0.001'
    $ErrorActionPreference = 'Stop'
    $script:LogPath = $null
    $script:Hard = New-Object 'System.Collections.Generic.List[string]'
    $script:Review = New-Object 'System.Collections.Generic.List[string]'
    $script:Errors = New-Object 'System.Collections.Generic.List[string]'
    $script:Info = New-Object 'System.Collections.Generic.List[string]'
    $script:IsVerbose = $false

    function Write-Log {
        param([string]$Message, [ValidateSet('INFO','SUCCESS','WARN','ERROR','DEBUG')][string]$Severity = 'INFO')
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Severity, $Message
        Write-Output $line
        if ($script:LogPath) {
            try { Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8 -ErrorAction Stop }
            catch { Write-Output ('LOG WRITE FAILURE: ' + $_.Exception.Message); $script:Errors.Add('Log write failed: ' + $_.Exception.Message) }
        }
    }
    function Write-Console {
        param([string]$Message, [string]$Severity = 'INFO', [int]$Indent = 0)
        $color = switch ($Severity) { 'SUCCESS' {'Green'} 'WARN' {'Yellow'} 'ERROR' {'Red'} 'DEBUG' {'Magenta'} 'PLAIN' {'Gray'} default {'Cyan'} }
        Write-Host ((' ' * $Indent) + '[' + $Severity + '] ' + $Message) -ForegroundColor $color
    }
    function Write-Banner { param([string]$Message) Write-Console ('===== ' + $Message + ' =====') -Severity 'PLAIN' }
    function Write-Section { param([string]$Message) Write-Console ('--- ' + $Message + ' ---') -Severity 'PLAIN' }
    function Write-Separator { Write-Console ('-' * 48) -Severity 'PLAIN' }
    function Write-VerboseLog {
        param([string]$Message, [string]$Severity = 'INFO')
        if ($script:IsVerbose) { Write-Log -Message $Message -Severity $Severity; Write-Console -Message $Message -Severity $Severity }
    }
    function Add-Finding {
        param([ValidateSet('HARD','REVIEW')][string]$Level, [string]$Message)
        if ($Level -eq 'HARD') { $script:Hard.Add($Message); Write-Log -Message ('IOC: ' + $Message) -Severity 'ERROR' }
        else { $script:Review.Add($Message); Write-Log -Message ('REVIEW: ' + $Message) -Severity 'WARN' }
    }
    function Invoke-Check {
        param([string]$Name, [scriptblock]$Action)
        Write-Section $Name
        try { & $Action }
        catch {
            $message = '{0}: {1}' -f $Name, $_.Exception.Message
            $script:Errors.Add($message)
            Write-Log -Message ('CHECK FAILED: ' + $message) -Severity 'ERROR'
        }
    }
    function Resolve-List {
        param([string[]]$Values)
        @($Values | ForEach-Object { [string]$_ -split '[,;\r\n]+' } | ForEach-Object { $_.Trim().TrimEnd('.').ToLowerInvariant() } | Where-Object { $_ } | Select-Object -Unique)
    }

    try {
        # Datto component variables take precedence over manually supplied parameters.
        if (-not [string]::IsNullOrWhiteSpace($env:KnownThumbprints)) { $KnownThumbprints = @($env:KnownThumbprints) }
        if (-not [string]::IsNullOrWhiteSpace($env:KnownRelayHosts)) { $KnownRelayHosts = @($env:KnownRelayHosts) }
        if (-not [string]::IsNullOrWhiteSpace($env:VerboseOutput)) { $VerboseOutput = $env:VerboseOutput }
        $KnownThumbprints = @(Resolve-List -Values $KnownThumbprints)
        $KnownRelayHosts = @(Resolve-List -Values $KnownRelayHosts)
        $script:IsVerbose = ([string]$VerboseOutput).Trim().ToLowerInvariant() -eq 'true'
        if (-not [Environment]::Is64BitProcess -or -not [Environment]::Is64BitOperatingSystem) {
            Write-Output 'SC_MONITOR_STATUS=INCOMPLETE'
            Write-Output 'FATAL: Requires 64-bit Windows PowerShell.'
            return 2
        }
        $base = 'C:\Databranch\ScriptLogs\Invoke-SCRelayTrapHunt'
        New-Item -Path $base -ItemType Directory -Force -ErrorAction Stop | Out-Null
        $script:LogPath = Join-Path $base ('Invoke-SCRelayTrapHunt_{0}.log' -f (Get-Date -Format 'yyyy-MM-dd'))
        if (-not (Test-Path -LiteralPath $script:LogPath)) { New-Item -Path $script:LogPath -ItemType File -ErrorAction Stop | Out-Null }
        # Retain the ten newest daily logs, including today's log.
        $old = @(Get-ChildItem -LiteralPath $base -Filter 'Invoke-SCRelayTrapHunt_*.log' -File -ErrorAction Stop | Sort-Object Name -Descending | Select-Object -Skip 10)
        foreach ($file in $old) { Remove-Item -LiteralPath $file.FullName -Force -ErrorAction Stop }
    }
    catch {
        Write-Output ('FATAL: Initialization failed: ' + $_.Exception.Message)
        Write-Output 'SC_MONITOR_STATUS=INCOMPLETE'
        return 2
    }

    Write-Banner 'ScreenConnect RelayTrap Monitor'
    Write-Log -Message ('===== Invoke-SCRelayTrapHunt {0} =====' -f $ScriptVersion)
    Write-Log -Message ('Site     : ' + $(if ($env:CS_PROFILE_NAME) { $env:CS_PROFILE_NAME } else { 'UnknownSite' }))
    Write-Log -Message ('Hostname : ' + $(if ($env:CS_HOSTNAME) { $env:CS_HOSTNAME } else { $env:COMPUTERNAME }))
    Write-Log -Message ('Run As   : ' + [Security.Principal.WindowsIdentity]::GetCurrent().Name)
    Write-Log -Message 'Mode     : READ-ONLY MONITOR'
    Write-Log -Message ('Log File : ' + $script:LogPath)
    Write-Log -Message ('Approved thumbprints: {0}; approved relays: {1}' -f $KnownThumbprints.Count, $KnownRelayHosts.Count)
    if ($KnownThumbprints.Count -eq 0 -and $KnownRelayHosts.Count -eq 0) {
        Write-Log -Message 'No allowlist configured: every non-IOC ScreenConnect client requires review.' -Severity WARN
    }

    $rogueThumbprints = @('2588ef5c15954b10','ed630cc2c873b091')
    $iocIPs = @('185.99.255.28','155.94.150.39')
    $iocDomains = @('newnewnew.gotdns.org','soxnewwork.homedns.org','payproofkit.com','mo7sen.dev','cdn007-digitaldownloads.com')
    $iocFiles = @('Panel-Lateral.ps1','runnew.cmd','ToolboxRelayUploader.exe','Run-Lateral-Full.bat')
    $iocRunValues = @('RelayTrapLiteAlert')
    $iocTaskNames = @('TrapWatch')
    $script:Profiles = @()

    Invoke-Check 'User profiles' {
        $script:Profiles = @(Get-ChildItem -LiteralPath 'C:\Users' -Directory -Force -ErrorAction Stop)
    }
    Invoke-Check 'ScreenConnect services' {
        $services = @(Get-CimInstance -ClassName Win32_Service -ErrorAction Stop | Where-Object {
            $_.Name -like 'ScreenConnect Client*' -or $_.PathName -match 'ScreenConnect\.ClientService\.exe'
        })
        foreach ($svc in $services) {
            $path = [string]$svc.PathName
            $thumb = 'unknown'
            if ($svc.Name -match '\(([^)]+)\)') { $thumb = $Matches[1].ToLowerInvariant() }
            $relay = 'unknown'
            if ($path -match '(?i)(?:[?&]|\s)h=([^&\s"\x27]+)') { $relay = $Matches[1].TrimEnd('.').ToLowerInvariant() }
            $line = "Service='$($svc.Name)' state=$($svc.State) relay=$relay"
            if ($rogueThumbprints -contains $thumb) { Add-Finding HARD ('ROGUE CLIENT ID: ' + $line) }
            elseif ($path -match '(?i)(?:[?&]|\s)c=Exploited(?:[&\s"\x27]|$)') { Add-Finding HARD ('c=Exploited PROPERTY: ' + $line) }
            elseif (@($iocIPs | Where-Object { $path -match [regex]::Escape($_) }).Count -gt 0) { Add-Finding HARD ('IOC RELAY IP: ' + $line) }
            elseif (@($iocDomains | Where-Object { $relay -eq $_ -or $relay.EndsWith('.' + $_) }).Count -gt 0) { Add-Finding HARD ('IOC RELAY DOMAIN: ' + $line) }
            elseif ($KnownThumbprints -contains $thumb -or $KnownRelayHosts -contains $relay) { Write-VerboseLog ('KNOWN CLIENT: ' + $line) }
            else { Add-Finding REVIEW ('UNKNOWN SC INSTANCE: ' + $line) }
        }
    }
    Invoke-Check 'Scheduled tasks' {
        foreach ($task in @(Get-ScheduledTask -ErrorAction Stop)) {
            if (@($iocTaskNames | Where-Object { $task.TaskName -like ('*' + $_ + '*') }).Count -gt 0) {
                $actions = @($task.Actions | ForEach-Object { $_.Execute + ' ' + $_.Arguments }) -join ' | '
                Add-Finding HARD ("SCHEDULED TASK: $($task.TaskPath)$($task.TaskName) -> $actions")
            }
        }
    }
    Invoke-Check 'Registry persistence' {
        $keys = New-Object 'System.Collections.Generic.List[string]'
        foreach ($key in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run','HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run','HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\RunOnce')) { $keys.Add($key) }
        foreach ($hive in @(Get-ChildItem -Path 'Registry::HKEY_USERS' -ErrorAction Stop | Where-Object { $_.PSChildName -notlike '*_Classes' })) {
            foreach ($suffix in @('Run','RunOnce')) { $keys.Add("Registry::HKEY_USERS\$($hive.PSChildName)\Software\Microsoft\Windows\CurrentVersion\$suffix") }
        }
        foreach ($key in $keys) {
            if (-not (Test-Path -LiteralPath $key)) { continue }
            $props = Get-ItemProperty -LiteralPath $key -ErrorAction Stop
            foreach ($prop in $props.PSObject.Properties) {
                if ($prop.Name -like 'PS*') { continue }
                if ($iocRunValues -contains $prop.Name -or [string]$prop.Value -match 'RelayTrap') {
                    Add-Finding HARD ("RUN KEY: $key\$($prop.Name) = $($prop.Value)")
                }
            }
        }
    }
    Invoke-Check 'Persistence folders' {
        if (Test-Path -LiteralPath 'C:\ProgramData\RelayTrap') { Add-Finding HARD 'FOLDER: C:\ProgramData\RelayTrap exists' }
        $tempRoots = @('C:\Windows\Temp') + @($script:Profiles | ForEach-Object { Join-Path $_.FullName 'AppData\Local\Temp' })
        foreach ($root in $tempRoots) {
            if (-not (Test-Path -LiteralPath $root)) { continue }
            foreach ($item in @(Get-ChildItem -LiteralPath $root -Filter 'sckit-*' -Force -ErrorAction SilentlyContinue)) { Add-Finding HARD ('TEMP ARTIFACT: ' + $item.FullName) }
        }
    }
    Invoke-Check 'Payload files' {
        $tempRoots = @('C:\Windows\Temp') + @($script:Profiles | ForEach-Object { Join-Path $_.FullName 'AppData\Local\Temp' })
        $roots = @('C:\ProgramData','C:\Users\Public') + $tempRoots + @($script:Profiles | ForEach-Object { Join-Path $_.FullName 'Downloads' })
        foreach ($root in @($roots | Select-Object -Unique)) {
            if (-not (Test-Path -LiteralPath $root)) { continue }
            # -Depth is supported by the Windows PowerShell 5.1 FileSystem provider.
            try {
                foreach ($file in @(Get-ChildItem -LiteralPath $root -Recurse -Depth 4 -File -Force -ErrorAction Stop)) {
                    if ($iocFiles -contains $file.Name) { Add-Finding HARD ("IOC FILE: $($file.FullName) modified=$($file.LastWriteTime)") }
                    elseif ($file.Name -ieq 'sqlite3.exe') { Add-Finding REVIEW ('SUSPICIOUS sqlite3.exe: ' + $file.FullName) }
                }
            }
            catch {
                $message = "File search $root : $($_.Exception.Message)"
                $script:Errors.Add($message)
                Write-Log -Message $message -Severity 'ERROR'
            }
        }
    }
    Invoke-Check 'Live TCP connections' {
        foreach ($conn in @(Get-NetTCPConnection -ErrorAction Stop | Where-Object { $iocIPs -contains $_.RemoteAddress })) {
            $procPath = 'unavailable'
            try { $procPath = (Get-Process -Id $conn.OwningProcess -ErrorAction Stop).Path } catch { }
            Add-Finding HARD ("C2 CONNECTION: $($conn.RemoteAddress):$($conn.RemotePort) state=$($conn.State) proc=$procPath")
        }
    }
    Invoke-Check 'DNS cache' {
        foreach ($record in @(Get-DnsClientCache -ErrorAction Stop)) {
            $name = ([string]$record.Entry).TrimEnd('.').ToLowerInvariant()
            if (@($iocDomains | Where-Object { $name -eq $_ -or $name.EndsWith('.' + $_) }).Count -gt 0) {
                Add-Finding HARD ("DNS CACHE HIT: $($record.Entry) -> $($record.Data)")
            }
        }
    }

    $hard = @($script:Hard | Select-Object -Unique)
    $review = @($script:Review | Select-Object -Unique)
    $errors = @($script:Errors | Select-Object -Unique)
    Write-Separator
    Write-Log -Message ("SUMMARY: HardIOCs=$($hard.Count) Review=$($review.Count) CheckErrors=$($errors.Count)")
    if ($hard.Count -gt 0) { $status = 'IOC_HIT'; $code = 3 }
    elseif ($errors.Count -gt 0) { $status = 'INCOMPLETE'; $code = 1 }
    elseif ($review.Count -gt 0) { $status = 'REVIEW'; $code = 0 }
    else { $status = 'CLEAN'; $code = 0 }
    if ($errors.Count -gt 0 -and $hard.Count -gt 0) { Write-Log -Message 'WARNING: IOC detected but some checks were incomplete.' -Severity WARN }
    Write-Log -Message ('SC_MONITOR_STATUS=' + $status) -Severity $(if ($code -eq 3) { 'ERROR' } elseif ($status -eq 'CLEAN') { 'SUCCESS' } else { 'WARN' })
    Write-Console -Message ('Final status: ' + $status) -Severity $(if ($code -eq 3) { 'ERROR' } elseif ($status -eq 'CLEAN') { 'SUCCESS' } else { 'WARN' })
    return $code
}

$Params = @{
    KnownThumbprints = $KnownThumbprints
    KnownRelayHosts = $KnownRelayHosts
    VerboseOutput = $VerboseOutput
}
$ExitCode = Invoke-SCRelayTrapHunt @Params
exit $ExitCode
