metadata description = 'Hub-spoke network: hub VNet + VPN gateway + S2S connections in the connectivity subscription, spoke VNets peered from landing zone subscriptions.'

targetScope = 'subscription'

type hubType = {
  resourceGroupName: string
  virtualNetworkName: string
  addressPrefixes: string[]
  @description('/27 or larger. Cannot be resized while the gateway exists.')
  gatewaySubnetPrefix: string
  dnsServers: string[]?
}

type vpnGatewayType = {
  name: string
  sku: ('VpnGw1AZ' | 'VpnGw2AZ' | 'VpnGw3AZ' | 'VpnGw4AZ' | 'VpnGw5AZ')?
  activeActive: bool?
  enableBgp: bool?
  @description('Azure-side ASN, used only with BGP.')
  asn: int?
  @description('[] in regions without availability zones.')
  publicIpZones: ('1' | '2' | '3')[]?
}

type onPremSiteType = {
  @description('Short site name, used in the local network gateway and connection names.')
  name: string
  @description('On-prem VPN device public IP. Set this or fqdn.')
  gatewayIpAddress: string?
  fqdn: string?
  @description('On-prem ranges (static routing), or only the BGP peer /32 (BGP).')
  addressPrefixes: string[]?
  @description('Set to use BGP for this site. Requires vpnGateway.enableBgp.')
  bgpSettings: {
    asn: int
    bgpPeeringAddress: string
  }?
  @description('Name of the Key Vault secret holding this site\'s pre-shared key.')
  sharedKeySecretName: string
  @description('S2S connection settings (modules/network/vpnConnection.bicep). Omitted fields use the module defaults.')
  connection: {
    connectionProtocol: ('IKEv2' | 'IKEv1')?
    @minValue(9)
    @maxValue(3600)
    dpdTimeoutSeconds: int?
    connectionMode: ('Default' | 'InitiatorOnly' | 'ResponderOnly')?
    @description('For policy-based on-prem devices. Requires exactly one entry in ipsecPolicies.')
    usePolicyBasedTrafficSelectors: bool?
    @description('Custom IKE/IPsec proposal. Empty uses the Azure default set.')
    ipsecPolicies: resourceInput<'Microsoft.Network/connections@2024-07-01'>.properties.ipsecPolicies?
  }?
}

type keyVaultRefType = {
  subscriptionId: string
  resourceGroupName: string
  name: string
}

type spokeType = {
  @description('Landing zone subscription ID.')
  subscriptionId: string
  resourceGroupName: string
  virtualNetworkName: string
  addressPrefixes: string[]
  subnets: {
    name: string
    addressPrefix: string
    securityRules: resourceInput<'Microsoft.Network/networkSecurityGroups@2024-07-01'>.properties.securityRules?
    delegation: string?
    privateEndpointNetworkPolicies: ('Enabled' | 'Disabled' | 'NetworkSecurityGroupEnabled' | 'RouteTableEnabled')?
  }[]
  dnsServers: string[]?
  @description('Default true. False: spoke reaches the hub only, not on-premises.')
  useHubGateway: bool?
}

param location string = deployment().location
param hub hubType
param vpnGateway vpnGatewayType
param onPremSites onPremSiteType[] = []

@description('Key Vault holding the pre-shared keys. Must have enabledForTemplateDeployment = true.')
param keyVault keyVaultRefType

param spokes spokeType[] = []

@description('Central private DNS zones in the hub RG, linked to the hub and every spoke, e.g. privatelink.file.core.windows.net.')
param privateDnsZoneNames string[] = []

param tags { *: string } = {}

var gatewayBgp = vpnGateway.?enableBgp ?? false

resource kv 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: keyVault.name
  scope: resourceGroup(keyVault.subscriptionId, keyVault.resourceGroupName)
}

resource hubRg 'Microsoft.Resources/resourceGroups@2024-03-01' = {
  name: hub.resourceGroupName
  location: location
  tags: tags
}

module hubVnet 'modules/network/virtualNetwork.bicep' = {
  scope: hubRg
  params: {
    name: hub.virtualNetworkName
    location: location
    addressPrefixes: hub.addressPrefixes
    dnsServers: hub.?dnsServers ?? []
    subnets: [
      { name: 'GatewaySubnet', addressPrefix: hub.gatewaySubnetPrefix }
    ]
    tags: tags
  }
}

module vgw 'modules/network/vpnGateway.bicep' = {
  scope: hubRg
  params: {
    name: vpnGateway.name
    location: location
    virtualNetworkName: hubVnet.outputs.name
    sku: vpnGateway.?sku ?? 'VpnGw1AZ'
    activeActive: vpnGateway.?activeActive ?? false
    enableBgp: gatewayBgp
    asn: vpnGateway.?asn ?? 65515
    publicIpZones: vpnGateway.?publicIpZones ?? ['1', '2', '3']
    tags: tags
  }
}

module localGateways 'modules/network/localNetworkGateway.bicep' = [
  for site in onPremSites: {
    scope: hubRg
    params: {
      name: 'lgw-${site.name}'
      location: location
      gatewayIpAddress: site.?gatewayIpAddress ?? ''
      fqdn: site.?fqdn ?? ''
      addressPrefixes: site.?addressPrefixes ?? []
      bgpSettings: gatewayBgp ? site.?bgpSettings : null
      tags: tags
    }
  }
]

module connections 'modules/network/vpnConnection.bicep' = [
  for (site, i) in onPremSites: {
    scope: hubRg
    params: {
      name: 'con-${vpnGateway.name}-to-${site.name}'
      location: location
      virtualNetworkGatewayId: vgw.outputs.id
      localNetworkGatewayId: localGateways[i].outputs.id
      sharedKey: kv.getSecret(site.sharedKeySecretName)
      // BGP only when both the gateway and the site have it, so the three resources cannot disagree.
      enableBgp: gatewayBgp && site.?bgpSettings != null
      connectionProtocol: site.?connection.?connectionProtocol ?? 'IKEv2'
      dpdTimeoutSeconds: site.?connection.?dpdTimeoutSeconds ?? 45
      connectionMode: site.?connection.?connectionMode ?? 'Default'
      usePolicyBasedTrafficSelectors: site.?connection.?usePolicyBasedTrafficSelectors ?? false
      ipsecPolicies: site.?connection.?ipsecPolicies ?? []
      tags: tags
    }
  }
]

module spokeRgs 'modules/resourceGroup.bicep' = [
  for spoke in spokes: {
    scope: subscription(spoke.subscriptionId)
    params: {
      name: spoke.resourceGroupName
      location: location
      tags: tags
    }
  }
]

module spokeNetworks 'modules/network/spokeNetwork.bicep' = [
  for (spoke, i) in spokes: {
    scope: resourceGroup(spoke.subscriptionId, spoke.resourceGroupName)
    params: {
      virtualNetworkName: spoke.virtualNetworkName
      location: location
      addressPrefixes: spoke.addressPrefixes
      subnets: spoke.subnets
      dnsServers: spoke.?dnsServers ?? []
      tags: tags
    }
    dependsOn: [
      spokeRgs[i]
    ]
  }
]

module peerings 'modules/network/hubSpokePeering.bicep' = [
  for (spoke, i) in spokes: {
    scope: hubRg
    params: {
      hubVirtualNetworkId: hubVnet.outputs.id
      spokeVirtualNetworkId: spokeNetworks[i].outputs.virtualNetworkId
      useHubGateway: spoke.?useHubGateway ?? true
    }
    // useRemoteGateways on the spoke side fails until the gateway exists.
    dependsOn: [
      vgw
    ]
  }
]

// Deterministic IDs (not module outputs) so what-if can expand the zone module.
resource hubVnetRef 'Microsoft.Network/virtualNetworks@2024-07-01' existing = {
  name: hub.virtualNetworkName
  scope: hubRg
}

resource spokeVnetRefs 'Microsoft.Network/virtualNetworks@2024-07-01' existing = [
  for spoke in spokes: {
    name: spoke.virtualNetworkName
    scope: resourceGroup(spoke.subscriptionId, spoke.resourceGroupName)
  }
]

var spokeVnetIds = [for (spoke, i) in spokes: spokeVnetRefs[i].id]

module privateDnsZones 'modules/network/privateDnsZone.bicep' = [
  for zoneName in privateDnsZoneNames: {
    scope: hubRg
    params: {
      zoneName: zoneName
      virtualNetworkIds: concat([hubVnetRef.id], spokeVnetIds)
      tags: tags
    }
    dependsOn: [
      hubVnet
      spokeNetworks
    ]
  }
]

output hubVirtualNetworkId string = hubVnet.outputs.id
output vpnGatewayPublicIps string[] = vgw.outputs.publicIpAddresses
output vpnGatewayBgpAsn int = vgw.outputs.bgpAsn
output vpnGatewayBgpPeeringAddress string = vgw.outputs.bgpPeeringAddress
output spokeVirtualNetworkIds string[] = [for (spoke, i) in spokes: spokeNetworks[i].outputs.virtualNetworkId]
output privateDnsZoneIds string[] = [for (zoneName, i) in privateDnsZoneNames: privateDnsZones[i].outputs.id]
