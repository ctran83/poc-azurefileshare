metadata description = 'Azure Files for on-prem clients over the S2S VPN: storage account, shares and a private endpoint in the landing zone spoke. Entra Kerberos is optional.'

type shareType = {
  name: string
  quotaGiB: int
  accessTier: ('TransactionOptimized' | 'Hot' | 'Cool')?
  @description('Share-level SMB roles for Entra groups. Applied only when enableEntraKerberos is true.')
  roleAssignments: {
    principalId: string
    role: 'Reader' | 'Contributor' | 'ElevatedContributor'
    principalType: ('Group' | 'User' | 'ServicePrincipal')?
    description: string?
  }[]?
}

type privateEndpointType = {
  @description('Spoke VNet created by main.bicep, in this resource group unless resourceGroupName is set.')
  virtualNetworkName: string
  subnetName: string
  resourceGroupName: string?
  @description('Pinned IP in the subnet; the on-prem DNS record points here.')
  staticIp: string
}

param location string = resourceGroup().location
param storageAccountName string
param tier ('Standard' | 'Premium') = 'Standard'
param redundancy ('LRS' | 'ZRS' | 'GRS' | 'GZRS') = 'ZRS'
param shares shareType[]
param privateEndpoint privateEndpointType

@description('Central privatelink.file zone (main.bicep output privateDnsZoneIds).')
param privateDnsZoneId string

@description('Testing only. True = public endpoint enabled from all networks, in addition to the private endpoint.')
param enablePublicNetworkAccess bool = false

@description('Off: clients mount with the account key (NTLMv2). On: Entra Kerberos, share RBAC, account key disabled.')
param enableEntraKerberos bool = false

@description('Kerberos only. Optional; needed to set ACLs from File Explorer.')
param adDomainName string = ''

@description('Kerberos only. Set together with adDomainName.')
param adDomainGuid string = ''

@description('Kerberos only. Share permission for identities without an RBAC assignment.')
param defaultSharePermission ('None' | 'StorageFileDataSmbShareReader' | 'StorageFileDataSmbShareContributor' | 'StorageFileDataSmbShareElevatedContributor') = 'None'

@description('Kerberos only. Gets Elevated Contributor on all shares to set folder ACLs. Empty = the deploying identity.')
param aclAdminObjectId string = ''

param aclAdminPrincipalType ('User' | 'Group' | 'ServicePrincipal') = 'User'

@description('Kerberos only. SMB share roles on the whole storage account (all shares). NTFS permissions still decide per folder.')
param accountRoleAssignments {
  principalId: string
  role: 'Reader' | 'Contributor' | 'ElevatedContributor'
  principalType: ('Group' | 'User' | 'ServicePrincipal')?
  description: string?
}[] = []

@description('Create the folders from folderTrees for the shares in \'shares\' with a deployment script. Needs enablePublicNetworkAccess = true: the script runs outside the VNet.')
param createFolders bool = false

@description('Folder trees for createFolders: the \'shares\' arrays of azsharestructure/<share>.json (same files as Set-FolderAccessRest.ps1), loaded in the parameter file with loadJsonContent(). Only shares listed in \'shares\' are used.')
param folderTrees object[] = []

param tags { *: string } = {}

// Flattened per level so parents are created before children.
var folderShares = filter(folderTrees, s => contains(map(shares, x => x.name), s.name))
var folderLevel1 = flatten(map(folderShares, s => map(s.?folders ?? [], f1 => { share: s.name, path: f1.name })))
var folderLevel2 = flatten(map(folderShares, s => flatten(map(s.?folders ?? [], f1 => map(f1.?folders ?? [], f2 => { share: s.name, path: '${f1.name}/${f2.name}' })))))
var folderLevel3 = flatten(map(folderShares, s => flatten(map(s.?folders ?? [], f1 => flatten(map(f1.?folders ?? [], f2 => map(f2.?folders ?? [], f3 => { share: s.name, path: '${f1.name}/${f2.name}/${f3.name}' })))))))
var folderLevel4 = flatten(map(folderShares, s => flatten(map(s.?folders ?? [], f1 => flatten(map(f1.?folders ?? [], f2 => flatten(map(f2.?folders ?? [], f3 => map(f3.?folders ?? [], f4 => { share: s.name, path: '${f1.name}/${f2.name}/${f3.name}/${f4.name}' })))))))))
var folderPaths = concat(folderLevel1, folderLevel2, folderLevel3, folderLevel4)

// Existing references compile to deterministic IDs, so what-if can expand the modules that use them.
resource sa 'Microsoft.Storage/storageAccounts@2024-01-01' existing = {
  name: storageAccountName
}

resource peVnet 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: privateEndpoint.virtualNetworkName
  scope: resourceGroup(privateEndpoint.?resourceGroupName ?? resourceGroup().name)

  resource subnet 'subnets' existing = {
    name: privateEndpoint.subnetName
  }
}

module storage 'modules/storage/storageAccount.bicep' = {
  params: {
    name: storageAccountName
    location: location
    tier: tier
    redundancy: redundancy
    enableEntraKerberos: enableEntraKerberos
    adDomainName: adDomainName
    adDomainGuid: adDomainGuid
    defaultSharePermission: defaultSharePermission
    enablePublicNetworkAccess: enablePublicNetworkAccess
    tags: tags
  }
}

module fileShares 'modules/storage/fileShare.bicep' = {
  params: {
    storageAccountName: storageAccountName
    shares: [
      for s in shares: {
        name: s.name
        quotaGiB: s.quotaGiB
        accessTier: tier == 'Premium' ? null : s.?accessTier
      }
    ]
  }
  dependsOn: [
    storage
  ]
}

module pe 'modules/network/privateEndpoint.bicep' = {
  params: {
    name: 'pe-${storageAccountName}-file'
    location: location
    privateLinkServiceId: sa.id
    groupId: 'file'
    subnetId: peVnet::subnet.id
    staticIp: privateEndpoint.staticIp
    privateDnsZoneId: privateDnsZoneId
    tags: tags
  }
  dependsOn: [
    storage
  ]
}

module shareRbac 'modules/identity/shareRoleAssignment.bicep' = [
  for s in (enableEntraKerberos ? shares : []): {
    params: {
      storageAccountName: storageAccountName
      shareName: s.name
      assignments: s.?roleAssignments ?? []
    }
    dependsOn: [
      fileShares
    ]
  }
]

module aclAdmin 'modules/identity/storageRoleAssignment.bicep' = if (enableEntraKerberos) {
  params: {
    storageAccountName: storageAccountName
    principalId: empty(aclAdminObjectId) ? deployer().objectId : aclAdminObjectId
    principalType: aclAdminPrincipalType
  }
  dependsOn: [
    storage
  ]
}

module accountRoles 'modules/identity/storageRoleAssignment.bicep' = [
  for (a, i) in (enableEntraKerberos ? accountRoleAssignments : []): {
    name: 'accountRole-${i}-${uniqueString(a.principalId, a.role)}'
    params: {
      storageAccountName: storageAccountName
      principalId: a.principalId
      principalType: a.?principalType ?? 'Group'
      role: a.role
      description: a.?description ?? 'Storage-account-level SMB permission'
    }
    dependsOn: [
      storage
    ]
  }
]

// Guard in the condition: module params are only evaluated at deploy time, so a fail() there passes what-if and validate.
module folders 'modules/storage/fileShareFolders.bicep' = if (createFolders
  ? (enablePublicNetworkAccess
      ? true
      : fail('createFolders = true needs enablePublicNetworkAccess = true: the deployment script runs outside the VNet.'))
  : false) {
  params: {
    storageAccountName: storageAccountName
    location: location
    folders: folderPaths
    tags: tags
  }
  dependsOn: [
    fileShares
  ]
}

output storageAccountId string = sa.id
output fileHostName string = storage.outputs.fileHostName
output privateEndpointIp string = privateEndpoint.staticIp
@description('On-prem DNS: create this zone with an A record at its apex pointing to privateEndpointIp.')
output onPremDnsRecord string = '${storage.outputs.fileHostName} A ${privateEndpoint.staticIp}'
@description('Kerberos only: app to consent and exclude from MFA Conditional Access.')
output entraAppDisplayName string = enableEntraKerberos ? '[Storage Account] ${storage.outputs.fileHostName}' : ''
output folderPaths string[] = map(folderPaths, f => '${f.share}/${f.path}')
