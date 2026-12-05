# RenameComputer

Intune Remediations-par som döper om Windows-datorn till BIOS-serienumret. Fungerar för Entra-, AD- och workgroup-datorer. Bygger på Michael Niehaus [RenameComputer](https://github.com/mtniehaus/RenameComputer) (v1.6 här).

| Fil | Roll |
|---|---|
| `RenameComputerDetection.ps1` | Detection: exit 1 om datornamnet inte motsvarar serienumret och inget namnbyte redan är schemalagt |
| `RenameComputerRemediation.ps1` | Remediation: döper om, eller schemalägger namnbytet om datorn inte är redo |

## Namnregler

- Serienumret rensas till `A-Z`, `a-z`, `0-9` och `-`
- Max 15 tecken (NetBIOS). Vid för långt serienummer behålls de **sista** 15 tecknen (`-KeepFrom End`), så att namnen blir unika
- Bindestreck i början/slutet tas bort

## Uppskjutning

Namnbytet skjuts upp till den schemalagda aktiviteten `RenameComputer` (daglig 09:00, vid inloggning, vid start och var 30:e minut) när:

1. OOBE/ESP pågår (`WWAHost`)
2. Ingen riktig användare är inloggad (bara `defaultuser0`)
3. Datorn startades för mindre än `-MinUptimeMinutes` minuter sedan (30)
4. AD-ansluten dator saknar kontakt med domänen

När namnbytet görs startas datorn om efter 10 minuter med en varning till användaren (eller exit 1641 under ESP).

## Inställningar i Intune

- Run this script using the logged-on credentials: **No**
- Run script in 64-bit PowerShell: **Yes**
- Schedule: **Once**

## Logg

`C:\ProgramData\Microsoft\RenameComputer\RenameComputer.log`
