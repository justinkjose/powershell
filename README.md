# Motion Entra ID Migration

PSAppDeployToolkit 4.1.8 (v4 template) package that removes a device from its current Entra ID
and restarts it, with a Restart Now / Skip popup for the user.

Package folder: `MotionEntraMigration`

| | |
|---|---|
| SCCM install command | `Invoke-AppDeployToolkit.exe -DeploymentType Install` |
| SCCM uninstall command | `Invoke-AppDeployToolkit.exe -DeploymentType Uninstall` |
| Run as | SYSTEM |
| Maximum allowed run time | 120 minutes |
| Detection | file `C:\ProgramData\MotionMigration\Migration.done` exists |
| Logs | `C:\Windows\Logs\Software` |

## Flow
1. `dsregcmd /leave`, then check `AzureAdJoined : NO` (exit code 69001 if it fails).
2. Log the logged on user.
3. Popup: **Restart Now** restarts immediately. **Skip** (or no answer in 5 minutes) restarts
   automatically after 60 minutes, with a warning popup 15 minutes before.

## Test the popup only
```powershell
powershell.exe -ExecutionPolicy Bypass -File .\MotionEntraMigration\Invoke-AppDeployToolkit.ps1 -TestPopup
```
Skips dsregcmd, does not restart the device and uses short wait times.

Changes from the old v3 script: `MotionEntraMigration\Notes-v3-to-v4.txt`.
