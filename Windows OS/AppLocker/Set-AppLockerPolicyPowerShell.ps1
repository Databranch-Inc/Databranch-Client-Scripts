#Requires -Version 5.1
<#
.SYNOPSIS
    Deploy a scoped AppLocker PowerShell executable policy through Datto RMM.
.DESCRIPTION
    Read-only by default. On clean local GP AppLocker configurations, installs
    standard EXE allow rules with exceptions for common PowerShell hosts.
    Admins and SYSTEM retain access via the Administrators and SYSTEM allow rules.
    This does NOT restrict arbitrary renamed/relocated PowerShell hosts or all .ps1
    execution mechanisms. No script collection is configured.
    Refuses to modify devices with existing local/effective GP rules or suspected
    AppLocker CSP policy. Audit first; enforcement requires an explicit token.
.PARAMETER PolicyMode
    AuditOnly or Enforced. Default AuditOnly.
.PARAMETER ReportOnly
    True by default. Set false to apply.
.PARAMETER ConfirmEnforcement
    Must be EXACTLY ENABLE-APPLOCKER-ENFORCEMENT for Enforced mode.
.PARAMETER VerboseOutput
    Include rule detail in stdout.
.NOTES
    Name: Set-AppLockerPowerShellPolicy.ps1
    Version: 1.0.0.001
    Company: Databranch
    PowerShell: 5.1
    Context: SYSTEM or elevated administrator
    Exit: 0 success/report-only; 1 failure; 2 unsafe preflight/refusal
    This component modifies LOCAL Group Policy only. Do not use to manage domain GPO or CSP.
#>
[CmdletBinding()]
param(
    [ValidateSet('AuditOnly','Enforced')][string]$PolicyMode = 'AuditOnly',
    [string]$ReportOnly = 'true',
    [string]$ConfirmEnforcement = '',
    [string]$VerboseOutput = 'false'
)
function Set-AppLockerPowerShellPolicy {
    [CmdletBinding()]
    param([string]$PolicyMode,[string]$ReportOnly,[string]$ConfirmEnforcement,[string]$VerboseOutput)
    $ErrorActionPreference = 'Stop'
    $script:LogFile = $null
    function Write-Log {
        param([string]$Message,[ValidateSet('INFO','WARN','ERROR','SUCCESS')][string]$Level='INFO')
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'),$Level,$Message
        [Console]::Out.WriteLine($line)
        if ($script:LogFile) {
            try { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 -ErrorAction Stop }
            catch { [Console]::Error.WriteLine('Log write failed: ' + $_.Exception.Message) }
        }
    }
    function Get-Option { param([string]$Name,[string]$Default)
        $value=[Environment]::GetEnvironmentVariable($Name,'Process')
        if ([string]::IsNullOrWhiteSpace($value)) { return $Default }
        return $value.Trim()
    }
    function Get-RuleCount { param([xml]$Document)
        $count=0
        foreach($collection in @($Document.AppLockerPolicy.RuleCollection)) {
            if ($null -ne $collection) { $count += @($collection.ChildNodes | Where-Object { $_.NodeType -eq [System.Xml.XmlNodeType]::Element }).Count }
        }
        return $count
    }
    try {
        $PolicyMode=Get-Option 'PolicyMode' $PolicyMode
        $ReportOnly=Get-Option 'ReportOnly' $ReportOnly
        $ConfirmEnforcement=Get-Option 'ConfirmEnforcement' $ConfirmEnforcement
        $VerboseOutput=Get-Option 'VerboseOutput' $VerboseOutput
        if ($PolicyMode -cnotin @('AuditOnly','Enforced') -or $ReportOnly -notmatch '^(true|false)$') {
            Write-Log 'Invalid PolicyMode or ReportOnly variable.' 'ERROR'; return 2
        }
        $dryRun=$ReportOnly -ieq 'true'
        $identity=[Security.Principal.WindowsIdentity]::GetCurrent()
        $principal=New-Object Security.Principal.WindowsPrincipal($identity)
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            Write-Log 'Administrator/SYSTEM token required.' 'ERROR'; return 2
        }
        $os=Get-CimInstance Win32_OperatingSystem
        $build=[int]$os.BuildNumber
        $supported=($os.Caption -match 'Windows 11' -or ($os.Caption -match 'Windows 10' -and $build -ge 19041) -or $os.Caption -match 'Windows Server (2016|2019|2022|2025)')
        if (-not $supported) { Write-Log "Unsupported/unverified OS: $($os.Caption), build $build" 'ERROR'; return 2 }
        if ($PolicyMode -eq 'Enforced' -and -not $dryRun -and $ConfirmEnforcement -cne 'ENABLE-APPLOCKER-ENFORCEMENT') {
            Write-Log 'Enforcement requires ConfirmEnforcement=ENABLE-APPLOCKER-ENFORCEMENT.' 'ERROR'; return 2
        }
        Import-Module AppLocker -ErrorAction Stop
        $local=[xml](Get-AppLockerPolicy -Local -Xml -ErrorAction Stop)
        $effective=[xml](Get-AppLockerPolicy -Effective -Xml -ErrorAction Stop)
        $localCount=Get-RuleCount $local; $effectiveCount=Get-RuleCount $effective
        Write-Log "Existing GP policy rules: Local=$localCount; Effective=$effectiveCount"
        if ($localCount -gt 0 -or $effectiveCount -gt 0) {
            Write-Log 'Refusing to change an existing AppLocker policy. Review and integrate rules manually.' 'ERROR'; return 2
        }
        if (Test-Path 'HKLM:\SOFTWARE\Microsoft\PolicyManager\current\device\AppLocker') {
            Write-Log 'Possible AppLocker CSP footprint. Refusing deployment pending MDM review.' 'ERROR'; return 2
        }
        $svc=Get-Service AppIDSvc -ErrorAction Stop
        Write-Log "AppIDSvc: $($svc.Status); PolicyMode=$PolicyMode; ReportOnly=$dryRun"
        # XML is assembled as nodes so all values are XML-escaped automatically.
        $doc=New-Object System.Xml.XmlDocument
        $decl=$doc.CreateXmlDeclaration('1.0','utf-8',$null); [void]$doc.AppendChild($decl)
        $root=$doc.CreateElement('AppLockerPolicy'); $root.SetAttribute('Version','1'); [void]$doc.AppendChild($root)
        $collection=$doc.CreateElement('RuleCollection'); $collection.SetAttribute('Type','Exe'); $XmlEnforcementMode = switch ($PolicyMode) {'AuditOnly' { 'AuditOnly' }'Enforced'  { 'Enabled' }};$collection.SetAttribute('EnforcementMode',$XmlEnforcementMode)
        
        $collection.SetAttribute('EnforcementMode',$PolicyMode); [void]$root.AppendChild($collection)
        function Add-PathRule {
            param([string]$Name,[string]$Sid,[string]$Path,[string[]]$Exceptions=@())
            $rule=$doc.CreateElement('FilePathRule')
            $rule.SetAttribute('Id',([guid]::NewGuid().ToString('D')))
            $rule.SetAttribute('Name',$Name); $rule.SetAttribute('Description','Databranch scoped PowerShell restriction v1.0.0.001')
            $rule.SetAttribute('UserOrGroupSid',$Sid); $rule.SetAttribute('Action','Allow')
            $conditions=$doc.CreateElement('Conditions'); $condition=$doc.CreateElement('FilePathCondition'); $condition.SetAttribute('Path',$Path)
            [void]$conditions.AppendChild($condition); [void]$rule.AppendChild($conditions)
            if ($Exceptions.Count -gt 0) {
                $exNode=$doc.CreateElement('Exceptions')
                foreach($exception in $Exceptions) {
                    $node=$doc.CreateElement('FilePathCondition'); $node.SetAttribute('Path',$exception); [void]$exNode.AppendChild($node)
                }
                [void]$rule.AppendChild($exNode)
            }
            [void]$collection.AppendChild($rule)
        }
        # No Deny rules: a Deny Everyone would override administrator/SYSTEM allows.
        Add-PathRule 'DB Allow all executables for Administrators' 'S-1-5-32-544' '*'
        Add-PathRule 'DB Allow all executables for SYSTEM' 'S-1-5-18' '*'
        $windowsExceptions=@(
            '%WINDIR%\System32\WindowsPowerShell\v1.0\powershell.exe',
            '%WINDIR%\SysWOW64\WindowsPowerShell\v1.0\powershell.exe',
            '%WINDIR%\System32\WindowsPowerShell\v1.0\powershell_ise.exe',
            '%WINDIR%\SysWOW64\WindowsPowerShell\v1.0\powershell_ise.exe'
        )
        $programExceptions=@(
            '%PROGRAMFILES%\PowerShell\*\pwsh.exe',
            '%PROGRAMFILES%\PowerShell\*\pwsh-preview.exe',
            '%PROGRAMFILES(X86)%\PowerShell\*\pwsh.exe',
            '%PROGRAMFILES(X86)%\PowerShell\*\pwsh-preview.exe'
        )
        Add-PathRule 'DB Allow Windows executables except PowerShell hosts' 'S-1-1-0' '%WINDIR%\*' $windowsExceptions
        Add-PathRule 'DB Allow Program Files executables except PowerShell hosts' 'S-1-1-0' '%PROGRAMFILES%\*' $programExceptions
        # Program Files (x86) often resolves under PROGRAMFILES but include separate rule explicitly.
        Add-PathRule 'DB Allow Program Files x86 executables except PowerShell hosts' 'S-1-1-0' '%PROGRAMFILES(X86)%\*' $programExceptions
        $ruleCount=Get-RuleCount $doc
        Write-Log "Proposed local policy: EXE rules=$ruleCount; Mode=$PolicyMode; other collections untouched."
        if ($VerboseOutput -ieq 'true') { foreach($rule in @($collection.FilePathRule)) { Write-Log "RULE: $($rule.Name)" } }
        Write-Log 'LIMITATION: This targets standard host paths; renamed/portable copies and other PowerShell hosting mechanisms are not fully blocked.' 'WARN'
        Write-Log 'LIMITATION: Script collection unchanged. Non-admin .ps1 execution is not universally prohibited.' 'WARN'
        if ($dryRun) { Write-Log 'REPORT ONLY: No policy or service changes made.' 'SUCCESS'; return 0 }
        $base='C:\ProgramData\Databranch\AppLocker'
        $backup=Join-Path $base 'Backups'
        $logDir='C:\Databranch\ScriptLogs\Set-AppLockerPowerShellPolicy'
        New-Item -ItemType Directory -Path $backup,$logDir -Force | Out-Null
        $script:LogFile=Join-Path $logDir ('Set-AppLockerPowerShellPolicy_{0}.log' -f (Get-Date -Format 'yyyy-MM-dd'))
        Get-ChildItem $logDir -Filter '*.log' -File | Sort-Object LastWriteTime -Descending | Select-Object -Skip 10 | Remove-Item -Force
        $stamp=Get-Date -Format 'yyyyMMdd_HHmmss'
        $backupFile=Join-Path $backup "LocalPolicy_Before_$stamp.xml"
        $local.Save($backupFile)
        $policyFile=Join-Path $backup "DB_Proposed_$stamp.xml"
        $doc.Save($policyFile)
        Write-Log "Backup=$backupFile; ProposedPolicy=$policyFile"
        # Ensure AppIDSvc is active. Startup changes are explicit and logged.
        & sc.exe config appidsvc start=auto | ForEach-Object { Write-Log "SC: $_" }
        if ($LASTEXITCODE -ne 0) { throw "Could not configure AppIDSvc startup (sc exit $LASTEXITCODE)" }
        Start-Service AppIDSvc -ErrorAction Stop
        Set-AppLockerPolicy -XmlPolicy $policyFile -ErrorAction Stop
        $post=[xml](Get-AppLockerPolicy -Local -Xml -ErrorAction Stop)
        $postExe=@($post.AppLockerPolicy.RuleCollection | Where-Object { $_.Type -eq 'Exe' })
        if ($postExe.Count -ne 1 -or $postExe[0].EnforcementMode -ne $PolicyMode -or (Get-RuleCount $post) -ne $ruleCount) {
            throw 'Post-apply local policy verification failed; manual recovery from backup may be necessary.'
        }
        Write-Log "SUCCESS: Local EXE policy installed and verified in $PolicyMode mode. Backup=$backupFile" 'SUCCESS'
        Write-Log 'Validate with a standard-user token and check GP/MDM precedence before expanding deployment.' 'WARN'
        return 0
    } catch {
        Write-Log ('FAILED: ' + $_.Exception.Message) 'ERROR'
        return 1
    }
}

$Params=@{PolicyMode=$PolicyMode;ReportOnly=$ReportOnly;ConfirmEnforcement=$ConfirmEnforcement;VerboseOutput=$VerboseOutput}
$ExitCode=Set-AppLockerPowerShellPolicy @Params
exit $ExitCode
