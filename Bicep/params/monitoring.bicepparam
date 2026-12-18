using '../monitoring.bicep'

// Capacity alerts for the shares on the storage account.
//
// Preview, then deploy (from Bicep/):
//   az deployment group what-if --subscription <landing-zone-subscription-id> -g rg-azfileshare-prod-noe-001 \
//     --template-file monitoring.bicep --parameters params/monitoring.bicepparam
//   az deployment group create --subscription <landing-zone-subscription-id> -g rg-azfileshare-prod-noe-001 \
//     --name monitoring-$(date +%Y%m%d%H%M) --template-file monitoring.bicep --parameters params/monitoring.bicepparam

param storageAccountName = 'stafsprodnoe001'

// Same share names as params/azfileshareprem.bicepparam (azsharestructure/<share>.json). Leave out test shares.
param shares = [
  'share01'
]

// Used >= 85 % of the quota = 15 % or less left.
param percentThreshold = 85

// REVIEW: who gets the alert e-mails.
param emailReceivers = [
  'alerts@example.com'
]

param actionGroupName = 'ag-azfileshare-prod-noe-001'
param actionGroupShortName = 'azfileshare'

// 2 = Warning.
param severity = 2

param tags = {
  environment: 'prod'
  workload: 'azfileshare'
  managedBy: 'advania'
}
