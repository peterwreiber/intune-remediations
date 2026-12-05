<#PSScriptInfo

.VERSION 1.6

.GUID 3b42d8c8-cda5-4411-a623-90d812a8e29e

.AUTHOR Michael Niehaus

.COMPANYNAME

.COPYRIGHT

.TAGS

.LICENSEURI

.PROJECTURI

.ICONURI

.EXTERNALMODULEDEPENDENCIES 

.REQUIREDSCRIPTS

.EXTERNALSCRIPTDEPENDENCIES

.RELEASENOTES
Version 1.6: ESP HasProvisioningCompleted is only logged, no longer blocks (never set to 1 on hybrid-joined devices)
Version 1.5: Defer the rename (via the RenameComputer scheduled task) while the device is in OOBE/ESP/pre-provisioning,
             or has no interactive user, or was booted recently. Task now also retries every 30 minutes.
Version 1.4: Long serial numbers are truncated from the START (keeps the last N chars) so names stay unique
Version 1.3: Only rename if the current name's prefix matches
Version 1.2: Fixed PowerShell 5.1 bug (BiosSeralNumber)
Version 1.1: Updated for AAD scenarios too.
Version 1.0: Initial version.

.PRIVATEDATA

#>

<# 

.DESCRIPTION 
Rename the computer using the logic contained in this script.  This will work for AD or AAD-joined devices, or even workgroup machines.
Note that if the device is joined to AD, there must be connectivity to the domain and the computer must have the rights to rename itself.

#> 

[CmdletBinding()]
Param(
    [Parameter(Mandatory = $False)] [string] $Prefix = "",
    # Max length of the computer name (NetBIOS limit is 15)
    [Parameter(Mandatory = $False)] [ValidateRange(1,15)] [int] $MaxLength = 15,
    # Which part of a too-long serial number to keep: "End" (last chars, default) or "Start" (first chars)
    [Parameter(Mandatory = $False)] [ValidateSet("End","Start")] [string] $KeepFrom = "End",
    # Minimum uptime (minutes) before renaming, so apps/policies can finish after boot. 0 = disabled
    [Parameter(Mandatory = $False)] [ValidateRange(0,1440)] [int] $MinUptimeMinutes = 30
)

# If we are running as a 32-bit process on an x64 system, re-launch as a 64-bit process
if ("$env:PROCESSOR_ARCHITEW6432" -ne "ARM64")
{
    if (Test-Path "$($env:WINDIR)\SysNative\WindowsPowerShell\v1.0\powershell.exe")
    {
        & "$($env:WINDIR)\SysNative\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy bypass -File "$PSCommandPath" -Prefix $Prefix -MaxLength $MaxLength -KeepFrom $KeepFrom -MinUptimeMinutes $MinUptimeMinutes
        Exit $lastexitcode
    }
}

# Create a tag file just so Intune knows this was installed
if (-not (Test-Path "$($env:ProgramData)\Microsoft\RenameComputer"))
{
    Mkdir "$($env:ProgramData)\Microsoft\RenameComputer"
}
Set-Content -Path "$($env:ProgramData)\Microsoft\RenameComputer\RenameComputer.ps1.tag" -Value "Installed"

# Initialization
$dest = "$($env:ProgramData)\Microsoft\RenameComputer"
if (-not (Test-Path $dest))
{
    mkdir $dest
}
Start-Transcript "$dest\RenameComputer.log" -Append

# Returns a reason string if the device is still being provisioned (or otherwise not ready), else $null
function Get-ProvisioningBlockReason {
    # 1. OOBE/ESP process running (technician phase and user ESP)
    if (Get-Process -Name WWAHost -ErrorAction SilentlyContinue) {
        return "OOBE/ESP running (WWAHost)"
    }

    # 2. ESP device setup flag - logged for diagnostics only, NOT used as a block
    #    (HasProvisioningCompleted is not reliably set to 1 on hybrid-joined devices)
    $EspKey  = 'HKLM:\SOFTWARE\Microsoft\Windows\Autopilot\EnrollmentStatusTracking\Device\Setup'
    $EspDone = (Get-ItemProperty -Path $EspKey -ErrorAction SilentlyContinue).HasProvisioningCompleted
    Write-Host "Info: HasProvisioningCompleted = [$EspDone]"

    # 3. No real interactive user (no explorer.exe, or only defaultuser0)
    $Owners = @()
    foreach ($Proc in Get-CimInstance -ClassName Win32_Process -Filter "Name='explorer.exe'" -ErrorAction SilentlyContinue) {
        try {
            $Owners += (Invoke-CimMethod -InputObject $Proc -MethodName GetOwner -ErrorAction Stop).User
        } catch { }
    }
    $RealUsers = $Owners | Where-Object { $_ -and $_ -notlike 'defaultuser*' }
    if (-not $RealUsers) {
        return "No interactive user logged on"
    }

    # 4. Recently booted
    if ($MinUptimeMinutes -gt 0) {
        $LastBoot = (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
        $Uptime   = (Get-Date) - $LastBoot
        if ($Uptime.TotalMinutes -lt $MinUptimeMinutes) {
            return "Uptime $([int]$Uptime.TotalMinutes) min < $MinUptimeMinutes min"
        }
    }

    return $null
}

# Bail out if the prefix doesn't match (if specified)
Write-Host $Prefix
$details = Get-ComputerInfo
if (($Prefix -ne "") -and (-not $details.CsName.StartsWith($Prefix))) {
    Write-Host "Device name doesn't match specified prefix, bailing out. Prefix=$Prefix ComputerName=$($details.CsName)"
    Stop-Transcript
    Exit 0
}

# See if we are AD or AAD joined
$isAD = $false
$isAAD = $false
$tenantID = $null
if ($details.CsPartOfDomain) {
    Write-Host "Device is joined to AD domain: $($details.CsDomain)"
    $isAD = $true
    $goodToGo = $false
} else {
    $goodToGo = $true
    if (Test-Path "HKLM:/SYSTEM/CurrentControlSet/Control/CloudDomainJoin/JoinInfo") {
        $subKey = Get-Item "HKLM:/SYSTEM/CurrentControlSet/Control/CloudDomainJoin/JoinInfo"
        $guids = $subKey.GetSubKeyNames()
        foreach($guid in $guids) {
            $guidSubKey = $subKey.OpenSubKey($guid);
            $tenantId = $guidSubKey.GetValue("TenantId");
        }
    }
    if ($null -ne $tenantID) {
        Write-Host "Device is joined to AAD tenant: $tenantID"
        $isAAD = $true
    } else {
        Write-Host "Not part of a AAD or AD, in a workgroup."
    }
}

# Make sure we have connectivity
$goodToGo = $true
if ($isAD) {
    $dcInfo = [ADSI]"LDAP://RootDSE"
    if ($null -eq $dcInfo.dnsHostName)
    {
        Write-Host "No connectivity to the domain, unable to rename at this point."
        $goodToGo = $false
    }
}

# Don't rename while the device is being provisioned - defer to the scheduled task instead
if ($goodToGo) {
    $blockReason = Get-ProvisioningBlockReason
    if ($blockReason) {
        Write-Host "Deferring rename: $blockReason"
        $goodToGo = $false
    }
}

# Good to go, we can rename the computer
if ($goodToGo)
{
    # Remove the scheduled task (if it exists)
    Disable-ScheduledTask -TaskName "RenameComputer" -ErrorAction Ignore
    Unregister-ScheduledTask -TaskName "RenameComputer" -Confirm:$false -ErrorAction Ignore
    Write-Host "Scheduled task unregistered."

    # Get serial number directly from BIOS
    $serialNumber = [string](Get-CimInstance -ClassName Win32_BIOS).SerialNumber

    # Abort if we couldn't retrieve a serial number
    if ([string]::IsNullOrWhiteSpace($serialNumber)) {
        Write-Host "ERROR: Unable to retrieve BIOS serial number. Computer will not be renamed."
        Stop-Transcript
        Exit 1
    }

    # Remove leading/trailing whitespace, and any characters not allowed in a computer name
    $serialNumber = ($serialNumber.Trim() -replace '[^A-Za-z0-9-]', '')
    Write-Host "BIOS serial number (cleaned): [$serialNumber] Length: $($serialNumber.Length)"

    # Windows computer names are limited to 15 characters.
    # Many serial numbers share the same beginning and differ only at the end,
    # so by default we keep the LAST $MaxLength characters.
    if ($serialNumber.Length -gt $MaxLength) {
        if ($KeepFrom -eq "End") {
            $newName = $serialNumber.Substring($serialNumber.Length - $MaxLength)
            Write-Host "Serial number longer than $MaxLength chars, keeping the last $MaxLength characters."
        } else {
            $newName = $serialNumber.Substring(0, $MaxLength)
            Write-Host "Serial number longer than $MaxLength chars, keeping the first $MaxLength characters."
        }
    } else {
        $newName = $serialNumber
    }

    # A computer name can't start or end with a hyphen
    $newName = $newName.Trim('-')

    Write-Host "Calculated computer name: [$newName]"

    # Is the computer name already set?  If so, bail out
    if ($newName -ieq $details.CsName) {
        Write-Host "No need to rename computer, name is already set to $newName"
        Stop-Transcript
        Exit 0
    }

    # Set the computer name
    Write-Host "Renaming computer to $($newName)"
    Rename-Computer -NewName $newName -Force

    # Make sure we reboot if still in ESP/OOBE by reporting a 1641 return code (hard reboot)
    if ($details.CsUserName -match "defaultUser")
    {
        Write-Host "Exiting during ESP/OOBE with return code 1641"
        Stop-Transcript
        Exit 1641
    }
    else {
        Write-Host "Initiating a restart in 10 minutes"
        & shutdown.exe /g /t 600 /f /c "Restarting the computer due to a computer name change.  Save your work."
        Stop-Transcript
        Exit 0
    }
}
else
{
    # Check to see if already scheduled
    $existingTask = Get-ScheduledTask -TaskName "RenameComputer" -ErrorAction SilentlyContinue
    if ($existingTask -ne $null)
    {
        Write-Host "Scheduled task already exists."
        Stop-Transcript
        Exit 0
    }

    # Copy myself to a safe place (always refresh, so the task runs the current version)
    if ($PSCommandPath -ne "$dest\RenameComputer.ps1")
    {
        Copy-Item $PSCommandPath "$dest\RenameComputer.ps1" -Force
    }

    # Create the scheduled task action
    $action = New-ScheduledTaskAction -Execute "Powershell.exe" -Argument "-NoProfile -ExecutionPolicy bypass -WindowStyle Hidden -File $dest\RenameComputer.ps1 -MaxLength $MaxLength -KeepFrom $KeepFrom -MinUptimeMinutes $MinUptimeMinutes"

    # Create the scheduled task triggers
    $timespan = New-Timespan -minutes 5
    $triggers = @()
    $triggers += New-ScheduledTaskTrigger -Daily -At 9am
    $triggers += New-ScheduledTaskTrigger -AtLogOn -RandomDelay $timespan
    $triggers += New-ScheduledTaskTrigger -AtStartup -RandomDelay $timespan
    # Retry every 30 minutes, so the rename happens soon after user ESP finishes
    $triggers += New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(30) -RepetitionInterval (New-TimeSpan -Minutes 30)
    
    # Register the scheduled task
    Register-ScheduledTask -User SYSTEM -Action $action -Trigger $triggers -TaskName "RenameComputer" -Description "RenameComputer" -Force
    Write-Host "Scheduled task created."
}

Stop-Transcript
