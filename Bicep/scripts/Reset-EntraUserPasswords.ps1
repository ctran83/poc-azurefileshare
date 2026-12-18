<#
.SYNOPSIS
  Resets the password of the users in one or more identity files (e.g. ../azsharestructure/share01-identity.json) to a
  new random password per user, with "force change password at next sign-in" turned off, and writes the passwords to
  <file>pass.csv next to the identity file (share01-identity.json -> share01-identitypass.csv). -Csv is required for this.

.DESCRIPTION
  - Reads the 'users' list (mailNickname + upnSuffix). Files without 'users' are skipped.
  - Every user gets its own random passphrase: three words, a number, hyphens and a special character, at least 16
    characters, with no fixed pattern (random order, case, number length and special character position), e.g.
    "maling-15-Jakke-arena%" (cryptographically random). Meets the Entra ID complexity rules.
  - Sets passwordProfile { password, forceChangePasswordNextSignIn = false } through Microsoft Graph with the Azure CLI
    login (az rest), so no Connect-MgGraph sign-in is needed.
  - Users that do not exist, and users synced from on-prem AD (their password comes from AD), are skipped.
  - -Csv is required: without it the script stops before anything is reset, so no password is set that is not saved.
  - The CSV (userPrincipalName, displayName, folder, password; UTF-8 with BOM for Excel) is written only for users
    whose reset succeeded, is readable only by the current user (chmod 600 on macOS/Linux) and is excluded from git
    (*-identitypass.csv in .gitignore). Hand the passwords out through a secure channel and delete the file afterwards.

  Single user (-UserPrincipalName, or -ConfigPath with exactly one -User): resets one cloud user to a password you
  type in (hidden prompt), or to -Password (SecureString). No password file is written. Add -ForceChangePassword to
  make the user change it at the next sign-in.

  Requirements:
    - az login as a user with User Administrator (or Privileged Authentication Administrator for admin accounts).

.EXAMPLE
  ./Reset-EntraUserPasswords.ps1 -ConfigPath ../azsharestructure/share01-identity.json -Csv -WhatIf

.EXAMPLE
  # Writes share01-identitypass.csv
  ./Reset-EntraUserPasswords.ps1 -ConfigPath ../azsharestructure/share01-identity.json -Csv

.EXAMPLE
  # Only some users (random passwords, written to the CSV)
  ./Reset-EntraUserPasswords.ps1 -ConfigPath ../azsharestructure/share01-identity.json -User share01.dept1.site1.room01, share01.dept1.site1.room02 -Csv

.EXAMPLE
  # One user from the identity file: prompts for the password, no password file
  ./Reset-EntraUserPasswords.ps1 -ConfigPath ../azsharestructure/share01-identity.json -User share01.dept1.site1.room02

.EXAMPLE
  # One user, password typed in at the prompt (hidden)
  ./Reset-EntraUserPasswords.ps1 -UserPrincipalName share01.dept1.site1.room01@contoso.com

.EXAMPLE
  # One user, password from a variable (never put the password in plain text on the command line)
  $pw = Read-Host -AsSecureString 'Password'
  ./Reset-EntraUserPasswords.ps1 -UserPrincipalName share01.dept1.site1.room01@contoso.com -Password $pw -ForceChangePassword
#>
[CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = 'File')]
param(
  [Parameter(Mandatory, ParameterSetName = 'File')] [string[]] $ConfigPath,
  # Only reset these users (mailNickname). Default: all users in the file. Exactly one = single-user mode (password prompt).
  [Parameter(ParameterSetName = 'File')] [string[]] $User,
  # Minimum passphrase length (file mode).
  [Parameter(ParameterSetName = 'File')] [ValidateRange(16, 64)] [int] $Length = 16,
  # Required for random passwords from an identity file: writes them to <file>pass.csv (e.g. for Excel).
  [Parameter(ParameterSetName = 'File')] [switch] $Csv,
  # Single user: full UPN, e.g. share01.dept1.site1.room01@contoso.com.
  [Parameter(Mandatory, ParameterSetName = 'Single')] [ValidatePattern('^[^@\s]+@[^@\s]+$')] [string] $UserPrincipalName,
  # Single user: the new password. Not set = prompt (hidden).
  [securestring] $Password,
  # Single user: the user must change the password at the next sign-in.
  [switch] $ForceChangePassword
)
$ErrorActionPreference = 'Stop'

# Passphrase: three words, a number, hyphens and a special character, at least $Length (16) characters, with no fixed
# pattern: the order of the words and the number is shuffled, every word is lower case, Capitalised or UPPER case, the
# number has 1-4 digits and the special character is put at a random position. E.g. "hei-SALTET-233-Vann!" or
# "7-lampe#-Fjell-KAFFE". Cryptographically random; Norwegian words without ae/oe/aa letters, so any keyboard layout works.
$PassphraseWords = @(
    'akse', 'alpakka', 'ananas', 'anker', 'appelsin', 'arena', 'avis', 'bakke', 'ballong', 'banan', 'bark', 'bjelle',
    'blad', 'blekk', 'blomst', 'bolle', 'bonde', 'bord', 'borg', 'brikke', 'bris', 'bru', 'brus', 'bukett', 'bunke',
    'burger', 'busk', 'butikk', 'dal', 'dekk', 'diamant', 'dikt', 'drage', 'drops', 'due', 'dukke', 'dyne', 'eik',
    'elg', 'elv', 'eple', 'fakkel', 'fasan', 'fiolin', 'fisk', 'fiske', 'fjell', 'fjord', 'flagg', 'flamme',
    'flaske', 'fly', 'fontene', 'fot', 'frosk', 'frukt', 'gaffel', 'gardin', 'gitar', 'glass', 'gran', 'gress',
    'grotte', 'gryte', 'gulrot', 'hammer', 'hane', 'hatt', 'hav', 'hei', 'hest', 'himmel', 'hjelm', 'hjort', 'holme',
    'honning', 'horn', 'hund', 'hylle', 'hytte', 'jakke', 'jakt', 'kaffe', 'kakao', 'kake', 'kamel', 'kanal',
    'kanne', 'kano', 'kart', 'katt', 'kirke', 'kjele', 'klokke', 'knapp', 'kniv', 'kobber', 'kompass', 'kopp',
    'kork', 'kost', 'krone', 'kryss', 'kurv', 'kyst', 'laks', 'lampe', 'lanterne', 'lefse', 'leir', 'lerke', 'lilje',
    'linse', 'lomme', 'loppe', 'lue', 'lyng', 'lys', 'magnet', 'mais', 'maling', 'mango', 'mast', 'meis', 'melk',
    'molo', 'mos', 'mugge', 'mus', 'mynt', 'myr', 'natt', 'nese', 'nisse', 'nordlys', 'noter', 'oliven',
    'ost', 'otter', 'pakke', 'palme', 'panne', 'papir', 'park', 'pepper', 'pil', 'pingvin', 'pinne', 'planet',
    'plomme', 'pute', 'pyramide', 'radio', 'rakett', 'regn', 'rein', 'ring', 'rips', 'robot', 'rose', 'rygg', 'saft',
    'sag', 'saks', 'salt', 'sand', 'seil', 'sekk', 'sild', 'sirkel', 'sjokolade', 'ski', 'skilpadde',
    'skjerf', 'sko', 'skog', 'skute', 'sky', 'slede', 'slott', 'snegl', 'snekke', 'sol', 'sommer', 'sopp', 'spade',
    'speil', 'spill', 'stein', 'stige', 'stjerne', 'stjert', 'stol', 'storm', 'strand', 'strikk', 'sukker',
    'svane', 'sykkel', 'tak', 'tavle', 'telt', 'tennis', 'tiger', 'tog', 'tomat', 'torden', 'trapp', 'tre', 'troll',
    'tromme', 'tulipan', 'tunnel', 'turbin', 'ugle', 'ulv', 'urt', 'vaffel', 'vann', 'vante', 'varde', 'vase', 'ved',
    'vei', 'veske', 'vifte', 'vind', 'vinter', 'vott', 'vulkan', 'zebra'
)

function New-RandomPassword([int] $Length) {
  $rng = [System.Security.Cryptography.RandomNumberGenerator]
  $specials = '!#%+?@'
  do {
    $words = @(1..3 | ForEach-Object { $PassphraseWords[$rng::GetInt32($PassphraseWords.Count)] })
    $parts = [System.Collections.Generic.List[string]]::new()
    foreach ($w in $words) {
      $parts.Add($(switch ($rng::GetInt32(3)) {
            0 { $w }                                               # lower case
            1 { $w.Substring(0, 1).ToUpper() + $w.Substring(1) }   # Capitalised
            2 { $w.ToUpper() }                                     # UPPER case
          }))
    }
    $digits = 1 + $rng::GetInt32(4)                                # 1-4 digits
    $parts.Add([string]$rng::GetInt32([int][math]::Pow(10, $digits - 1) * [int]($digits -gt 1), [int][math]::Pow(10, $digits)))
    for ($i = $parts.Count - 1; $i -gt 0; $i--) {                  # shuffle the order of words and number
      $j = $rng::GetInt32($i + 1); $t = $parts[$i]; $parts[$i] = $parts[$j]; $parts[$j] = $t
    }
    $pw = $parts -join '-'
    $pos = $rng::GetInt32($pw.Length + 1)                          # special character at a random position
    $pw = $pw.Insert($pos, [string]$specials[$rng::GetInt32($specials.Length)])
  } while ($pw.Length -lt $Length -or @($words | Select-Object -Unique).Count -lt 3)
  $pw
}

function Invoke-Graph([string] $Method, [string] $Url, [object] $Body) {
  $azArgs = @('rest', '--method', $Method, '--url', $Url, '-o', 'json')
  $tmp = $null
  if ($Body) {
    # Body through a temp file so the password never appears on a command line.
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

# Graph error for a user that does not exist; any other error (sign-in, Conditional Access, rights) is a real failure.
function Test-NotFound([System.Management.Automation.ErrorRecord] $ErrorRecord) {
  "$($ErrorRecord.Exception.Message)" -match 'Request_ResourceNotFound|ResourceNotFound|Not Found\('
}

$null = az account show -o none 2>$null
if ($LASTEXITCODE -ne 0) { throw 'Not signed in to the Azure CLI. Run: az login --tenant <tenant-id>' }

# One file and exactly one -User = single-user mode: you type the password, no password file.
if ($PSCmdlet.ParameterSetName -eq 'File' -and $ConfigPath.Count -eq 1 -and $User -and $User.Count -eq 1) {
  $cfg = Get-Content -Raw -LiteralPath $ConfigPath[0] | ConvertFrom-Json
  if (-not $cfg.upnSuffix) { throw "$($ConfigPath[0]): 'upnSuffix' is missing." }
  if (-not @($cfg.users | Where-Object { $_.mailNickname -eq $User[0] })) { throw "$($User[0]) is not in $($ConfigPath[0])." }
  $UserPrincipalName = "$($User[0])@$($cfg.upnSuffix)"
}

if ($UserPrincipalName) {
  try {
    $found = Invoke-Graph GET "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($UserPrincipalName))?`$select=id,onPremisesSyncEnabled"
  } catch {
    if (Test-NotFound $_) { throw "User not found: $UserPrincipalName" }
    throw "Lookup of $UserPrincipalName failed (sign in again with az login?): $($_.Exception.Message)"
  }
  if ($found.onPremisesSyncEnabled) { throw "$UserPrincipalName is synced from AD; reset the password on-prem." }

  if (-not $Password) { $Password = Read-Host -AsSecureString "New password for $UserPrincipalName" }
  $pw = [System.Net.NetworkCredential]::new('', $Password).Password
  # Entra ID: 8-256 characters, at least 3 of upper case, lower case, digits and symbols.
  $classes = @('[A-Z]', '[a-z]', '\d', '[^A-Za-z0-9]' | Where-Object { $pw -cmatch $_ }).Count
  if ($pw.Length -lt 8 -or $pw.Length -gt 256 -or $classes -lt 3) {
    throw 'Password must be 8-256 characters with at least 3 of: upper case, lower case, digits, symbols. Nothing changed.'
  }

  if ($PSCmdlet.ShouldProcess($UserPrincipalName, "Reset password (forceChangePasswordNextSignIn = $([bool]$ForceChangePassword))")) {
    $null = Invoke-Graph PATCH "https://graph.microsoft.com/v1.0/users/$($found.id)" @{
      passwordProfile = @{ password = $pw; forceChangePasswordNextSignIn = [bool]$ForceChangePassword }
    }
    Write-Host "Reset:   $UserPrincipalName"
  }
  $pw = $null
  return
}

if ($Password -or $ForceChangePassword) { throw '-Password and -ForceChangePassword are for one user only: use -UserPrincipalName, or -ConfigPath with exactly one -User.' }
if (-not $Csv) { throw 'Random passwords from an identity file are only written to a CSV: add -Csv (writes <file>pass.csv). Nothing changed.' }

$total = @{ Reset = 0; Skipped = 0; Failed = 0 }
foreach ($path in $ConfigPath) {
  $cfg = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
  if (-not $cfg.users) { Write-Host "${path}: no 'users'; skipped."; continue }
  if (-not $cfg.upnSuffix) { throw "${path}: 'upnSuffix' is missing." }
  $users = @($cfg.users | Where-Object { -not $User -or $User -contains $_.mailNickname })
  $outPath = $path -replace '\.json$', 'pass.csv'
  Write-Host "== $path : $($users.Count) user(s) -> $outPath"

  $results = [System.Collections.Generic.List[object]]::new()
  foreach ($u in $users) {
    $upn = "$($u.mailNickname)@$($cfg.upnSuffix)"
    try {
      $found = Invoke-Graph GET "https://graph.microsoft.com/v1.0/users/$([uri]::EscapeDataString($upn))?`$select=id,onPremisesSyncEnabled"
    } catch {
      if (Test-NotFound $_) { Write-Warning "Not found: $upn"; $total.Skipped++; continue }
      throw "Lookup of $upn failed (sign in again with az login?): $($_.Exception.Message)"
    }
    if ($found.onPremisesSyncEnabled) { Write-Warning "Synced from AD, password is managed on-prem: $upn"; $total.Skipped++; continue }
    if (-not $PSCmdlet.ShouldProcess($upn, 'Reset password (forceChangePasswordNextSignIn = false)')) { continue }

    $pw = New-RandomPassword $Length
    try {
      $null = Invoke-Graph PATCH "https://graph.microsoft.com/v1.0/users/$($found.id)" @{
        passwordProfile = @{ password = $pw; forceChangePasswordNextSignIn = $false }
      }
      $results.Add([pscustomobject]@{ userPrincipalName = $upn; displayName = $u.displayName; folder = $u.folder; password = $pw })
      Write-Host "Reset:   $upn"
      $total.Reset++
    } catch {
      Write-Warning "Failed:  $upn - $($_.Exception.Message)"
      $total.Failed++
    }
  }

  if ($results.Count) {
    # UTF-8 with BOM so Excel shows the characters correctly. SECRET: hand out securely, then delete the file.
    $results | Select-Object userPrincipalName, displayName, folder, password |
      Export-Csv -LiteralPath $outPath -Encoding utf8BOM -WhatIf:$false
    if (-not $IsWindows) { chmod 600 $outPath }
    Write-Host "Passwords written to $outPath ($($results.Count) user(s))."
  }
}
Write-Host "`nDone. Reset: $($total.Reset), skipped: $($total.Skipped), failed: $($total.Failed)$(if ($WhatIfPreference) { ' (WhatIf, nothing changed)' })."
if ($total.Failed) { exit 1 }
