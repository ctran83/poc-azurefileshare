metadata description = 'Network security group. ALZ policy denies spoke subnets without one; never attach to GatewaySubnet.'

param name string
param location string = resourceGroup().location
param securityRules resourceInput<'Microsoft.Network/networkSecurityGroups@2024-07-01'>.properties.securityRules = []
param tags { *: string } = {}

resource nsg 'Microsoft.Network/networkSecurityGroups@2024-07-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    securityRules: securityRules
  }
}

output id string = nsg.id
output name string = nsg.name
