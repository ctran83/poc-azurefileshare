<#
.SYNOPSIS
  Adds the users in one or more identity files (e.g. ../azsharestructure/share01-identity.json) as members of an
  Entra ID group (-Group).

.DESCRIPTION
  - Reads the 'users' list (mailNickname + upnSuffix). Files without 'users' are skipped.
  - Looks the group up by displayName (or object ID) and reads its current direct members once.
  - Users that are already members are skipped; users that do not exist are reported and skipped.
  - Uses Microsoft Graph through the Azure CLI login (az rest), so no Connect-MgGraph sign-in is needed.
  - Membership only: no folder or share permissions are changed. Typical use: a group that has an SMB share role on the
    storage account (accountRoleAssignments in azfileshare.bicep) or one that is excluded from MFA Conditional Access.

  Requirements:
    - az login as an owner of the group, or Groups Administrator / User Administrator.
    - The group must be a cloud-only security group (synced or dynamic groups can't be changed here).

.EXAMPLE
  ./Add-EntraGroupMembers.ps1 -ConfigPath ../azsharestructure/share01-identity.json -Group 'grp-afs-all-users' -WhatIf

.EXAMPLE
  ./Add-EntraGroupMembers.ps1 -ConfigPath ../azsharestructure/share01-identity.json, ../azsharestructure/share02-identity.json -Group 'grp-afs-all-users'

.EXAMPLE
  # Only some users
  ./Add-EntraGroupMembers.ps1 -ConfigPath ../azsharestructure/share01-identity.json -User share01.dept1.site1.room01 -Group 'grp-afs-all-users'
#>
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)] [string[]] $ConfigPath,
  # Group displayName or object ID.
  [Parameter(Mandatory)] [string] $Group,
  # Only add these users (mailNickname). Default: all users in the file(s).
  [string[]] $User
)
$ErrorActionPreference = 'Stop'
# pwsh -File passes a comma list as one string.
$ConfigPath = @($ConfigPath -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($User) { $User = @($User -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }) }

function Invoke-Graph([string] $Method, [string] $Url, [object] $Body) {
  $azArgs = @('rest', '--method', $Method, '--url', $Url, '-o', 'json')
  $tmp = $null
  if ($Body) {
    $tmp = [System.IO.Path]::GetTempFileName()
    ($Body | ConvertTo-Json -Depth 5 -Compress) | Set-Content -LiteralPath $tmp -NoNewline
    $azArgs += @('--headers', 'Content-Type=application/json', '--body', "@$tmp")
  }
  try {
    $out = & az @azArgs 2>&1
    if ($LASTEXITCODE -ne 0) { throw ($out | Out-String).Trim() }
    if ($out) { ($out | Out-String) | ConvertFrom-Json } else { $null }
  } finally {
    if ($tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
  }
}

$null = az account show -o none 2>$null
if ($LASTEXITCODE -ne 0) { throw 'Not signed in to the Azure CLI. Run: az login --use-device-code' }

# Group
if ($Group -match '^[0-9a-fA-F-]{36}$') {
  $g = Invoke-Graph GET "https://graph.microsoft.com/v1.0/groups/$Group`?`$select=id,displayName,onPremisesSyncEnabled,groupTypes"
} else {
  $filter = [uri]::EscapeDataString("displayName eq '$($Group -replace "'", "''")'")
  $found = @((Invoke-Graph GET "https://graph.microsoft.com/v1.0/groups?`$filter=$filter&`$select=id,displayName,onPremisesSyncEnabled,groupTypes").value)
  if ($found.Count -ne 1) { throw "Expected exactly one group named '$Group', found $($found.Count)." }
  $g = $found[0]
}
if ($g.onPremisesSyncEnabled) { throw "Group '$($g.displayName)' is synced from AD; add members in AD instead." }
if ($g.groupTypes -contains 'DynamicMembership') { throw "Group '$($g.displayName)' has dynamic membership; members can't be added." }

# Current direct members (paged)
$members = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$url = "https://graph.microsoft.com/v1.0/groups/$($g.id)/members?`$select=id&`$top=999"
while ($url) {
  $page = Invoke-Graph GET $url
  foreach ($m in $page.value) { [void]$members.Add($m.id) }
  $url = $page.'@odata.nextLink'
}
Write-Host "Group: $($g.displayName) ($($g.id)), $($members.Count) member(s) now."

$total = @{ Added = 0; Already = 0; Skipped = 0; Failed = 0 }
foreach ($path in $ConfigPath) {
  $cfg = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
  if (-not $cfg.users) { Write-Host "== $path : no 'users', skipped."; continue }
  $users = @($cfg.users | Where-Object { -not $User -or $User -contains $_.mailNickname })
  Write-Host "== $path : $($users.Count) user(s)"

  foreach ($u in $users) {
    $upn = "$($u.mailNickname)@$($cfg.upnSuffix)"
    try {
      $found = Invoke-Graph GET "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($upn))?`$select=id"
    } catch {
      Write-Warning "Not found: $upn"; $total.Skipped++; continue
    }
    if ($members.Contains($found.id)) { Write-Verbose "Already member: $upn"; $total.Already++; continue }
    if (-not $PSCmdlet.ShouldProcess($upn, "Add to group $($g.displayName)")) { continue }
    try {
      $null = Invoke-Graph POST "https://graph.microsoft.com/v1.0/groups/$($g.id)/members/`$ref" @{
        '@odata.id' = "https://graph.microsoft.com/v1.0/directoryObjects/$($found.id)"
      }
      [void]$members.Add($found.id)
      Write-Host "Added:   $upn"
      $total.Added++
    } catch {
      Write-Warning "Failed:  $upn - $($_.Exception.Message)"
      $total.Failed++
    }
  }
}
Write-Host "`nDone. Added: $($total.Added), already member: $($total.Already), not found: $($total.Skipped), failed: $($total.Failed)$(if ($WhatIfPreference) { ' (WhatIf, nothing changed)' }). Group now has $($members.Count) member(s)."
if ($total.Failed) { exit 1 }
