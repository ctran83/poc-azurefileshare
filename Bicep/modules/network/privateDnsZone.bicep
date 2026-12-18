metadata description = 'Private DNS zone linked to VNets. One zone per name per estate: a VNet can link only one zone with a given name.'

@description('e.g. privatelink.file.core.windows.net')
param zoneName string

@description('VNets to link. Auto-registration is off; private endpoints write their own records.')
param virtualNetworkIds string[]

param tags { *: string } = {}

resource zone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: zoneName
  location: 'global'
  tags: tags
}

resource links 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = [
  for vnetId in virtualNetworkIds: {
    parent: zone
    name: 'link-${last(split(vnetId, '/'))}'
    location: 'global'
    tags: tags
    properties: {
      virtualNetwork: { id: vnetId }
      registrationEnabled: false
    }
  }
]

output id string = zone.id
output name string = zone.name
