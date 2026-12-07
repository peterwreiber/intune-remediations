# Remediation: create C:\Temp and grant Authenticated Users (S-1-5-11) Modify
# on this folder, subfolders and files. Existing permissions are kept.

$Path = 'C:\Temp'
$Sid  = New-Object System.Security.Principal.SecurityIdentifier('S-1-5-11')   # Authenticated Users

try {
    if (-not (Test-Path -Path $Path -PathType Container)) {
        New-Item -Path $Path -ItemType Directory -Force | Out-Null
        Write-Output "Created $Path"
    }

    $folder = Get-Item -Path $Path -Force
    # Read/write only the access part (DACL) to avoid owner-related errors with Set-Acl
    $acl = $folder.GetAccessControl('Access')

    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
        $Sid,
        [System.Security.AccessControl.FileSystemRights]::Modify,
        [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit',
        [System.Security.AccessControl.PropagationFlags]::None,
        [System.Security.AccessControl.AccessControlType]::Allow
    )

    # AddAccessRule merges with any existing ACE for the same SID
    $acl.AddAccessRule($rule)
    $folder.SetAccessControl($acl)

    Write-Output "Granted Modify for Authenticated Users on $Path"
    exit 0
}
catch {
    Write-Output "Remediation error: $($_.Exception.Message)"
    exit 1
}
