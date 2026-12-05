<#
.SYNOPSIS
    Intune Remediations - DETECTION
    Hittar OEM-Office (konsument), OneNote Free och Office-språkpaket
    utöver de språk som ska behållas.

    exit 0 = inget att åtgärda (eller väntar)
    exit 1 = något ska tas bort -> remediation körs

.DESCRIPTION
    Remediation startas först när ALLA villkor är uppfyllda:
      1. OOBE och Enrollment Status Page är klara
      2. En riktig användare är inloggad vid skrivbordet (inte defaultuser0)
      3. Det har gått minst $MinHoursAfterReady timmar sedan datorn första
         gången uppfyllde 1 och 2 (sparas som FirstReady i registret)
      4. Inga Office-program är öppna. Har det gått $ForceCloseAfterDays dagar
         sedan FirstReady körs remediation ändå; användaren förvarnas och
         Office stängs efter $WaitForAppsMinutes minuter (se remediation-skriptet).

    Finns inget att ta bort vid första kontrollen markeras datorn direkt som
    klar, så språkpaket som installeras senare får vara kvar.

.NOTES
    Run this script using the logged-on credentials: No
    Enforce script signature check:                   No
    Run script in 64-bit PowerShell:                  Yes
    Schedule:                                         Hourly (rekommenderas) eller Daily

    Registervärden under HKLM\SOFTWARE\SBGSTAD\Remediations\RemoveOEMOffice:
      FirstReady = första gången datorn var klar (yyyy-MM-ddTHH:mm:ss)
      Completed  = när städningen blev klar. Radera för att köra om.
#>

# ===== Konfiguration (håll synkad med Remediate-OEMOffice.ps1) =====
$ProductIds          = @('O365HomePremRetail', 'OneNoteFreeRetail')
$KeepLanguages       = @('en-us', 'sv-se')
$MarkerKey           = 'HKLM:\SOFTWARE\SBGSTAD\Remediations\RemoveOEMOffice'
$MinHoursAfterReady  = 2      # Väntetid efter att datorn först var klar med inloggad användare
$ForceCloseAfterDays = 3      # Efter så här många dagar stängs öppna Office-program (0 = direkt efter väntetiden)
$UserApps            = @('WINWORD','EXCEL','POWERPNT','OUTLOOK','ONENOTE','MSACCESS','MSPUB')
# ====================================================================

# Kör alltid i 64-bit (annars omdirigeras registret till WOW6432Node)
if ($env:PROCESSOR_ARCHITEW6432 -eq 'AMD64' -and -not [Environment]::Is64BitProcess) {
    & "$env:SystemRoot\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -ExecutionPolicy Bypass -NoProfile -File $PSCommandPath
    exit $LASTEXITCODE
}

function Get-OfficeTargets {
    param([string[]]$ProductIds, [string[]]$KeepLanguages)

    $uninstallRoot = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
    $all = @(Get-ChildItem $uninstallRoot -ErrorAction Stop | ForEach-Object {
        $p = Get-ItemProperty $_.PSPath
        if ($p.UninstallString -match 'OfficeClickToRun\.exe' -and
            $p.UninstallString -match 'productstoremove=([^\s]+)') {
            $toRemove = $Matches[1]
            $culture = $null
            if     ($p.UninstallString -match 'culture=([^\s]+)') { $culture = $Matches[1].ToLower() }
            elseif ($toRemove -match '\.\d+_([^_]+)_')            { $culture = $Matches[1].ToLower() }
            [pscustomobject]@{
                KeyName         = $_.PSChildName
                DisplayName     = $p.DisplayName
                ProductId       = ($toRemove -split '\.')[0]
                Culture         = $culture
                UninstallString = $p.UninstallString
                KeyPath         = $_.PSPath
                Reason          = $null
            }
        }
    })

    $pattern = '^(' + (($ProductIds | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')$'

    $full = @($all | Where-Object { $_.ProductId -match $pattern })
    $full | ForEach-Object { $_.Reason = 'product' }
    if ($full | Where-Object { $_.ProductId -match 'ProPlus|O365Business' }) {
        throw 'Företagsprodukt i listan över produkter som tas bort helt.'
    }

    $lang = @()
    foreach ($grp in (@($all | Where-Object { $_.ProductId -notmatch $pattern }) | Group-Object ProductId)) {
        $kept   = @($grp.Group | Where-Object { -not $_.Culture -or $KeepLanguages -contains $_.Culture })
        $remove = @($grp.Group | Where-Object { $_.Culture -and $KeepLanguages -notcontains $_.Culture })
        # Ta aldrig bort sista språket i en produkt
        if ($remove.Count -gt 0 -and $kept.Count -gt 0) {
            $remove | ForEach-Object { $_.Reason = 'language' }
            $lang += $remove
        }
    }

    return @($full) + @($lang)
}

function Get-SetupState {
    # Returnerar en orsak om datorn är i OOBE/ESP eller ingen användare är vid skrivbordet, annars $null

    # 1. Är OOBE klar?
    try {
        Add-Type -Namespace SbgOobe -Name Native -MemberDefinition `
            '[DllImport("kernel32.dll")] public static extern int OOBEComplete(ref int bIsOOBEComplete);' -ErrorAction Stop
        $oobeDone = 0
        [void][SbgOobe.Native]::OOBEComplete([ref]$oobeDone)
        if ($oobeDone -eq 0) { return 'OOBE pågår' }
    } catch {}

    # 2. Pågår Enrollment Status Page (enhets- eller användarfas)?
    $firstSync = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Enrollments\*\FirstSync' -Recurse -ErrorAction SilentlyContinue |
        ForEach-Object { Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue } |
        Where-Object { $null -ne $_.IsSyncDone -and $_.IsSyncDone -eq 0 }
    if ($firstSync) { return 'Enrollment Status Page pågår' }

    # 3. Är en riktig användare inloggad vid skrivbordet (inte defaultuser0)?
    $users = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue |
        ForEach-Object { (Invoke-CimMethod -InputObject $_ -MethodName GetOwner -ErrorAction SilentlyContinue).User } |
        Where-Object { $_ -and $_ -notlike 'defaultuser*' }
    if (-not $users) { return 'Ingen användare inloggad vid skrivbordet' }

    return $null
}

function Get-FirstReady {
    # Läser FirstReady, eller sätter den till nu om den saknas/är ogiltig
    $raw    = (Get-ItemProperty -Path $MarkerKey -Name 'FirstReady' -ErrorAction SilentlyContinue).FirstReady
    $parsed = [datetime]::MinValue
    if ($raw -and [datetime]::TryParseExact([string]$raw, 's', [Globalization.CultureInfo]::InvariantCulture,
                                            [Globalization.DateTimeStyles]::None, [ref]$parsed)) {
        return $parsed
    }
    $now = Get-Date
    try {
        if (-not (Test-Path $MarkerKey)) { New-Item -Path $MarkerKey -Force -ErrorAction Stop | Out-Null }
        Set-ItemProperty -Path $MarkerKey -Name 'FirstReady' -Value $now.ToString('s') -Force -ErrorAction Stop
    } catch {}
    return $now
}

function Set-CompletedMarker {
    try {
        if (-not (Test-Path $MarkerKey)) { New-Item -Path $MarkerKey -Force -ErrorAction Stop | Out-Null }
        Set-ItemProperty -Path $MarkerKey -Name 'Completed' -Value (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -Force -ErrorAction Stop
    } catch {}
}

# --- Redan utfört en gång -> rör aldrig språken igen ---
$completed = (Get-ItemProperty -Path $MarkerKey -Name 'Completed' -ErrorAction SilentlyContinue).Completed
if ($completed) {
    Write-Output "OK - städning utförd $completed"
    exit 0
}

# --- 1+2: OOBE/ESP klar och användare inloggad ---
$setup = Get-SetupState
if ($setup) {
    Write-Output "Väntar: $setup"
    exit 0
}

# --- Finns något att ta bort? ---
try {
    $targets = @(Get-OfficeTargets -ProductIds $ProductIds -KeepLanguages $KeepLanguages)
} catch {
    Write-Output "Fel vid läsning: $($_.Exception.Message)"
    exit 0   # Kör inte remediation om vi inte kan läsa status säkert
}

if ($targets.Count -eq 0) {
    # Inget att ta bort -> markera som klar så att senare språk lämnas ifred
    Set-CompletedMarker
    Write-Output "OK - ingen OEM-Office och bara $($KeepLanguages -join '/') installerade"
    exit 0
}

$products = @($targets | Where-Object Reason -eq 'product'  | Select-Object -ExpandProperty ProductId -Unique)
$langs    = @($targets | Where-Object Reason -eq 'language' | Select-Object -ExpandProperty Culture   -Unique)
$msg = @()
if ($products) { $msg += "Produkter: $($products -join ', ')" }
if ($langs)    { $msg += "Språk: $($langs -join ', ')" }
$summary = "($($targets.Count)) " + ($msg -join ' | ')

# --- 3: Väntetid efter att datorn först var klar ---
$firstReady = Get-FirstReady
$runAfter   = $firstReady.AddHours($MinHoursAfterReady)
if ((Get-Date) -lt $runAfter) {
    Write-Output "Väntar: tidigast $($runAfter.ToString('yyyy-MM-dd HH:mm')) - $summary"
    exit 0
}

# --- 4: Office öppet? Vänta, tills tvångsgränsen passerats ---
$running = @(Get-Process -Name $UserApps -ErrorAction SilentlyContinue)
if ($running.Count -gt 0) {
    $forceAt = $firstReady.AddDays($ForceCloseAfterDays)
    if ((Get-Date) -lt $forceAt) {
        $names = ($running.Name | Sort-Object -Unique) -join ', '
        Write-Output "Väntar: Office öppet ($names), stängs tidigast $($forceAt.ToString('yyyy-MM-dd HH:mm')) - $summary"
        exit 0
    }
}

Write-Output "Att ta bort $summary"
exit 1
