<#
.SYNOPSIS
  Post-deployment Entra ID steps that Bicep cannot perform for Entra Kerberos on Azure Files.
  Only for enableEntraKerberos = true. Run after azfileshare.bicep, e.g. -StorageAccountName stafsprodnoe001.

.DESCRIPTION
  1. Grants admin consent (openid, profile, User.Read) on the auto-created app
     "[Storage Account] <name>.file.core.windows.net".
  2. Adds the private-link FQDN as an identifier URI so Kerberos works through the private endpoint.
  3. Cloud-only groups support: groupMembershipClaims = SecurityGroup and the optional claim 'groups' on the
     access, ID and SAML2 tokens and on the Kerberos ticket (with cloud_only_group_sids), so SIDs of cloud-only
     Entra groups (e.g. grp-afs-all-users) are in the user's Kerberos ticket. Portal: the app > Token configuration
     (groups claim) and Manifest (optionalClaims.kerberosTicket).
  Safe to rerun: existing consent and claims are left as they are.
  Requires: Microsoft.Graph module; a Global Administrator or Privileged Role Administrator.
  Remaining manual step: exclude the same app from any Conditional Access policy that enforces MFA.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
  [Parameter(Mandatory)] [string] $StorageAccountName,
  [string] $EndpointSuffix = 'file.core.windows.net'
)
$ErrorActionPreference = 'Stop'
Import-Module Microsoft.Graph.Applications
Connect-MgGraph -Scopes 'Application.ReadWrite.All','DelegatedPermissionGrant.ReadWrite.All' | Out-Null

$fqdn = "$StorageAccountName.$EndpointSuffix"
$displayName = "[Storage Account] $fqdn"
$app = Get-MgApplication -Filter "displayName eq '$displayName'"
if (-not $app) { throw "App '$displayName' not found. Entra Kerberos must be enabled on the storage account first." }
$sp = Get-MgServicePrincipal -Filter "appId eq '$($app.AppId)'"
$graphSp = Get-MgServicePrincipal -Filter "appId eq '00000003-0000-0000-c000-000000000000'"

$grant = Get-MgOauth2PermissionGrant -Filter "clientId eq '$($sp.Id)' and resourceId eq '$($graphSp.Id)' and consentType eq 'AllPrincipals'"
if ($grant) {
  Write-Host "Admin consent already granted: $($grant.Scope.Trim())"
} elseif ($PSCmdlet.ShouldProcess($displayName, 'Grant admin consent')) {
  New-MgOauth2PermissionGrant -BodyParameter @{
    clientId    = $sp.Id
    consentType = 'AllPrincipals'
    resourceId  = $graphSp.Id
    scope       = 'openid profile User.Read'
  } | Out-Null
  Write-Host "Admin consent granted."
}

$privateLinkUri = "api://$StorageAccountName.privatelink.$EndpointSuffix"
$cifsUri = "HOST/$StorageAccountName.privatelink.$EndpointSuffix"
$uris = @($app.IdentifierUris) + $privateLinkUri + $cifsUri | Select-Object -Unique
if ($PSCmdlet.ShouldProcess($displayName, "Add identifier URIs for private link")) {
  Update-MgApplication -ApplicationId $app.Id -IdentifierUris $uris
  Write-Host "Identifier URIs now: $($uris -join ', ')"
}

# Keep any other optional claims; add 'groups' where it is missing.
$groupsClaim = @{
  accessToken    = @{ name = 'groups'; essential = $false; additionalProperties = @() }
  idToken        = @{ name = 'groups'; essential = $false; additionalProperties = @() }
  saml2Token     = @{ name = 'groups'; essential = $false; additionalProperties = @() }
  kerberosTicket = @{ name = 'groups'; essential = $false; additionalProperties = @('cloud_only_group_sids') }
}
$appClaims = Invoke-MgGraphRequest -Method GET -Uri "v1.0/applications/$($app.Id)?`$select=groupMembershipClaims,optionalClaims"
$current = $appClaims.optionalClaims
$optionalClaims = @{}
$missing = @()
foreach ($tokenType in $groupsClaim.Keys) {
  $claims = @($current.$tokenType | Where-Object { $_ })
  $existing = $claims | Where-Object { $_.name -eq 'groups' }
  $wanted = @($groupsClaim[$tokenType].additionalProperties)
  if (-not $existing -or ($wanted | Where-Object { @($existing.additionalProperties) -notcontains $_ })) {
    $claims = @($claims | Where-Object { $_.name -ne 'groups' }) + $groupsClaim[$tokenType]
    $missing += $tokenType
  }
  $optionalClaims[$tokenType] = $claims
}
if (-not $missing -and $appClaims.groupMembershipClaims -eq 'SecurityGroup') {
  Write-Host "Cloud-only group claims already set."
} elseif ($PSCmdlet.ShouldProcess($displayName, "Set groupMembershipClaims = SecurityGroup and 'groups' claim ($($groupsClaim.Keys -join ', '))")) {
  Invoke-MgGraphRequest -Method PATCH -Uri "v1.0/applications/$($app.Id)" -Body (@{
      groupMembershipClaims = 'SecurityGroup'
      optionalClaims        = $optionalClaims
    } | ConvertTo-Json -Depth 10) -ContentType 'application/json' | Out-Null
  Write-Host "Cloud-only group claims set (groupMembershipClaims = SecurityGroup, kerberosTicket: groups + cloud_only_group_sids)."
}

Write-Host "`nManual: exclude '$displayName' from Conditional Access MFA policies, then test with: net use Z: \\$fqdn\<share>"
