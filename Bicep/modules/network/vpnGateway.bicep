metadata description = 'Route-based VPN gateway (AZ SKU) in the hub GatewaySubnet, with its own public IP(s).'

param name string
param location string = resourceGroup().location

@description('Hub virtual network that already contains a subnet named GatewaySubnet.')
param virtualNetworkName string

@description('Non-AZ SKUs (VpnGw1-5) are retired; only AZ SKUs can be created.')
param sku ('VpnGw1AZ' | 'VpnGw2AZ' | 'VpnGw3AZ' | 'VpnGw4AZ' | 'VpnGw5AZ') = 'VpnGw1AZ'

@description('Two gateway instances with one public IP each. The on-premises device must build a tunnel to both.')
param activeActive bool = false

@description('Dynamic routing with on-premises. Off means static routes from the local network gateway prefixes.')
param enableBgp bool = false

@description('Azure-side ASN. Must differ from the on-premises ASN. Ignored when enableBgp is false.')
param asn int = 65515

@description('Set to [] in regions without availability zones.')
param publicIpZones ('1' | '2' | '3')[] = ['1', '2', '3']

param tags { *: string } = {}

// VpnGw1AZ exists only in Generation1; VpnGw4AZ/5AZ only in Generation2.
var generation = sku == 'VpnGw1AZ' ? 'Generation1' : 'Generation2'
var ipConfigNames = activeActive ? ['default', 'activeActive'] : ['default']

resource vnet 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: virtualNetworkName

  resource gatewaySubnet 'subnets' existing = {
    name: 'GatewaySubnet'
  }
}

module publicIps 'publicIpAddress.bicep' = [
  for (ipConfigName, i) in ipConfigNames: {
    params: {
      name: '${name}-pip-${i + 1}'
      location: location
      zones: publicIpZones
      tags: tags
    }
  }
]

resource gateway 'Microsoft.Network/virtualNetworkGateways@2024-07-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    gatewayType: 'Vpn'
    vpnType: 'RouteBased'
    vpnGatewayGeneration: generation
    sku: {
      name: sku
      tier: sku
    }
    activeActive: activeActive
    enableBgp: enableBgp
    bgpSettings: enableBgp ? { asn: asn } : null
    ipConfigurations: [
      for (ipConfigName, i) in ipConfigNames: {
        name: ipConfigName
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          subnet: { id: vnet::gatewaySubnet.id }
          publicIPAddress: { id: publicIps[i].outputs.id }
        }
      }
    ]
  }
}

output id string = gateway.id
output name string = gateway.name
output publicIpAddresses string[] = [for (ipConfigName, i) in ipConfigNames: publicIps[i].outputs.ipAddress]
output bgpAsn int = gateway.properties.?bgpSettings.?asn ?? 0
@description('Comma-separated when active-active.')
output bgpPeeringAddress string = gateway.properties.?bgpSettings.?bgpPeeringAddress ?? ''
