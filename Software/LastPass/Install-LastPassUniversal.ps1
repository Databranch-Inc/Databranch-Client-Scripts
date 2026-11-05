#Requires -Version 5.1
<#
.SYNOPSIS
    Installs LastPass Universal Windows Installer with Chrome and Edge extensions.
.DESCRIPTION
    Datto RMM-ready installer that attempts to discover an MSI link from the public
    LastPass download page, then falls back to a LastPassInstaller.msi bundled in
    the component working directory. Creates structured script and MSI verbose logs
    in the same Databranch log folder.
.PARAMETER ReportOnly
    Safe-by-default switch. Set to false to download and install.
.PARAMETER DownloadPageUrl
    Public LastPass download page used to discover a direct MSI URL.
.PARAMETER InstallerFileName
    Name of the MSI bundled with the Datto RMM component.
.PARAMETER LogRoot
    Root folder for script and MSI logs.
.NOTES
    Author: Josh Britton
    Company: Databranch
    Version: 1.0.0.0
    Exit codes: 0 = success/report-only, 1 = runtime/install failure, 2 = fatal pre-flight failure.
#>
[CmdletBinding()]
param (
    [Parameter(Mandatory = $false)]
    [string]$ReportOnly = $(if ($env:ReportOnly) { $env:ReportOnly } else { 'true' }),

    [Parameter(Mandatory = $false)]
    [string]$DownloadPageUrl = $(if ($env:DownloadPageUrl) { $env:DownloadPageUrl } else { 'https://download.cloud.lastpass.com/windows_installer/LastPassInstaller.msi' }),

    [Parameter(Mandatory = $false)]
    [string]$InstallerFileName = $(if ($env:InstallerFileName) { $env:InstallerFileName } else { 'LastPassInstaller.msi' }),

    [Parameter(Mandatory = $false)]
    [string]$LogRoot = $(if ($env:LogRoot) { $env:LogRoot } else { 'C:\Databranch\ScriptLogs\Install-LastPassUniversal' })
)

# TLS 1.2 must follow param() because it is executable code.
[Net.ServicePointManager]::SecurityProtocol = [Enum]::ToObject([Net.SecurityProtocolType], 3072)

function Install-LastPassUniversal {
    [CmdletBinding()]
    param (
        [string]$ReportOnly,
        [string]$DownloadPageUrl,
        [string]$InstallerFileName,
        [string]$LogRoot
    )

    $ErrorActionPreference = 'Stop'
    $script:LogFile = $null

    function Initialize-Logging {
        if (-not (Test-Path -LiteralPath $LogRoot)) {
            New-Item -Path $LogRoot -ItemType Directory -Force | Out-Null
        }

        Get-ChildItem -LiteralPath $LogRoot -Filter '*.log' -File -ErrorAction SilentlyContinue |
            Sort-Object LastWriteTime -Descending |
            Select-Object -Skip 20 |
            Remove-Item -Force -ErrorAction SilentlyContinue

        $stamp = Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'
        $script:LogFile = Join-Path $LogRoot "Install-LastPassUniversal_$stamp.log"
        return $stamp
    }

    function Write-Log {
        param (
            [Parameter(Mandatory = $true)][string]$Message,
            [ValidateSet('INFO','SUCCESS','DEBUG','WARN','ERROR')][string]$Severity = 'INFO'
        )

        $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Severity, $Message
        if ($script:LogFile) { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 }

        switch ($Severity) {
            'WARN'  { Write-Warning $line }
            'ERROR' { Write-Error $line -ErrorAction Continue }
            default { Write-Output $line }
        }
    }

    function Get-LastPassMsiUrl {
        param ([string]$PageUrl)

        Write-Log "Inspecting LastPass download page for a direct MSI link: $PageUrl" -Severity INFO
        $response = Invoke-WebRequest -Uri $PageUrl -UseBasicParsing -MaximumRedirection 5 -ErrorAction Stop
        $baseUri = [Uri]$response.BaseResponse.ResponseUri

        $candidate = $response.Links |
            ForEach-Object { $_.href } |
            Where-Object { $_ -and ($_ -match '(?i)LastPassInstaller\.msi(?:\?|$)') } |
            Select-Object -First 1

        if (-not $candidate) { return $null }
        return ([Uri]::new($baseUri, $candidate)).AbsoluteUri
    }

    function Test-MsiFile {
        param ([string]$Path)

        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
        $item = Get-Item -LiteralPath $Path
        if ($item.Length -lt 1MB) { return $false }

        $stream = [System.IO.File]::OpenRead($Path)
        try {
            $header = New-Object byte[] 8
            [void]$stream.Read($header, 0, 8)
            $oleHeader = [byte[]](0xD0,0xCF,0x11,0xE0,0xA1,0xB1,0x1A,0xE1)
            return (-not (Compare-Object $header $oleHeader -SyncWindow 0))
        }
        finally { $stream.Dispose() }
    }

    $exitCode = 1
    try {
        $runStamp = Initialize-Logging
        $msiLog = Join-Path $LogRoot "LastPassInstaller_$runStamp.msi.log"
        $isReportOnly = ($ReportOnly.Trim().ToLower() -ne 'false')
        $workingDirectory = (Get-Location).Path
        $installerPath = Join-Path $workingDirectory $InstallerFileName

        Write-Log 'Starting LastPass Universal Windows Installer deployment.' -Severity INFO
        Write-Log "Site: $($env:CS_PROFILE_NAME); Hostname: $($env:CS_HOSTNAME); Run As: $([Security.Principal.WindowsIdentity]::GetCurrent().Name)" -Severity INFO
        Write-Log "Script log: $script:LogFile" -Severity INFO
        Write-Log "MSI log: $msiLog" -Severity INFO
        Write-Log "Mode: $(if ($isReportOnly) { 'REPORT-ONLY (no changes made)' } else { 'WRITE MODE (changes committed)' })" -Severity INFO

        if (-not [Environment]::Is64BitOperatingSystem) {
            Write-Log 'A supported 64-bit Windows operating system is required.' -Severity ERROR
            return 2
        }

        if ($isReportOnly) {
            Write-Log "[SKIPPED-REPORT] Would inspect $DownloadPageUrl for a direct MSI, fall back to '$installerPath', and install ChromeExtension plus EdgeExtension." -Severity DEBUG
            Write-Log 'Report-only validation completed.' -Severity SUCCESS
            return 0
        }

        try {
            $msiUrl = Get-LastPassMsiUrl -PageUrl $DownloadPageUrl
            if ($msiUrl) {
                Write-Log "Direct MSI link found. Downloading to '$installerPath'." -Severity INFO
                Invoke-WebRequest -Uri $msiUrl -OutFile $installerPath -UseBasicParsing -MaximumRedirection 5 -ErrorAction Stop
            }
            else {
                Write-Log 'The public page did not expose a direct LastPassInstaller.msi link. Checking for a component-bundled MSI.' -Severity WARN
            }
        }
        catch {
            Write-Log "Automatic MSI discovery/download failed: $($_.Exception.Message). Checking for a component-bundled MSI." -Severity WARN
        }

        if (-not (Test-MsiFile -Path $installerPath)) {
            Write-Log "A valid MSI was not found at '$installerPath'. Add LastPassInstaller.msi to the Datto RMM component files." -Severity ERROR
            return 2
        }

        $arguments = @(
            '/i', ('"{0}"' -f $installerPath),
            '/quiet', '/norestart',
            'ADDLOCAL=ChromeExtension,EdgeExtension',
            'UNINSTALLSURVEY=0',
            '/l*v', ('"{0}"' -f $msiLog)
        ) -join ' '

        Write-Log 'Launching msiexec with ChromeExtension and EdgeExtension features.' -Severity INFO
        $process = Start-Process -FilePath "$env:SystemRoot\System32\msiexec.exe" -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden

        switch ($process.ExitCode) {
            0    { Write-Log 'LastPass installation completed successfully.' -Severity SUCCESS; $exitCode = 0 }
            3010 { Write-Log 'LastPass installation completed successfully; a reboot is required (3010).' -Severity WARN; $exitCode = 0 }
            1641 { Write-Log 'LastPass installation initiated a reboot (1641).' -Severity WARN; $exitCode = 0 }
            default { Write-Log "LastPass installation failed with MSI exit code $($process.ExitCode). Review '$msiLog'." -Severity ERROR; $exitCode = 1 }
        }
    }
    catch {
        if ($script:LogFile) {
            try { Write-Log "Unhandled failure: $($_.Exception.Message)" -Severity ERROR } catch { Write-Output "[ERROR] $($_.Exception.Message)" }
        }
        else { Write-Output "[ERROR] $($_.Exception.Message)" }
        $exitCode = 1
    }

    return $exitCode
}

$Params = @{
    ReportOnly        = $ReportOnly
    DownloadPageUrl   = $DownloadPageUrl
    InstallerFileName = $InstallerFileName
    LogRoot           = $LogRoot
}

$Result = Install-LastPassUniversal @Params
exit $Result
