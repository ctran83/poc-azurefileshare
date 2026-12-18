metadata description = 'Private endpoint with a pinned IP and a DNS zone group that writes its A record into the private DNS zone.'

param name string
param location string = resourceGroup().location

@description('Resource ID of the target resource, e.g. the storage account.')
param privateLinkServiceId string

@description('Sub-resource, e.g. file, blob.')
param groupId string

param subnetId string

@description('Static IP inside the subnet. Pinned so on-prem DNS records stay valid if the endpoint is recreated.')
param staticIp string

@description('Resource ID of the matching privatelink.* private DNS zone.')
param privateDnsZoneId string

param tags { *: string } = {}

resource pe 'Microsoft.Network/privateEndpoints@2024-07-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    subnet: { id: subnetId }
    customNetworkInterfaceName: '${name}-nic'
    privateLinkServiceConnections: [
      {
        name: name
        properties: {
          privateLinkServiceId: privateLinkServiceId
          groupIds: [groupId]
        }
      }
    ]
    ipConfigurations: [
      {
        name: groupId
        properties: {
          groupId: groupId
          memberName: groupId
          privateIPAddress: staticIp
        }
      }
    ]
  }
}

resource dnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2024-07-01' = {
  parent: pe
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: groupId
        properties: { privateDnsZoneId: privateDnsZoneId }
      }
    ]
  }
}

output id string = pe.id
output name string = pe.name
