# TempFolder

Intune Remediations-par som ser till att `C:\Temp` finns och att **Authenticated Users** har **Ändra** (Modify) på mappen, undermappar och filer. Behörigheter som redan finns behålls.

| Fil | Roll |
|---|---|
| `Detect-TempFolder.ps1` | Detection: exit 1 om `C:\Temp` saknas eller om Authenticated Users saknar en uttrycklig Modify-ACE som ärvs till undermappar och filer |
| `Remediate-TempFolder.ps1` | Remediation: skapar mappen vid behov och lägger till Modify för Authenticated Users |

## Detaljer

- Gruppen anges med SID `S-1-5-11`, så skripten fungerar oavsett språk på Windows
- Bara DACL:en läses och skrivs (`GetAccessControl('Access')`), vilket undviker ägarfel som `Set-Acl` kan ge
- `AddAccessRule` slås ihop med en befintlig ACE för samma SID i stället för att ersätta andra behörigheter

## Inställningar i Intune

- Run this script using the logged-on credentials: **No**
- Run script in 64-bit PowerShell: **Yes**
