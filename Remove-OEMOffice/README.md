# Remove-OEMOffice

Intune Remediations-par som tar bort förinstallerad konsument-Office (OEM, `O365HomePremRetail`), OneNote Free (`OneNoteFreeRetail`) och Office-språkpaket utöver `en-us` och `sv-se`. Microsoft 365 Apps for enterprise lämnas kvar.

| Fil | Roll |
|---|---|
| `Detect-OEMOffice.ps1` | Detection: exit 1 när något ska tas bort och datorn är redo |
| `Remediate-OEMOffice.ps1` | Remediation: avinstallerar tyst via Click-to-Run, en post i taget |

## Villkor innan remediation körs

1. OOBE och Enrollment Status Page är klara
2. En riktig användare är inloggad (inte `defaultuser0`)
3. Minst `$MinHoursAfterReady` timmar (2) sedan datorn först var redo
4. Inga Office-program öppna – efter `$ForceCloseAfterDays` dagar (3) förvarnas användaren och Office stängs efter `$WaitForAppsMinutes` minuter (5)

Finns inget att ta bort vid första kontrollen markeras datorn som klar, så språk som installeras senare får vara kvar.

## Inställningar i Intune

- Run this script using the logged-on credentials: **No**
- Enforce script signature check: **No**
- Run script in 64-bit PowerShell: **Yes**
- Schedule: **Hourly** (rekommenderas) eller Daily

## Status och logg

- Register: `HKLM\SOFTWARE\SBGSTAD\Remediations\RemoveOEMOffice` – `FirstReady`, `Completed` (radera `Completed` för att köra om)
- Logg: `C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\Remove-OEMOffice.log`

Håll konfigurationsblocket överst i båda skripten synkat.
