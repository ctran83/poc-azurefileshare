metadata description = 'Local network gateway representing the on-premises VPN device.'

type bgpSettingsType = {
  @description('On-premises ASN.')
  asn: int
  @description('BGP peer IP on the on-premises device.')
  bgpPeeringAddress: string
}

param name string
param location string = resourceGroup().location

@description('Public IP of the on-premises VPN device. Set this or fqdn.')
param gatewayIpAddress string = ''

@description('FQDN of the on-premises VPN device. Set this or gatewayIpAddress.')
param fqdn string = ''

@description('On-premises prefixes routed over the tunnel. With BGP, only the BGP peer /32 is needed.')
param addressPrefixes string[] = []

@description('Null means static routing.')
param bgpSettings bgpSettingsType?

param tags { *: string } = {}

resource lng 'Microsoft.Network/localNetworkGateways@2024-07-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    gatewayIpAddress: empty(gatewayIpAddress) ? null : gatewayIpAddress
    fqdn: empty(fqdn) ? null : fqdn
    localNetworkAddressSpace: {
      addressPrefixes: addressPrefixes
    }
    bgpSettings: bgpSettings
  }
}

output id string = lng.id
output name string = lng.name
