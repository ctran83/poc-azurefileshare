<#
.SYNOPSIS
  Pushes the permissions of one folder down to all subfolders and files below it in an Azure file share, over the
  Azure Files REST API with your Azure CLI (Entra) login. Standalone: no other script or module needed.

.DESCRIPTION
  Azure Files only calculates NTFS inheritance for changes made over SMB (Explorer, icacls, robocopy). Content uploaded
  over REST (portal, Storage Explorer, AzCopy) and permissions changed in the portal or over REST stay on the item
  itself: new items get the Azure default ACL and nothing is inherited. This script does what Explorer's
  "Replace all child object permission entries with inheritable permission entries from this object" does, but
  without SMB, so it also runs on macOS.

  Steps:
    1. Optional: -Grant / -Remove entries on the starting folder (-Path).
    2. Every subfolder and file below it gets inheritance turned on and its inherited entries rebuilt from its parent,
       the way Windows calculates them (folders: container-inherit entries; files: object-inherit entries;
       CREATOR OWNER resolved to the owner; generic rights mapped).
    3. Children keep their own explicit entries (default), minus anything in -Remove. With -ReplaceChildExplicit they
       get inherited entries only.
  Only items whose ACL changes are written, so the script can be rerun. The old ACL of every changed item is saved to a
  backup file that -RestoreFrom puts back. File content, attributes, timestamps and content headers are kept.

  Requirements:
    - az login as a user with "Storage File Data Privileged Contributor" on the storage account.
    - HTTPS to <account>.file.core.windows.net (public access on, or through the private endpoint).
    - Microsoft Graph access for -Grant / -Remove by name (well-known aliases and SIDs need no lookup).

.PARAMETER ShareName
  File share, e.g. share01.

.PARAMETER Path
  Folder to start from, relative to the share root, e.g. Upload or DEPT1/SITE1/room01. The share root itself cannot be
  used.

.PARAMETER Grant
  Entries to add on the starting folder, as 'identity=Access'. Access: Read, ReadWrite (Modify), List (this folder
  only) or FullControl. Identity: group display name, user mailNickname or UPN, or a SID.

.PARAMETER Remove
  Principals to remove from the starting folder and from the explicit entries of everything below it.
  SDDL alias (AU = Authenticated Users, BU = BUILTIN\Users, WD = Everyone), SID, group, user or UPN.

.PARAMETER ReplaceChildExplicit
  Children get inherited entries only; their own explicit entries are dropped (Explorer "Replace all").

.PARAMETER NoFiles
  Only fix folders.

.PARAMETER RestoreFrom
  Backup file from an earlier run: puts those ACLs back and does nothing else.

.EXAMPLE
  ./Repair-AclInheritance.ps1 -StorageAccountName stafsprodnoe001 -ShareName share01 -Path Upload -WhatIf

.EXAMPLE
  # Push Upload's permissions down and remove Authenticated Users and BUILTIN\Users everywhere below it
  ./Repair-AclInheritance.ps1 -StorageAccountName stafsprodnoe001 -ShareName share01 -Path Upload -Remove AU, BU

.EXAMPLE
  ./Repair-AclInheritance.ps1 -StorageAccountName stafsprodnoe001 -ShareName share01 -Path DEPT1 -Grant 'grp-afs-dept1-all=ReadWrite' -Remove AU, BU

.EXAMPLE
  ./Repair-AclInheritance.ps1 -StorageAccountName stafsprodnoe001 -RestoreFrom ./acl-backup-share01-Upload-20260101-120000.json
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'Repair')]
param(
  [Parameter(Mandatory, ParameterSetName = 'Repair')] [string] $ShareName,
  [Parameter(Mandatory, ParameterSetName = 'Repair')] [string] $Path,
  [Parameter(ParameterSetName = 'Repair')] [string[]] $Grant = @(),
  [Parameter(ParameterSetName = 'Repair')] [string[]] $Remove = @(),
  [Parameter(ParameterSetName = 'Repair')] [switch] $ReplaceChildExplicit,
  [Parameter(ParameterSetName = 'Repair')] [switch] $NoFiles,
  [Parameter(ParameterSetName = 'Repair')] [string] $BackupPath,
  # Identity file with resolved principals (name, sid). Default: ../azsharestructure/<ShareName>-identity.json next to
  # this script, if it exists. Names not in it are looked up in Microsoft Graph.
  [Parameter(ParameterSetName = 'Repair')] [string] $IdentityPath,
  [Parameter(Mandatory, ParameterSetName = 'Restore')] [string] $RestoreFrom,
  [Parameter(Mandatory)] [string] $StorageAccountName
)

$ErrorActionPreference = 'Stop'
$ApiVersion = '2024-11-04'

#region Auth and REST
$script:token = $null
$script:tokenTime = [datetime]::MinValue
function Get-Token {
  # Storage tokens last about an hour; refresh well before that on long runs.
  if (-not $script:token -or ((Get-Date) - $script:tokenTime).TotalMinutes -gt 40) {
    $t = az account get-access-token --resource https://storage.azure.com --query accessToken -o tsv 2>$null
    if (-not $t) { throw 'No storage token. Run: az login --tenant <tenant-id>' }
    $script:token = $t; $script:tokenTime = Get-Date
  }
  $script:token
}

function Get-Headers([hashtable] $Extra = @{}) {
  $h = @{
    'Authorization'            = "Bearer $(Get-Token)"
    'x-ms-version'             = $ApiVersion
    'x-ms-file-request-intent' = 'backup'
  }
  foreach ($k in $Extra.Keys) { $h[$k] = $Extra[$k] }
  $h
}

function Get-ShareBase([string] $Share) { "https://$StorageAccountName.file.core.windows.net/$Share" }

function Get-ItemUrl([string] $Share, [string] $ItemPath, [string] $Query) {
  $encoded = (($ItemPath -split '/') | Where-Object { $_ } | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
  $u = "$(Get-ShareBase $Share)/$encoded"
  if ($Query) { "$u`?$Query" } else { $u }
}

$permCache = @{}   # permission key -> SDDL
$keyCache = @{}    # share|SDDL -> permission key

function Get-ItemInfo([string] $Share, [string] $ItemPath, [bool] $IsDir) {
  $q = if ($IsDir) { 'restype=directory' } else { $null }
  $r = Invoke-WebRequest -Method Head -Uri (Get-ItemUrl $Share $ItemPath $q) -Headers (Get-Headers)
  $key = @($r.Headers['x-ms-file-permission-key'])[0]
  if (-not $permCache.ContainsKey($key)) {
    $p = Invoke-RestMethod -Method Get -Uri "$(Get-ShareBase $Share)?restype=share&comp=filepermission" `
      -Headers (Get-Headers @{ 'x-ms-file-permission-key' = $key; 'x-ms-file-permission-format' = 'sddl' })
    $permCache[$key] = $p.permission
  }
  [pscustomobject]@{ Sddl = $permCache[$key]; Headers = $r.Headers }
}

function Get-PermissionKey([string] $Share, [string] $Sddl) {
  $ck = "$Share|$Sddl"
  if (-not $keyCache.ContainsKey($ck)) {
    $body = @{ permission = $Sddl; format = 'sddl' } | ConvertTo-Json -Compress
    $r = Invoke-WebRequest -Method Put -Uri "$(Get-ShareBase $Share)?restype=share&comp=filepermission" `
      -Headers (Get-Headers) -ContentType 'application/json' -Body $body
    $keyCache[$ck] = @($r.Headers['x-ms-file-permission-key'])[0]
  }
  $keyCache[$ck]
}

function Set-ItemSddl([string] $Share, [string] $ItemPath, [bool] $IsDir, [string] $Sddl, $OldHeaders) {
  $h = @{
    'x-ms-file-permission-key'  = Get-PermissionKey $Share $Sddl
    'x-ms-file-attributes'      = 'preserve'
    'x-ms-file-creation-time'   = 'preserve'
    'x-ms-file-last-write-time' = 'preserve'
  }
  if ($IsDir) {
    $q = 'restype=directory&comp=properties'
  } else {
    $q = 'comp=properties'
    # Set File Properties clears content headers that are not sent, so send the current ones back.
    $map = @{
      'Content-Type' = 'x-ms-content-type'; 'Content-Encoding' = 'x-ms-content-encoding'; 'Content-Language' = 'x-ms-content-language'
      'Cache-Control' = 'x-ms-cache-control'; 'Content-Disposition' = 'x-ms-content-disposition'; 'Content-MD5' = 'x-ms-content-md5'
    }
    foreach ($k in $map.Keys) {
      $v = @($OldHeaders[$k])[0]
      if ($v) { $h[$map[$k]] = $v }
    }
  }
  $null = Invoke-WebRequest -Method Put -Uri (Get-ItemUrl $Share $ItemPath $q) -Headers (Get-Headers $h)
}

function Get-Children([string] $Share, [string] $ItemPath) {
  $marker = ''
  do {
    $q = 'restype=directory&comp=list' + $(if ($marker) { "&marker=$([uri]::EscapeDataString($marker))" })
    $raw = (Invoke-WebRequest -Method Get -Uri (Get-ItemUrl $Share $ItemPath $q) -Headers (Get-Headers)).Content
    if ($raw -is [byte[]]) { $raw = [Text.Encoding]::UTF8.GetString($raw) }
    $xml = [xml]($raw.TrimStart([char]0xFEFF))
    foreach ($d in @($xml.EnumerationResults.Entries.Directory)) { if ($d) { [pscustomobject]@{ Name = $d.Name; IsDir = $true } } }
    foreach ($f in @($xml.EnumerationResults.Entries.File)) { if ($f) { [pscustomobject]@{ Name = $f.Name; IsDir = $false } } }
    $marker = $xml.EnumerationResults.NextMarker
  } while ($marker)
}
#endregion

#region Identities
$sidAliases = @{ 'S-1-5-11' = 'AU'; 'S-1-5-32-545' = 'BU'; 'S-1-1-0' = 'WD'; 'S-1-5-18' = 'SY'; 'S-1-5-32-544' = 'BA'; 'S-1-3-0' = 'CO' }
$knownAliases = @('AU', 'BU', 'WD', 'SY', 'BA', 'CO')

function ConvertTo-EntraSid([string] $ObjectId) {
  $b = ([guid]$ObjectId).ToByteArray()
  'S-1-12-1-' + ((0, 4, 8, 12 | ForEach-Object { [BitConverter]::ToUInt32($b, $_) }) -join '-')
}

function Get-GraphPrincipal([string] $Kind, [string] $Filter) {
  $url = "https://graph.microsoft.com/v1.0/$Kind`?`$filter=$([uri]::EscapeDataString($Filter))&`$select=id,onPremisesSecurityIdentifier"
  $r = az rest --method get --url $url -o json | ConvertFrom-Json
  @($r.value)[0]
}

# Returns the SID as Azure Files writes it in SDDL (well-known SIDs as their alias).
function Resolve-Sid([string] $Name) {
  if ($knownAliases -contains $Name.ToUpper()) { return $Name.ToUpper() }
  if ($Name -match '^S-1-[0-9-]+$') { return $(if ($sidAliases.ContainsKey($Name)) { $sidAliases[$Name] } else { $Name }) }
  if ($identities.ContainsKey($Name)) { return [string]$identities[$Name].sid }
  $short = ($Name -split '\\')[-1]
  $p = Get-GraphPrincipal 'groups' "displayName eq '$short'"
  if (-not $p) { $p = Get-GraphPrincipal 'users' "mailNickname eq '$short'" }
  if (-not $p -and $short -like '*@*') { $p = Get-GraphPrincipal 'users' "userPrincipalName eq '$short'" }
  if (-not $p) { throw "Cannot resolve '$Name' (group display name, user mailNickname or UPN, alias or SID)." }
  if ($p.onPremisesSecurityIdentifier) { return $p.onPremisesSecurityIdentifier }
  $sid = ConvertTo-EntraSid $p.id
  Write-Warning "'$Name' is cloud-only (not synced from AD); using its Entra SID $sid."
  $sid
}
#endregion

#region SDDL
$accessMap = @{
  Read        = @{ Mask = '0x1200a9'; Flags = 'OICI' }
  ReadWrite   = @{ Mask = '0x1301bf'; Flags = 'OICI' }
  List        = @{ Mask = '0x1200a9'; Flags = '' }
  FullControl = @{ Mask = 'FA'; Flags = 'OICI' }
}
$genericMap = @{ GA = 0x1F01FF; GR = 0x120089; GW = 0x120116; GX = 0x1200A0 }

function Get-FlagList([string] $Flags) { @([regex]::Matches($Flags, '..') | ForEach-Object { $_.Value }) }

function Split-Sddl([string] $Sddl) {
  if ($Sddl -notmatch '^O:(?<o>.+?)G:(?<g>.+?)D:(?<f>[A-Z]*)(?<aces>(\([^)]*\))*)') { throw "Unexpected SDDL: $Sddl" }
  $o = $Matches.o; $g = $Matches.g; $f = $Matches.f
  $aces = @([regex]::Matches($Matches.aces, '\(([^)]*)\)') | ForEach-Object {
      $p = $_.Groups[1].Value -split ';'
      [pscustomobject]@{ Type = $p[0]; Flags = $p[1]; Rights = $p[2]; Obj = $p[3]; InhObj = $p[4]; Sid = $p[5]; Text = $_.Value }
    })
  [pscustomobject]@{ Owner = $o; Group = $g; DaclFlags = $f; Aces = $aces }
}

function Test-Inherited($Ace) { (Get-FlagList $Ace.Flags) -contains 'ID' }

function Convert-Generic([string] $Rights) {
  if (-not $Rights.StartsWith('G')) { return $null }
  $parts = Get-FlagList $Rights
  if (@($parts | Where-Object { -not $genericMap.ContainsKey($_) }).Count) { return $null }
  $v = 0; foreach ($p in $parts) { $v = $v -bor $genericMap[$p] }
  if ($v -eq 0x1F01FF) { 'FA' } else { '0x{0:x}' -f $v }
}

# Inherited entries for a child folder, as Windows calculates them.
function Get-FolderInherited([object] $Parent, [string] $Owner) {
  $out = foreach ($a in $Parent.Aces) {
    $f = @(Get-FlagList $a.Flags | Where-Object { $_ -ne 'ID' })
    $oi = $f -contains 'OI'; $ci = $f -contains 'CI'; $np = $f -contains 'NP'
    $tail = "$($a.Obj);$($a.InhObj)"
    $mapped = Convert-Generic $a.Rights
    $eff = if ($mapped) { $mapped } else { $a.Rights }
    if ($ci -and -not $np) {
      $inh = "$(if ($oi) { 'OI' })CI"
      if ($a.Sid -eq 'CO') {
        "($($a.Type);${inh}IOID;$($a.Rights);$tail;CO)"
        "($($a.Type);ID;$eff;$tail;$Owner)"
      } elseif ($mapped) {
        "($($a.Type);${inh}IOID;$($a.Rights);$tail;$($a.Sid))"
        "($($a.Type);ID;$mapped;$tail;$($a.Sid))"
      } else {
        "($($a.Type);${inh}ID;$($a.Rights);$tail;$($a.Sid))"
      }
    } elseif ($ci -and $np) {
      "($($a.Type);ID;$eff;$tail;$(if ($a.Sid -eq 'CO') { $Owner } else { $a.Sid }))"
    } elseif ($oi -and -not $np) {
      "($($a.Type);OIIOID;$($a.Rights);$tail;$($a.Sid))"
    }
  }
  Remove-Redundant @($out)
}

# Inherited entries for a file: only object-inherit entries apply, without inheritance flags.
function Get-FileInherited([object] $Parent, [string] $Owner) {
  $out = foreach ($a in $Parent.Aces) {
    $f = @(Get-FlagList $a.Flags | Where-Object { $_ -ne 'ID' })
    if ($f -notcontains 'OI') { continue }
    $mapped = Convert-Generic $a.Rights
    $eff = if ($mapped) { $mapped } else { $a.Rights }
    "($($a.Type);ID;$eff;$($a.Obj);$($a.InhObj);$(if ($a.Sid -eq 'CO') { $Owner } else { $a.Sid }))"
  }
  @($out | Select-Object -Unique)
}

# Drop "this item only" entries already covered by the same inheritable entry (e.g. CREATOR OWNER resolving to SYSTEM).
function Remove-Redundant([string[]] $Aces) {
  @($Aces | Where-Object {
      $_ -notmatch '^\((\w+);ID;([^;]+);;;([^)]+)\)$' -or
      $Aces -notcontains "($($Matches[1]);OICIID;$($Matches[2]);;;$($Matches[3]))"
    })
}
#endregion

#region Restore
if ($PSCmdlet.ParameterSetName -eq 'Restore') {
  $b = Get-Content -Raw -LiteralPath $RestoreFrom | ConvertFrom-Json
  $StorageAccountName = $b.storageAccount
  $n = 0
  foreach ($i in @($b.items)) {
    if ($PSCmdlet.ShouldProcess("$($b.share)/$($i.path)", 'Restore ACL')) {
      $info = Get-ItemInfo $b.share $i.path ([bool]$i.isDir)
      Set-ItemSddl $b.share $i.path ([bool]$i.isDir) $i.sddl $info.Headers
      $n++
    }
  }
  Write-Host "Restored $n item(s) from $RestoreFrom."
  return
}
#endregion

#region Repair
$Path = $Path.Trim('/', '\') -replace '\\', '/'
if (-not $Path) { throw 'Use a folder below the share root (-Path); the script does not change the root.' }

if (-not $IdentityPath) { $IdentityPath = Join-Path $PSScriptRoot "../azsharestructure/$ShareName-identity.json" }
$identities = @{}
if (Test-Path -LiteralPath $IdentityPath) {
  foreach ($p in @((Get-Content -Raw -LiteralPath $IdentityPath | ConvertFrom-Json).principals | Where-Object { $_ })) { $identities[[string]$p.name] = $p }
  Write-Host "Identity file: $IdentityPath ($($identities.Count) principals)."
}

$grantAces = foreach ($g in $Grant) {
  if ($g -notmatch '^(?<id>.+)=(?<acc>Read|ReadWrite|List|FullControl)$') { throw "-Grant '$g': use 'identity=Read|ReadWrite|List|FullControl'." }
  $m = $accessMap[$Matches.acc]
  "(A;$($m.Flags);$($m.Mask);;;$(Resolve-Sid $Matches.id))"
}
$removeSids = @($Remove | ForEach-Object { Resolve-Sid $_ })

if (-not $BackupPath) {
  $BackupPath = Join-Path (Get-Location) ("acl-backup-$ShareName-$($Path -replace '[\\/:*?""<>| ]', '_')-$(Get-Date -Format yyyyMMdd-HHmmss).json")
}
$backup = [System.Collections.Generic.List[object]]::new()
$stats = [ordered]@{ FoldersChanged = 0; FilesChanged = 0; Unchanged = 0; Errors = 0 }

function Write-Item([string] $ItemPath, [bool] $IsDir, [string] $Old, [string] $New, $Headers, [string] $Label) {
  if ($New -eq ($Old -replace 'S:.*$', '')) { $stats.Unchanged++; return }
  Write-Verbose "$ShareName/$ItemPath`n  old: $Old`n  new: $New"
  if ($PSCmdlet.ShouldProcess("$ShareName/$ItemPath", "Set ACL ($Label)")) {
    Set-ItemSddl $ShareName $ItemPath $IsDir $New $Headers
    $backup.Add([pscustomobject]@{ path = $ItemPath; isDir = $IsDir; sddl = $Old })
  }
  if ($IsDir) { $stats.FoldersChanged++ } else { $stats.FilesChanged++ }
}

function Get-ChildExplicit([object] $Parsed) {
  if ($ReplaceChildExplicit) { return @() }
  @($Parsed.Aces | Where-Object { -not (Test-Inherited $_) -and $removeSids -notcontains $_.Sid } | ForEach-Object { $_.Text })
}

function Invoke-Tree([string] $FolderPath, [object] $FolderParsed) {
  $children = @(Get-Children $ShareName $FolderPath)
  foreach ($c in $children) {
    if (-not $c.IsDir -and $NoFiles) { continue }
    $p = "$FolderPath/$($c.Name)"
    try {
      $info = Get-ItemInfo $ShareName $p $c.IsDir
      $cur = Split-Sddl $info.Sddl
      $explicit = Get-ChildExplicit $cur
      $inherited = if ($c.IsDir) { Get-FolderInherited $FolderParsed $cur.Owner } else { Get-FileInherited $FolderParsed $cur.Owner }
      $new = "O:$($cur.Owner)G:$($cur.Group)D:AI$($explicit -join '')$($inherited -join '')"
      Write-Item $p $c.IsDir $info.Sddl $new $info.Headers $(if ($c.IsDir) { 'folder' } else { 'file' })
      if ($c.IsDir) { Invoke-Tree $p (Split-Sddl $new) }
    } catch {
      $stats.Errors++
      Write-Warning "$ShareName/$p : $($_.Exception.Message)"
    }
  }
}

try {
  $start = Get-ItemInfo $ShareName $Path $true
  $cur = Split-Sddl $start.Sddl
  $explicit = @($cur.Aces | Where-Object { -not (Test-Inherited $_) -and $removeSids -notcontains $_.Sid } | ForEach-Object { $_.Text })
  $explicit += @($grantAces | Where-Object { $explicit -notcontains $_ })
  $inherited = @($cur.Aces | Where-Object { (Test-Inherited $_) -and $removeSids -notcontains $_.Sid } | ForEach-Object { $_.Text })
  $newStart = "O:$($cur.Owner)G:$($cur.Group)D:$($cur.DaclFlags)$($explicit -join '')$($inherited -join '')"
  Write-Item $Path $true $start.Sddl $newStart $start.Headers 'start folder'
  Invoke-Tree $Path (Split-Sddl $newStart)
} finally {
  if ($backup.Count) {
    [pscustomobject]@{ storageAccount = $StorageAccountName; share = $ShareName; path = $Path; created = (Get-Date).ToString('o'); items = $backup } |
      ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $BackupPath -WhatIf:$false
    Write-Host "Backup of previous ACLs: $BackupPath"
  }
}

$suffix = if ($WhatIfPreference) { ' (WhatIf, nothing written)' } else { '' }
Write-Host ("{0}/{1}: folders changed {2}, files changed {3}, unchanged {4}, errors {5}{6}." -f `
    $ShareName, $Path, $stats.FoldersChanged, $stats.FilesChanged, $stats.Unchanged, $stats.Errors, $suffix)
if ($stats.Errors) { exit 1 }
#endregion
