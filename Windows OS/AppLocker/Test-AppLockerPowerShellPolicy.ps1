#Requires -Version 5.1
<#
.SYNOPSIS
    Read-only Datto RMM verification of AppLocker PowerShell restrictions.
.DESCRIPTION
    Verifies GP-based effective executable policy, Databranch rule inventory,
    Application Identity service, policy decisions for a representative standard
    user, and recent AppLocker events. Never launches a target executable or
    changes policy. CSP-delivered policies are not covered by Get-AppLockerPolicy.
.PARAMETER StandardUser
    Required for meaningful user decision tests, e.g. DOMAIN\username.
    Datto environment variable StandardUser also supported.
.PARAMETER ExpectedMode
    AuditOnly (default) or Enforced.
.PARAMETER EventLookbackHours
    Lookback for AppLocker EXE audit/block events, default 24.
.PARAMETER VerboseOutput
    true/false, default false.
.NOTES
    Name: Test-AppLockerPowerShellPolicy.ps1
    Version: 1.0.0.001
    Context: SYSTEM or elevated administrator
    Datto RMM: PowerShell 5.1; stdout + file logs; exit 0 pass, 1 fail, 2 incomplete
    No policy modifications or test executable launches.
#>
[CmdletBinding()]
param(
    [string]$StandardUser = '',
    [ValidateSet('AuditOnly','Enforced')][string]$ExpectedMode = 'AuditOnly',
    [ValidateRange(1,720)][int]$EventLookbackHours = 24,
    [string]$VerboseOutput = 'false'
)
function Test-AppLockerPowerShellPolicy {
    [CmdletBinding()]
    param([string]$StandardUser,[string]$ExpectedMode,[int]$EventLookbackHours,[string]$VerboseOutput)
    $ErrorActionPreference='Stop'
    $script:LogFile=$null
    $fail=New-Object 'System.Collections.Generic.List[string]'
    $review=New-Object 'System.Collections.Generic.List[string]'
    function Write-Log {
        param([string]$Message,[string]$Level='INFO')
        $line='{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$Level,$Message
        [Console]::Out.WriteLine($line)
        if($script:LogFile){try{Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 -ErrorAction Stop}catch{[Console]::Error.WriteLine($_.Exception.Message)}}
    }
    function Get-Option {param([string]$Name,[string]$Default)
        $v=[Environment]::GetEnvironmentVariable($Name,'Process')
        if([string]::IsNullOrWhiteSpace($v)){return $Default}; return $v.Trim()
    }
    function Add-Fail {param([string]$Text) $fail.Add($Text);Write-Log $Text 'ERROR'}
    function Add-Review {param([string]$Text) $review.Add($Text);Write-Log $Text 'WARN'}
    try {
        $StandardUser=Get-Option 'StandardUser' $StandardUser
        $ExpectedMode=Get-Option 'ExpectedMode' $ExpectedMode
        $EventLookbackHours=[int](Get-Option 'EventLookbackHours' ([string]$EventLookbackHours))
        $VerboseOutput=Get-Option 'VerboseOutput' $VerboseOutput
        if($ExpectedMode -cnotin @('AuditOnly','Enforced') -or $EventLookbackHours -lt 1 -or $EventLookbackHours -gt 720){Write-Log 'Invalid Datto variables' 'ERROR';return 2}
        $dir='C:\Databranch\ScriptLogs\Test-AppLockerPowerShellPolicy'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $script:LogFile=Join-Path $dir ('Test-AppLockerPowerShellPolicy_{0}.log' -f (Get-Date -Format 'yyyy-MM-dd'))
        Get-ChildItem -LiteralPath $dir -Filter '*.log' -File | Sort-Object LastWriteTime -Descending | Select-Object -Skip 10 | Remove-Item -Force
        Write-Log 'Test-AppLockerPowerShellPolicy v1.0.0.001 (read-only)'
        Write-Log "Computer=$env:COMPUTERNAME; StandardUser=$StandardUser; ExpectedMode=$ExpectedMode"
        $id=[Security.Principal.WindowsIdentity]::GetCurrent()
        $principal=New-Object Security.Principal.WindowsPrincipal($id)
        if(-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)){Add-Fail 'Elevated Administrator or SYSTEM required';return 1}
        $svc=Get-Service -Name AppIDSvc -ErrorAction Stop
        Write-Log "AppIDSvc=$($svc.Status)"
        if($svc.Status -ne 'Running'){Add-Fail 'Application Identity service is not running'}
        if(Test-Path 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\AppLocker'){
            Add-Review 'Possible AppLocker CSP policy; GP effective policy does not include CSP'
        }
        Import-Module AppLocker -ErrorAction Stop
        [xml]$xml=Get-AppLockerPolicy -Effective -Xml -ErrorAction Stop
        $exe=@($xml.AppLockerPolicy.RuleCollection | Where-Object {$_.Type -eq 'Exe'})
        if($exe.Count -ne 1){Add-Fail "Expected one EXE collection; found $($exe.Count)"}
        else {
            $xmlMode=if($ExpectedMode -eq 'Enforced'){'Enabled'}else{'AuditOnly'}
            Write-Log "EXE collection enforcement mode=$($exe[0].EnforcementMode)"
            if($exe[0].EnforcementMode -ne $xmlMode){Add-Fail "Expected EXE mode=$xmlMode"}
            $names=@($exe[0].FilePathRule | ForEach-Object {$_.Name})
            $required=@('DB Allow all executables for Administrators','DB Allow all executables for SYSTEM','DB Allow Windows executables except PowerShell hosts','DB Allow Program Files executables except PowerShell hosts','DB Allow Program Files x86 executables except PowerShell hosts')
            foreach($name in $required){if($names -notcontains $name){Add-Fail "Missing rule: $name"}}
            Write-Log "EXE rules=$($names.Count); Databranch rules=$(@($names | Where-Object {$_ -like 'DB *'}).Count)"
            if($VerboseOutput -ieq 'true'){
                foreach($rule in @($exe[0].FilePathRule)){
                    Write-Log "RULE Name=$($rule.Name); SID=$($rule.UserOrGroupSid); Action=$($rule.Action)"
                }
            }
        }
        $paths=@(
            (Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'),
            (Join-Path $env:windir 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'),
            (Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell_ise.exe'),
            (Join-Path $env:windir 'SysWOW64\WindowsPowerShell\v1.0\powershell_ise.exe')
        )
        foreach($root in @($env:ProgramFiles,${env:ProgramFiles(x86)})){
            if($root){$base=Join-Path $root 'PowerShell';if(Test-Path $base){$paths+=@(Get-ChildItem $base -Filter 'pwsh.exe' -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object {$_.FullName})}}
        }
        $paths=@($paths | Where-Object {Test-Path -LiteralPath $_ -PathType Leaf} | Select-Object -Unique)
        if($paths.Count -eq 0){Add-Fail 'No known PowerShell executable found'}
        if([string]::IsNullOrWhiteSpace($StandardUser)){
            Add-Review 'StandardUser not configured: cannot verify standard-user policy decisions'
        } else {
            try {
                $account=New-Object Security.Principal.NTAccount($StandardUser)
                $sid=$account.Translate([Security.Principal.SecurityIdentifier]).Value
                Write-Log "StandardUser resolved SID=$sid"
                $policy=Get-AppLockerPolicy -Effective -ErrorAction Stop
                foreach($path in $paths){
                    $decisions=@($policy | Test-AppLockerPolicy -Path $path -User $StandardUser -ErrorAction Stop)
                    if($decisions.Count -ne 1){Add-Review "Unexpected decision count for $path";continue}
                    $decision=[string]$decisions[0].PolicyDecision
                    Write-Log "USER TEST: $path => $decision"
                    if($decision -notin @('Denied','DeniedByDefault')){Add-Fail "Standard user is not predicted blocked: $path ($decision)"}
                }
                $safe=Join-Path $env:windir 'System32\notepad.exe'
                if(Test-Path $safe){
                    $d=@($policy | Test-AppLockerPolicy -Path $safe -User $StandardUser -ErrorAction Stop)
                    if($d.Count -eq 1){Write-Log "CONTROL TEST: $safe => $($d[0].PolicyDecision)";if([string]$d[0].PolicyDecision -notin @('Allowed','AllowedByDefault')){Add-Fail 'Standard user not predicted allowed for Notepad'}}
                }
            } catch {Add-Review "Could not evaluate StandardUser: $($_.Exception.Message)"}
        }
        try {
            $since=(Get-Date).AddHours(-$EventLookbackHours)
            $events=@(Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-AppLocker/EXE and DLL';Id=@(8000,8003,8004);StartTime=$since} -MaxEvents 250 -ErrorAction Stop)
            foreach($group in @($events | Group-Object Id)){Write-Log "EVENTS: Id=$($group.Name); SampleCount=$($group.Count)"}
            foreach($e in @($events | Where-Object {$_.Id -eq 8000})){Add-Fail "AppLocker policy conversion failure event at $($e.TimeCreated)"}
            if($VerboseOutput -ieq 'true'){
                foreach($e in @($events | Where-Object {$_.Id -in @(8003,8004)} | Select-Object -First 10)){
                    Write-Log "EVENT: $($e.TimeCreated) Id=$($e.Id) $($e.Message -replace '[\r\n]+',' ')"
                }
            }
            if($events.Count -ge 250){Add-Review 'Event sample limit reached; counts incomplete'}
        } catch {
            if($_.Exception.Message -match 'No events were found'){Write-Log 'EVENTS: No matching events in lookback'}
            else{Add-Review "Event log query unavailable: $($_.Exception.Message)"}
        }
        Add-Review 'Test-AppLockerPolicy predicts decisions only; actual user-token launch tests and packaged-app coverage are still required'
        Write-Log "SUMMARY: Failures=$($fail.Count); ReviewFindings=$($review.Count); Mode=$ExpectedMode"
        if($fail.Count -gt 0){Write-Log 'VERDICT=FAIL' 'ERROR';return 1}
        if($review.Count -gt 1 -or [string]::IsNullOrWhiteSpace($StandardUser)){Write-Log 'VERDICT=REVIEW' 'WARN';return 2}
        Write-Log 'VERDICT=PASS (GP-based policy checks; field validation still required)' 'SUCCESS'
        return 0
    } catch {Write-Log "VERDICT=ERROR: $($_.Exception.Message)" 'ERROR';return 1}
}
$Params=@{StandardUser=$StandardUser;ExpectedMode=$ExpectedMode;EventLookbackHours=$EventLookbackHours;VerboseOutput=$VerboseOutput}
$ExitCode=Test-AppLockerPowerShellPolicy @Params
exit $ExitCode
