#Requires -Version 5.1
<#
.SYNOPSIS
    Restarts a stalled Microsoft Connected Cache (MCC) setup in MTA mode.
.DESCRIPTION
    #************************************************************************************************************
    # Disclaimer
    #
    # This sample script is not supported under any Microsoft standard support program or service. This sample
    # script is provided AS IS without warranty of any kind. Microsoft further disclaims all implied warranties
    # including, without limitation, any implied warranties of merchantability or of fitness for a particular
    # purpose. The entire risk arising out of the use or performance of this sample script and documentation
    # remains with you. In no event shall Microsoft, its authors, or anyone else involved in the creation,
    # production, or delivery of this script be liable for any damages whatsoever (including, without limitation,
    # damages for loss of business profits, business interruption, loss of business information, or other
    # pecuniary loss) arising out of the use of or inability to use this sample script or documentation, even
    # if Microsoft has been advised of the possibility of such damages.
    #************************************************************************************************************
    
    Run locally on the distribution point with administrative privileges.
    Reads LogDirectory from
    HKLM:\SOFTWARE\Microsoft\SMS\DP\Logging\@GLOBAL and replaces the trailing
    sms\logs with Ms.Dsp.Do.Inc.Setup to locate DoincSetup.log.

    Only restarts setup if the last log line contains
    "Disposing of Manager Microsoft.Web.Administration.ServerManager".
    Uses the last "Host Application: powershell.exe -NoProfile" entry.
    Preserves its arguments and inserts -MTA before any -File or -Command
    argument so that it applies to the PowerShell host, not the setup script.
    Waits for setup to exit and reports a nonzero exit code as an error.
    Only run this script against a trusted setup log.
.EXAMPLE
    .\Invoke-RepairMCC.ps1
#>
[CmdletBinding()]
param()

$registryPath = 'HKLM:\SOFTWARE\Microsoft\SMS\DP\Logging\@GLOBAL'
$logging = Get-ItemProperty -LiteralPath $registryPath -ErrorAction Stop
$logDirectory = $logging.LogDirectory
if ([string]::IsNullOrWhiteSpace($logDirectory))
{
    throw "LogDirectory does not contain a path in '$registryPath'."
}

if ($logDirectory -notmatch '(?i)\\sms\\logs\\?$')
{
    throw "The logging directory '$logDirectory' does not end with '\sms\logs'."
}

$setupDirectory = $logDirectory -replace '(?i)\\sms\\logs\\?$', '\Ms.Dsp.Do.Inc.Setup'
$setupLog = Join-Path -Path $setupDirectory -ChildPath 'DoincSetup.log'
$lastLine = Get-Content -LiteralPath $setupLog -Tail 1 -ErrorAction Stop
$stalledMessage = 'Disposing of Manager Microsoft.Web.Administration.ServerManager'

if (-not $lastLine -or -not $lastLine.Contains($stalledMessage))
{
    Write-Output 'The last MCC setup log line does not indicate the known stall. No repair started.'
    return
}

$commandPattern = '^Host Application:\s*powershell\.exe\s+(?<Arguments>-NoProfile\b.*)$'
$hostEntry = Select-String -LiteralPath $setupLog -Pattern $commandPattern -ErrorAction Stop |
    Select-Object -Last 1

if (-not $hostEntry)
{
    throw "No 'Host Application: powershell.exe -NoProfile' command found in '$setupLog'."
}

$loggedArguments = $hostEntry.Matches[0].Groups['Arguments'].Value
# Host switches after -File or -Command would be passed to the setup instead.
$setupArguments = '-NoProfile -MTA' + $loggedArguments.Substring('-NoProfile'.Length)
$powershellPath = Join-Path -Path $env:SystemRoot -ChildPath 'System32\WindowsPowerShell\v1.0\powershell.exe'

$process = Start-Process -FilePath $powershellPath -ArgumentList $setupArguments `
    -WorkingDirectory $setupDirectory -Wait -PassThru -ErrorAction Stop
if ($process.ExitCode -ne 0)
{
    throw "MCC setup exited with code $($process.ExitCode). Check '$setupLog' for details."
}

Write-Output "MCC setup exited with code 0. Check '$setupLog' for installation details."
