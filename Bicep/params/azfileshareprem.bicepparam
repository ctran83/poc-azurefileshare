using '../azfileshare.bicep'

// Premium (SSD, provisioned) storage account. Review every line marked REVIEW before deploying.
//
// Preview, then deploy (landing zone resource group, from Bicep/):
//   az deployment group what-if --subscription <landing-zone-subscription-id> -g rg-azfileshare-prod-noe-001 \
//     --template-file azfileshare.bicep --parameters params/azfileshareprem.bicepparam
//   az deployment group create --subscription <landing-zone-subscription-id> -g rg-azfileshare-prod-noe-001 \
//     --name azfileshareprem-$(date +%Y%m%d%H%M) --template-file azfileshare.bicep --parameters params/azfileshareprem.bicepparam

// REVIEW: region.
param location = 'norwayeast'

param tags = {
  environment: 'prod'
  workload: 'azfileshare'
  managedBy: 'advania'
}

// REVIEW: name. 3-24 lower-case letters/digits, globally unique (check with az storage account check-name). Can't be
// renamed after deploy.
param storageAccountName = 'stafsprodnoe001'

// Premium = kind FileStorage (SSD), provisioned billing: you pay for quotaGiB whether it's used or not.
// Standard = kind StorageV2 (HDD), pay per used GiB; set accessTier per share instead.
param tier = 'Premium'
// Premium supports LRS and ZRS only. REVIEW: check that Premium_ZRS is available in the region.
param redundancy = 'ZRS'

// Share-level SMB roles (Kerberos only) from the identity file: every principal with a 'shareRole' gets that role.
// One block per share: copy share01 and change the file names.
var share01Roles = map(filter(loadJsonContent('../azsharestructure/share01-identity.json').principals, p => contains(p, 'shareRole')), p => { principalId: p.objectId, role: p.shareRole, principalType: p.type, description: p.name })

// Shared folders (azsharestructure/sharedaccess.json, optional): a group a folder is shared with gets the share role on
// that share too. Principals that already have a role there from the identity file are skipped (same role assignment ID
// otherwise).
var sharedPrincipals = loadJsonContent('../azsharestructure/sharedaccess.json').principals
var share01Shared = map(filter(sharedPrincipals, p => contains(p.shares, 'share01') && !contains(map(share01Roles, r => r.principalId), p.objectId)), p => { principalId: p.objectId, role: p.shareRole, principalType: p.type, description: '${p.name} (shared folder)' })

param shares = [
  {
    // Folders from azsharestructure/share01.json, share roles from azsharestructure/share01-identity.json +
    // sharedaccess.json.
    name: 'share01'
    // REVIEW: provisioned size in GiB (Premium min 100). Also sets the share's IOPS/throughput. Can be increased
    // later; decreases are limited to once per 24 h.
    quotaGiB: 100
    // No accessTier: Premium shares have none.
    roleAssignments: concat(share01Roles, share01Shared)
  }
]

// Folder trees for createFolders: one entry per share file.
param folderTrees = flatten([
  loadJsonContent('../azsharestructure/share01.json').shares
])

param privateEndpoint = {
  virtualNetworkName: 'vnet-azfileshare-prod-noe-001'
  subnetName: 'snet-pe'
  // REVIEW: free IP in the snet-pe range (10.0.100.64/27; Azure reserves .64-.67). The on-prem DNS record for
  // <storageAccountName>.file.core.windows.net must point here.
  staticIp: '10.0.100.68'
}

// REVIEW: main.bicep output privateDnsZoneIds (connectivity subscription).
param privateDnsZoneId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-connectivity-prod-noe-001/providers/Microsoft.Network/privateDnsZones/privatelink.file.core.windows.net'

// Private endpoint only. Set to true temporarily (together with createFolders) to create folders or run the REST
// permission scripts from outside the VNet.
param enablePublicNetworkAccess = false

// Folders from folderTrees via a deployment script (folders only, no NTFS permissions). Needs public access on.
param createFolders = false

// On: identity-based SMB only; account key and NTLMv2 are disabled. The account needs post-deploy steps
// (admin consent for its storage app, MFA/Conditional Access exclusion): see README.
param enableEntraKerberos = true
param adDomainName = ''
param adDomainGuid = ''
param defaultSharePermission = 'None'

// Optional: SMB share role on every share of the account, e.g. a group for shared devices. NTFS permissions
// still decide per folder.
// param accountRoleAssignments = [
//   {
//     principalId: '00000000-0000-0000-0000-000000000105'
//     role: 'Contributor'
//     principalType: 'Group'
//     description: 'grp-afs-all-users'
//   }
// ]
