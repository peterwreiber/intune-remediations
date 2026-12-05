# Detection: datornamnet ska motsvara BIOS-serienumret
# Samma logik som RenameComputer.ps1 (v1.5): vid för långt serienummer behålls de SISTA 15 tecknen
# Ingen provisioning-spärr här (schemat är "Once") – remediation-scriptet skjuter själv upp
# namnbytet via schemalagda aktiviteten "RenameComputer" under OOBE/ESP/pre-provisioning.

$MaxLength = 15
$KeepFrom  = "End"   # "End" = sista tecknen, "Start" = första tecknen

$SerialNumber = [string](Get-CimInstance -ClassName Win32_BIOS).SerialNumber

if ([string]::IsNullOrWhiteSpace($SerialNumber)) {
    # Inget serienummer – remediation kan ändå inte döpa om, så kör den inte
    Write-Output "Compliant - no BIOS serial number found"
    Exit 0
}

# Samma rensning som i remediation-scriptet
$SerialNumber = ($SerialNumber.Trim() -replace '[^A-Za-z0-9-]', '')

if ($SerialNumber.Length -gt $MaxLength) {
    if ($KeepFrom -eq "End") {
        $ExpectedName = $SerialNumber.Substring($SerialNumber.Length - $MaxLength)
    } else {
        $ExpectedName = $SerialNumber.Substring(0, $MaxLength)
    }
} else {
    $ExpectedName = $SerialNumber
}

$ExpectedName = $ExpectedName.Trim('-')

if ($env:COMPUTERNAME -ieq $ExpectedName) {
    Write-Output "Compliant - $env:COMPUTERNAME"
    Exit 0
}

# Namnbytet är redan uppskjutet till schemalagda aktiviteten – räkna det som åtgärdat
if (Get-ScheduledTask -TaskName "RenameComputer" -ErrorAction SilentlyContinue) {
    Write-Output "Compliant (pending) - rename to $ExpectedName scheduled, current: $env:COMPUTERNAME"
    Exit 0
}

Write-Output "Non-compliant - current: $env:COMPUTERNAME, expected: $ExpectedName"
Exit 1
