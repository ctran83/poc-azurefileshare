metadata description = 'One direction of a virtual network peering, created on the local VNet in this resource group.'

param localVirtualNetworkName string
param remoteVirtualNetworkId string
param name string = 'peer-to-${last(split(remoteVirtualNetworkId, '/'))}'
param allowForwardedTraffic bool = true

@description('Set on the hub side so spokes can use its VPN gateway.')
param allowGatewayTransit bool = false

@description('Set on the spoke side. The remote VNet must have a gateway and allow gateway transit.')
param useRemoteGateways bool = false

resource localVnet 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: localVirtualNetworkName
}

resource peering 'Microsoft.Network/virtualNetworks/virtualNetworkPeerings@2024-07-01' = {
  parent: localVnet
  name: name
  properties: {
    remoteVirtualNetwork: {
      id: remoteVirtualNetworkId
    }
    allowVirtualNetworkAccess: true
    allowForwardedTraffic: allowForwardedTraffic
    allowGatewayTransit: allowGatewayTransit
    useRemoteGateways: useRemoteGateways
  }
}

output id string = peering.id
output name string = peering.name
