#Requires -Version 5.1

<#
.SYNOPSIS
    Detects running PHP executables on a Windows device.

.DESCRIPTION
    Datto RMM monitoring component that searches active processes for PHP.
    Returns Success (Exit 0) when no PHP processes are detected.
    Returns Failure (Exit 1) when one or more PHP processes are running.

.NOTES
    Script Name : Test-PHPProcessMonitor.ps1
    Version     : v1.0.0.001
    Author      : Josh Britton
    Company     : Databranch

.EXITCODES
    0 = No PHP processes detected
    1 = PHP process(es) detected
    2 = Fatal execution failure

.CHANGELOG
    v1.0.0.001
      - Initial release
      - Detects php.exe and php-cgi.exe processes
#>

[CmdletBinding()]
param()

function Test-PHPProcessMonitor {

    $ErrorActionPreference = 'Stop'
    $ScriptVersion = 'v1.0.0.001'

    try {

        Write-Output "===== Test-PHPProcessMonitor $ScriptVersion ====="
        Write-Output "Site     : $($env:CS_PROFILE_NAME)"
        Write-Output "Hostname : $($env:CS_HOSTNAME)"
        Write-Output ""

        $PhpProcesses = Get-CimInstance Win32_Process | Where-Object {
            $_.Name -match '^php(\-cgi)?\.exe$' -or
            $_.ExecutablePath -match '\\php(\-cgi)?\.exe$'
        }

        if (-not $PhpProcesses) {
            write-host '<-Start Result->'            
            Write-Output "SUCCESS: No PHP processes detected."
            write-host '<-End Result->'
            exit 0
        }

        write-host '<-Start Result->'
        Write-Output "FAILURE: PHP processes detected."
        Write-Output ""

        foreach ($Process in $PhpProcesses) {

            Write-Output "Process ID     : $($Process.ProcessId)"
            Write-Output "Parent PID     : $($Process.ParentProcessId)"
            Write-Output "Name           : $($Process.Name)"
            Write-Output "ExecutablePath : $($Process.ExecutablePath)"
            Write-Output "CommandLine    : $($Process.CommandLine)"
            Write-Output "--------------------------------------------------"
        write-host '<-End Result->'
        }

        exit 1

    }
    catch {

        Write-Output "ERROR: $($_.Exception.Message)"
        exit 2
    }
}

Test-PHPProcessMonitor