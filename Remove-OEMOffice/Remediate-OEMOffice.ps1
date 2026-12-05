<#
.SYNOPSIS
    Intune Remediations - REMEDIATION
    Tar bort OEM-Office (konsument), OneNote Free och Office-språkpaket
    utöver de språk som ska behållas. Microsoft 365 Apps for enterprise
    lämnas kvar med en-us och sv-se.

.DESCRIPTION
    Körs bara när Detect-OEMOffice.ps1 svarat exit 1, dvs. när OOBE/ESP är
    klar, en användare är inloggad, väntetiden har gått och Office antingen
    är stängt eller tvångsgränsen passerats.

    Kör varje Click-to-Run-posts egen UninstallString tyst (DisplayLevel=False),
    en i taget. Är Office-program öppna förvarnas användaren och programmen
    stängs efter $WaitForAppsMinutes minuter.

    Hinner inte allt tas bort inom $MaxTotalMinutes avslutas skriptet med
    exit 1 och fortsätter vid nästa körning.

.NOTES
    Run this script using the logged-on credentials: No
    Enforce script signature check:                   No
    Run script in 64-bit PowerShell:                  Yes
    Schedule:                                         Hourly (rekommenderas) eller Daily
    Logg: C:\ProgramData\Microsoft\IntuneManagementExtension\Logs\Remove-OEMOffice.log
#>

# ===== Konfiguration (håll synkad med Detect-OEMOffice.ps1) =====
$ProductIds            = @('O365HomePremRetail', 'OneNoteFreeRetail')
$KeepLanguages         = @('en-us', 'sv-se')
$MarkerKey             = 'HKLM:\SOFTWARE\SBGSTAD\Remediations\RemoveOEMOffice'
$UserApps              = @('WINWORD','EXCEL','POWERPNT','OUTLOOK','ONENOTE','MSACCESS','MSPUB')
$BackgroundApps        = @('ONENOTEM','lync')   # Stängs utan förvarning
$WaitForAppsMinutes    = 5       # Vänta så här länge på att användaren stänger Office, sedan stängs det
$TimeoutMinutesPerItem = 15
$MaxTotalMinutes       = 45      # Påbörja inga nya avinstallationer efter detta
# ================================================================

# Kör alltid i 64-bit (annars omdirigeras registret till WOW6432Node)
if ($env:PROCESSOR_ARCHITEW6432 -eq 'AMD64' -and -not [Environment]::Is64BitProcess) {
    & "$env:SystemRoot\Sysnative\WindowsPowerShell\v1.0\powershell.exe" -ExecutionPolicy Bypass -NoProfile -File $PSCommandPath
    exit $LASTEXITCODE
}

$ErrorActionPreference = 'Stop'
$LogFile = Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs\Remove-OEMOffice.log'
$start   = Get-Date

function Write-Log {
    param([string]$Message)
    $line = '{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Message
    Write-Host $line
    try { Add-Content -Path $LogFile -Value $line -ErrorAction Stop } catch {}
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
        if ($remove.Count -gt 0 -and $kept.Count -eq 0) {
            Write-Log "VARNING: $($grp.Name) har inget av språken $($KeepLanguages -join '/') - språken lämnas orörda."
        }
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
    try {
        Add-Type -Namespace SbgOobe -Name Native -MemberDefinition `
            '[DllImport("kernel32.dll")] public static extern int OOBEComplete(ref int bIsOOBEComplete);' -ErrorAction Stop
        $oobeDone = 0
        [void][SbgOobe.Native]::OOBEComplete([ref]$oobeDone)
        if ($oobeDone -eq 0) { return 'OOBE pågår' }
    } catch {}

    $firstSync = Get-ChildItem 'HKLM:\SOFTWARE\Microsoft\Enrollments\*\FirstSync' -Recurse -ErrorAction SilentlyContinue |
        ForEach-Object { Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue } |
        Where-Object { $null -ne $_.IsSyncDone -and $_.IsSyncDone -eq 0 }
    if ($firstSync) { return 'Enrollment Status Page pågår' }

    $users = Get-CimInstance Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue |
        ForEach-Object { (Invoke-CimMethod -InputObject $_ -MethodName GetOwner -ErrorAction SilentlyContinue).User } |
        Where-Object { $_ -and $_ -notlike 'defaultuser*' }
    if (-not $users) { return 'Ingen användare inloggad vid skrivbordet' }

    return $null
}

function Set-CompletedMarker {
    if (-not (Test-Path $MarkerKey)) { New-Item -Path $MarkerKey -Force | Out-Null }
    Set-ItemProperty -Path $MarkerKey -Name 'Completed' -Value (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') -Force
    Write-Log "Markerad som klar: $MarkerKey"
}

try {
    Write-Log '===== Remediation start ====='

    if ((Get-ItemProperty -Path $MarkerKey -Name 'Completed' -ErrorAction SilentlyContinue).Completed) {
        Write-Log 'Redan utförd tidigare - inget görs.'
        Write-Output 'Redan utförd tidigare'
        exit 0
    }

    # Extra skydd - detection ska redan ha kontrollerat detta
    $setup = Get-SetupState
    if ($setup) {
        Write-Log "Avbryter: $setup"
        Write-Output "Avbruten: $setup"
        exit 1
    }

    $targets = @(Get-OfficeTargets -ProductIds $ProductIds -KeepLanguages $KeepLanguages)
    if ($targets.Count -eq 0) {
        Write-Log 'Inget att ta bort.'
        Set-CompletedMarker
        Write-Output 'Inget att ta bort'
        exit 0
    }
    $targets | ForEach-Object { Write-Log "   [ta bort] $($_.DisplayName)  ($($_.ProductId) $($_.Culture), $($_.Reason))" }

    # --- Öppna Office-program? Förvarna, vänta, stäng ---
    $running = @(Get-Process -Name $UserApps -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        $names = ($running.Name | Sort-Object -Unique) -join ', '
        Write-Log "Office-program är öppna ($names) - ber användaren stänga dem."

        # Meddelande till inloggade användare (msg.exe fungerar från SYSTEM)
        $text = "IT uppdaterar Office på din dator. Spara ditt arbete och stäng Word, Excel, Outlook m.fl. " +
                "Programmen stängs automatiskt om $WaitForAppsMinutes minuter."
        $msgTime = "/TIME:$($WaitForAppsMinutes * 60)"
        try { & "$env:SystemRoot\System32\msg.exe" '*' $msgTime $text } catch {}

        $deadline = (Get-Date).AddMinutes($WaitForAppsMinutes)
        while ((Get-Process -Name $UserApps -ErrorAction SilentlyContinue) -and (Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 15
        }

        $still = @(Get-Process -Name $UserApps -ErrorAction SilentlyContinue)
        if ($still.Count -gt 0) {
            Write-Log "Stänger $(($still.Name | Sort-Object -Unique) -join ', ')"
            $still | Stop-Process -Force -ErrorAction SilentlyContinue
            Start-Sleep -Seconds 5
        } else {
            Write-Log 'Användaren stängde programmen.'
        }
    }

    # Bakgrundsprogram stängs utan förvarning
    $bg = @(Get-Process -Name $BackgroundApps -ErrorAction SilentlyContinue)
    if ($bg.Count -gt 0) {
        Write-Log "Stänger bakgrundsprogram: $(($bg.Name | Sort-Object -Unique) -join ', ')"
        $bg | Stop-Process -Force -ErrorAction SilentlyContinue
    }

    # --- Avinstallera en post i taget ---
    $done = 0; $failed = 0
    foreach ($t in $targets) {
        if (((Get-Date) - $start).TotalMinutes -ge $MaxTotalMinutes) {
            Write-Log "Tidsbudget ($MaxTotalMinutes min) slut - resten tas vid nästa körning."
            break
        }

        if (-not (Test-Path $t.KeyPath)) {
            Write-Log "Redan borta: $($t.DisplayName)"
            $done++
            continue
        }

        Write-Log "Avinstallerar: $($t.DisplayName)"
        if ($t.UninstallString -match '^\s*"([^"]+)"\s*(.*)$') {
            $exe = $Matches[1]; $exeArgs = $Matches[2]
        } else {
            $exe     = ($t.UninstallString -split '\s+', 2)[0]
            $exeArgs = ($t.UninstallString -split '\s+', 2)[1]
        }
        $exeArgs = ([string]$exeArgs -replace 'DisplayLevel=\w+', '').Trim() + ' DisplayLevel=False'
        Write-Log "   RUN $exe $exeArgs"

        Start-Process -FilePath $exe -ArgumentList $exeArgs -Wait -WindowStyle Hidden

        # Vänta tills posten försvinner (C2R jobbar vidare i bakgrunden)
        $deadline = (Get-Date).AddMinutes($TimeoutMinutesPerItem)
        while ((Test-Path $t.KeyPath) -and (Get-Date) -lt $deadline) {
            Start-Sleep -Seconds 10
        }
        if (Test-Path $t.KeyPath) {
            Write-Log "   VARNING: posten finns kvar efter $TimeoutMinutesPerItem min: $($t.DisplayName)"
            $failed++
        } else {
            Write-Log "   Klar: $($t.DisplayName)"
            $done++
        }
    }

    $left = @(Get-OfficeTargets -ProductIds $ProductIds -KeepLanguages $KeepLanguages).Count
    Write-Log "Borttagna: $done, misslyckade: $failed, kvar: $left"
    Write-Log '===== Remediation slut ====='
    Write-Output "Borttagna: $done, misslyckade: $failed, kvar: $left"

    if ($left -gt 0) { exit 1 }   # Ingen markering -> försöker igen vid nästa körning
    Set-CompletedMarker
    exit 0
}
catch {
    Write-Log "FEL: $($_.Exception.Message)"
    Write-Output "FEL: $($_.Exception.Message)"
    exit 1
}
