metadata description = 'Standard, static, zone-redundant public IP (the only kind VPN Gateway AZ SKUs accept).'

param name string
param location string = resourceGroup().location

@description('Set to [] in regions without availability zones (e.g. Norway West).')
param zones ('1' | '2' | '3')[] = ['1', '2', '3']

param tags { *: string } = {}

resource pip 'Microsoft.Network/publicIPAddresses@2024-07-01' = {
  name: name
  location: location
  tags: tags
  zones: empty(zones) ? null : zones
  sku: {
    name: 'Standard'
    tier: 'Regional'
  }
  properties: {
    publicIPAllocationMethod: 'Static'
    publicIPAddressVersion: 'IPv4'
  }
}

output id string = pip.id
output name string = pip.name
output ipAddress string = pip.properties.ipAddress
