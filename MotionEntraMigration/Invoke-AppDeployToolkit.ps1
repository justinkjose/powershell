<#
.SYNOPSIS
Motion Entra ID Migration - leaves the current Entra ID and restarts the device.

.DESCRIPTION
Install steps:
 1. Run dsregcmd /leave and check the device is no longer Entra ID joined.
 2. Find the logged on user.
 3. Show a restart popup:
      Restart Now - restarts the device immediately.
      Skip        - restarts automatically after 60 minutes.
    No answer within 5 minutes is treated as Skip.
 4. 15 minutes before the automatic restart, warn the user to save their work.

Uninstall removes the "done" marker so the package can run again.
Logs: C:\Windows\Logs\Software (PSADT log).

.PARAMETER DeploymentType
Install or Uninstall. Default is Install.

.PARAMETER DeployMode
Auto, Interactive, NonInteractive or Silent. Leave it at the default so the user sees the popup.

.PARAMETER TestPopup
Test the popups only. Skips dsregcmd, does not restart the device (the shutdown command is only
written to the log), uses short wait times and can be run any number of times.

.EXAMPLE
Invoke-AppDeployToolkit.exe -DeploymentType Install

SCCM install command (runs as SYSTEM).

.EXAMPLE
powershell.exe -ExecutionPolicy Bypass -File .\Invoke-AppDeployToolkit.ps1 -TestPopup

Test the popups on your own machine.

.NOTES
Built on the PSAppDeployToolkit 4.1.8 v4 template. Changes from the old v3 script are listed in
Notes-v3-to-v4.txt in this folder. The main ones:
 - Deploy-Application.ps1 is now Invoke-AppDeployToolkit.ps1.
 - Write-Log, Show-InstallationPrompt, Execute-Process, Get-LoggedOnUser and Exit-Script are now
   Write-ADTLogEntry, Show-ADTInstallationPrompt, Start-ADTProcess, Get-ADTLoggedOnUser and Close-ADTSession.
 - NoProcessDetection must stay $true, otherwise the toolkit runs silently and no popup is shown.

SCCM: set Maximum allowed run time to 120 minutes (the Skip path waits up to 45 minutes).
Detection: C:\ProgramData\MotionMigration\Migration.done exists.

Exit codes: 0 = success, 69001 = Entra ID leave failed, 60001 = unexpected error.
#>

[CmdletBinding()]
param
(
    [Parameter(Mandatory = $false)]
    [ValidateSet('Install', 'Uninstall')]
    [System.String]$DeploymentType,

    [Parameter(Mandatory = $false)]
    [ValidateSet('Auto', 'Interactive', 'NonInteractive', 'Silent')]
    [System.String]$DeployMode,

    [Parameter(Mandatory = $false)]
    [System.Management.Automation.SwitchParameter]$SuppressRebootPassThru,

    [Parameter(Mandatory = $false)]
    [System.Management.Automation.SwitchParameter]$TerminalServerMode,

    [Parameter(Mandatory = $false)]
    [System.Management.Automation.SwitchParameter]$DisableLogging,

    [Parameter(Mandatory = $false)]
    [System.Management.Automation.SwitchParameter]$TestPopup
)


##================================================
## MARK: Variables
##================================================

$adtSession = @{
    AppVendor = 'Motion'
    AppName = 'Entra Migration'
    AppVersion = '1.0'
    AppArch = 'x64'
    AppLang = 'EN'
    AppRevision = '01'
    AppSuccessExitCodes = @(0)
    AppRebootExitCodes = @(1641, 3010)
    AppScriptVersion = '1.0.0'
    AppScriptDate = '2026-12-21'
    AppScriptAuthor = 'Infosys'
    RequireAdmin = !$TestPopup

    # Keep this $true. Without it the toolkit switches to silent mode and the popup is not shown.
    NoProcessDetection = $true

    InstallName = 'Entra_Migration'
    InstallTitle = 'Motion Entra ID Migration'

    DeployAppScriptFriendlyName = $MyInvocation.MyCommand.Name
    DeployAppScriptParameters = $PSBoundParameters
    DeployAppScriptVersion = '4.1.8'
}

# Times are in seconds
$PopupTimeout = 300        # 5 minutes to answer the popup
$WaitBeforeWarning = 2700  # 45 minutes after Skip
$WarningTime = 900         # 15 minute warning, then restart
$MigrationFolder = 'C:\ProgramData\MotionMigration'

if ($TestPopup)
{
    $PopupTimeout = 60
    $WaitBeforeWarning = 120
    $WarningTime = 60
    $MigrationFolder = "$env:TEMP\MotionMigrationTest"
}

$DoneFile = Join-Path $MigrationFolder 'Migration.done'
$Shutdown = "$env:SystemRoot\System32\shutdown.exe"
$DsregCmd = "$env:SystemRoot\System32\dsregcmd.exe"


function Restart-Device
{
    param ([int]$Seconds, [string]$Comment)

    # Mark the migration as done first, so SCCM does not run it again after the restart.
    New-Item -Path $DoneFile -ItemType File -Force | Out-Null

    $Arguments = "/r /f /t $Seconds"
    if ($Comment) { $Arguments += " /c `"$Comment`"" }

    if ($TestPopup)
    {
        Write-ADTLogEntry -Message "TEST: restart skipped. Command would be: shutdown.exe $Arguments" -Severity 2
        return
    }

    Write-ADTLogEntry -Message "Running: shutdown.exe $Arguments"
    # 1190 = a restart is already scheduled
    Start-ADTProcess -FilePath $Shutdown -ArgumentList $Arguments -CreateNoWindow -SuccessExitCodes 0, 1190
}


function Install-ADTDeployment
{
    [CmdletBinding()]
    param
    (
    )

    ##================================================
    ## MARK: Pre-Install
    ##================================================
    $adtSession.InstallPhase = "Pre-$($adtSession.DeploymentType)"

    if (!(Test-Path -LiteralPath $MigrationFolder))
    {
        New-Item -Path $MigrationFolder -ItemType Directory -Force | Out-Null
    }

    # In test mode the popup can be run again and again, so the done file is ignored.
    if (!$TestPopup -and (Test-Path -LiteralPath $DoneFile))
    {
        Write-ADTLogEntry -Message 'Migration already completed on this device. Nothing to do.'
        Close-ADTSession -ExitCode 0
    }


    ##================================================
    ## MARK: Install
    ##================================================
    $adtSession.InstallPhase = $adtSession.DeploymentType

    # Step 1 - Leave Entra ID and check it worked
    if ($TestPopup)
    {
        Write-ADTLogEntry -Message 'TEST: dsregcmd /leave skipped.' -Severity 2
    }
    else
    {
        try
        {
            Write-ADTLogEntry -Message 'Running dsregcmd /leave.'
            Start-ADTProcess -FilePath $DsregCmd -ArgumentList '/leave' -CreateNoWindow

            Start-Sleep -Seconds 10

            $Status = & $DsregCmd /status | Out-String
            if ($Status -notmatch '(?m)^\s*AzureAdJoined\s*:\s*NO\s*$')
            {
                throw 'Device is still Entra ID joined.'
            }
            Write-ADTLogEntry -Message 'Validation successful. AzureAdJoined = NO.'
        }
        catch
        {
            Write-ADTLogEntry -Message "Entra ID leave failed. $($_.Exception.Message)" -Severity 3
            Close-ADTSession -ExitCode 69001
        }
    }


    ##================================================
    ## MARK: Post-Install
    ##================================================
    $adtSession.InstallPhase = "Post-$($adtSession.DeploymentType)"

    # Step 2 - Find the logged on user
    $User = Get-ADTLoggedOnUser | Where-Object { $_.IsActiveUserSession } | Select-Object -First 1
    if (!$User)
    {
        Write-ADTLogEntry -Message 'No user is logged on. Restarting now.'
        Restart-Device -Seconds 0
        return
    }
    Write-ADTLogEntry -Message "Logged on user: $($User.NTAccount)"

    # Step 3 - Restart popup
    $Message = "Your device has been updated for the Motion environment.`n`n" +
        "A restart is required to continue the migration.`n`n" +
        "[bold]Restart Now[/bold]: restart the device immediately.`n" +
        "[bold]Skip[/bold]: the device restarts automatically after 60 minutes.`n`n" +
        "You will get a warning 15 minutes before the restart to save your work."

    $Choice = Show-ADTInstallationPrompt -Message $Message -Subtitle 'Restart required' -ButtonLeftText 'Skip' -ButtonRightText 'Restart Now' -Timeout $PopupTimeout -NoExitOnTimeout
    Write-ADTLogEntry -Message "User selection: $Choice"

    if ("$Choice" -eq 'Restart Now')
    {
        Restart-Device -Seconds 0
        return
    }

    # Step 4 - Skip or no answer: wait, then warn and restart
    if ("$Choice" -ne 'Skip')
    {
        Write-ADTLogEntry -Message 'No answer from the user. Treating it as Skip.'
    }

    $WarnAt = (Get-Date).AddSeconds($WaitBeforeWarning)
    Write-ADTLogEntry -Message "Warning will show at $WarnAt. Restart at $($WarnAt.AddSeconds($WarningTime))."
    while ((Get-Date) -lt $WarnAt)
    {
        Start-Sleep -Seconds 30
    }

    $Minutes = 15   # the message always says 15 minutes, also in test mode
    Restart-Device -Seconds $WarningTime -Comment "Motion migration: your device will restart in $Minutes minutes. Please save your work."
    Show-ADTInstallationPrompt -Message "[bold]Your device will restart in $Minutes minutes.`n`nPlease save your work now.[/bold]" -Subtitle 'Restart warning' -ButtonRightText 'OK' -Timeout $WarningTime -NoWait
    Write-ADTLogEntry -Message 'Restart warning shown.'
}


function Uninstall-ADTDeployment
{
    [CmdletBinding()]
    param
    (
    )

    $adtSession.InstallPhase = $adtSession.DeploymentType

    if (Test-Path -LiteralPath $DoneFile)
    {
        Remove-Item -LiteralPath $DoneFile -Force
        Write-ADTLogEntry -Message 'Removed the migration done marker.'
    }
}


##================================================
## MARK: Initialization
##================================================

# Set strict error handling across entire operation.
$ErrorActionPreference = [System.Management.Automation.ActionPreference]::Stop
$ProgressPreference = [System.Management.Automation.ActionPreference]::SilentlyContinue
Set-StrictMode -Version 1

# Import the module and instantiate a new session.
try
{
    # Import the module locally if available, otherwise try to find it from PSModulePath.
    if (Test-Path -LiteralPath "$PSScriptRoot\PSAppDeployToolkit\PSAppDeployToolkit.psd1" -PathType Leaf)
    {
        Get-ChildItem -LiteralPath "$PSScriptRoot\PSAppDeployToolkit" -Recurse -File | Unblock-File -ErrorAction Ignore
        Import-Module -FullyQualifiedName @{ ModuleName = "$PSScriptRoot\PSAppDeployToolkit\PSAppDeployToolkit.psd1"; Guid = '8c3c366b-8606-4576-9f2d-4051144f7ca2'; ModuleVersion = '4.1.8' } -Force
    }
    else
    {
        Import-Module -FullyQualifiedName @{ ModuleName = 'PSAppDeployToolkit'; Guid = '8c3c366b-8606-4576-9f2d-4051144f7ca2'; ModuleVersion = '4.1.8' } -Force
    }

    # Open a new deployment session, replacing $adtSession with a DeploymentSession.
    $iadtParams = Get-ADTBoundParametersAndDefaultValues -Invocation $MyInvocation
    $iadtParams.Remove('TestPopup') | Out-Null
    $adtSession = Remove-ADTHashtableNullOrEmptyValues -Hashtable $adtSession
    $adtSession = Open-ADTSession @adtSession @iadtParams -PassThru
}
catch
{
    $Host.UI.WriteErrorLine((Out-String -InputObject $_ -Width ([System.Int32]::MaxValue)))
    exit 60008
}


##================================================
## MARK: Invocation
##================================================

# Commence the actual deployment operation.
try
{
    # Import any found extensions before proceeding with the deployment.
    Get-ChildItem -LiteralPath $PSScriptRoot -Directory | & {
        process
        {
            if ($_.Name -match 'PSAppDeployToolkit\..+$')
            {
                Get-ChildItem -LiteralPath $_.FullName -Recurse -File | Unblock-File -ErrorAction Ignore
                Import-Module -Name $_.FullName -Force
            }
        }
    }

    # Invoke the deployment and close out the session.
    & "$($adtSession.DeploymentType)-ADTDeployment"
    Close-ADTSession
}
catch
{
    # An unhandled error has been caught.
    $mainErrorMessage = "An unhandled error within [$($MyInvocation.MyCommand.Name)] has occurred.`n$(Resolve-ADTErrorRecord -ErrorRecord $_)"
    Write-ADTLogEntry -Message $mainErrorMessage -Severity 3

    ## Error details hidden from the user by default. Show a simple dialog with full stack trace:
    # Show-ADTDialogBox -Text $mainErrorMessage -Icon Stop -NoWait

    ## Or, a themed dialog with basic error message:
    # Show-ADTInstallationPrompt -Message "$($adtSession.DeploymentType) failed at line $($_.InvocationInfo.ScriptLineNumber), char $($_.InvocationInfo.OffsetInLine):`n$($_.InvocationInfo.Line.Trim())`n`nMessage:`n$($_.Exception.Message)" -ButtonRightText OK -Icon Error -NoWait

    Close-ADTSession -ExitCode 60001
}

