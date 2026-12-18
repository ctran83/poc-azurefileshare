metadata description = 'Email alert per file share when used capacity reaches a percentage of the share quota (PercentFileShareUtilization).'

param storageAccountName string

@description('Share names on the storage account, e.g. share01. One alert per share.')
param shares string[]

@description('Alert when used capacity is at or above this percentage of the quota (85 = 15 % left).')
@minValue(1)
@maxValue(100)
param percentThreshold int = 85

@description('Email addresses that get the alert (fired and resolved).')
@minLength(1)
param emailReceivers string[]

param actionGroupName string

@description('Shown as sender in SMS/voice; max 12 characters.')
@maxLength(12)
param actionGroupShortName string

@allowed([0, 1, 2, 3, 4])
param severity int = 2

param tags object = {}

resource sa 'Microsoft.Storage/storageAccounts@2024-01-01' existing = {
  name: storageAccountName

  resource fileService 'fileServices' existing = {
    name: 'default'
  }
}

resource actionGroup 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: actionGroupName
  location: 'global'
  tags: tags
  properties: {
    groupShortName: actionGroupShortName
    enabled: true
    emailReceivers: [
      for (email, i) in emailReceivers: {
        name: 'email-${i + 1}'
        emailAddress: email
        useCommonAlertSchema: true
      }
    ]
  }
}

resource capacityAlert 'Microsoft.Insights/metricAlerts@2018-03-01' = [
  for s in shares: {
    name: 'alert-${storageAccountName}-${s}-capacity'
    location: 'global'
    tags: tags
    properties: {
      description: 'Share ${s} on ${storageAccountName}: ${100 - percentThreshold} % or less of the quota left (used >= ${percentThreshold} %).'
      severity: severity
      enabled: true
      scopes: [
        sa::fileService.id
      ]
      // Capacity metrics are emitted hourly.
      evaluationFrequency: 'PT1H'
      windowSize: 'PT6H'
      targetResourceType: 'Microsoft.Storage/storageAccounts/fileServices'
      autoMitigate: true
      criteria: {
        'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
        allOf: [
          {
            criterionType: 'StaticThresholdCriterion'
            name: 'PercentFileShareUtilization'
            metricNamespace: 'Microsoft.Storage/storageAccounts/fileServices'
            metricName: 'PercentFileShareUtilization'
            dimensions: [
              {
                name: 'FileShare'
                operator: 'Include'
                values: [
                  s
                ]
              }
            ]
            operator: 'GreaterThanOrEqual'
            threshold: percentThreshold
            timeAggregation: 'Average'
          }
        ]
      }
      actions: [
        {
          actionGroupId: actionGroup.id
        }
      ]
    }
  }
]

output actionGroupId string = actionGroup.id
output alertNames string[] = [for (s, i) in shares: capacityAlert[i].name]
