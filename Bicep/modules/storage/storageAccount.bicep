metadata description = 'Storage account for SMB file shares behind a private endpoint, with optional public access for testing. Entra Kerberos is optional; when off, clients mount with the account key.'

@minLength(3)
@maxLength(24)
@description('Globally unique, 3-24 lowercase letters and digits.')
param name string

param location string = resourceGroup().location

@description('Standard = StorageV2 (HDD). Premium = FileStorage (SSD).')
param tier ('Standard' | 'Premium') = 'Standard'

@description('Premium supports LRS and ZRS only.')
param redundancy ('LRS' | 'ZRS' | 'GRS' | 'GZRS') = 'ZRS'

@description('Off: no identity-based auth, shared key and NTLMv2 on (key mount). On: Entra Kerberos only, shared key off.')
param enableEntraKerberos bool = false

@description('On-prem AD DNS domain name. Optional; needed to set ACLs from File Explorer. Kerberos only.')
param adDomainName string = ''

@description('On-prem AD domain GUID. Set together with adDomainName. Kerberos only.')
param adDomainGuid string = ''

@description('Share permission for authenticated identities without an RBAC assignment. Kerberos only.')
param defaultSharePermission ('None' | 'StorageFileDataSmbShareReader' | 'StorageFileDataSmbShareContributor' | 'StorageFileDataSmbShareElevatedContributor') = 'None'

@minValue(1)
@maxValue(365)
param shareSoftDeleteDays int = 14

@description('True = public endpoint "Enabled from all networks" (testing). False = private endpoint only.')
param enablePublicNetworkAccess bool = false

param tags { *: string } = {}

var hasAdProperties = !empty(adDomainName) && !empty(adDomainGuid)

resource sa 'Microsoft.Storage/storageAccounts@2024-01-01' = {
  name: name
  location: location
  tags: tags
  kind: tier == 'Premium' ? 'FileStorage' : 'StorageV2'
  sku: {
    name: '${tier}_${redundancy}'
  }
  properties: {
    accessTier: tier == 'Premium' ? null : 'Hot'
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowBlobPublicAccess: false
    allowCrossTenantReplication: false
    allowSharedKeyAccess: !enableEntraKerberos
    defaultToOAuthAuthentication: true
    publicNetworkAccess: enablePublicNetworkAccess ? 'Enabled' : 'Disabled'
    largeFileSharesState: tier == 'Premium' ? null : 'Enabled'
    networkAcls: {
      defaultAction: enablePublicNetworkAccess ? 'Allow' : 'Deny'
      bypass: 'AzureServices'
    }
    encryption: {
      requireInfrastructureEncryption: true
      keySource: 'Microsoft.Storage'
      services: {
        file: { enabled: true, keyType: 'Account' }
        blob: { enabled: true, keyType: 'Account' }
      }
    }
    azureFilesIdentityBasedAuthentication: enableEntraKerberos
      ? {
          directoryServiceOptions: 'AADKERB'
          defaultSharePermission: defaultSharePermission
          activeDirectoryProperties: hasAdProperties
            ? {
                domainName: adDomainName
                domainGuid: adDomainGuid
              }
            : null
        }
      : {
          directoryServiceOptions: 'None'
        }
  }
}

resource fileService 'Microsoft.Storage/storageAccounts/fileServices@2024-01-01' = {
  parent: sa
  name: 'default'
  properties: {
    shareDeleteRetentionPolicy: {
      enabled: true
      days: shareSoftDeleteDays
    }
    protocolSettings: {
      smb: {
        versions: 'SMB3.1.1'
        // NTLMv2 is the key-mount path; removing it is what makes Kerberos the only way in.
        authenticationMethods: enableEntraKerberos ? 'Kerberos' : 'NTLMv2;Kerberos'
        kerberosTicketEncryption: 'AES-256'
        // Windows 10 negotiates AES-128-GCM; AES-256-GCM needs Windows 11 / Server 2022.
        channelEncryption: 'AES-128-GCM;AES-256-GCM'
      }
    }
  }
}

output id string = sa.id
output name string = sa.name
output fileHostName string = '${sa.name}.file.${environment().suffixes.storage}'
