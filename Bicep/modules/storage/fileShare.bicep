metadata description = 'SMB file shares on an existing storage account.'

type shareType = {
  name: string
  quotaGiB: int
  @description('Standard only. Premium shares ignore it.')
  accessTier: ('TransactionOptimized' | 'Hot' | 'Cool')?
}

param storageAccountName string
param shares shareType[]

resource sa 'Microsoft.Storage/storageAccounts@2024-01-01' existing = {
  name: storageAccountName

  resource fileService 'fileServices' existing = {
    name: 'default'
  }
}

resource share 'Microsoft.Storage/storageAccounts/fileServices/shares@2024-01-01' = [
  for s in shares: {
    parent: sa::fileService
    name: s.name
    properties: {
      enabledProtocols: 'SMB'
      shareQuota: s.quotaGiB
      accessTier: s.?accessTier
    }
  }
]

output names string[] = [for (s, i) in shares: share[i].name]
