metadata description = 'Bidirectional hub-spoke peering across subscriptions. Each side deploys into the resource group parsed from its VNet ID.'

@description('Hub VNet resource ID (connectivity subscription).')
param hubVirtualNetworkId string

@description('Spoke VNet resource ID (landing zone subscription).')
param spokeVirtualNetworkId string

@description('Spoke reaches on-premises through the hub VPN gateway. The gateway must already exist.')
param useHubGateway bool = true

var hubParts = split(hubVirtualNetworkId, '/')
var spokeParts = split(spokeVirtualNetworkId, '/')
var hub = {
  subscriptionId: hubParts[2]
  resourceGroup: hubParts[4]
  name: hubParts[8]
}
var spoke = {
  subscriptionId: spokeParts[2]
  resourceGroup: spokeParts[4]
  name: spokeParts[8]
}

// Explicit names: generated names would collide in the hub RG when several spokes peer to it.
module hubToSpoke 'virtualNetworkPeering.bicep' = {
  name: take('peer-${hub.name}-to-${spoke.name}', 64)
  scope: resourceGroup(hub.subscriptionId, hub.resourceGroup)
  params: {
    localVirtualNetworkName: hub.name
    remoteVirtualNetworkId: spokeVirtualNetworkId
    allowGatewayTransit: useHubGateway
  }
}

module spokeToHub 'virtualNetworkPeering.bicep' = {
  name: take('peer-${spoke.name}-to-${hub.name}', 64)
  scope: resourceGroup(spoke.subscriptionId, spoke.resourceGroup)
  params: {
    localVirtualNetworkName: spoke.name
    remoteVirtualNetworkId: hubVirtualNetworkId
    useRemoteGateways: useHubGateway
  }
  dependsOn: [
    hubToSpoke
  ]
}

output hubToSpokePeeringId string = hubToSpoke.outputs.id
output spokeToHubPeeringId string = spokeToHub.outputs.id
