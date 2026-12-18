metadata description = 'Spoke VNet for a landing zone, with one NSG per subnet (ALZ policy requires an NSG on every subnet).'

type spokeSubnetType = {
  name: string
  addressPrefix: string
  @description('NSG rules for this subnet. Empty keeps only the default rules.')
  securityRules: resourceInput<'Microsoft.Network/networkSecurityGroups@2024-07-01'>.properties.securityRules?
  @description('Service to delegate the subnet to, e.g. Microsoft.Web/serverFarms.')
  delegation: string?
  privateEndpointNetworkPolicies: ('Enabled' | 'Disabled' | 'NetworkSecurityGroupEnabled' | 'RouteTableEnabled')?
}

param virtualNetworkName string
param location string = resourceGroup().location
param addressPrefixes string[]
param subnets spokeSubnetType[]

@description('Custom DNS servers. Empty uses Azure-provided DNS.')
param dnsServers string[] = []

param tags { *: string } = {}

module nsgs 'networkSecurityGroup.bicep' = [
  for subnet in subnets: {
    params: {
      name: 'nsg-${virtualNetworkName}-${subnet.name}'
      location: location
      securityRules: subnet.?securityRules ?? []
      tags: tags
    }
  }
]

module vnet 'virtualNetwork.bicep' = {
  params: {
    name: virtualNetworkName
    location: location
    addressPrefixes: addressPrefixes
    dnsServers: dnsServers
    subnets: [
      for (subnet, i) in subnets: {
        name: subnet.name
        addressPrefix: subnet.addressPrefix
        networkSecurityGroupId: nsgs[i].outputs.id
        delegation: subnet.?delegation
        privateEndpointNetworkPolicies: subnet.?privateEndpointNetworkPolicies
      }
    ]
    tags: tags
  }
}

output virtualNetworkId string = vnet.outputs.id
output virtualNetworkName string = vnet.outputs.name
output subnetIds { *: string } = vnet.outputs.subnetIds
