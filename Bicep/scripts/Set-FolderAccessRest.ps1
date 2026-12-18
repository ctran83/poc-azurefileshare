<#
.SYNOPSIS
  Applies the 'access' entries from a share JSON (e.g. ../azsharestructure/share01.json) to existing folders over the
  Azure Files REST API with Entra auth, and turns on inheritance below the top-level folders.

.DESCRIPTION
  Runs on macOS, Linux or Windows: no SMB, no domain controller, no account key (shared key is disabled on the account).
  Identities are resolved through Microsoft Graph (az rest): groups by displayName, users by mailNickname or UPN.
  Synced identities use their on-prem AD SID; cloud-only identities use their Entra SID (S-1-12-1-..., from the object ID).
  A 'sid' in the JSON skips the lookup.

  For every folder in the share:
    - Top-level folders keep their current ACL; missing JSON entries are added as explicit ACEs.
    - Folders below them get inheritance turned on: only the folder's JSON entries as explicit ACEs (other explicit
      ACEs, such as the Azure default ACL of folders created over REST, are removed) plus the ACEs inherited from the
      parent, recomputed from the parent's new ACL.
  The share root is only changed with -IncludeRoot: its 'root.access' entries are added (e.g. List for the share's
  groups); nothing is removed there (Authenticated Users / BUILTIN\Users stay, users need them to open the share).
  Changes over REST do not flow down, so the root never affects the folders below.
  Files are not changed (use Repair-AclInheritance.ps1 for files uploaded over REST).
  A folder is only written when its ACL actually changes, so the script can be rerun.

  Access levels:
    Read      = Read & execute, this folder, subfolders and files
    ReadWrite = Modify,         this folder, subfolders and files
    List      = Read & execute, this folder only

  With -AssignShareRole, every identity in the JSON also gets a share-level role ("Storage File Data SMB Share
  Contributor" by default) on the share, which is needed while defaultSharePermission = 'None'.

  Protected folders: with "protectFolders": { "exempt": [ "<identity>" ] } on the share, every folder from the JSON gets
  an explicit Deny DELETE (this folder only) for each identity with ReadWrite on it (directly or from a JSON ancestor),
  except the exempt identities. Users can then create, change and delete files and folders they or others add, but
  cannot delete or rename the folders from the JSON. Folders not in the JSON are not protected.

  Shared folders: ../azsharestructure/sharedaccess.json (or -SharedAccessPath) is merged into the share JSON before
  anything is applied, only when -StorageAccountName is in its 'storageAccounts' list. For every shared folder of this
  share the 'sharedWith' group gets its 'access' (e.g. ReadWrite) on the folder, inherited by everything in it, and List
  on the location, the unit (top-level) folder and (with -IncludeRoot) the share root. Its principals are used like the
  identity file. Entries a group already has on a folder are left as they are.

  Requirements:
    - Azure CLI signed in (az login) as a user with "Storage File Data Privileged Contributor" on the storage account
      (and Owner / User Access Administrator for -AssignShareRole).
    - Reach to <account>.file.core.windows.net over HTTPS (public access on, or through the private endpoint).

.EXAMPLE
  # Preview: shows what would change, writes nothing
  ./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/share01.json -StorageAccountName stafsprodnoe001 -WhatIf

.EXAMPLE
  ./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/share01.json -StorageAccountName stafsprodnoe001

.EXAMPLE
  # Clean the Azure default ACL on top-level folders (no BUILTIN\Users, no duplicate entries) and re-propagate
  ./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/share01.json -StorageAccountName stafsprodnoe001 -NormalizeTopLevel

.EXAMPLE
  # Standard run after adding a group or a top-level folder: root, top-level folders and everything below
  # (shared folders from sharedaccess.json are included when the account is in its 'storageAccounts' list)
  ./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/share01.json -StorageAccountName stafsprodnoe001 -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU -WhatIf


.EXAMPLE
  # Also give every identity in the JSON SMB Share Contributor on the share
  ./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/share01.json -StorageAccountName stafsprodnoe001 -AssignShareRole
#>
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)] [string] $ConfigPath,
  [Parameter(Mandatory)] [string] $StorageAccountName,
  # Only used with -AssignShareRole.
  [string] $ResourceGroupName = 'rg-azfileshare-prod-noe-001',
  # Only used with -AssignShareRole. Default: the current az account.
  [string] $SubscriptionId,
  [switch] $AssignShareRole,
  [ValidateSet('Reader', 'Contributor', 'ElevatedContributor')] [string] $ShareRole = 'Contributor',
  # Cleans the Azure default ACL on top-level folders: removes BUILTIN\Users and the SYSTEM "this folder only" duplicate,
  # and converts generic rights (GA, GR, GX...) to specific ones so children show one entry per principal.
  [switch] $NormalizeTopLevel,
  # Principals removed from top-level folders (and so from everything that inherits below them).
  # SDDL alias or SID, e.g. AU / S-1-5-11 (Authenticated Users), BU / S-1-5-32-545 (BUILTIN\Users).
  [string[]] $RemovePrincipal = @(),
  # Also apply the share root: add the root.access entries from the JSON (e.g. List for the share's groups).
  # Nothing is removed at the root; -RemovePrincipal / -NormalizeTopLevel only apply to the folders.
  [switch] $IncludeRoot,
  # With -IncludeRoot: principals removed from the share root (name, SDDL alias or SID). Use only for principals that
  # should not be on the root at all; never AU / BU, which users need to open the share.
  [string[]] $RemoveFromRoot = @(),
  # Previous ACLs of every folder the script reads are saved here before anything is written.
  [string] $BackupPath,
  # Identity file with resolved principals (name, type, objectId, sid, shareRole). Default: <ConfigPath>-identity.json
  # next to the share file (share01.json -> share01-identity.json). Names not in it are looked up in Microsoft Graph.
  [string] $IdentityPath,
  # Folders shared with another unit. Default: sharedaccess.json next to the share file; skipped if it does not exist.
  [string] $SharedAccessPath
)

$ErrorActionPreference = 'Stop'
$ApiVersion = '2024-11-04'

$config = Get-Content -Raw -LiteralPath $ConfigPath | ConvertFrom-Json
$share = @($config.shares)[0]
if (-not $share) { throw "No share in $ConfigPath." }
$shareName = $share.name
# Optional "protectFolders": { "exempt": [ <identity>, ... ] } on the share: folders from the JSON cannot be deleted or renamed.
$protectFolders = [bool]$share.PSObject.Properties['protectFolders']
$protectExempt = @($share.protectFolders.exempt | Where-Object { $_ })
$base = "https://$StorageAccountName.file.core.windows.net/$shareName"
if (-not $BackupPath) { $BackupPath = Join-Path (Get-Location) "acl-backup-$shareName-$(Get-Date -Format yyyyMMdd-HHmmss).json" }

if (-not $IdentityPath) { $IdentityPath = $ConfigPath -replace '\.json$', '-identity.json' }
$identities = @{}
if (Test-Path -LiteralPath $IdentityPath) {
  foreach ($p in @((Get-Content -Raw -LiteralPath $IdentityPath | ConvertFrom-Json).principals | Where-Object { $_ })) { $identities[[string]$p.name] = $p }
  Write-Host "Identity file: $IdentityPath ($($identities.Count) principals)."
}

#region Shared folders (sharedaccess.json)
function Add-Access([object] $Folder, [string] $Identity, [string] $Access) {
  $current = @($Folder.access | Where-Object { $_ })
  if ($current | Where-Object { $_.identity -eq $Identity }) { return 0 }
  $entry = [pscustomobject]@{ identity = $Identity; access = $Access }
  if ($Folder.PSObject.Properties['access']) { $Folder.access = @($current) + $entry } else { $Folder | Add-Member -NotePropertyName access -NotePropertyValue @($entry) }
  return 1
}

if (-not $SharedAccessPath) { $SharedAccessPath = Join-Path (Split-Path -Parent $ConfigPath) 'sharedaccess.json' }
$shared = if (Test-Path -LiteralPath $SharedAccessPath) { Get-Content -Raw -LiteralPath $SharedAccessPath | ConvertFrom-Json }
if ($shared -and @($shared.storageAccounts) -notcontains $StorageAccountName) {
  Write-Host "Shared access: $SharedAccessPath not applied ($StorageAccountName is not in storageAccounts)."
  $shared = $null
}
if ($shared) {
  foreach ($p in @($shared.principals | Where-Object { $_ })) {
    if (-not $identities.ContainsKey([string]$p.name)) { $identities[[string]$p.name] = $p }
  }
  $sharedFolders = 0; $sharedAdded = 0
  foreach ($u in @(@($shared.shares | Where-Object { $_.name -eq $shareName }).units | Where-Object { $_ })) {
    $unit = @($share.folders | Where-Object { $_.name -eq $u.unit })[0]
    if (-not $unit) { throw "${SharedAccessPath}: folder '$($u.unit)' is not in $ConfigPath." }
    foreach ($l in @($u.locations | Where-Object { $_ })) {
      $loc = @($unit.folders | Where-Object { $_.name -eq $l.location })[0]
      if (-not $loc) { throw "${SharedAccessPath}: folder '$($u.unit)/$($l.location)' is not in $ConfigPath." }
      # List on the way down (root, unit, location) so the shared-with group can browse to its folders.
      if ($IncludeRoot) { $sharedAdded += Add-Access $share.root $l.identity 'List' }
      $sharedAdded += Add-Access $unit $l.identity 'List'
      $sharedAdded += Add-Access $loc $l.identity 'List'
      foreach ($f in @($l.folders | Where-Object { $_ })) {
        $target = @($loc.folders | Where-Object { $_.name -eq $f.folder })[0]
        if (-not $target) { throw "${SharedAccessPath}: folder '$($u.unit)/$($l.location)/$($f.folder)' is not in $ConfigPath." }
        $sharedAdded += Add-Access $target $l.identity $l.access
        $sharedFolders++
      }
    }
  }
  Write-Host "Shared access: $SharedAccessPath ($sharedFolders folders in $shareName, $sharedAdded entries added)."
}
#endregion

$accessMap = @{
  Read      = @{ Mask = '0x1200a9'; Flags = 'OICI' }
  ReadWrite = @{ Mask = '0x1301bf'; Flags = 'OICI' }
  List      = @{ Mask = '0x1200a9'; Flags = '' }
}

# Generic rights as Windows maps them for files, used when an inheritable generic ACE becomes effective on a child.
$genericMap = @{ GA = 0x1F01FF; GR = 0x120089; GW = 0x120116; GX = 0x1200A0 }

# SDDL aliases for well-known SIDs, as Azure Files returns them.
$sidAliases = @{ 'S-1-5-11' = 'AU'; 'S-1-5-32-545' = 'BU'; 'S-1-1-0' = 'WD'; 'S-1-5-18' = 'SY'; 'S-1-5-32-544' = 'BA'; 'S-1-3-0' = 'CO' }
$removeSids = @($RemovePrincipal | ForEach-Object { if ($sidAliases.ContainsKey($_)) { $sidAliases[$_] } else { $_ } })

#region Identity resolution
$sidCache = @{}

# Entra SID of a cloud-only principal: S-1-12-1 followed by the object ID as four little-endian uint32 values.
function ConvertTo-EntraSid([string] $ObjectId) {
  $b = ([guid]$ObjectId).ToByteArray()
  'S-1-12-1-' + ((0, 4, 8, 12 | ForEach-Object { [BitConverter]::ToUInt32($b, $_) }) -join '-')
}

function Get-GraphPrincipal([string] $Kind, [string] $Filter) {
  $url = "https://graph.microsoft.com/v1.0/$Kind`?`$filter=$([uri]::EscapeDataString($Filter))&`$select=id,onPremisesSecurityIdentifier"
  $r = az rest --method get --url $url -o json | ConvertFrom-Json
  @($r.value)[0]
}

function Resolve-Principal {
  param([object] $Entry)
  $name = [string]$Entry.identity
  if ($sidCache.ContainsKey($name)) { return $sidCache[$name] }
  $result = $null
  if ($Entry.sid) {
    $result = [pscustomobject]@{ Sid = $Entry.sid; ObjectId = $null; Type = $null; ShareRole = $null }
  } elseif ($identities.ContainsKey($name)) {
    $i = $identities[$name]
    $result = [pscustomobject]@{ Sid = $i.sid; ObjectId = $i.objectId; Type = $i.type; ShareRole = $i.shareRole }
  } else {
    $short = ($name -split '\\')[-1]
    $type = 'Group'
    $p = Get-GraphPrincipal 'groups' "displayName eq '$short'"
    if (-not $p) { $type = 'User'; $p = Get-GraphPrincipal 'users' "mailNickname eq '$short'" }
    if (-not $p -and $short -like '*@*') { $p = Get-GraphPrincipal 'users' "userPrincipalName eq '$short'" }
    if (-not $p) { throw "Cannot resolve '$name'. It must be a group (displayName) or user (mailNickname or UPN) in Entra ID, or have a 'sid' in the JSON." }
    $sid = $p.onPremisesSecurityIdentifier
    if (-not $sid) {
      # Cloud-only identity: needs Entra Kerberos cloud-only support on the storage account/clients to be usable over SMB.
      $sid = ConvertTo-EntraSid $p.id
      Write-Warning "'$name' is cloud-only (not synced from AD); using its Entra SID $sid."
    }
    $result = [pscustomobject]@{ Sid = $sid; ObjectId = $p.id; Type = $type; ShareRole = $null }
  }
  $sidCache[$name] = $result
  return $result
}
#endregion

#region REST helpers
$token = az account get-access-token --resource https://storage.azure.com --query accessToken -o tsv
if (-not $token) { throw 'No storage token. Run az login first.' }

function Get-Headers([hashtable] $Extra = @{}) {
  $h = @{
    'Authorization'            = "Bearer $token"
    'x-ms-version'             = $ApiVersion
    'x-ms-file-request-intent' = 'backup'
  }
  foreach ($k in $Extra.Keys) { $h[$k] = $Extra[$k] }
  $h
}

function Get-Url([string] $Path, [string] $Query) {
  $encoded = (($Path -split '/') | Where-Object { $_ } | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
  if ($encoded) { "$base/$encoded`?$Query" } else { "$base`?$Query" }
}

# The share root directory is addressed as "<share>/" (trailing slash); "<share>?restype=directory" is the share itself.
function Get-DirUrl([string] $Path, [string] $Query) {
  if ($Path) { Get-Url $Path $Query } else { "$base/?$Query" }
}

# ACL Azure Files applies to a share root that never had one set (no permission key).
$defaultRootSddl = 'O:SYG:SYD:(A;OICI;FA;;;BA)(A;OICI;FA;;;SY)(A;;0x1200a9;;;BU)(A;OICIIO;GXGR;;;BU)(A;OICI;0x1301bf;;;AU)(A;;FA;;;SY)(A;OICIIO;GA;;;CO)'

function Get-FolderSddl([string] $Path) {
  $head = Invoke-WebRequest -Method Head -Uri (Get-DirUrl $Path 'restype=directory') -Headers (Get-Headers)
  $key = @($head.Headers['x-ms-file-permission-key'])[0]
  if (-not $key) { return $defaultRootSddl }
  $perm = Invoke-RestMethod -Method Get -Uri "$base`?restype=share&comp=filepermission" `
    -Headers (Get-Headers @{ 'x-ms-file-permission-key' = $key; 'x-ms-file-permission-format' = 'sddl' })
  $perm.permission
}

function Set-FolderSddl([string] $Path, [string] $Sddl) {
  $null = Invoke-WebRequest -Method Put -Uri (Get-DirUrl $Path 'restype=directory&comp=properties') -Headers (Get-Headers @{
      'x-ms-file-permission'        = $Sddl
      'x-ms-file-permission-format' = 'sddl'
      'x-ms-file-attributes'        = 'preserve'
      'x-ms-file-creation-time'     = 'preserve'
      'x-ms-file-last-write-time'   = 'preserve'
    })
}

function Get-SubFolders([string] $Path) {
  $marker = ''
  do {
    $q = 'restype=directory&comp=list' + $(if ($marker) { "&marker=$([uri]::EscapeDataString($marker))" })
    $raw = (Invoke-WebRequest -Method Get -Uri (Get-Url $Path $q) -Headers (Get-Headers)).Content
    if ($raw -is [byte[]]) { $raw = [Text.Encoding]::UTF8.GetString($raw) }
    $xml = [xml]($raw.TrimStart([char]0xFEFF))
    foreach ($d in @($xml.EnumerationResults.Entries.Directory)) { if ($d) { $d.Name } }
    $marker = $xml.EnumerationResults.NextMarker
  } while ($marker)
}
#endregion

#region SDDL helpers
function Split-Sddl([string] $Sddl) {
  if ($Sddl -notmatch '^O:(?<o>.+?)G:(?<g>.+?)D:(?<f>[A-Z]*)(?<aces>(\([^)]*\))*)') { throw "Unexpected SDDL: $Sddl" }
  $aces = [regex]::Matches($Matches.aces, '\(([^)]*)\)') | ForEach-Object {
    $p = $_.Groups[1].Value -split ';'
    [pscustomobject]@{ Type = $p[0]; Flags = $p[1]; Rights = $p[2]; Obj = $p[3]; InhObj = $p[4]; Sid = $p[5]; Text = $_.Value }
  }
  [pscustomobject]@{ Owner = $Matches.o; Group = $Matches.g; DaclFlags = $Matches.f; Aces = @($aces) }
}

function Get-FlagList([string] $Flags) { @([regex]::Matches($Flags, '..') | ForEach-Object { $_.Value }) }

function Convert-Generic([string] $Rights) {
  if (-not $Rights.StartsWith('G')) { return $null }
  $parts = Get-FlagList $Rights
  if (@($parts | Where-Object { -not $genericMap.ContainsKey($_) }).Count) { return $null }
  $v = 0; foreach ($p in $parts) { $v = $v -bor $genericMap[$p] }
  if ($v -eq 0x1F01FF) { 'FA' } else { '0x{0:x}' -f $v }
}

# ACEs a child folder inherits from its parent, the way Windows computes them.
function Get-InheritedAces([object] $Parent, [string] $ChildOwner) {
  foreach ($a in $Parent.Aces) {
    $f = @(Get-FlagList $a.Flags | Where-Object { $_ -ne 'ID' })
    $oi = $f -contains 'OI'; $ci = $f -contains 'CI'; $np = $f -contains 'NP'
    $tail = "$($a.Obj);$($a.InhObj)"
    $mapped = Convert-Generic $a.Rights
    if ($ci -and -not $np) {
      $inh = "$(if ($oi) { 'OI' })CI"
      if ($a.Sid -eq 'CO') {
        "($($a.Type);${inh}IOID;$($a.Rights);$tail;CO)"
        "($($a.Type);ID;$(if ($mapped) { $mapped } else { $a.Rights });$tail;$ChildOwner)"
      } elseif ($mapped) {
        "($($a.Type);${inh}IOID;$($a.Rights);$tail;$($a.Sid))"
        "($($a.Type);ID;$mapped;$tail;$($a.Sid))"
      } else {
        "($($a.Type);${inh}ID;$($a.Rights);$tail;$($a.Sid))"
      }
    } elseif ($ci -and $np) {
      $sid = if ($a.Sid -eq 'CO') { $ChildOwner } else { $a.Sid }
      "($($a.Type);ID;$(if ($mapped) { $mapped } else { $a.Rights });$tail;$sid)"
    } elseif ($oi -and -not $np) {
      "($($a.Type);OIIOID;$($a.Rights);$tail;$($a.Sid))"
    }
  }
}

function Get-JsonAces([object] $Folder) {
  foreach ($e in @($Folder.access | Where-Object { $_ })) {
    if (-not $accessMap.ContainsKey([string]$e.access)) { throw "Folder '$($Folder.name)': access '$($e.access)' must be Read, ReadWrite or List." }
    $m = $accessMap[[string]$e.access]
    $p = Resolve-Principal $e
    "(A;$($m.Flags);$($m.Mask);;;$($p.Sid))"
  }
}
# Deny DELETE (this folder only) on a folder from the JSON for every identity that has ReadWrite (Modify) on it, directly
# or inherited from a JSON ancestor, except the exempt identities. Modify still lets them create, change and delete
# files and folders that are not in the JSON. Deny ACEs go first so they win over the inherited Modify.
function Get-DenyAces([string[]] $RwNames) {
  foreach ($n in @($RwNames | Where-Object { $protectExempt -notcontains $_ } | Select-Object -Unique)) {
    "(D;;SD;;;$((Resolve-Principal ([pscustomobject]@{ identity = $n })).Sid))"
  }
}
#endregion

#region Walk
$backup = [ordered]@{}
$stats = @{ Changed = 0; Unchanged = 0 }

# Explicit ACEs of the share root or a top-level folder after -RemovePrincipal and -NormalizeTopLevel.
function Get-CleanExplicit([object[]] $Aces) {
  $count = 0
  if ($removeSids) {
    $before = $Aces.Count
    $Aces = @($Aces | Where-Object { $removeSids -notcontains $_.Sid })
    $count += $before - $Aces.Count
  }
  if ($NormalizeTopLevel) {
    $before = $Aces.Count
    $systemFull = $Aces | Where-Object { $_.Sid -eq 'SY' -and $_.Rights -eq 'FA' -and $_.Flags -eq 'OICI' }
    $Aces = @($Aces | Where-Object {
        $_.Sid -ne 'BU' -and -not ($systemFull -and $_.Sid -eq 'SY' -and $_.Rights -eq 'FA' -and $_.Flags -eq '')
      })
    $Aces = @($Aces | ForEach-Object {
        $m = Convert-Generic $_.Rights
        if ($m) { $_ | Select-Object *, @{ n = 'NewText'; e = { "($($_.Type);$($_.Flags);$m;$($_.Obj);$($_.InhObj);$($_.Sid))" } } } else { $_ }
      })
    $count += ($before - $Aces.Count) + @($Aces | Where-Object { $_.PSObject.Properties['NewText'] }).Count
  }
  [pscustomobject]@{
    Explicit = @($Aces | ForEach-Object { if ($_.PSObject.Properties['NewText']) { $_.NewText } else { $_.Text } })
    Count    = $count
  }
}

# Share root: keeps all its current entries (including Authenticated Users / BUILTIN\Users, which users need to open
# the share) and only adds missing root.access entries. -RemovePrincipal / -NormalizeTopLevel are NOT applied here.
# Changes made over REST do not flow down, so the folders below are not affected.
function Invoke-Root {
  $current = Get-FolderSddl ''
  $backup['(root)'] = $current
  $cur = Split-Sddl $current
  $rootRemoveSids = @($RemoveFromRoot | ForEach-Object {
      if ($sidAliases.ContainsKey($_)) { $sidAliases[$_] } elseif ($_ -match '^(S-1-|[A-Z]{2}$)') { $_ } else { (Resolve-Principal ([pscustomobject]@{ identity = $_ })).Sid }
    })
  if (@($rootRemoveSids | Where-Object { $_ -in 'AU', 'BU' })) { throw '-RemoveFromRoot must not remove AU / BU: users need them to open the share.' }
  $kept = @($cur.Aces | Where-Object { $rootRemoveSids -notcontains $_.Sid })
  $removed = $cur.Aces.Count - $kept.Count
  $explicit = @($kept | ForEach-Object { $_.Text })
  $added = @(Get-JsonAces $share.root | Where-Object { $explicit -notcontains $_ })
  $explicit += $added
  $new = "O:$($cur.Owner)G:$($cur.Group)D:$($cur.DaclFlags)$($explicit -join '')"
  $label = 'root' + $(if ($added) { "; +$($added.Count) ACE" }) + $(if ($removed) { "; -$removed ACE" })
  Write-Folder -Path '' -Current $current -New $new -Label $label
}

function Write-Folder([string] $Path, [string] $Current, [string] $New, [string] $Label) {
  if ($New -eq ($Current -replace 'S:.*$', '')) { $stats.Unchanged++; return }
  Write-Verbose "$shareName/$Path`n  old: $Current`n  new: $New"
  if ($PSCmdlet.ShouldProcess("$shareName/$Path", "Set ACL ($Label)")) {
    Set-FolderSddl -Path $Path -Sddl $New
    Write-Host "OK   $shareName/$Path  [$Label]"
  }
  $stats.Changed++
}

function Invoke-Folder([string] $Path, [object] $JsonFolder, [object] $ParentParsed, [int] $Level, [string[]] $AncestorRw = @()) {
  $current = Get-FolderSddl $Path
  $backup[$Path] = $current
  $cur = Split-Sddl $current
  $rwNames = @($AncestorRw) + @($JsonFolder.access | Where-Object { $_ -and $_.access -eq 'ReadWrite' } | ForEach-Object { [string]$_.identity })
  $explicitAces = @($cur.Aces | Where-Object { (Get-FlagList $_.Flags) -notcontains 'ID' })
  if ($protectFolders) { $explicitAces = @($explicitAces | Where-Object { -not ($_.Type -eq 'D' -and $_.Rights -in 'SD', '0x10000') }) }
  $normalized = 0
  if ($Level -le 1) {
    $clean = Get-CleanExplicit $explicitAces
    $explicit = $clean.Explicit; $normalized = $clean.Count
  } else {
    $explicit = @($explicitAces | ForEach-Object { $_.Text })
  }
  if ($Level -gt 1) {
    # Below the top level only the JSON entries are explicit; anything else (e.g. the Azure default ACL of folders
    # created over REST, with Authenticated Users and BUILTIN\Users) is dropped, so the folder only inherits.
    $normalized += @($explicit | Where-Object { @(Get-JsonAces $JsonFolder) -notcontains $_ }).Count
    $explicit = @()
  }
  $added = @(Get-JsonAces $JsonFolder | Where-Object { $explicit -notcontains $_ })
  $explicit += $added
  if ($protectFolders -and -not $JsonFolder.synthetic) {
    $deny = @(Get-DenyAces $rwNames)
    $explicit = $deny + $explicit
    $added = @($added) + @($deny | Where-Object { $cur.Aces.Text -notcontains $_ })
  }

  if ($Level -eq 1) {
    # Keep the top-level folder's DACL flags and inherited ACEs as they are; only add missing explicit ACEs.
    $inherited = @($cur.Aces | Where-Object { (Get-FlagList $_.Flags) -contains 'ID' } | ForEach-Object { $_.Text })
    $new = "O:$($cur.Owner)G:$($cur.Group)D:$($cur.DaclFlags)$($explicit -join '')$($inherited -join '')"
  } else {
    $inherited = @(Get-InheritedAces -Parent $ParentParsed -ChildOwner $cur.Owner)
    # Drop "this folder only" ACEs already covered by the same inheritable ACE (e.g. CREATOR OWNER resolving to SYSTEM).
    $inherited = @($inherited | Where-Object {
        $_ -notmatch '^\((\w+);ID;([^;]+);;;([^)]+)\)$' -or
        $inherited -notcontains "($($Matches[1]);OICIID;$($Matches[2]);;;$($Matches[3]))"
      })
    $new = "O:$($cur.Owner)G:$($cur.Group)D:AI$($explicit -join '')$($inherited -join '')"
  }
  $label = "level $Level" + $(if ($added) { "; +$($added.Count) ACE" }) + $(if ($normalized) { "; normalized $normalized ACE" }) + $(if ($Level -gt 1) { '; inherit' })
  Write-Folder -Path $Path -Current $current -New $new -Label $label

  $parsed = Split-Sddl $new
  $jsonChildren = @($JsonFolder.folders | Where-Object { $_ })
  foreach ($child in @(Get-SubFolders $Path)) {
    $jc = $jsonChildren | Where-Object { $_.name -eq $child } | Select-Object -First 1
    if (-not $jc) { $jc = [pscustomobject]@{ name = $child; access = @(); folders = @(); synthetic = $true } }
    Invoke-Folder -Path "$Path/$child" -JsonFolder $jc -ParentParsed $parsed -Level ($Level + 1) -AncestorRw $rwNames
  }
}
#endregion

# Resolve all identities first, so a typo stops the run before anything is written.
function Get-AllEntries([object[]] $Folders) {
  foreach ($f in @($Folders | Where-Object { $_ })) { @($f.access | Where-Object { $_ }); Get-AllEntries $f.folders }
}
$entries = @(Get-AllEntries $share.folders)
if ($IncludeRoot) { $entries += @($share.root.access | Where-Object { $_ }) }
foreach ($e in $entries) { $null = Resolve-Principal $e }
foreach ($n in $sidCache.Keys) {
  if (-not $identities.ContainsKey($n)) { Write-Warning "'$n' is not in $IdentityPath; add it with objectId, sid and shareRole so it gets a share role." }
  elseif (-not $identities[$n].shareRole) { Write-Warning "'$n' has no shareRole in $IdentityPath; without a share role it cannot open the share." }
}
Write-Host "Share $shareName : $($entries.Count) access entries, $($sidCache.Count) identities resolved."

$liveTop = @(Get-SubFolders '')
foreach ($jf in @($share.folders | Where-Object { $_ })) {
  if ($liveTop -notcontains $jf.name) { Write-Warning "Top-level folder '$($jf.name)' is in the JSON but not on the share; skipped. Create it first (Bicep createFolders)." }
}
try {
  if ($IncludeRoot) { Invoke-Root }
  foreach ($top in $liveTop) {
    $jf = @($share.folders) | Where-Object { $_.name -eq $top } | Select-Object -First 1
    if (-not $jf) { $jf = [pscustomobject]@{ name = $top; access = @(); folders = @(); synthetic = $true } }
    Invoke-Folder -Path $top -JsonFolder $jf -ParentParsed $null -Level 1
  }
} finally {
  if ($backup.Count) { $backup | ConvertTo-Json | Set-Content -LiteralPath $BackupPath -WhatIf:$false; Write-Host "Backup of previous ACLs: $BackupPath" }
}
Write-Host "Folders changed: $($stats.Changed), unchanged: $($stats.Unchanged)$(if ($WhatIfPreference) { ' (WhatIf, nothing written)' })."

if ($AssignShareRole) {
  $roleNames = @{
    Reader              = 'Storage File Data SMB Share Reader'
    Contributor         = 'Storage File Data SMB Share Contributor'
    ElevatedContributor = 'Storage File Data SMB Share Elevated Contributor'
  }
  if (-not $SubscriptionId) { $SubscriptionId = az account show --query id -o tsv }
  $scope = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroupName/providers/Microsoft.Storage/storageAccounts/$StorageAccountName/fileServices/default/fileshares/$shareName"
  foreach ($name in $sidCache.Keys) {
    $p = $sidCache[$name]
    if (-not $p.ObjectId) { Write-Warning "$name has only a SID in the JSON; no share role assigned."; continue }
    # The identity file's shareRole wins over -ShareRole.
    $role = $roleNames[$(if ($p.ShareRole) { [string]$p.ShareRole } else { $ShareRole })]
    $existing = az role assignment list --assignee $p.ObjectId --scope $scope --role $role --query "length(@)" -o tsv
    if ([int]$existing -gt 0) { Write-Host "Role already assigned: $name"; continue }
    if ($PSCmdlet.ShouldProcess($name, "Assign '$role' on share $shareName")) {
      az role assignment create --assignee-object-id $p.ObjectId --assignee-principal-type $p.Type --role $role --scope $scope -o none
      Write-Host "Role assigned: $name -> $role"
    }
  }
}
