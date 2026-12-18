metadata description = 'Share-level SMB permissions: Entra groups to built-in SMB roles, scoped to one share. Folder ACLs are set by scripts/Set-FolderAccessRest.ps1.'

type assignmentType = {
  @description('Object ID of the Entra group (or user/service principal).')
  principalId: string
  role: 'Reader' | 'Contributor' | 'ElevatedContributor'
  principalType: ('Group' | 'User' | 'ServicePrincipal')?
  description: string?
}

param storageAccountName string
param shareName string
param assignments assignmentType[]

var roleIds = {
  Reader: 'aba4ae5f-2193-4029-9191-0cb91df5e314' // Storage File Data SMB Share Reader
  Contributor: '0c867c2a-1d8c-454a-a3db-ab2ea1bdc8bb' // Storage File Data SMB Share Contributor
  ElevatedContributor: 'a7264617-510b-434b-a828-9731dc254ea7' // Storage File Data SMB Share Elevated Contributor
}

// Azure Files checks share-level SMB roles at the data scope .../fileServices/default/fileshares/<share>, not at the
// ARM resource .../fileServices/default/shares/<share>. Role assignments on 'shares' are not honored for SMB access.
#disable-next-line BCP081
resource fileshare 'Microsoft.Storage/storageAccounts/fileServices/fileshares@2024-01-01' existing = {
  name: '${storageAccountName}/default/${shareName}'
}

resource ra 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for a in assignments: {
    name: guid(fileshare.id, a.principalId, roleIds[a.role])
    scope: fileshare
    properties: {
      principalId: a.principalId
      principalType: a.?principalType ?? 'Group'
      roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', roleIds[a.role])
      description: a.?description ?? 'SMB share permission on ${shareName}'
    }
  }
]
