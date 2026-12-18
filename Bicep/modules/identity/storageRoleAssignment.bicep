metadata description = 'SMB role on the whole storage account (all shares) for one principal. Used for the ACL admin and for accountRoleAssignments.'

param storageAccountName string
param principalId string
param principalType ('User' | 'Group' | 'ServicePrincipal') = 'User'
param role ('Reader' | 'Contributor' | 'ElevatedContributor') = 'ElevatedContributor'
param description string = 'Storage-account-level SMB permission (ACL admin)'

var roleIds = {
  Reader: 'aba4ae5f-2193-4029-9191-0cb91df5e314' // Storage File Data SMB Share Reader
  Contributor: '0c867c2a-1d8c-454a-a3db-ab2ea1bdc8bb' // Storage File Data SMB Share Contributor
  ElevatedContributor: 'a7264617-510b-434b-a828-9731dc254ea7' // Storage File Data SMB Share Elevated Contributor
}

resource sa 'Microsoft.Storage/storageAccounts@2024-01-01' existing = {
  name: storageAccountName
}

resource ra 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(sa.id, principalId, roleIds[role])
  scope: sa
  properties: {
    principalId: principalId
    principalType: principalType
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleIds[role])
    description: description
  }
}
