# Detection: C:\Temp exists and Authenticated Users (S-1-5-11) has an explicit
# Modify ACE that applies to this folder, subfolders and files.
# Exit 0 = compliant, Exit 1 = run remediation.

$Path = 'C:\Temp'
$Sid  = 'S-1-5-11'   # Authenticated Users - language independent

try {
    if (-not (Test-Path -Path $Path -PathType Container)) {
        Write-Output "Missing: $Path does not exist"
        exit 1
    }

    $acl   = (Get-Item -Path $Path -Force).GetAccessControl('Access')
    $rules = $acl.GetAccessRules($true, $false, [System.Security.Principal.SecurityIdentifier])

    $modify   = [System.Security.AccessControl.FileSystemRights]::Modify
    $inherit  = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'

    $match = $rules | Where-Object {
        $_.IdentityReference.Value -eq $Sid -and
        $_.AccessControlType -eq 'Allow' -and
        (($_.FileSystemRights -band $modify) -eq $modify) -and
        (($_.InheritanceFlags -band $inherit) -eq $inherit) -and
        $_.PropagationFlags -eq 'None'
    }

    if ($match) {
        Write-Output "Compliant: $Path exists with Modify for Authenticated Users"
        exit 0
    }

    Write-Output "Not compliant: Modify for Authenticated Users missing on $Path"
    exit 1
}
catch {
    Write-Output "Detection error: $($_.Exception.Message)"
    exit 1
}
