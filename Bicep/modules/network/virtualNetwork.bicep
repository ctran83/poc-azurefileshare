metadata description = 'Virtual network with inline subnets. Used for the hub (connectivity) and the spokes (landing zones).'

type subnetType = {
  @description('Use "GatewaySubnet" for the VPN gateway subnet (/27 or larger, no NSG).')
  name: string
  addressPrefix: string
  networkSecurityGroupId: string?
  routeTableId: string?
  @description('Service to delegate the subnet to, e.g. Microsoft.Web/serverFarms.')
  delegation: string?
  privateEndpointNetworkPolicies: ('Enabled' | 'Disabled' | 'NetworkSecurityGroupEnabled' | 'RouteTableEnabled')?
}

param name string
param location string = resourceGroup().location
param addressPrefixes string[]
param subnets subnetType[] = []

@description('Custom DNS servers. Empty uses Azure-provided DNS.')
param dnsServers string[] = []

param tags { *: string } = {}

resource vnet 'Microsoft.Network/virtualNetworks@2024-07-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: addressPrefixes
    }
    dhcpOptions: empty(dnsServers) ? null : {
      dnsServers: dnsServers
    }
    // Inline subnets keep redeployments idempotent; child subnet resources get removed and re-added.
    subnets: [
      for subnet in subnets: {
        name: subnet.name
        properties: {
          addressPrefix: subnet.addressPrefix
          networkSecurityGroup: subnet.?networkSecurityGroupId == null ? null : { id: subnet.networkSecurityGroupId! }
          routeTable: subnet.?routeTableId == null ? null : { id: subnet.routeTableId! }
          delegations: subnet.?delegation == null
            ? []
            : [
                {
                  name: 'delegation'
                  properties: { serviceName: subnet.delegation! }
                }
              ]
          privateEndpointNetworkPolicies: subnet.?privateEndpointNetworkPolicies
        }
      }
    ]
  }
}

output id string = vnet.id
output name string = vnet.name
output subnetIds { *: string } = toObject(vnet.properties.subnets, s => s.name, s => s.id)
