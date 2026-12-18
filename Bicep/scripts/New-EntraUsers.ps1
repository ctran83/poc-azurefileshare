<#
.SYNOPSIS
  Creates Entra ID users from one or more identity JSON files, e.g. ../azsharestructure/share01-identity.json.

.DESCRIPTION
  Each file has 'upnSuffix', optional 'defaults' and 'users' (mailNickname, displayName). UPN = <mailNickname>@<upnSuffix>.
  A user value overrides 'defaults' (accountEnabled, usageLocation, forceChangePasswordNextSignIn).
  All files are validated before anything is created. Users that already exist are skipped, so the script can be rerun.
  Every new user gets the same password (-Password). Intended for test; do not use a shared password in production.
  Requires: Microsoft.Graph.Users module; User Administrator (or higher) in the tenant.

.EXAMPLE
  ./New-EntraUsers.ps1 -ConfigPath ../azsharestructure/share01-identity.json -WhatIf

.EXAMPLE
  # Dev container / no browser: sign in with a code on another device
  ./New-EntraUsers.ps1 -ConfigPath ../azsharestructure/share01-identity.json -UseDeviceCode -WhatIf

.EXAMPLE
  ./New-EntraUsers.ps1 -ConfigPath ../azsharestructure/share01-identity.json, ../azsharestructure/share02-identity.json
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)] [string[]] $ConfigPath,
    # Prompted (masked) when omitted, so the password never ends up in the repo or shell history.
    [Parameter(Mandatory)] [SecureString] $Password,
    [string] $TenantId,
    [switch] $UseDeviceCode
)
$ErrorActionPreference = 'Stop'

function Get-Value($Object, [string] $Name, $Default) {
    if ($null -ne $Object -and $null -ne $Object.$Name) { $Object.$Name } else { $Default }
}

$users = foreach ($path in $ConfigPath) {
    $cfg = Get-Content -Raw -Path $path | ConvertFrom-Json
    if (-not $cfg.users) { Write-Host "${path}: no 'users' to create (only 'principals'); skipped."; continue }
    if (-not $cfg.upnSuffix) { throw "${path}: 'upnSuffix' is missing." }
    foreach ($u in $cfg.users) {
        if (-not $u.mailNickname -or -not $u.displayName) { throw "${path}: every user needs 'mailNickname' and 'displayName'." }
        if ($u.mailNickname -notmatch '^[A-Za-z0-9._-]+$') { throw "${path}: invalid mailNickname '$($u.mailNickname)'." }
        [pscustomobject]@{
            Source            = Split-Path $path -Leaf
            UserPrincipalName = "$($u.mailNickname)@$($cfg.upnSuffix)"
            MailNickname      = $u.mailNickname
            DisplayName       = $u.displayName
            AccountEnabled    = [bool](Get-Value $u 'accountEnabled' (Get-Value $cfg.defaults 'accountEnabled' $true))
            UsageLocation     = Get-Value $u 'usageLocation' (Get-Value $cfg.defaults 'usageLocation' $null)
            ForceChange       = [bool](Get-Value $u 'forceChangePasswordNextSignIn' (Get-Value $cfg.defaults 'forceChangePasswordNextSignIn' $false))
        }
    }
}

$duplicates = $users | Group-Object UserPrincipalName | Where-Object Count -gt 1
if ($duplicates) { throw "Duplicate UPNs across files: $($duplicates.Name -join ', ')" }
Write-Host "Loaded $($users.Count) users from $($ConfigPath.Count) file(s)."
if (-not $users) { Write-Host 'Nothing to create.'; return }

Import-Module Microsoft.Graph.Users
$context = Get-MgContext
if ($context -and $context.Scopes -contains 'User.ReadWrite.All' -and (-not $TenantId -or $context.TenantId -eq $TenantId)) {
    Write-Host "Using existing Graph session: $($context.Account) (tenant $($context.TenantId))."
}
else {
    $connect = @{ Scopes = 'User.ReadWrite.All'; NoWelcome = $true }
    if ($TenantId) { $connect.TenantId = $TenantId }
    if ($UseDeviceCode) { $connect.UseDeviceCode = $true }
    elseif ($IsLinux -and -not $env:DISPLAY -and -not $env:WAYLAND_DISPLAY) {
        # MSAL only offers browser sign-in on Linux when DISPLAY is set; it opens the URL via xdg-open.
        if (-not (Get-Command xdg-open -ErrorAction SilentlyContinue)) {
            throw "No xdg-open found for browser sign-in. Create one that calls `$BROWSER, or use -UseDeviceCode."
        }
        $env:DISPLAY = ':0'
    }
    Connect-MgGraph @connect
    $context = Get-MgContext
    Write-Host "Signed in to Graph as $($context.Account) (tenant $($context.TenantId))."
}

$plainPassword = [System.Net.NetworkCredential]::new('', $Password).Password
$created = 0; $skipped = 0; $failed = 0

foreach ($u in $users) {
    $upn = $u.UserPrincipalName
    if (Get-MgUser -Filter "userPrincipalName eq '$($upn -replace "'", "''")'") {
        Write-Host "Exists:  $upn"
        $skipped++
        continue
    }
    if (-not $PSCmdlet.ShouldProcess("$upn ($($u.Source))", 'Create Entra ID user')) { continue }

    $body = @{
        accountEnabled    = $u.AccountEnabled
        displayName       = $u.DisplayName
        mailNickname      = $u.MailNickname
        userPrincipalName = $upn
        passwordProfile   = @{ password = $plainPassword; forceChangePasswordNextSignIn = $u.ForceChange }
    }
    if ($u.UsageLocation) { $body.usageLocation = $u.UsageLocation }

    try {
        New-MgUser -BodyParameter $body | Out-Null
        Write-Host "Created: $upn"
        $created++
    }
    catch {
        Write-Warning "Failed:  $upn - $($_.Exception.Message)"
        $failed++
    }
}

Write-Host "`nDone. Created: $created, already existed: $skipped, failed: $failed, total: $($users.Count)."
if ($failed) { exit 1 }
