<#
.SYNOPSIS
  Logon script for one Azure file share: maps a drive letter to \\<account>.file.core.windows.net\<share> and, once
  the drive exists, creates a Start menu shortcut to it.

.DESCRIPTION
  Template: one copy per share (e.g. Set-ShareDriveMapping-share01.ps1) with the defaults of -StorageAccountName,
  -Share, -DriveLetter and -ShortcutName set for that share, because Intune platform scripts cannot pass parameters.
  Who gets which script is decided by the Intune assignment (group), so this script does not check group membership:
  access to the share itself comes from the share role and folder permissions. Deploy as an Intune platform script
  with "Run this script using the logged on credentials = Yes" (Windows, Entra Kerberos; no password or account key
  is used).

  In this order:
    1. Waits up to -WaitSeconds for TCP 445 on the storage account (VPN / private endpoint).
    2. Maps the drive letter to the share (persistent). Left as it is when already mapped to the share; when the
       letter is used for another path, nothing is changed.
    3. Checks that the drive is mapped to the share AND exists (the drive root can be opened; retried up to 15 s).
    4. Only then creates the Start menu shortcut -> <drive>:\. If the drive does not exist, no shortcut is created and
       an existing one is removed.
  Rerunning is safe.

  Log: %LOCALAPPDATA%\UserMapping\usermapping.log (shared by all copies, lines start with the share name).

.EXAMPLE
  # Preview: shows what would be mapped/created, changes nothing
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Set-ShareDriveMapping.ps1 -WhatIf

.EXAMPLE
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Set-ShareDriveMapping.ps1 -Share share01 -DriveLetter P -ShortcutName 'Share 01'
#>
[CmdletBinding(SupportsShouldProcess)]
param(
  # REVIEW per copy: storage account, share, drive letter and Start menu shortcut name.
  [string] $StorageAccountName = 'stafsprodnoe001',
  [string] $Share = 'share01',
  [ValidatePattern('^[D-Zd-z]$')] [string] $DriveLetter = 'P',
  [string] $ShortcutName = 'Share 01',
  [int] $WaitSeconds = 60
)
$ErrorActionPreference = 'Stop'

$server = "$StorageAccountName.file.core.windows.net"
$unc = "\\$server\$Share"
$drive = "$DriveLetter`:"
$lnkPath = Join-Path ([Environment]::GetFolderPath('Programs')) "$ShortcutName.lnk"   # user's Start menu\Programs

$logDir = Join-Path $env:LOCALAPPDATA 'UserMapping'
$null = New-Item -ItemType Directory -Path $logDir -Force -WhatIf:$false
$logFile = Join-Path $logDir 'usermapping.log'

function Write-Log([string] $Message) {
  $line = '{0:yyyy-MM-dd HH:mm:ss} {1}: {2}' -f (Get-Date), $Share, $Message
  Write-Host $line
  Add-Content -LiteralPath $logFile -Value $line -WhatIf:$false
}

function Wait-SmbReachable([string] $HostName, [int] $Seconds) {
  $deadline = (Get-Date).AddSeconds($Seconds)
  do {
    $client = New-Object System.Net.Sockets.TcpClient
    try {
      if ($client.ConnectAsync($HostName, 445).Wait(3000) -and $client.Connected) { return $true }
    } catch { } finally { $client.Dispose() }
    Start-Sleep -Seconds 5
  } while ((Get-Date) -lt $deadline)
  $false
}

# Current remote path of the drive letter ($null if not mapped).
function Get-DriveTarget {
  $key = "HKCU:\Network\$DriveLetter"
  if (Test-Path $key) { return (Get-ItemProperty $key).RemotePath }
  $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='$drive'" -ErrorAction SilentlyContinue
  if ($disk) { return $disk.ProviderName }
  $null
}

# True when the drive letter is mapped to the share AND the drive exists.
function Test-DriveMapped([int] $Seconds = 15) {
  $target = Get-DriveTarget
  if (-not $target -or $target.TrimEnd('\') -ine $unc) { return $false }
  $deadline = (Get-Date).AddSeconds($Seconds)
  do {
    if (Test-Path -LiteralPath "$drive\") { return $true }
    Start-Sleep -Seconds 3
  } while ((Get-Date) -lt $deadline)
  $false
}

Write-Log "Start: $env:USERDOMAIN\$env:USERNAME on $env:COMPUTERNAME, $drive -> $unc$(if ($WhatIfPreference) { ' (WhatIf)' })"

# 1-2. Drive mapping
$wouldMap = $false
$current = Get-DriveTarget
if ($current -and $current.TrimEnd('\') -ieq $unc) {
  Write-Log "$drive already mapped to $unc"
} elseif ($current) {
  Write-Log "WARNING $drive is already used for $current; not changed."
} elseif (-not (Wait-SmbReachable $server $WaitSeconds)) {
  Write-Log "WARNING $server`:445 not reachable within $WaitSeconds s (VPN / DNS?); drive not mapped."
} else {
  $wouldMap = $true
  if ($PSCmdlet.ShouldProcess($drive, "Map $unc")) {
    $out = net use $drive $unc /persistent:yes 2>&1
    if ($LASTEXITCODE -eq 0) { Write-Log "mapped $drive -> $unc" }
    else { Write-Log "ERROR mapping $drive -> $unc : $(($out | Out-String).Trim())" }
  }
}

# 3-4. Start menu shortcut, only when the drive is mapped to the share and exists
$mapped = Test-DriveMapped
if (-not $mapped -and $WhatIfPreference -and $wouldMap) { $mapped = $true }   # preview: would have been mapped above
if (-not $mapped) {
  Write-Log "$drive does not exist or is not mapped to $unc; no shortcut."
  if ((Test-Path -LiteralPath $lnkPath) -and $PSCmdlet.ShouldProcess($lnkPath, 'Remove shortcut (drive not mapped)')) {
    Remove-Item -LiteralPath $lnkPath -Force
    Write-Log "removed shortcut '$ShortcutName'"
  }
} elseif ($PSCmdlet.ShouldProcess($lnkPath, "Create shortcut -> $drive\")) {
  $shell = New-Object -ComObject WScript.Shell
  if ((Test-Path -LiteralPath $lnkPath) -and $shell.CreateShortcut($lnkPath).TargetPath -eq "$drive\") {
    Write-Log "shortcut '$ShortcutName' already in place"
  } else {
    $lnk = $shell.CreateShortcut($lnkPath)
    $lnk.TargetPath = "$drive\"
    $lnk.IconLocation = "$env:SystemRoot\System32\imageres.dll,137"   # network drive icon
    $lnk.Description = "File share $unc"
    $lnk.Save()
    Write-Log "shortcut '$ShortcutName' -> $drive\"
  }
}
Write-Log 'Done.'
