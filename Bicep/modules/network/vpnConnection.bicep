metadata description = 'Site-to-site IPsec connection between the hub VPN gateway and a local network gateway.'

param name string
param location string = resourceGroup().location
param virtualNetworkGatewayId string
param localNetworkGatewayId string

@secure()
@description('Pre-shared key. Pass from Key Vault with getSecret(); never commit it.')
param sharedKey string

param connectionProtocol ('IKEv2' | 'IKEv1') = 'IKEv2'

@description('Requires enableBgp on both the VPN gateway and the local network gateway.')
param enableBgp bool = false

@description('Custom IPsec/IKE policy. Empty uses the Azure default proposal set.')
param ipsecPolicies resourceInput<'Microsoft.Network/connections@2024-07-01'>.properties.ipsecPolicies = []

@description('For policy-based on-premises devices. Requires exactly one entry in ipsecPolicies.')
param usePolicyBasedTrafficSelectors bool = false

@minValue(9)
@maxValue(3600)
param dpdTimeoutSeconds int = 45

param connectionMode ('Default' | 'InitiatorOnly' | 'ResponderOnly') = 'Default'

param tags { *: string } = {}

resource connection 'Microsoft.Network/connections@2024-07-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    connectionType: 'IPsec'
    connectionProtocol: connectionProtocol
    virtualNetworkGateway1: {
      id: virtualNetworkGatewayId
      properties: {}
    }
    localNetworkGateway2: {
      id: localNetworkGatewayId
      properties: {}
    }
    sharedKey: sharedKey
    enableBgp: enableBgp
    ipsecPolicies: ipsecPolicies
    usePolicyBasedTrafficSelectors: usePolicyBasedTrafficSelectors
    dpdTimeoutSeconds: dpdTimeoutSeconds
    connectionMode: connectionMode
  }
}

output id string = connection.id
output name string = connection.name
