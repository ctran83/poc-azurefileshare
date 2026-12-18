metadata description = 'Creates folders in Azure file shares with a deployment script (Azure CLI, Entra auth). Folders only: NTFS permissions are set by scripts/Set-FolderAccessRest.ps1.'

type folderType = {
  share: string
  @description('Path relative to the share root, levels separated by /.')
  path: string
}

param storageAccountName string
param location string = resourceGroup().location

@description('Parents must come before children; azfileshare.bicep orders them by level.')
param folders folderType[]

param tags { *: string } = {}

var folderLines = join(map(folders, f => '${f.share}|${f.path}'), '\n')

resource sa 'Microsoft.Storage/storageAccounts@2024-01-01' existing = {
  name: storageAccountName
}

resource identity 'Microsoft.ManagedIdentity/userAssignedIdentities@2023-01-31' = {
  name: 'id-${storageAccountName}-folders'
  location: location
  tags: tags
}

// Storage File Data Privileged Contributor: create directories over REST with Entra auth, overriding ACLs.
resource dataRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(sa.id, identity.id, '69566ab7-960f-475b-8e7c-b3118f30c6bd')
  scope: sa
  properties: {
    principalId: identity.properties.principalId
    principalType: 'ServicePrincipal'
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', '69566ab7-960f-475b-8e7c-b3118f30c6bd')
  }
}

resource createFolders 'Microsoft.Resources/deploymentScripts@2023-08-01' = {
  name: 'ds-${storageAccountName}-folders'
  location: location
  tags: tags
  kind: 'AzureCLI'
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${identity.id}': {}
    }
  }
  properties: {
    azCliVersion: '2.63.0'
    // Reruns only when the folder list changes.
    forceUpdateTag: uniqueString(folderLines)
    retentionInterval: 'PT1H'
    cleanupPreference: 'OnSuccess'
    timeout: 'PT30M'
    environmentVariables: [
      { name: 'ACCOUNT', value: storageAccountName }
      { name: 'FOLDERS', value: folderLines }
    ]
    scriptContent: '''
      set -euo pipefail
      count=0
      while IFS='|' read -r share path; do
        [ -z "$share" ] && continue
        # New role assignments can take a few minutes to apply.
        for attempt in 1 2 3 4 5 6 7 8 9 10; do
          if az storage directory create --account-name "$ACCOUNT" --share-name "$share" --name "$path" \
               --auth-mode login --backup-intent --only-show-errors -o none; then
            echo "OK   $share/$path"; count=$((count + 1)); break
          fi
          [ "$attempt" -eq 10 ] && { echo "FAILED $share/$path"; exit 1; }
          echo "retry $attempt for $share/$path"; sleep 30
        done
      done <<< "$FOLDERS"
      echo "{\"foldersEnsured\": $count}" > "$AZ_SCRIPTS_OUTPUT_PATH"
    '''
  }
  dependsOn: [
    dataRole
  ]
}

output foldersEnsured int = createFolders.properties.outputs.foldersEnsured
