using '../main.bicep'

// Example: one on-prem site with static routing, one landing zone spoke. Replace every subscription ID, IP address
// and range (REVIEW) before deploying.
//
// Preview, then deploy (from Bicep/):
//   az deployment sub what-if --subscription <connectivity-subscription-id> -l norwayeast \
//     --template-file main.bicep --parameters params/main.bicepparam
//   az deployment sub create --subscription <connectivity-subscription-id> -l norwayeast \
//     --name hubspoke-$(date +%Y%m%d%H%M) --template-file main.bicep --parameters params/main.bicepparam

param location = 'norwayeast'

param tags = {
  environment: 'prod'
  workload: 'connectivity'
  managedBy: 'advania'
}

param hub = {
  resourceGroupName: 'rg-connectivity-prod-noe-001'
  virtualNetworkName: 'vnet-connectivity-prod-noe-001'
  addressPrefixes: ['10.0.0.0/22']
  gatewaySubnetPrefix: '10.0.0.0/26'
}

param vpnGateway = {
  name: 'vgw-prod-noe-001'
  sku: 'VpnGw2AZ'
  activeActive: false
  enableBgp: false
}

param keyVault = {
  // REVIEW: connectivity subscription.
  subscriptionId: '00000000-0000-0000-0000-000000000000'
  resourceGroupName: 'rg-connectivity-prod-noe-001'
  name: 'kv-connectivity-noe-001'
}

param onPremSites = [
  {
    // REVIEW: site name and the public IP of the on-prem VPN device (203.0.113.0/24 is a documentation range).
    name: 'onprem-hq'
    gatewayIpAddress: '203.0.113.10'
    // REVIEW: on-prem ranges routed into the tunnel.
    addressPrefixes: [
      // Office networks
      '10.10.0.0/16'
      '10.20.0.0/16'
      // Remote-access VPN clients
      '10.30.0.0/20'
    ]
    // Key Vault secret name, not the key; main.bicep reads the value with getSecret() at deploy time.
    sharedKeySecretName: 's2svpn-psk-onprem-hq'
    // S2S connection con-<gateway>-to-<site>; must match the on-prem device.
    connection: {
      connectionProtocol: 'IKEv2'
      dpdTimeoutSeconds: 45
      connectionMode: 'Default'
      usePolicyBasedTrafficSelectors: false
      ipsecPolicies: [
        {
          ikeEncryption: 'GCMAES256'
          ikeIntegrity: 'SHA384'
          // DH group 20 = ECP384 in Azure
          dhGroup: 'ECP384'
          ipsecEncryption: 'GCMAES256'
          ipsecIntegrity: 'GCMAES256'
          pfsGroup: 'ECP256'
          saLifeTimeSeconds: 3600
          saDataSizeKilobytes: 102400000
        }
      ]
    }
  }
]

param spokes = [
  {
    // REVIEW: landing zone subscription.
    subscriptionId: '11111111-1111-1111-1111-111111111111'
    resourceGroupName: 'rg-azfileshare-prod-noe-001'
    virtualNetworkName: 'vnet-azfileshare-prod-noe-001'
    addressPrefixes: ['10.0.100.0/24']
    subnets: [
      {
        name: 'snet-app'
        addressPrefix: '10.0.100.0/26'
        securityRules: [
          {
            name: 'Allow-OnPrem-HTTPS'
            properties: {
              priority: 100
              direction: 'Inbound'
              access: 'Allow'
              protocol: 'Tcp'
              // REVIEW: same on-prem ranges as onPremSites (NSGs reject overlapping prefixes).
              sourceAddressPrefixes: [
                // Office networks
                '10.10.0.0/16'
                '10.20.0.0/16'
                // Remote-access VPN clients
                '10.30.0.0/20'
              ]
              sourcePortRange: '*'
              destinationAddressPrefix: 'VirtualNetwork'
              destinationPortRange: '443'
            }
          }
        ]
      }
      {
        name: 'snet-pe'
        addressPrefix: '10.0.100.64/27'
        privateEndpointNetworkPolicies: 'Enabled'
        securityRules: [
          {
            name: 'Allow-SMB-OnPrem-And-Spoke'
            properties: {
              priority: 100
              direction: 'Inbound'
              access: 'Allow'
              protocol: 'Tcp'
              // REVIEW: same on-prem ranges as onPremSites (NSGs reject overlapping prefixes).
              sourceAddressPrefixes: [
                // Office networks
                '10.10.0.0/16'
                '10.20.0.0/16'
                // Remote-access VPN clients
                '10.30.0.0/20'
              ]
              sourcePortRange: '*'
              destinationAddressPrefix: '10.0.100.64/27'
              destinationPortRange: '445'
            }
          }
          {
            name: 'Allow-HTTPS-OnPrem'
            properties: {
              priority: 110
              direction: 'Inbound'
              access: 'Allow'
              protocol: 'Tcp'
              // REVIEW: same on-prem ranges as onPremSites (NSGs reject overlapping prefixes).
              sourceAddressPrefixes: [
                // Office networks
                '10.10.0.0/16'
                '10.20.0.0/16'
                // Remote-access VPN clients
                '10.30.0.0/20'
              ]
              sourcePortRange: '*'
              destinationAddressPrefix: '10.0.100.64/27'
              destinationPortRange: '443'
            }
          }
          {
            name: 'Deny-All-Inbound'
            properties: {
              priority: 4096
              direction: 'Inbound'
              access: 'Deny'
              protocol: '*'
              sourceAddressPrefix: '*'
              sourcePortRange: '*'
              destinationAddressPrefix: '*'
              destinationPortRange: '*'
            }
          }
        ]
      }
    ]
  }
]

param privateDnsZoneNames = [
  'privatelink.file.core.windows.net'
]
