metadata description = 'Monitoring for Azure Files: email alert when a share has 15 % (percentThreshold) or less of its quota left. Separate from azfileshare.bicep.'

@description('Existing storage account in this resource group.')
param storageAccountName string

@description('Shares to monitor, e.g. share01.')
param shares string[]

@description('Alert when used capacity is at or above this percentage of the quota (85 = 15 % left).')
param percentThreshold int = 85

param emailReceivers string[]

param actionGroupName string
param actionGroupShortName string
param severity int = 2
param tags object = {}

module shareCapacity 'modules/monitoring/shareCapacityAlert.bicep' = {
  name: 'shareCapacityAlert'
  params: {
    storageAccountName: storageAccountName
    shares: shares
    percentThreshold: percentThreshold
    emailReceivers: emailReceivers
    actionGroupName: actionGroupName
    actionGroupShortName: actionGroupShortName
    severity: severity
    tags: tags
  }
}

output actionGroupId string = shareCapacity.outputs.actionGroupId
output alertNames string[] = shareCapacity.outputs.alertNames
