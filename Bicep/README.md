# Hub-spoke network with S2S VPN, and Azure Files over private endpoint

Bicep modules for a hub VNet with a VPN gateway in the **connectivity** subscription,
a site-to-site connection to on-premises, and peering to spoke VNets in **landing zone** subscriptions.
A second template, `azfileshare.bicep`, puts an Azure file share behind a private endpoint in a spoke so on-prem clients reach it over the tunnel.

```mermaid
flowchart LR
  onprem[On-prem VPN device] -- IPsec S2S --> vgw
  subgraph conn[Connectivity subscription]
    subgraph hub[Hub VNet]
      vgw[VPN gateway<br/>GatewaySubnet]
    end
    lng[Local network gateway]
  end
  subgraph lz1[Landing zone subscription]
    spoke1[Spoke VNet]
  end
  hub <-- peering<br/>gateway transit --> spoke1
```

## Contents

- [Folder structure](#folder-structure)
- [Prerequisites](#prerequisites)
- [Deployment](#deployment)
- [Modules](#modules-modulesnetwork)
- [Deployment order](#deployment-order)
- [main.bicep](#mainbicep)
- [Parameter files](#parameter-files)
- [Module reference](#module-reference)
- [Using the modules directly](#using-the-modules-directly)
- [Validate and deploy](#validate-and-deploy)
- [S2S VPN and network access to the storage account](#s2s-vpn-and-network-access-to-the-storage-account)
- [Azure Files (azfileshare.bicep)](#azure-files-azfilesharebicep)
- [Azure Files permissions and scripts](#azure-files-permissions-and-scripts)
- [Share folders (createFolders)](#share-folders-createfolders)
- [Shares and Entra users](#shares-and-entra-users)
- [Monitoring (monitoring.bicep)](#monitoring-monitoringbicep)
- [Decisions](#decisions)
- [Flags: on vs off](#flags-on-vs-off)
- [Steps outside the IaC](#steps-outside-the-iac)
- [Troubleshooting](#troubleshooting)

## Folder structure

```text
Bicep/
├── README.md
├── azsharestructure.md             # share definitions: folder trees, permissions, Entra users, runbooks
├── restoresoftdelete.md            # step-by-step: restore deleted shares, files and folders (portal, Windows, scripts)
├── docs/images/restore/            # illustrations (SVG) used in restoresoftdelete.md
├── main.bicep                      # subscription scope, deployed to the connectivity subscription
├── azfileshare.bicep               # resource group scope, deployed to the file share landing zone RG
├── monitoring.bicep                # resource group scope: share capacity alerts (email), separate deployment
├── params/
│   ├── main.bicepparam             # static routing, one site, one spoke, central DNS zone (REVIEW placeholders)
│   ├── azfileshareprem.bicepparam  # Premium (SSD, ZRS) account stafsprodnoe001: example share share01 100 GiB, private endpoint .68
│   └── monitoring.bicepparam       # capacity alerts for share01 at 85 % used (15 % left), email
├── azsharestructure/               # share definitions (JSON), one set per share
│   ├── share01.json                # example share: folder tree + permissions, for createFolders (folderTrees) and Set-FolderAccessRest.ps1
│   ├── share01-identity.json       # resolved identities (SID, objectId, shareRole) + cloud-only users for New-EntraUsers.ps1
│   └── sharedaccess.json           # folders shared with another unit (optional), merged by Set-FolderAccessRest.ps1
├── scripts/
│   ├── Complete-EntraKerberosSetup.ps1
│   ├── Set-FolderAccessRest.ps1    # folder permissions + inheritance over REST (Entra login, any OS)
│   ├── Repair-AclInheritance.ps1   # push one folder's permissions down to all subfolders and files (REST, standalone)
│   ├── New-EntraUsers.ps1          # create Entra ID users from identity JSON files
│   ├── Reset-EntraUserPasswords.ps1 # random passphrase per user (-Csv required, writes <share>-identitypass.csv) or one user with own password
│   ├── Add-EntraGroupMembers.ps1   # add the users of identity JSON files to a group (-Group required)
│   └── Set-ShareDriveMapping.ps1   # Intune logon script template: map one share to a drive letter + Start menu shortcut once mapped
└── modules/
    ├── resourceGroup.bicep         # subscription scope
    ├── network/
    │   ├── virtualNetwork.bicep
    │   ├── networkSecurityGroup.bicep
    │   ├── publicIpAddress.bicep
    │   ├── vpnGateway.bicep
    │   ├── localNetworkGateway.bicep
    │   ├── vpnConnection.bicep
    │   ├── virtualNetworkPeering.bicep
    │   ├── hubSpokePeering.bicep
    │   ├── spokeNetwork.bicep
    │   ├── privateDnsZone.bicep
    │   └── privateEndpoint.bicep
    ├── storage/
    │   ├── storageAccount.bicep
    │   ├── fileShare.bicep
    │   └── fileShareFolders.bicep  # folders via deployment script (no permissions)
    ├── monitoring/
    │   └── shareCapacityAlert.bicep # action group (email) + metric alert per share on PercentFileShareUtilization
    └── identity/
        ├── shareRoleAssignment.bicep # SMB share roles, scope fileServices/default/fileshares/<share>
        └── storageRoleAssignment.bicep
```

## Prerequisites

- Azure CLI with Bicep CLI (built and verified with Bicep `0.49.2`).
- Deployment identity has **Contributor** (or a custom role with resource group, network and deployment write) on the connectivity subscription and on every landing zone subscription listed in `spokes`. `main.bicep` creates the resource groups and writes peerings on both sides.
- An existing Key Vault holding one pre-shared key secret per on-prem site:
  - `enabledForTemplateDeployment` set to `true`;
  - deployment identity has `Microsoft.KeyVault/vaults/deploy/action` on the vault (included in Contributor and Owner).
- From the on-prem network team: VPN device public IP (or FQDN), on-prem address ranges, supported IKE/IPsec proposals, BGP ASN and peer IP if BGP is used.
- A non-overlapping address plan. Example:

| Network         | Range                              | Notes                                                                                                 |
| --------------- | ---------------------------------- | ----------------------------------------------------------------------------------------------------- |
| Hub VNet        | `10.0.0.0/22`                      |                                                                                                       |
| `GatewaySubnet` | `10.0.0.0/26`                      | /27 minimum; /26 leaves room for ExpressRoute coexistence. Resizing later means deleting the gateway. |
| Spoke 1         | `10.1.0.0/24`                      | One range per landing zone                                                                            |
| On-prem         | `10.10.0.0/16` (example)           | Must not overlap any Azure range                                                                      |

## Deployment

End-to-end deployment code. Run from the `Bicep/` folder. Steps 1 and 2 are one-time. Replace the placeholders (**REVIEW**) with your own values.

```bash
cd Bicep

CONN_SUB=<connectivity-subscription-id>     # connectivity
LZ_SUB=<landing-zone-subscription-id>       # landing zone (file share)
LOCATION=norwayeast
HUB_RG=rg-connectivity-prod-noe-001
LZ_RG=rg-azfileshare-prod-noe-001
KV=kv-connectivity-noe-001
```

### 1. Key Vault and pre-shared key (one-time)

```bash
az account set --subscription $CONN_SUB
az group create -n $HUB_RG -l $LOCATION
az keyvault create -n $KV -g $HUB_RG -l $LOCATION \
  --enable-rbac-authorization true --enabled-for-template-deployment true --enable-purge-protection true

# Assign by object ID: Conditional Access may block Microsoft Graph for the CLI, and then --assignee <upn> fails
az role assignment create --role "Key Vault Secrets Officer" \
  --assignee-object-id <your-object-id> --assignee-principal-type User \
  --scope "$(az keyvault show -n $KV -g $HUB_RG --query id -o tsv)"

# Wait a few minutes for the role, then store the PSK without echoing it (name = sharedKeySecretName)
read -rs PSK && az keyvault secret set --vault-name $KV -n s2svpn-psk-onprem-hq --value "$PSK" -o none; unset PSK
az keyvault secret show --vault-name $KV -n s2svpn-psk-onprem-hq --query "{id:id, enabled:attributes.enabled}"
```

### 2. Compile (every change)

```bash
for f in main.bicep azfileshare.bicep modules/*.bicep modules/*/*.bicep; do
  az bicep build --file "$f" --stdout > /dev/null || echo "FAILED: $f"
done
for p in params/*.bicepparam; do az bicep build-params --file "$p" --stdout > /dev/null || echo "FAILED: $p"; done
```

Read the warnings, not only the exit code. Compiling does not catch everything: values Azure validates at deploy time (for example an IPsec DH group, see `vpnConnection.bicep` in the module reference) only fail in preflight.

### 3. Hub, VPN and spokes (main.bicep)

```bash
# Preview
az deployment sub what-if --subscription $CONN_SUB --location $LOCATION \
  --template-file main.bicep --parameters params/main.bicepparam

# Deploy (first run: the VPN gateway alone can take 45 minutes or more)
DEPLOY=hubspoke-$(date +%Y%m%d%H%M)
az deployment sub create --subscription $CONN_SUB --location $LOCATION --name $DEPLOY \
  --template-file main.bicep --parameters params/main.bicepparam

# Outputs: gateway IP for the on-prem team, zone ID for azfileshareprem.bicepparam
az deployment sub show --subscription $CONN_SUB --name $DEPLOY \
  --query "properties.outputs.{vpnIps:vpnGatewayPublicIps.value, dnsZones:privateDnsZoneIds.value}"
```

How to read the `main.bicep` what-if:

| You see                                                                                                                 | Meaning                                                                                                                                                                |
| ----------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `Create` privateDnsZones + 2 virtualNetworkLinks, `Modify` NSG on `snet-pe`                                             | Intended changes                                                                                                                                                       |
| `Modify` on the gateway / public IP with `Delete` of `ddosSettings`, `vpnStack`, `zones`, `bgpSettings.asn` and similar | Noise: properties Azure fills in that the template does not set; nothing is removed                                                                                    |
| `Delete properties.virtualNetworkPeerings` on the hub VNet                                                              | The VNet template does not list peerings; the same deployment re-applies both peerings right after. Expect at most a short blip, so deploy outside business hours      |
| Connection, spoke VNet and peerings missing from the list                                                               | What-if skips modules that take another module's output ([arm-template-whatif #157](https://github.com/Azure/arm-template-whatif/issues/157)); they are still deployed |

Give the on-prem team: the gateway IP from the outputs, the Azure ranges (`10.0.0.0/22`, `10.0.100.0/24`), the PSK (from Key Vault, out of band) and the `connection` block (protocol, IPsec policy, DPD) in `params/main.bicepparam`.

### 4. Azure Files (azfileshare.bicep)

```bash
# Pre-check: main.bicep must have completed; the zone must exist or the private endpoint fails
az network private-dns zone show --subscription $CONN_SUB -g $HUB_RG -n privatelink.file.core.windows.net --query id -o tsv

# Preview: expect Create for storage account, fileServices, share, private endpoint, DNS zone group
# With createFolders = true also: managed identity, its role assignment and the deployment script
az deployment group what-if --subscription $LZ_SUB -g $LZ_RG \
  --template-file azfileshare.bicep --parameters params/azfileshareprem.bicepparam

az deployment group create --subscription $LZ_SUB -g $LZ_RG --name azfileshare-$(date +%Y%m%d%H%M) \
  --template-file azfileshare.bicep --parameters params/azfileshareprem.bicepparam
```

This what-if is complete: every module gets deterministic IDs, so nothing is skipped.

### 5. Before the first mount (outside Azure)

| Step                                                                                                                                                                                                            | Who                  |
| --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | -------------------- |
| Configure the VPN device: peer = gateway IP, PSK, IPsec policy, Azure ranges                                                                                                                                    | On-prem network team |
| Route `10.0.100.0/24` into the tunnel and allow TCP 445 to `10.0.100.68`                                                                                                                                        | On-prem network team |
| Kerberos off only: hand the storage key to clients securely ([key mount](#enableentrakerberos-off-vs-on)). Kerberos on (as in the parameter file): see [Steps outside the IaC (Azure Files)](#steps-outside-the-iac-azure-files) | Platform team        |

### 6. Verify

```bash
# Tunnel and peering
az network vpn-connection show --subscription $CONN_SUB -g $HUB_RG -n con-vgw-prod-noe-001-to-onprem-hq --query connectionStatus
az network vnet peering list --subscription $LZ_SUB -g $LZ_RG --vnet-name vnet-azfileshare-prod-noe-001 \
  --query "[].{name:name, state:peeringState, remoteGw:useRemoteGateways}" -o table

# Private endpoint and DNS record in the central zone
az network private-endpoint show --subscription $LZ_SUB -g $LZ_RG -n pe-stafsprodnoe001-file \
  --query "customDnsConfigs[].{fqdn:fqdn, ip:ipAddresses[0]}"
```

```powershell
# From an on-prem client
Resolve-DnsName stafsprodnoe001.file.core.windows.net               # 10.0.100.68
Test-NetConnection stafsprodnoe001.file.core.windows.net -Port 445  # TcpTestSucceeded : True
net use Z: \\stafsprodnoe001.file.core.windows.net\share01
```

### 7. When a deployment fails

```bash
# Latest deployments and their state
az deployment sub list --subscription $CONN_SUB \
  --query "sort_by([?starts_with(name,'hubspoke-')], &properties.timestamp)[-3:].{name:name, state:properties.provisioningState}" -o table

# The failed operations with the real error (nested deployments carry it in details)
az deployment operation sub list --subscription $CONN_SUB --name <deployment-name> \
  --query "[?properties.provisioningState=='Failed'].{target:properties.targetResource.resourceName, error:properties.statusMessage.error}" -o json

# Same for azfileshare.bicep
az deployment operation group list --subscription $LZ_SUB -g $LZ_RG --name <deployment-name> \
  --query "[?properties.provisioningState=='Failed'].{target:properties.targetResource.resourceName, error:properties.statusMessage.error}" -o json
```

Fix, compile, preview, redeploy with a new `--name`. Deployments are incremental: resources that already succeeded are left as they are.

### Adding a landing zone later

Append an entry to `spokes` in `params/main.bicepparam` and redeploy `main.bicep`. The new spoke is created, peered and linked to the central DNS zones; existing resources are updated in place.

## Modules (`modules/network`)

| Module                        | Scope        | Purpose                                                                            |
| ----------------------------- | ------------ | ---------------------------------------------------------------------------------- |
| `virtualNetwork.bicep`        | RG           | VNet with inline subnets. Hub needs a subnet named `GatewaySubnet`, /27 or larger. |
| `networkSecurityGroup.bicep`  | RG           | NSG for spoke subnets. Never attach one to `GatewaySubnet`.                        |
| `publicIpAddress.bicep`       | RG           | Standard, static, zone-redundant IP. Called by `vpnGateway`.                       |
| `vpnGateway.bicep`            | RG           | Route-based AZ-SKU gateway plus its public IP(s).                                  |
| `localNetworkGateway.bicep`   | RG           | On-premises device IP/FQDN, prefixes, optional BGP.                                |
| `vpnConnection.bicep`         | RG           | IPsec connection, `@secure()` PSK, optional custom IPsec policy.                   |
| `virtualNetworkPeering.bicep` | RG           | One direction of a peering.                                                        |
| `hubSpokePeering.bicep`       | any RG       | Both directions across subscriptions; scopes are parsed from the VNet IDs.         |
| `spokeNetwork.bicep`          | RG           | Spoke VNet with one NSG per subnet (`nsg-<vnet>-<subnet>`).                        |
| `privateDnsZone.bicep`        | RG           | Private DNS zone linked to a list of VNets.                                        |
| `privateEndpoint.bicep`       | RG           | Private endpoint with a pinned IP and a DNS zone group.                            |
| `../resourceGroup.bicep`      | subscription | Resource group in any subscription.                                                |

## Deployment order

`main.bicep` handles the order through dependencies; the diagram shows what it does.

```mermaid
flowchart LR
  subgraph conn[Connectivity subscription]
    A[virtualNetwork<br/>hub] --> B[vpnGateway]
    C[localNetworkGateway] --> D[vpnConnection]
    B --> D
  end
  subgraph lz[Landing zone subscription]
    E[networkSecurityGroup] --> F[virtualNetwork<br/>spoke]
  end
  B --> G[hubSpokePeering]
  F --> G
```

1. Hub resource group, hub VNet with `GatewaySubnet`.
2. VPN gateway. Creation can take 45 minutes or more.
3. Local network gateway and S2S connection per on-prem site.
4. Per landing zone: resource group, NSG(s), spoke VNet (runs in parallel with 1–3).
5. Per landing zone: `hubSpokePeering`, after the gateway. The spoke side sets `useRemoteGateways`, which fails if the hub gateway does not exist yet.

## main.bicep

`targetScope = 'subscription'`. Deploy it to the **connectivity** subscription; it reaches into landing zone subscriptions through module scopes.

### Parameters

| Parameter             | Type               | Default             | Description                                                                |
| --------------------- | ------------------ | ------------------- | -------------------------------------------------------------------------- |
| `location`            | string             | deployment location | Region for every resource                                                  |
| `hub`                 | `hubType`          | required            | Hub RG and VNet                                                            |
| `vpnGateway`          | `vpnGatewayType`   | required            | Gateway settings                                                           |
| `onPremSites`         | `onPremSiteType[]` | `[]`                | One local network gateway + connection per site                            |
| `keyVault`            | `keyVaultRefType`  | required            | Vault holding the pre-shared keys                                          |
| `spokes`              | `spokeType[]`      | `[]`                | Landing zone VNets to create and peer                                      |
| `privateDnsZoneNames` | string[]           | `[]`                | Central private DNS zones in the hub RG, linked to the hub and every spoke |
| `tags`                | `{ *: string }`    | `{}`                | Applied to every resource and resource group                               |

`hubType`:

| Field                 | Required | Description            |
| --------------------- | -------- | ---------------------- |
| `resourceGroupName`   | yes      | Created if missing     |
| `virtualNetworkName`  | yes      |                        |
| `addressPrefixes`     | yes      | Hub address space      |
| `gatewaySubnetPrefix` | yes      | /27 or larger          |
| `dnsServers`          | no       | Custom DNS for the hub |

`vpnGatewayType`:

| Field           | Required | Default         | Description                                  |
| --------------- | -------- | --------------- | -------------------------------------------- |
| `name`          | yes      |                 | Gateway name; also prefixes connection names |
| `sku`           | no       | `VpnGw1AZ`      | `VpnGw1AZ`…`VpnGw5AZ`                        |
| `activeActive`  | no       | `false`         |                                              |
| `enableBgp`     | no       | `false`         |                                              |
| `asn`           | no       | `65515`         | Azure-side ASN                               |
| `publicIpZones` | no       | `['1','2','3']` | `[]` in regions without zones                |

`onPremSiteType`:

| Field                       | Required       | Description                                                         |
| --------------------------- | -------------- | ------------------------------------------------------------------- |
| `name`                      | yes            | Short site name → `lgw-<name>`, `con-<gateway>-to-<name>`           |
| `gatewayIpAddress` / `fqdn` | one of them    | On-prem VPN device address                                          |
| `addressPrefixes`           | static routing | On-prem ranges; with BGP only the BGP peer `/32`                    |
| `bgpSettings`               | BGP only       | `{ asn, bgpPeeringAddress }`; ignored unless `vpnGateway.enableBgp` |
| `sharedKeySecretName`       | yes            | Key Vault secret name for this site's PSK                           |
| `connection`                | no             | S2S connection settings, see below                                  |

`onPremSiteType.connection` (maps to [vpnConnection.bicep](modules/network/vpnConnection.bicep); the connection is named `con-<gateway>-to-<site>`):

| Field                            | Default   | Description                                                                                  |
| -------------------------------- | --------- | -------------------------------------------------------------------------------------------- |
| `connectionProtocol`             | `IKEv2`   | `IKEv2` or `IKEv1`                                                                           |
| `dpdTimeoutSeconds`              | `45`      | Dead peer detection, 9–3600                                                                  |
| `connectionMode`                 | `Default` | `Default`, `InitiatorOnly`, `ResponderOnly`                                                  |
| `usePolicyBasedTrafficSelectors` | `false`   | For policy-based on-prem devices; needs exactly one `ipsecPolicies` entry                    |
| `ipsecPolicies`                  | `[]`      | Custom IKE/IPsec proposal; `[]` = Azure defaults. Allowed values under `vpnConnection.bicep` |

`enableBgp` and the PSK are not in this block: BGP is derived from the gateway and the site, the PSK comes from `sharedKeySecretName`.

BGP on a connection is enabled only when the gateway has `enableBgp` **and** the site has `bgpSettings`, so the gateway, local network gateway and connection cannot disagree.

`keyVaultRefType`: `subscriptionId`, `resourceGroupName`, `name`.

`spokeType`:

| Field                | Required | Description                                                                                                              |
| -------------------- | -------- | ------------------------------------------------------------------------------------------------------------------------ |
| `subscriptionId`     | yes      | Landing zone subscription                                                                                                |
| `resourceGroupName`  | yes      | Created if missing                                                                                                       |
| `virtualNetworkName` | yes      |                                                                                                                          |
| `addressPrefixes`    | yes      | Must not overlap hub, other spokes or on-prem                                                                            |
| `subnets`            | yes      | `{ name, addressPrefix, securityRules?, delegation?, privateEndpointNetworkPolicies? }[]`; every subnet gets its own NSG |
| `dnsServers`         | no       | Custom DNS for the spoke                                                                                                 |
| `useHubGateway`      | no       | Default `true`; `false` = no on-prem route for this spoke                                                                |

### Outputs

| Output                        | Description                                                                              |
| ----------------------------- | ---------------------------------------------------------------------------------------- |
| `hubVirtualNetworkId`         | Hub VNet resource ID                                                                     |
| `vpnGatewayPublicIps`         | Give these to the on-prem team (two when active-active)                                  |
| `vpnGatewayBgpAsn`            | Azure ASN, `0` without BGP                                                               |
| `vpnGatewayBgpPeeringAddress` | Azure BGP peer IP(s), empty without BGP                                                  |
| `spokeVirtualNetworkIds`      | Spoke VNet IDs, in `spokes` order                                                        |
| `privateDnsZoneIds`           | Zone IDs, in `privateDnsZoneNames` order; pass the file zone to `azfileshareprem.bicepparam` |

The DNS zones are central on purpose: a VNet can link only one zone with a given name, so a `privatelink.file` zone per workload would collide as soon as a second workload needs one.

## Parameter files

[params/main.bicepparam](params/main.bicepparam) is the example parameter file: static routing, `VpnGw2AZ` active-standby, one on-prem site by IP with a pinned IPsec policy (IKE GCMAES256/SHA384/DHGroup20, IPsec GCMAES256/ECP256), one spoke with an app subnet and a private endpoint subnet (`snet-pe`: SMB 445 allowed from on-prem and the spoke, all other inbound denied), and the central `privatelink.file.core.windows.net` zone.

One file is used per deployment. For more environments, copy it (e.g. `params/test.bicepparam`), keep `using '../main.bicep'` on the first line, and change the values.

Common variations:

| Want                       | Change                                                                                                                                      |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------- |
| Active-active              | `vpnGateway.activeActive: true`; on-prem device builds a tunnel to each IP in `vpnGatewayPublicIps`                                         |
| BGP                        | `vpnGateway.enableBgp: true`; add `bgpSettings: { asn, bgpPeeringAddress }` to the site and set its `addressPrefixes` to the BGP peer `/32` |
| On-prem device by DNS name | Replace `gatewayIpAddress` with `fqdn`                                                                                                      |
| Another landing zone       | Append an entry to `spokes`                                                                                                                 |

## Module reference

All modules take `location` (default: resource group location) and, except the peering modules, `tags` (`{ *: string }`, default `{}`).

### virtualNetwork.bicep

| Parameter         | Type           | Default  | Description                   |
| ----------------- | -------------- | -------- | ----------------------------- |
| `name`            | string         | required | VNet name                     |
| `addressPrefixes` | string[]       | required | Address space                 |
| `subnets`         | `subnetType[]` | `[]`     | Subnets, see below            |
| `dnsServers`      | string[]       | `[]`     | Custom DNS; empty = Azure DNS |

`subnetType`:

| Field                            | Required | Description                                                               |
| -------------------------------- | -------- | ------------------------------------------------------------------------- |
| `name`                           | yes      | `GatewaySubnet` for the gateway                                           |
| `addressPrefix`                  | yes      | Subnet CIDR                                                               |
| `networkSecurityGroupId`         | no       | NSG resource ID                                                           |
| `routeTableId`                   | no       | Route table resource ID                                                   |
| `delegation`                     | no       | Service name, e.g. `Microsoft.Web/serverFarms`                            |
| `privateEndpointNetworkPolicies` | no       | `Enabled`, `Disabled`, `NetworkSecurityGroupEnabled`, `RouteTableEnabled` |

Outputs: `id`, `name`, `subnetIds` (object: subnet name → ID, e.g. `vnet.outputs.subnetIds.GatewaySubnet`).

Subnets are declared inline so redeploying the VNet does not remove and recreate them.

### networkSecurityGroup.bicep

| Parameter       | Type                                        | Default  | Description                                 |
| --------------- | ------------------------------------------- | -------- | ------------------------------------------- |
| `name`          | string                                      | required | NSG name                                    |
| `securityRules` | NSG `securityRules` (resource-derived type) | `[]`     | Same shape as the ARM `securityRules` array |

Outputs: `id`, `name`.

### publicIpAddress.bicep

| Parameter | Type                    | Default         | Description                                |
| --------- | ----------------------- | --------------- | ------------------------------------------ |
| `name`    | string                  | required        | Public IP name                             |
| `zones`   | (`'1'`\|`'2'`\|`'3'`)[] | `['1','2','3']` | `[]` in regions without availability zones |

Always Standard SKU, Static, IPv4. Outputs: `id`, `name`, `ipAddress`.

### vpnGateway.bicep

| Parameter            | Type                  | Default         | Description                                                           |
| -------------------- | --------------------- | --------------- | --------------------------------------------------------------------- |
| `name`               | string                | required        | Gateway name; public IPs are named `<name>-pip-1`, `<name>-pip-2`     |
| `virtualNetworkName` | string                | required        | Hub VNet in the same RG, must contain `GatewaySubnet`                 |
| `sku`                | `VpnGw1AZ`…`VpnGw5AZ` | `VpnGw1AZ`      | Generation is derived: `VpnGw1AZ` → Generation1, others → Generation2 |
| `activeActive`       | bool                  | `false`         | Two instances, two public IPs                                         |
| `enableBgp`          | bool                  | `false`         | Dynamic routing                                                       |
| `asn`                | int                   | `65515`         | Azure-side ASN, used only with BGP                                    |
| `publicIpZones`      | zones[]               | `['1','2','3']` | Passed to the public IPs                                              |

Outputs: `id`, `name`, `publicIpAddresses` (string[]), `bgpAsn` (0 without BGP), `bgpPeeringAddress` (comma-separated when active-active, empty without BGP).

SKU sizing (from Microsoft Learn):

| SKU             | S2S tunnels | Aggregate throughput |
| --------------- | ----------- | -------------------- |
| VpnGw1AZ        | 30          | 650 Mbps             |
| VpnGw2AZ (Gen2) | 30          | 1.25 Gbps            |
| VpnGw3AZ (Gen2) | 30          | 2.5 Gbps             |
| VpnGw4AZ        | 100         | 5 Gbps               |
| VpnGw5AZ        | 100         | 10 Gbps              |

### localNetworkGateway.bicep

| Parameter          | Type                                       | Default  | Description                                               |
| ------------------ | ------------------------------------------ | -------- | --------------------------------------------------------- |
| `name`             | string                                     | required | LNG name                                                  |
| `gatewayIpAddress` | string                                     | `''`     | On-prem device public IP. Set this **or** `fqdn`          |
| `fqdn`             | string                                     | `''`     | On-prem device FQDN                                       |
| `addressPrefixes`  | string[]                                   | `[]`     | On-prem ranges (static), or only the BGP peer `/32` (BGP) |
| `bgpSettings`      | `{ asn: int, bgpPeeringAddress: string }?` | `null`   | On-prem ASN and BGP peer IP                               |

Outputs: `id`, `name`.

The on-prem ASN must differ from the Azure ASN and must not be one Azure reserves (65515, 65517–65520, 8074, 8075, 12076).

### vpnConnection.bicep

| Parameter                 | Type                                               | Default  | Description                           |
| ------------------------- | -------------------------------------------------- | -------- | ------------------------------------- |
| `name`                    | string                                             | required | Connection name                       |
| `virtualNetworkGatewayId` | string                                             | required | From `vpnGateway.outputs.id`          |
| `localNetworkGatewayId`   | string                                             | required | From `localNetworkGateway.outputs.id` |
| `sharedKey`               | secure string                                      | required | PSK, pass with `getSecret()`          |
| `connectionProtocol`      | `IKEv2` \| `IKEv1`                                 | `IKEv2`  |                                       |
| `enableBgp`               | bool                                               | `false`  | Must match gateway and LNG            |
| `ipsecPolicies`           | connection `ipsecPolicies` (resource-derived type) | `[]`     | Empty = Azure default proposals       |

The resource type accepts any string, so a wrong value compiles and only fails in preflight. Values Azure accepts for a custom policy:

| Field               | Allowed                                                               |
| ------------------- | --------------------------------------------------------------------- |
| `ikeEncryption`     | `GCMAES256`, `GCMAES128`, `AES256`, `AES128`                          |
| `ikeIntegrity`      | `SHA384`, `SHA256`                                                    |
| `dhGroup`           | `ECP384` (group 20), `ECP256` (group 19), `DHGroup24`, `DHGroup14`    |
| `ipsecEncryption`   | `GCMAES256`, `GCMAES128`, `AES256`, `AES128`, `None`                  |
| `ipsecIntegrity`    | `GCMAES256`, `GCMAES128`, `SHA256` (GCM must match `ipsecEncryption`) |
| `pfsGroup`          | `ECP384`, `ECP256`, `PFS24`, `PFS14`, `None`                          |
| `saLifeTimeSeconds` | 300 or more                                                           |

Azure names DH groups 19 and 20 `ECP256` and `ECP384`; `DHGroup20` does not exist and fails preflight.
| `usePolicyBasedTrafficSelectors` | bool | `false` | For policy-based on-prem devices; needs exactly one `ipsecPolicies` entry |
| `dpdTimeoutSeconds` | int (9–3600) | `45` | Dead peer detection timeout |
| `connectionMode` | `Default` \| `InitiatorOnly` \| `ResponderOnly` | `Default` | |

Outputs: `id`, `name`.

### virtualNetworkPeering.bicep

| Parameter                 | Type   | Default                      | Description                         |
| ------------------------- | ------ | ---------------------------- | ----------------------------------- |
| `localVirtualNetworkName` | string | required                     | VNet in the deployment RG           |
| `remoteVirtualNetworkId`  | string | required                     | Full resource ID of the remote VNet |
| `name`                    | string | `peer-to-<remote VNet name>` | Peering name                        |
| `allowForwardedTraffic`   | bool   | `true`                       |                                     |
| `allowGatewayTransit`     | bool   | `false`                      | Hub side                            |
| `useRemoteGateways`       | bool   | `false`                      | Spoke side                          |

Outputs: `id`, `name`.

### hubSpokePeering.bicep

| Parameter               | Type   | Default  | Description                                                        |
| ----------------------- | ------ | -------- | ------------------------------------------------------------------ |
| `hubVirtualNetworkId`   | string | required | Hub VNet ID (connectivity subscription)                            |
| `spokeVirtualNetworkId` | string | required | Spoke VNet ID (landing zone subscription)                          |
| `useHubGateway`         | bool   | `true`   | Sets `allowGatewayTransit` on hub and `useRemoteGateways` on spoke |

Subscription and resource group for each side are parsed from the IDs, so it can be deployed from any resource group. Hub-to-spoke is created first, then spoke-to-hub. Outputs: `hubToSpokePeeringId`, `spokeToHubPeeringId`.

### spokeNetwork.bicep

| Parameter            | Type                | Default  | Description                                                                             |
| -------------------- | ------------------- | -------- | --------------------------------------------------------------------------------------- |
| `virtualNetworkName` | string              | required | Spoke VNet name                                                                         |
| `addressPrefixes`    | string[]            | required | Address space                                                                           |
| `subnets`            | `spokeSubnetType[]` | required | `{ name, addressPrefix, securityRules?, delegation?, privateEndpointNetworkPolicies? }` |
| `dnsServers`         | string[]            | `[]`     | Custom DNS                                                                              |

Creates `nsg-<vnet>-<subnet>` per subnet and attaches it. Outputs: `virtualNetworkId`, `virtualNetworkName`, `subnetIds`.

### privateDnsZone.bicep

| Parameter           | Type     | Default  | Description                                               |
| ------------------- | -------- | -------- | --------------------------------------------------------- |
| `zoneName`          | string   | required | e.g. `privatelink.file.core.windows.net`                  |
| `virtualNetworkIds` | string[] | required | VNets to link (`link-<vnet name>`), auto-registration off |

Outputs: `id`, `name`.

### privateEndpoint.bicep

| Parameter              | Type   | Default  | Description                                                |
| ---------------------- | ------ | -------- | ---------------------------------------------------------- |
| `name`                 | string | required | NIC is named `<name>-nic`                                  |
| `privateLinkServiceId` | string | required | Target resource ID                                         |
| `groupId`              | string | required | Sub-resource, e.g. `file`                                  |
| `subnetId`             | string | required | Subnet with `privateEndpointNetworkPolicies` set as needed |
| `staticIp`             | string | required | Pinned IP, so on-prem DNS records survive a recreate       |
| `privateDnsZoneId`     | string | required | Matching `privatelink.*` zone                              |

Outputs: `id`, `name`.

### storage/storageAccount.bicep, storage/fileShare.bicep, identity/\*

Documented under [Azure Files](#azure-files-azfilesharebicep).

### resourceGroup.bicep

`targetScope = 'subscription'`. Parameters: `name`, `location` (required), `tags`. Outputs: `name`, `id`.

## Using the modules directly

For a deployment that does not fit `main.bicep`, compose the modules yourself. Both examples compile against the modules as they are.

### Connectivity subscription (hub + VPN)

```bicep
param location string = resourceGroup().location
param onPremGatewayIp string
param onPremPrefixes string[]
param keyVaultName string
param keyVaultResourceGroup string

resource kv 'Microsoft.KeyVault/vaults@2023-07-01' existing = {
  name: keyVaultName
  scope: resourceGroup(keyVaultResourceGroup)
}

module hubVnet 'modules/network/virtualNetwork.bicep' = {
  params: {
    name: 'vnet-hub-noe-001'
    location: location
    addressPrefixes: ['10.0.0.0/22']
    subnets: [
      { name: 'GatewaySubnet', addressPrefix: '10.0.0.0/26' }
    ]
  }
}

module vpnGateway 'modules/network/vpnGateway.bicep' = {
  params: {
    name: 'vgw-hub-noe-001'
    location: location
    virtualNetworkName: hubVnet.outputs.name
    sku: 'VpnGw1AZ'
  }
}

module onPrem 'modules/network/localNetworkGateway.bicep' = {
  params: {
    name: 'lgw-onprem-001'
    location: location
    gatewayIpAddress: onPremGatewayIp
    addressPrefixes: onPremPrefixes
  }
}

module s2s 'modules/network/vpnConnection.bicep' = {
  params: {
    name: 'con-hub-to-onprem-001'
    location: location
    virtualNetworkGatewayId: vpnGateway.outputs.id
    localNetworkGatewayId: onPrem.outputs.id
    sharedKey: kv.getSecret('vpn-psk-onprem-001')
  }
}

output vpnPublicIps string[] = vpnGateway.outputs.publicIpAddresses
```

### Landing zone subscription (spoke + peering)

```bicep
param location string = resourceGroup().location
param hubVirtualNetworkId string

module nsg 'modules/network/networkSecurityGroup.bicep' = {
  params: {
    name: 'nsg-app1-workload-001'
    location: location
    securityRules: [
      {
        name: 'Allow-OnPrem-RDP'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '192.168.0.0/16'
          sourcePortRange: '*'
          destinationAddressPrefix: 'VirtualNetwork'
          destinationPortRange: '3389'
        }
      }
    ]
  }
}

module spokeVnet 'modules/network/virtualNetwork.bicep' = {
  params: {
    name: 'vnet-app1-noe-001'
    location: location
    addressPrefixes: ['10.1.0.0/24']
    subnets: [
      { name: 'snet-workload', addressPrefix: '10.1.0.0/26', networkSecurityGroupId: nsg.outputs.id }
    ]
  }
}

module peering 'modules/network/hubSpokePeering.bicep' = {
  params: {
    hubVirtualNetworkId: hubVirtualNetworkId
    spokeVirtualNetworkId: spokeVnet.outputs.id
  }
}
```

BGP variant: set `enableBgp: true` on `vpnGateway` and `vpnConnection`, pass `bgpSettings: { asn: 65010, bgpPeeringAddress: '192.168.255.1' }` to `localNetworkGateway`, and set `addressPrefixes: ['192.168.255.1/32']`.

## Validate and deploy

```bash
# Compile everything; read the warnings, not only the exit code
for f in main.bicep azfileshare.bicep modules/*.bicep modules/*/*.bicep; do az bicep build --file "$f" --stdout > /dev/null; done
for p in params/*.bicepparam; do az bicep build-params --file "$p" --stdout > /dev/null; done

# Preview and deploy main.bicep (see Deployment)
az deployment sub what-if --subscription <connectivity-sub-id> --location norwayeast \
  --template-file main.bicep --parameters params/<env>.bicepparam
az deployment sub create  --subscription <connectivity-sub-id> --location norwayeast \
  --template-file main.bicep --parameters params/<env>.bicepparam

# Peer an existing spoke to the hub on its own
az deployment group create \
  --subscription <lz-sub-id> \
  --resource-group <spoke-rg> \
  --template-file modules/network/hubSpokePeering.bicep \
  --parameters hubVirtualNetworkId=<hub-vnet-id> spokeVirtualNetworkId=<spoke-vnet-id>

# After deploy: tunnel status (connection name: con-<gateway>-to-<site>)
az network vpn-connection show -g <hub-rg> -n con-vgw-prod-noe-001-to-onprem-hq --query connectionStatus

# Peering state from the spoke side
az network vnet peering list -g <spoke-rg> --vnet-name <spoke-vnet> --subscription <lz-sub-id> \
  --query "[].{name:name, state:peeringState, remoteGw:useRemoteGateways}" -o table
```

## S2S VPN and network access to the storage account

On-prem clients reach `stafsprodnoe001` **only** through the site-to-site (S2S) VPN and the private endpoint `10.0.100.68`. The public endpoint is disabled, so a PC that is not on the on-prem network or VPN cannot open the shares. A location (an office network or VPN pool) can use the shares only if it is **allowed in every layer below**. Each layer checks something different, and one missing entry is enough to block it.

The names, addresses and ranges below are the example values from the parameter files; replace them with your own (**REVIEW**).

### Architecture

```mermaid
flowchart LR
  subgraph onprem["On-prem (site onprem-hq and connected sites)"]
    office["Office clients<br/>10.10.0.0/16, 10.20.0.0/16"]
    ravpn["Remote-access VPN clients<br/>10.30.0.0/20"]
    odns["On-prem DNS<br/>stafsprodnoe001.file.core.windows.net<br/>A 10.0.100.68"]
    fw["Firewall / VPN device<br/>203.0.113.10<br/>routes 10.0.0.0/22 + 10.0.100.0/24 into the tunnel"]
  end

  subgraph conn["Connectivity subscription · rg-connectivity-prod-noe-001"]
    subgraph hub["Hub VNet vnet-connectivity-prod-noe-001 · 10.0.0.0/22"]
      vgw["VPN gateway vgw-prod-noe-001<br/>VpnGw2AZ, route-based, static routing<br/>public IP from output vpnGatewayPublicIps"]
    end
    lgw["Local network gateway lgw-onprem-hq<br/>= allowed on-prem ranges"]
    zone["Private DNS zone<br/>privatelink.file.core.windows.net<br/>A stafsprodnoe001 → 10.0.100.68"]
  end

  subgraph lz["Landing zone subscription · rg-azfileshare-prod-noe-001"]
    subgraph spoke["Spoke VNet vnet-azfileshare-prod-noe-001 · 10.0.100.0/24"]
      nsg["NSG on snet-pe 10.0.100.64/27<br/>allow TCP 445 + 443 from allowed ranges<br/>deny all other inbound"]
      pe["Private endpoint<br/>pe-stafsprodnoe001-file<br/>10.0.100.68"]
    end
    sa[("stafsprodnoe001<br/>Premium ZRS, share share01<br/>public network access Disabled")]
  end

  internet["PC on internet / at home<br/>without VPN"]

  office --> fw
  ravpn --> fw
  odns -. "name → 10.0.100.68" .-> office
  odns -. "name → 10.0.100.68" .-> ravpn
  fw == "IPsec IKEv2 tunnel<br/>con-vgw-prod-noe-001-to-onprem-hq" ==> vgw
  lgw -. "return routes" .- vgw
  vgw -- "peering + gateway transit" --> nsg
  nsg --> pe
  pe -- "Private Link" --> sa
  zone -. "Azure-internal DNS" .- spoke
  internet -- "public endpoint: BLOCKED" --x sa
```

| Component | Name | Address | Role |
| --- | --- | --- | --- |
| On-prem VPN device | (on-prem firewall) | `203.0.113.10` | Ends the IPsec tunnel on-prem. Sends traffic for the Azure ranges into the tunnel |
| VPN gateway | `vgw-prod-noe-001` (VpnGw2AZ, route-based, no BGP) | `<vpn-gateway-public-ip>` (output `vpnGatewayPublicIps`) | Ends the tunnel in Azure, in the hub VNet's `GatewaySubnet` `10.0.0.0/26` |
| S2S connection | `con-vgw-prod-noe-001-to-onprem-hq` | – | IKEv2, GCMAES256, PSK from Key Vault `kv-connectivity-noe-001` (`s2svpn-psk-onprem-hq`) |
| Local network gateway | `lgw-onprem-hq` | on-prem ranges | Tells Azure **which on-prem ranges are behind the tunnel** (static routing) |
| Hub VNet | `vnet-connectivity-prod-noe-001` | `10.0.0.0/22` | Holds the gateway; peered to the spoke |
| Peering | `peer-to-vnet-azfileshare-prod-noe-001` ↔ `peer-to-vnet-connectivity-prod-noe-001` | – | Hub: `allowGatewayTransit`. Spoke: `useRemoteGateways`. The spoke uses the hub's tunnel and learns the on-prem routes |
| Spoke VNet | `vnet-azfileshare-prod-noe-001` | `10.0.100.0/24` | `snet-app` `10.0.100.0/26`, `snet-pe` `10.0.100.64/27` |
| NSG | `nsg-vnet-azfileshare-prod-noe-001-snet-pe` | – | Filters traffic **into** the private endpoint (`privateEndpointNetworkPolicies: Enabled`, so the NSG applies) |
| Private endpoint | `pe-stafsprodnoe001-file` (`groupId: file`) | `10.0.100.68` (pinned) | The storage account's address inside the spoke |
| Private DNS zone | `privatelink.file.core.windows.net` (hub RG, linked to hub and spoke) | – | Name resolution for resources **in Azure**. On-prem cannot query it |
| Storage account | `stafsprodnoe001` | – | `publicNetworkAccess: Disabled`, firewall default `Deny`, no IP or VNet rules. Only the private endpoint is open |

### What happens when a user opens a mapped drive (step by step)

1. **Name lookup.** The PC asks the on-prem DNS for `stafsprodnoe001.file.core.windows.net`. The on-prem zone with that exact name answers `10.0.100.68` (see [On-prem DNS](#on-prem-dns)). Without that record, public DNS answers with a public IP, which the storage firewall blocks.
2. **Sign-in.** With Entra Kerberos the PC first gets a Kerberos ticket from Entra ID over the **internet** (`login.microsoftonline.com`). This traffic does not go through the tunnel.
3. **To the firewall.** The PC sends SMB (TCP 445) to `10.0.100.68`. Its default gateway forwards it to the on-prem firewall/VPN device. Remote-access VPN users reach the same firewall through their VPN client, and the split tunnel must include `10.0.100.0/24`.
4. **Into the tunnel.** The firewall has a route for `10.0.100.0/24` (and `10.0.0.0/22`) into the IPsec tunnel to the VPN gateway's public IP, and a policy that allows 445/443 to `10.0.100.68`. The tunnel is route-based with `usePolicyBasedTrafficSelectors: false`, so the traffic selectors are any-to-any and **routing decides** what is sent.
5. **Through Azure.** The VPN gateway decrypts the packet. Thanks to the peering with gateway transit, it forwards it to the spoke.
6. **NSG.** The NSG on `snet-pe` checks the **source address**. Only the ranges in `Allow-SMB-OnPrem-And-Spoke` (445) and `Allow-HTTPS-OnPrem` (443) pass; everything else hits `Deny-All-Inbound` (priority 4096).
7. **Private endpoint → storage account.** The private endpoint passes the traffic to the storage account over Private Link. Private endpoint traffic is not affected by the disabled public endpoint or the firewall `Deny`.
8. **The reply.** The storage account answers from `10.0.100.68` to the PC's address. Azure sends the reply into the tunnel **only if the PC's range is in the local network gateway** `lgw-onprem-hq`. If it is not, Azure has no route back to the PC. The reply is lost and the PC sees a timeout, even though the NSG allowed the request.
9. **Permissions.** Over SMB the share role (RBAC) and then the folder ACLs (NTFS) decide what the user can do ([Azure Files permissions and scripts](#azure-files-permissions-and-scripts)).

### Allowed locations: where a range must be listed

A location is a source address range: an office network or a VPN pool. It must be listed in **every** row below. The Azure rows come from [params/main.bicepparam](params/main.bicepparam). The last three rows are configured on-prem and are not in this repository.

| # | Layer | Where it is set | What it decides | If the range is missing |
| --- | --- | --- | --- | --- |
| 1 | **Local network gateway** `lgw-onprem-hq` | `onPremSites[].addressPrefixes` in `params/main.bicepparam` | Which on-prem ranges Azure routes **back** into the tunnel. The spoke learns them through gateway transit | Requests arrive but replies are not routed back: timeout |
| 2 | **NSG** on `snet-pe` | `spokes[].subnets[snet-pe].securityRules[].sourceAddressPrefixes` in `params/main.bicepparam` (rules 100 = 445, 110 = 443) | Which sources may connect to the private endpoint | Dropped by `Deny-All-Inbound`: timeout on 445 |
| 3 | **Storage account firewall** | `azfileshare.bicep` (`enablePublicNetworkAccess`) | Only the public endpoint. Private endpoint traffic is **not** filtered by it, so no range is needed here. IP rules cannot be used for private (`10.x`) ranges | Nothing for private endpoint traffic. Without VPN/DNS a PC uses the public endpoint and is blocked |
| 4 | **On-prem firewall / VPN device** | On-prem (network team) | Routes `10.0.100.0/24` and `10.0.0.0/22` into the tunnel and allows TCP 445/443 to `10.0.100.68` from the location | Traffic goes to the internet or is dropped before the tunnel |
| 5 | **Remote-access VPN** (VPN users) | On-prem (network team) | Split tunnel must include `10.0.100.0/24`, and clients must use the on-prem DNS | Traffic or DNS goes to the internet: public IP, blocked |
| 6 | **On-prem DNS** | On-prem (DNS admin) | Clients at the location must get `10.0.100.68` for `stafsprodnoe001.file.core.windows.net` | Resolves to a public IP: blocked by the storage firewall |

Allowed ranges in the example parameter file (**REVIEW**):

| Range | Location | Layer 1: LGW | Layer 2: NSG `snet-pe` (445 and 443) |
| --- | --- | --- | --- |
| `10.10.0.0/16` | Office | ✅ | ✅ |
| `10.20.0.0/16` | Office | ✅ | ✅ |
| `10.30.0.0/20` | Remote-access VPN | ✅ | ✅ |

Notes:

- The NSG has no rule for the spoke or hub themselves. Despite the name `Allow-SMB-OnPrem-And-Spoke`, `Deny-All-Inbound` (4096) also blocks resources in `snet-app` or the hub from reaching the private endpoint, because it comes before the default `AllowVnetInBound` (65000). Add `10.0.100.0/26` to the source list if a VM in Azure needs the shares.
- The `snet-app` NSG (`Allow-OnPrem-HTTPS`, 443 from the same ranges) is not used by the storage account.
- An NSG rule cannot list two ranges that overlap (for example a `/20` and a `/22` inside it): list only the bigger one.
- `params/azfileshareprem.bicepparam` sets `enablePublicNetworkAccess = false`. If you turn it on temporarily (for example for `createFolders` or a script run), set it back to `false` and redeploy afterwards; a change made only in the portal is overwritten by the next deployment.

### Adding a new location

Example: a new office uses `10.40.0.0/16`.

1. Check that the range does not overlap the Azure ranges (`10.0.0.0/22`, `10.0.100.0/24`) or another allowed range.
2. In [params/main.bicepparam](params/main.bicepparam), add the range in **three** places and keep them identical:
   - `onPremSites[0].addressPrefixes` (local network gateway, layer 1)
   - `snet-pe` → `Allow-SMB-OnPrem-And-Spoke` → `sourceAddressPrefixes` (445, layer 2)
   - `snet-pe` → `Allow-HTTPS-OnPrem` → `sourceAddressPrefixes` (443, layer 2)

   If it should also reach `snet-app`, add it to `Allow-OnPrem-HTTPS` as well. Do not list a range in an NSG rule that is already covered by a bigger one (the NSG rejects overlaps).
3. Run what-if and deploy `main.bicep` ([Deployment, step 3](#3-hub-vpn-and-spokes-mainbicep)). Expected changes: the local network gateway and the `snet-pe` NSG only. Changing the local network gateway can briefly re-establish the tunnel, so do it outside office hours.
4. Ask the on-prem network team to route `10.0.100.0/24` from the new location into the tunnel and to allow TCP 445/443 to `10.0.100.68`. For a VPN pool, they should also add `10.0.100.0/24` to the split tunnel.
5. Ask the DNS admin to make sure the location's clients use the DNS server that has the `stafsprodnoe001.file.core.windows.net` record.
6. Verify from a PC at the new location (below).

To **remove** a location, delete the range from the same three places and deploy. The on-prem team should remove the route and policy.

### Verify and troubleshoot the path

From a PC at the location (PowerShell):

```powershell
Resolve-DnsName stafsprodnoe001.file.core.windows.net          # layer 6: expect 10.0.100.68
Test-NetConnection 10.0.100.68 -Port 445                        # layers 1, 2, 4: TcpTestSucceeded : True
Test-NetConnection stafsprodnoe001.file.core.windows.net -Port 445
ipconfig | findstr IPv4                                         # is the PC's address in an allowed range?
```

From Azure (CLI):

```bash
# Tunnel up? (expect Connected)
az network vpn-connection show --subscription <connectivity-subscription-id> -g rg-connectivity-prod-noe-001 \
  -n con-vgw-prod-noe-001-to-onprem-hq --query connectionStatus -o tsv
# Layer 1: ranges Azure routes back into the tunnel
az network local-gateway show --subscription <connectivity-subscription-id> -g rg-connectivity-prod-noe-001 \
  -n lgw-onprem-hq --query localNetworkAddressSpace.addressPrefixes -o tsv
# Layer 2: NSG rules on snet-pe
az network nsg rule list --subscription <landing-zone-subscription-id> -g rg-azfileshare-prod-noe-001 \
  --nsg-name nsg-vnet-azfileshare-prod-noe-001-snet-pe \
  --query "[].{priority:priority,name:name,access:access,sources:join(',',sourceAddressPrefixes),port:destinationPortRange}" -o table
```

| Test result | Layer that fails |
| --- | --- |
| `Resolve-DnsName` gives a public IP (`20.x`) | 6 (DNS), or 5 (VPN client not using on-prem DNS) |
| Resolves to `10.0.100.68`, `Test-NetConnection` fails, and the PC's range is new | 1 or 2: range missing in `params/main.bicepparam` |
| `Test-NetConnection` fails for **all** locations | Tunnel down (connection not `Connected`) or 4 (on-prem route/firewall) |
| Works in the office, fails on the remote-access VPN | 5: split tunnel or DNS for VPN clients, or the VPN pool range missing |
| Port 445 works, but the drive asks for a password | Not a network problem: Kerberos / permissions (see [Troubleshooting](#troubleshooting)) |

## Azure Files (azfileshare.bicep)

A storage account with SMB file shares behind a private endpoint in the spoke's `snet-pe`. On-prem clients reach it over the S2S tunnel. Public network access is off by default; `enablePublicNetworkAccess = true` opens it from all networks for testing, next to the private endpoint. Microsoft Entra Kerberos is optional; it is **on** in `params/azfileshareprem.bicepparam` (domain `ads.domstol.no`).

```mermaid
flowchart LR
  client[On-prem client<br/>10.150.0.0/16] -- SMB 445 over S2S --> vgw[Hub VPN gateway]
  vgw -- peering / gateway transit --> pe[Private endpoint<br/>snet-pe 10.0.100.69]
  pe --> sa[stazfilespremprodnoe001<br/>public access Disabled]
  dns[On-prem DNS<br/>stazfilespremprodnoe001.file.core.windows.net A 10.0.100.69] -.-> client
  zone[privatelink.file.core.windows.net<br/>connectivity sub] -.-> pe
```

### Order of deployment

Full commands are in [Deployment](#deployment) (steps 3–6). In short:

1. `main.bicep` with `privateDnsZoneNames` set: creates the spoke VNet, `snet-pe` with its NSG, and the central zone.
2. `azfileshare.bicep` into the spoke resource group:

```bash
az deployment group what-if --subscription 790e87d4-13fd-4b81-88cc-1507b51f9a61 \
  -g rg-azfileshare-prod-noe-001 --template-file azfileshare.bicep --parameters params/azfileshareprem.bicepparam
az deployment group create  --subscription 790e87d4-13fd-4b81-88cc-1507b51f9a61 \
  -g rg-azfileshare-prod-noe-001 --template-file azfileshare.bicep --parameters params/azfileshareprem.bicepparam
```

Every module receives deterministic IDs (`existing` references, not module outputs), so what-if previews all of it: storage account, file service, shares, private endpoint, DNS zone group, and with Kerberos on the role assignments.

### Parameters

| Parameter                      | Type                                    | Default         | Description                                                                                                                                                                      |
| ------------------------------ | --------------------------------------- | --------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `storageAccountName`           | string                                  | required        | Globally unique, 3-24 lowercase letters and digits                                                                                                                               |
| `tier`                         | `Standard` \| `Premium`                 | `Standard`      | Premium = FileStorage (SSD)                                                                                                                                                      |
| `redundancy`                   | `LRS` \| `ZRS` \| `GRS` \| `GZRS`       | `ZRS`           | Premium: LRS/ZRS only                                                                                                                                                            |
| `shares`                       | `shareType[]`                           | required        | `{ name, quotaGiB, accessTier?, roleAssignments? }`                                                                                                                              |
| `privateEndpoint`              | `privateEndpointType`                   | required        | `{ virtualNetworkName, subnetName, resourceGroupName?, staticIp }`                                                                                                               |
| `privateDnsZoneId`             | string                                  | required        | Central zone from `main.bicep` output `privateDnsZoneIds`                                                                                                                        |
| `enablePublicNetworkAccess`    | bool                                    | `false`         | Testing only: `true` = public endpoint "Enabled from all networks". The private endpoint is unchanged either way                                                                 |
| `createFolders`                | bool                                    | `false`         | Create the folders from `azsharestructure/*.json` with a deployment script. Requires `enablePublicNetworkAccess = true`; the deployment fails with a clear message otherwise |
| `enableEntraKerberos`          | bool                                    | `false`         | See the on/off table below                                                                                                                                                       |
| `adDomainName`, `adDomainGuid` | string                                  | `''`            | Kerberos only; needed to set ACLs from File Explorer                                                                                                                             |
| `defaultSharePermission`       | enum                                    | `None`          | Kerberos only; share role for identities without an assignment                                                                                                                   |
| `aclAdminObjectId`             | string                                  | `''` (deployer) | Kerberos only; gets Elevated Contributor on all shares to set ACLs                                                                                                               |
| `aclAdminPrincipalType`        | `User` \| `Group` \| `ServicePrincipal` | `User`          |                                                                                                                                                                                  |
| `accountRoleAssignments`       | array                                   | `VisningsPC-KioskUserPool` = Contributor | Kerberos only; SMB share roles on the **whole storage account** (all shares), `{ principalId, role, principalType?, description? }`. Set `[]` to remove the default |

`roleAssignments` entries: `{ principalId, role: Reader|Contributor|ElevatedContributor, principalType?, description? }`. Object IDs come from the Entra portal; the CLI cannot look them up in this tenant (Conditional Access blocks Microsoft Graph tokens).

Outputs: `storageAccountId`, `fileHostName`, `privateEndpointIp`, `onPremDnsRecord`, `entraAppDisplayName` (Kerberos only).

### Storage account settings (both modes)

| Setting               | Value                                                                                     | Why                                                                      |
| --------------------- | ----------------------------------------------------------------------------------------- | ------------------------------------------------------------------------ |
| `publicNetworkAccess` | `Disabled` (`enablePublicNetworkAccess = false`) or `Enabled` + firewall `Allow` (`true`) | Private endpoint is the intended path; public access is for testing only |

`enablePublicNetworkAccess`: off vs on

|                                              | `false` (default)                                     | `true` (testing)                                                                                   |
| -------------------------------------------- | ----------------------------------------------------- | -------------------------------------------------------------------------------------------------- |
| Public endpoint                              | Disabled                                              | Enabled from all networks (firewall default `Allow`)                                               |
| Private endpoint `10.0.100.69`               | Works                                                 | Works, unchanged                                                                                   |
| Clients using on-prem DNS / the private zone | Private endpoint                                      | Private endpoint (DNS still returns `10.0.100.69`)                                                 |
| Clients on public DNS (home, internet)       | Blocked                                               | Reach the public endpoint; SMB needs outbound 445, which many ISPs block                           |
| Azure portal / Storage Explorer              | Needs the private path on 443                         | Works from anywhere with Storage File Data Privileged Contributor                                  |
| Authentication                               | Unchanged: Kerberos or key, per `enableEntraKerberos` | Unchanged; with Kerberos off, **anyone on the internet with the key has full access**              |
| Policy                                       | Compliant                                             | Landing zone policies that deny public network access on storage will block or flag the deployment |

Turn it off with `enablePublicNetworkAccess = false` and redeploy; nothing else changes. Changing the setting in the portal is overwritten by the next deployment.
| SMB versions | `SMB3.1.1` | Encryption in transit |
| SMB channel encryption | `AES-128-GCM;AES-256-GCM` | Windows 10 negotiates AES-128-GCM; AES-256-GCM needs Windows 11 / Server 2022 |
| Kerberos ticket encryption | `AES-256` | No RC4 |
| TLS | 1.2 minimum, HTTPS only | |
| Infrastructure encryption | On | Cannot be changed after creation |
| Share soft delete | 14 days | |
| Large file shares | On (Standard) | Up to 100 TiB per share |

### enableEntraKerberos: off vs on

|                            | Off (template default)                                                                    | On (this environment)                                                                                 |
| -------------------------- | ----------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------- |
| How clients mount          | Storage account key (`net use` with `localhost\<account>`)                                | Signed-in user, Kerberos ticket from Entra                                                            |
| `allowSharedKeyAccess`     | `true` (required)                                                                         | `false`                                                                                               |
| SMB authentication methods | `NTLMv2;Kerberos` (key mount uses NTLMv2)                                                 | `Kerberos` only                                                                                       |
| Who can do what            | **Anyone with the key has full control of every share.** No per-user permissions or audit | Share-level RBAC per Entra group + NTFS folder ACLs                                                   |
| Extra resources            | None                                                                                      | Role assignments per share + one for the ACL admin                                                    |
| Steps outside the IaC      | Hand the key to clients securely                                                          | Admin consent, private-link identifier URIs, Conditional Access exclusion, client policy, folder ACLs |
| Fit                        | Interim only                                                                              | Target state                                                                                          |

Switching off → on is a parameter change and a redeploy; shares and data are untouched. Clients that mounted with the key must remount.

Key mount (off) from a Windows client, key retrieved by someone with Contributor:

```powershell
$key = az storage account keys list -n stazfilespremprodnoe001 -g rg-azfileshare-prod-noe-001 --query "[0].value" -o tsv
cmdkey /add:stazfilespremprodnoe001.file.core.windows.net /user:localhost\stazfilespremprodnoe001 /pass:$key
net use Z: \\stazfilespremprodnoe001.file.core.windows.net\s01 /persistent:yes
```

Rotate the key (`az storage account keys renew`) when someone who had it leaves; every client must then be updated.

### Permission model (Kerberos on)

Summary below; the full model, role reference and scripts are in [Azure Files permissions and scripts](#azure-files-permissions-and-scripts).

| Layer           | Where                                                                | Set by                                                                                                                                             |
| --------------- | -------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------- |
| Share-level     | Azure RBAC on each share                                             | `shares[].roleAssignments` in the params file                                                                                                      |
| ACL admin       | Azure RBAC on the storage account (all shares), Elevated Contributor | `aclAdminObjectId` (default: deploying identity)                                                                                                   |
| Account-wide groups | Azure RBAC on the storage account (all shares), e.g. SMB Share Contributor for `VisningsPC-KioskUserPool` | `accountRoleAssignments` (default in `azfileshare.bicep`) |
| Folder and file | NTFS ACLs inside the share                                           | [scripts/Set-FolderAccessRest.ps1](scripts/Set-FolderAccessRest.ps1) from `access` in [azsharestructure/s0X.json](azsharestructure/) |

Share-level is the ceiling: Reader at share level cannot write even if an ACL grants Modify. Suggested groups per share: `SG-Files-<Share>-Admins` (Elevated Contributor), `-RW` (Contributor), `-RO` (Reader).

### On-prem DNS

A private DNS zone is answered only by Azure's resolver (168.63.129.16), which on-prem clients cannot query over the VPN. On-prem DNS therefore needs its own record:

| Do                                                                                                                   | Don't                                                                          |
| -------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| Create a zone named exactly `stazfilespremprodnoe001.file.core.windows.net` with an A record at its apex → `10.0.100.69` | Create a zone for `file.core.windows.net` (breaks every other storage account) |
| Use the public name; the SMB client uses it for the Kerberos service principal                                       | Point clients at the `privatelink` name                                        |

The private endpoint IP is pinned (`privateEndpoint.staticIp`) so the record survives a recreate. If many private endpoints follow, replace per-account records with an Azure DNS Private Resolver and one conditional forwarder. How DNS fits with the VPN, routes and NSG is described in [S2S VPN and network access to the storage account](#s2s-vpn-and-network-access-to-the-storage-account).

### Steps outside the IaC (Azure Files)

| Step                                                                                                                                         | Who                                                  | When                      |
| -------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------- | ------------------------- |
| Route `10.0.100.0/24` into the tunnel (static routing) and allow TCP 445 to `10.0.100.69`                                                    | On-prem network team                                 | Before first mount        |
| On-prem DNS zone + A record (above)                                                                                                          | On-prem DNS admin                                    | Before first mount        |
| Off: distribute the account key to clients securely                                                                                          | Platform team                                        | Kerberos off              |
| On: `scripts/Complete-EntraKerberosSetup.ps1 -StorageAccountName stazfilespremprodnoe001` (admin consent, private-link identifier URIs, cloud-only group claims) | Global Administrator / Privileged Role Administrator | After deploy, Kerberos on |
| On: exclude `[Storage Account] stazfilespremprodnoe001.file.core.windows.net` from MFA Conditional Access policies (in this tenant done by group: the share users are in a group excluded from MFA, which covers the storage app) | Entra admin                                          | Kerberos on               |
| On: client policy _Allow retrieving the Azure AD Kerberos Ticket Granting Ticket during logon_ (Intune/GPO)                                  | Endpoint admin                                       | Kerberos on               |
| On: `scripts/Set-FolderAccessRest.ps1 -ConfigPath azsharestructure/s0X.json` per share ([Runbook](azsharestructure.md#runbook-share-roles-and-folder-permissions)) | Platform team                                        | Kerberos on               |

Kerberos prerequisites: users and groups synced from AD DS (Entra Connect / Cloud Sync); Windows 10 2004+ / Windows 11 clients, Entra hybrid-joined.

### Verify (from an on-prem client)

```powershell
Resolve-DnsName stazfilespremprodnoe001.file.core.windows.net      # expect 10.0.100.69
Test-NetConnection stazfilespremprodnoe001.file.core.windows.net -Port 445   # TcpTestSucceeded : True
net use Z: \\stazfilespremprodnoe001.file.core.windows.net\s01      # key mount (off) or own identity (on)
```

## Azure Files permissions and scripts

Applies when `enableEntraKerberos = true`. With Kerberos off, everyone who mounts uses the account key and none of the share roles or folder ACLs below are enforced.

### How a user gets access

```mermaid
sequenceDiagram
  participant U as User (hybrid-joined PC)
  participant E as Microsoft Entra ID
  participant S as stazfilespremprodnoe001 (private endpoint 10.0.100.69)
  U->>E: Sign-in: Entra issues a cloud Kerberos TGT (client policy required)
  U->>E: Request service ticket cifs/stazfilespremprodnoe001.file.core.windows.net
  E-->>U: Service ticket with user + AD group SIDs
  U->>S: SMB 3.1.1 over the S2S tunnel, port 445
  S->>S: 1. Share-level check: Azure RBAC role on the share (or default share permission)
  S->>S: 2. File/folder check: NTFS ACL on the path
  S-->>U: Allowed only if both checks allow the operation
```

The service ticket can only be issued after the storage app has admin consent and is not blocked by MFA Conditional Access, which is what `Complete-EntraKerberosSetup.ps1` and the Conditional Access exclusion handle.

### The two layers

| Layer                       | Question it answers                                                    | Granularity                  | Where it is defined                                                                                                                                       |
| --------------------------- | ---------------------------------------------------------------------- | ---------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1. Share-level (Azure RBAC) | May this identity open the share at all, and with what maximum rights? | Per share (or whole account) | `shares[].roleAssignments` in [params/azfileshareprem.bicepparam](params/azfileshareprem.bicepparam), deployed by Bicep. For `s01`–`s05` built from `shareRole` in `azsharestructure/s0X-identity.json` |
| 2. File/folder (NTFS ACLs)  | What may this identity do on this folder or file?                      | Any folder or file           | `access` in `azsharestructure/s0X.json` via [scripts/Set-FolderAccessRest.ps1](scripts/Set-FolderAccessRest.ps1) |

**Effective access is the more restrictive of the two.** The share role is the ceiling; ACLs narrow it per folder. Applied to `s01`–`s05` (why every group needs Contributor even though NTFS restricts it to one folder): [azsharestructure.md](azsharestructure.md#share-role-vs-folder-permissions).

| Share role                            | Folder ACL                          | Result                                |
| ------------------------------------- | ----------------------------------- | ------------------------------------- |
| Contributor                           | Modify                              | Read and write                        |
| Reader                                | Modify                              | Read only (share role is the ceiling) |
| Contributor                           | ReadAndExecute                      | Read only (ACL narrows)               |
| Contributor                           | no ACE for the user or their groups | No access to that folder              |
| none, `defaultSharePermission = None` | FullControl                         | No access (cannot open the share)     |

### Role reference

SMB roles (layer 1, enforced on SMB mounts with Kerberos):

| Role                                             | Allows                               | Use for                                                          |
| ------------------------------------------------ | ------------------------------------ | ---------------------------------------------------------------- |
| Storage File Data SMB Share Reader               | Read files and folders               | `SG-Files-<Share>-RO`                                            |
| Storage File Data SMB Share Contributor          | Read, write, delete                  | `SG-Files-<Share>-RW`                                            |
| Storage File Data SMB Share Elevated Contributor | Read, write, delete, **change ACLs** | `SG-Files-<Share>-Admins` and the ACL admin (`aclAdminObjectId`) |

Other roles that touch the data but do **not** belong in `roleAssignments`:

| Role                                              | What it does                                                                                                                | Note                                                                                                                                      |
| ------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| Storage File Data Privileged Reader / Contributor | Read (or read, write, ACL change) over REST, e.g. Azure portal and Storage Explorer with Entra sign-in, **overriding ACLs**. Not used for SMB: a user with only Privileged Reader can browse in the portal but not upload | Admin roles. Portal browsing also needs network access to the private endpoint on HTTPS 443, which the `snet-pe` NSG does not allow today |
| Storage File Data SMB Admin                       | Admin access over SMB equivalent to the account key                                                                         | Break-glass only                                                                                                                          |
| Storage File Data SMB Take Ownership              | Take ownership of files and folders                                                                                         | Recovery when ACLs lock everyone out                                                                                                      |
| Owner / Contributor                               | Manage the storage account (control plane)                                                                                  | Does **not** grant access to file data over SMB                                                                                           |

`defaultSharePermission` (`None` here) gives one share role to every authenticated identity without an explicit assignment. A user always gets the higher of the default and their own assignment, so leave it at `None` and grant through groups.

### Recommended group pattern

Per share, three AD groups synced to Entra (groups created only in Entra are not in the Kerberos ticket):

| Group                     | Share role (layer 1) | Root ACL (layer 2) |
| ------------------------- | -------------------- | ------------------ |
| `SG-Files-<Share>-Admins` | Elevated Contributor | FullControl        |
| `SG-Files-<Share>-RW`     | Contributor          | Modify             |
| `SG-Files-<Share>-RO`     | Reader               | ReadAndExecute     |

For a restricted folder (for example `Data\HR`), add a group such as `SG-Files-Data-HR`, give it Contributor at share level, and give it Modify on that folder only with `breakInheritance: true` so the share-wide RW and RO groups lose access there.

### Script: Complete-EntraKerberosSetup.ps1

One-time Entra ID setup that Bicep cannot do, run after `azfileshare.bicep` has enabled Kerberos.

|         |                                                                                                                |
| ------- | -------------------------------------------------------------------------------------------------------------- |
| Run as  | Global Administrator or Privileged Role Administrator                                                          |
| Runs on | Any machine with PowerShell and the `Microsoft.Graph.Applications` module                                      |
| Command | `./scripts/Complete-EntraKerberosSetup.ps1 -StorageAccountName stazfilespremprodnoe001` (add `-WhatIf` to preview) |

The storage account creates the app itself, so it is not in Bicep (the Microsoft Graph Bicep extension only manages apps it creates). The script is the code for these settings; every step is skipped when it is already in place, so it is safe to rerun.

What it does:

1. Finds the app Azure created when Kerberos was enabled: `[Storage Account] stazfilespremprodnoe001.file.core.windows.net`. Fails if Kerberos is not on yet.
2. Grants tenant-wide admin consent for `openid profile User.Read` on Microsoft Graph, so Entra can issue tickets for the storage account. Skipped if the grant already exists.
3. Adds `api://stazfilespremprodnoe001.privatelink.file.core.windows.net` and `HOST/stazfilespremprodnoe001.privatelink.file.core.windows.net` to the app's identifier URIs, so Kerberos also works when the endpoint is reached through private link.
4. Cloud-only groups support: sets `groupMembershipClaims = SecurityGroup` and the optional claim `groups` on the access, ID and SAML2 tokens and on the Kerberos ticket with `cloud_only_group_sids`, so SIDs of cloud-only Entra groups (for example `afs.users.datr_test`) are in the user's Kerberos ticket. Other optional claims are kept. Users get the new claim after signing out and in (or `klist purge`).
5. Prints the one remaining manual step: exclude the same app from MFA Conditional Access policies (in this tenant done by group instead).

If Conditional Access blocks the Graph sign-in in this tenant, do steps 2–4 in the Entra admin center instead: **App registrations > All applications > the app > API permissions > Grant admin consent**, add the two URIs in the app's **Manifest** (`identifierUris`), and for step 4 use **Token configuration > Add groups claim > Security groups** (ID, Access, SAML) plus, in the **Manifest**, `optionalClaims.kerberosTicket = [{ "name": "groups", "additionalProperties": ["cloud_only_group_sids"] }]` (the Kerberos ticket claim is not shown under Token configuration).

### Granting access: workflow

1. Create or reuse the AD group and wait for it to sync to Entra.
2. Add `{ principalId: '<group objectId>', role: '...' }` to the share's `roleAssignments` and redeploy `azfileshare.bicep` (layer 1). Role assignments can take a while to take effect.
3. Add the group to `access` in the share's `azsharestructure/s0X.json` and run `Set-FolderAccessRest.ps1` (layer 2). To stop users from deleting or renaming the folders from the JSON, set `protectFolders` on the share (see [Protected folders](azsharestructure.md#protected-folders-protectfolders)).
4. Users pick up new group membership only with a new Kerberos ticket: sign out and in, or run `klist purge`.

To remove access, reverse the order: remove the ACEs (edit the JSON with `breakInheritance` on that path, or `icacls /remove`), then remove the entry from `roleAssignments` **and** delete the assignment in Azure. Deployments are incremental, so redeploying without the entry leaves the existing assignment in place:

```bash
SA_ID=/subscriptions/790e87d4-13fd-4b81-88cc-1507b51f9a61/resourceGroups/rg-azfileshare-prod-noe-001/providers/Microsoft.Storage/storageAccounts/stazfilespremprodnoe001
# Find the assignment for the group, then delete it by ID
az rest --method get --url "https://management.azure.com${SA_ID}/fileServices/default/fileshares/<share>/providers/Microsoft.Authorization/roleAssignments?api-version=2022-04-01&\$filter=assignedTo('<group objectId>')" \
  --query "value[].{id:id, scope:properties.scope}" -o table
az role assignment delete --ids <assignment id>
```

## Share folders (createFolders)

The folder trees for the shares come from `azsharestructure/s0X.json` (see [Shares s01–s06](#shares-s01s06-and-entra-users)). Bicep creates the folders; [Set-FolderAccessRest.ps1](scripts/Set-FolderAccessRest.ps1) sets the permissions.

### Creating the folders with Bicep (`createFolders`)

ARM has no resource type for folders inside a file share, so Bicep creates them through a deployment script ([modules/storage/fileShareFolders.bicep](modules/storage/fileShareFolders.bicep)):

1. `azfileshare.bicep` reads the trees from `azsharestructure/s01.json` … `s06.json` (`loadJsonContent`), so folder names live in one place, and flattens it level by level so parents come first. Only shares that are also in the `shares` parameter are used.
2. The module creates a user-assigned managed identity `id-stazfilespremprodnoe001-folders` with **Storage File Data Privileged Contributor** on the account.
3. A deployment script `ds-stazfilespremprodnoe001-folders` (Azure CLI in a temporary container) runs `az storage directory create --auth-mode login --backup-intent` for each folder, retrying while the role assignment propagates. Existing folders are left alone.
4. The script reruns only when the folder list changes (`forceUpdateTag` = hash of the list).

|                       | Bicep (`createFolders`)                        | `Set-FolderAccessRest.ps1`                     |
| --------------------- | ---------------------------------------------- | ---------------------------------------------- |
| Creates folders       | Yes                                            | No                                             |
| Sets NTFS permissions | **No** (folders get the parent's default ACL)  | Yes                                            |
| Runs from             | Any deployment, incl. the Mac                  | Any OS with the Azure CLI login, incl. the Mac |
| Network               | Public endpoint (script runs outside the VNet) | Public endpoint, or the private endpoint over the tunnel |

Use Bicep to create the tree, then `Set-FolderAccessRest.ps1` to apply the permissions.

What it adds and what to watch:

- **Requires public network access.** With `enablePublicNetworkAccess = false` the deployment stops with an error, because the script container cannot reach the share. Turn `createFolders` off before closing public access, or extend the module with deployment script private networking (a subnet delegated to `Microsoft.ContainerInstance/containerGroups` in the spoke).
- **Extra resources:** the managed identity, its role assignment, the deployment script resource (kept 1 hour) and a temporary storage account and container instance that Azure creates for the run and removes on success. Policies that block container instances or storage accounts with shared key access in the landing zone will block the script.
- **Removing a folder from the JSON does not delete it** in the share.
- **Renaming a folder in the JSON creates a new folder** next to the old one. Rename in the share first, then update the JSON.

To check the share against the JSON, list it recursively:

```bash
walk() {
  az storage file list --account-name stazfilespremprodnoe001 --share-name s01 --auth-mode login --backup-intent \
    ${1:+--path "$1"} --query "[?type=='dir'].name" -o tsv | while IFS= read -r d; do
    echo "${1:+$1/}$d"; walk "${1:+$1/}$d"
  done
}
walk
```

### Deleting a folder (AzCopy)

Neither Bicep nor the scripts delete folders. To remove one, with everything in it, use AzCopy (installed in the devcontainer by [post-create.sh](../.devcontainer/post-create.sh)) with your Azure CLI login:

```bash
az login --tenant 393307ec-c3cc-4b86-9450-3913c933d3bc   # if not already logged in
export AZCOPY_AUTO_LOGIN_TYPE=AZCLI
export AZCOPY_TENANT_ID=393307ec-c3cc-4b86-9450-3913c933d3bc

# Optional: see what will be deleted
azcopy list "https://stazfilespremprodnoe001.file.core.windows.net/s01/TOSL/sal127"

azcopy remove "https://stazfilespremprodnoe001.file.core.windows.net/s01/TOSL/sal127" --recursive
```

In PowerShell (`pwsh`), set the variables with `$env:` instead of `export`:

```powershell
$env:AZCOPY_AUTO_LOGIN_TYPE = 'AZCLI'
$env:AZCOPY_TENANT_ID = '393307ec-c3cc-4b86-9450-3913c933d3bc'
```

- **AzCopy not found** (`The term 'azcopy' is not recognized`): install it, on macOS with `brew install azcopy`, on Windows with `winget install Microsoft.Azure.AZCopy.10`, then open a new terminal.
- **There is no undo** unless share soft delete or a snapshot covers it. Check the path twice; quote it, since folder names contain spaces.
- Your user needs **Storage File Data Privileged Contributor** on the storage account (the SMB share roles are not enough for OAuth access over REST).
- AzCopy uses the REST endpoint, so it needs network access to the account: public network access enabled, or run it from a machine that resolves the private endpoint over the tunnel.
- **Remove the folder from the share's `azsharestructure/s0X.json` as well**, or the next deployment with `createFolders = true` creates it again.

## Shares s01–s06 and Entra users

Five additional shares are defined in [azsharestructure/](azsharestructure/) and **deployed** (2026-11-30): the shares and folders by `azfileshare.bicep` (`createFolders`), the permissions by [Set-FolderAccessRest.ps1](scripts/Set-FolderAccessRest.ps1). Each top-level folder lives in exactly one share. Full details (trees, permissions, schema, usage): [azsharestructure.md](azsharestructure.md).

| Share                      | File                                                                     | Content                                                   | Access                                              |
| -------------------------- | ------------------------------------------------------------------------ | --------------------------------------------------------- | --------------------------------------------------- |
| `s01`                      | [s01.json](azsharestructure/s01.json)                                      | `TOSL` with 42 folders (39 `salNNN`, `FPC`, `KPC`, `SPC`) | `r.users.tosl_alle`, `r.users.tsol_alle`, 2 cloud test users on `TOSL`; 42 users `s01.tosl.*` = Modify on their `TOSL/<folder>` |
| `s02`                      | [s02.json](azsharestructure/s02.json)                                      | 6 / 17 / 59 folders (`level1/level2/level3`)              | `r.users.<top>_alle` = Modify per top-level folder; 59 users `s02.<top>.<loc>.<room>` = Modify on their courtroom folder |
| `s03`                      | [s03.json](azsharestructure/s03.json)                                      | 6 / 17 / 58 folders (`level1/level2/level3`)              | `r.users.<top>_alle` = Modify per top-level folder; 58 users `s03.<top>.<loc>.<room>` = Modify on their courtroom folder (no root List) |
| `s04`                      | [s04.json](azsharestructure/s04.json)                                      | 8 / 21 / 62 folders (`level1/level2/level3`)              | `r.users.<top>_alle` = Modify per top-level folder ; 62 users `s04.<top>.<loc>.<room>` = Modify on their courtroom folder (no root List) |
| `s05`                      | [s05.json](azsharestructure/s05.json)                                      | 7 / 16 / 64 folders (`level1/level2/level3`)           | `r.users.<top>_alle` = Modify per top-level folder ; 64 users `s05.<top>.<loc>.<room>` = Modify on their courtroom folder (no root List) |
| `s06`                      | [s06.json](azsharestructure/s06.json)                                      | Test share: `DATR` / `sal1`–`sal3`                         | `afs.users.datr_test` (cloud-only) = Modify on `DATR` |

All five are in `shares` in [params/azfileshareprem.bicepparam](params/azfileshareprem.bicepparam) (share names need 3–63 characters, hence `s01` … `s05`; the files are named after the share, `s01.json` … `s05.json`). Below every top-level folder, inheritance is on: a group on a top-level folder reaches all folders and files below it.

### How roles and permissions are applied

The JSON files in [azsharestructure/](azsharestructure/) are the source of truth for the Premium storage account `stazfilespremprodnoe001` ([params/azfileshareprem.bicepparam](params/azfileshareprem.bicepparam), `s01` 500 GiB + `s02`–`s05` 300 GiB + `s06` 100 GiB). Apply every change to it.

| Layer | Source | Command (per account) |
| --- | --- | --- |
| Share role (RBAC, *may connect*) | `principals[].shareRole` in `s0X-identity.json` | `az deployment group what-if` / `create … --parameters params/azfileshareprem.bicepparam` |
| Folder permissions (NTFS, *may read/write where*) | `access` / `root.access` in `s0X.json` | `./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s0X.json -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU [-StorageAccountName stazfilespremprodnoe001]` with `-WhatIf` first, then without, then `-WhatIf` again (expect 0 changes) |
| Users (Entra ID) | `users` in `s0X-identity.json` | create, then `Reset-EntraUserPasswords.ps1`, optionally `Add-EntraGroupMembers.ps1` |

Step-by-step runbook, expected what-if output, rights and the courtroom-user procedure: [azsharestructure.md – Runbook](azsharestructure.md#runbook-share-roles-and-folder-permissions) and [Procedure: adding courtroom users](azsharestructure.md#procedure-adding-courtroom-users-one-user-per-folder).

### Script: Set-FolderAccessRest.ps1

Applies the `access` entries of a share file to existing folders over the Azure Files REST API, with the Azure CLI (Entra) login. No SMB, domain controller or account key, so it also runs on macOS. Details: [azsharestructure.md](azsharestructure.md#usage--set-folderaccessrestps1).

|          |                                                                                                                       |
| -------- | --------------------------------------------------------------------------------------------------------------------- |
| Run as   | `az login` user with **Storage File Data Privileged Contributor** on the storage account (+ Owner/UAA for share roles) |
| Requires | Identities in Entra ID (on-prem SID if synced from AD, else the cloud SID `S-1-12-1-…`), HTTPS to the storage account |
| Command  | `./scripts/Set-FolderAccessRest.ps1 -ConfigPath azsharestructure/s02.json -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU -WhatIf`, then without `-WhatIf` (standard run) |

| Parameter            | Purpose                                                                                                     |
| -------------------- | ----------------------------------------------------------------------------------------------------------- |
| `-IdentityPath`      | Identity file; default `<share file>-identity.json`. SIDs, object IDs and share roles are taken from it (no Graph lookup) |
| `-ConfigPath`        | Share file (`s01.json` … `s05.json`)                                                                          |
| `-NormalizeTopLevel` | Clean the Azure default ACL on top-level folders: no `BUILTIN\Users`, no duplicate entries, no generic rights |
| `-RemovePrincipal`   | Remove a principal from the top-level folders and so from everything below, e.g. `AU` (Authenticated Users); not applied to the root |
| `-StorageAccountName` | `stazfilespremprodnoe001` |
| `-IncludeRoot`       | Also apply the share root: add missing `root.access` entries (List for the share's groups); nothing is removed at the root |
| `-RemoveFromRoot`    | With `-IncludeRoot`: remove these principals (name or SID) from the share root. Refuses `AU` / `BU` |
| `-AssignShareRole`   | Also give every identity in the file an SMB share role (`-ShareRole`, default `Contributor`)                 |
| `-WhatIf`            | Show what would change; `-Verbose` shows old and new SDDL                                                    |

- Top-level folders keep their ACL (plus missing JSON entries); every folder below gets inheritance on, keeps only its JSON entries as explicit entries and is rebuilt from its parent (Azure default entries such as `Authenticated Users` are dropped). Files: use `Repair-AclInheritance.ps1`.
- Only folders whose ACL changes are written, so it can be rerun. Previous ACLs go to `acl-backup-<share>-<timestamp>.json`.
- **Share root** (only with `-IncludeRoot`): keeps the Azure default ACL (Administrators, SYSTEM, CREATOR OWNER, **Authenticated Users = Modify, BUILTIN\Users = Read**) and gets **List** for the share's groups added; nothing is removed there. Without Authenticated Users / BUILTIN\Users users could not open the share (2026-12-02), so they stay. Never change the root over SMB: Windows would push Authenticated Users = Modify into all folders. Details: [Share root permissions](azsharestructure.md#share-root-permissions).

#### Removing a principal from all folders

Removing an entry from the JSON does not remove it from the shares. To take a principal (e.g. `VisningsPC-KioskUserPool`, share level only since 2026-12-04) out of every folder, file and share root:

```powershell
cd scripts
$sid = 'S-1-12-1-2603668053-1316529268-2528514181-320278795'   # VisningsPC-KioskUserPool
foreach ($s in 's01','s02','s03','s04','s05','s06') {
  $cfg = Get-Content -Raw "../azsharestructure/$s.json" | ConvertFrom-Json
  foreach ($f in $cfg.shares[0].folders) { ./Repair-AclInheritance.ps1 -ShareName $s -Path $f.name -Remove $sid -WhatIf }
  ./Set-FolderAccessRest.ps1 -ConfigPath "../azsharestructure/$s.json" -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU -RemoveFromRoot $sid -WhatIf
}
```

Run it without `-WhatIf` once the preview looks right. The share role (RBAC) is not touched.
- Over REST the root is addressed as `<share>/` (trailing slash); a root that was never set has no stored ACL and gets an implicit default with `Authenticated Users` and `BUILTIN\Users`.
- Adding a top-level folder or group, step by step (JSON, identity file, Bicep, this script, Repair for files): [Procedure](azsharestructure.md#procedure-adding-a-top-level-folder-or-a-group).

### Script: Repair-AclInheritance.ps1

Standalone script that pushes the permissions of **one folder** down to all subfolders **and files** below it, for any share, over REST. Use it after content was uploaded with the portal, Storage Explorer or AzCopy, or after permissions were changed in the portal: over REST Azure Files does not calculate inheritance, so new items keep the Azure default ACL (with `Authenticated Users` and `BUILTIN\Users`) and get nothing from their parent.

| Parameter               | Purpose                                                                                                 |
| ----------------------- | ------------------------------------------------------------------------------------------------------- |
| `-ShareName`, `-Path`   | Share and starting folder (required), e.g. `s01` and `Demofiler` or `TOSL/sal127`. The share root is not supported by the script |
| `-Grant`                | Add entries on the starting folder first: `'identity=Read\|ReadWrite\|List\|FullControl'`               |
| `-Remove`               | Remove principals from the starting folder and from the explicit entries of everything below (`AU`, `BU`, name or SID) |
| `-ReplaceChildExplicit` | Children get inherited entries only (Explorer "Replace all"). Default: children keep their own explicit entries |
| `-NoFiles`              | Folders only                                                                                            |
| `-RestoreFrom`          | Put the ACLs from a backup file back                                                                    |
| `-WhatIf`, `-Verbose`   | Preview; show old and new SDDL per item                                                                 |

```powershell
./scripts/Repair-AclInheritance.ps1 -ShareName s01 -Path Demofiler -Remove AU, BU -WhatIf
./scripts/Repair-AclInheritance.ps1 -ShareName s01 -Path Demofiler -Remove AU, BU
./scripts/Repair-AclInheritance.ps1 -ShareName s02 -Path TROG -Grant 'r.users.trog_alle=ReadWrite' -Remove AU, BU
./scripts/Repair-AclInheritance.ps1 -RestoreFrom ./acl-backup-s01-Demofiler-<timestamp>.json
```

- Only items whose ACL changes are written; rerunning is safe. Old ACLs go to `acl-backup-<share>-<path>-<timestamp>.json`.
- File content, size, attributes, timestamps and content headers are kept.
- Uploading over SMB (mapped drive, `robocopy`) applies inheritance automatically and needs no repair. Empty folders created with `az storage directory create --auth-mode login --backup-intent` also inherited directly (observed 2026-12-03).
- Renaming a folder is not possible over REST: create the new one, delete the old (empty) one; see [Changing the structure](azsharestructure.md#changing-the-structure).
- Which way of granting access is inherited (Explorer, `icacls`, portal, the scripts) and how manual changes survive script runs: [azsharestructure.md](azsharestructure.md#granting-access-later--what-is-inherited).

### Script: Add-EntraGroupMembers.ps1

Adds the users of one or more identity files to an Entra ID group, by default `VisningsPC-KioskUserPool`. Uses Microsoft Graph through `az rest` (no `Connect-MgGraph`). Membership only; no folder or share permissions are changed.

|          |                                                                                                                       |
| -------- | --------------------------------------------------------------------------------------------------------------------- |
| Run as   | `az login` as group owner, **Groups Administrator** or **User Administrator**                                          |
| Command  | `./scripts/Add-EntraGroupMembers.ps1 -ConfigPath azsharestructure/s02-identity.json -WhatIf`, then without `-WhatIf` |

| Parameter     | Default                    | Purpose                                     |
| ------------- | -------------------------- | ------------------------------------------- |
| `-ConfigPath` | required                   | One or more identity JSON files             |
| `-Group`      | `VisningsPC-KioskUserPool` | Group displayName or object ID              |
| `-User`       | all                        | Only these `mailNickname`s                  |
| `-WhatIf`     | off                        | Show which users would be added             |

- Existing members are skipped, so it can be rerun; users that don't exist are reported and skipped.
- Refuses groups synced from AD and dynamic groups.

### Script: Reset-EntraUserPasswords.ps1

Resets the password of every user in an identity file (or only `-User`) to a **new random passphrase per user** (three words, a number, hyphens and a special character, at least 16 characters, with no fixed pattern: random order, random case per word, 1–4 digits, special character at a random position, e.g. `maling-15-Jakke-arena%`), with `forceChangePasswordNextSignIn = false`, so the users don't have to change it at first sign-in. Uses Microsoft Graph through `az rest` (no `Connect-MgGraph`).

|          |                                                                                                                              |
| -------- | ---------------------------------------------------------------------------------------------------------------------------- |
| Run as   | `az login` as **User Administrator** (or higher)                                                                             |
| Command  | `./scripts/Reset-EntraUserPasswords.ps1 -ConfigPath azsharestructure/s06-identity.json -Csv -WhatIf`, then without `-WhatIf` |
| Output   | `azsharestructure/s06-identitypass.csv` (`s0X-identity.json` → `s0X-identitypass.csv`)                                       |

| Parameter            | Default  | Purpose                                                                                              |
| -------------------- | -------- | ---------------------------------------------------------------------------------------------------- |
| `-ConfigPath`        | required | One or more identity JSON files                                                                      |
| `-Csv`               | required | Writes the passwords to `s0X-identitypass.csv`; without it the script stops before anything is reset |
| `-User`              | all      | Only these `mailNickname`s (exactly one = single-user mode, see below)                               |
| `-Length`            | 16       | Minimum passphrase length (16–64)                                                                    |
| `-WhatIf`            | off      | Show which users would be reset; no file written                                                     |
| `-UserPrincipalName` |          | Single user: you type the password (hidden prompt) or pass `-Password`; no file, no `-Csv` needed    |

- Users that don't exist, and users synced from AD (password comes from AD), are skipped. Any other lookup error (sign-in expired, Conditional Access, rights) stops the script: run `az login` again.
- Only successful resets are written to the CSV (`userPrincipalName`, `displayName`, `folder`, `password`; UTF-8 with BOM for Excel); the file is `chmod 600` and ignored by git (`*-identitypass.csv` in `.gitignore`).
- **The CSV is a secret:** hand the passwords out through a secure channel and delete the file afterwards. A new run overwrites it.
- The CSV is created readable by your user only. To read or export it from another account: `chmod 644 azsharestructure/s0X-identitypass.csv`; lock it again with `chmod 600` (or delete it) after handout. See [azsharestructure.md – Resetting passwords](azsharestructure.md#resetting-passwords--reset-entrauserpasswordsps1).

### Script: New-EntraUsers.ps1

Creates Entra ID users from one or more identity files, e.g. [azsharestructure/s01-identity.json](azsharestructure/s01-identity.json) (42 users for `s01`) [azsharestructure/s02-identity.json](azsharestructure/s02-identity.json) (59 users for `s02`) and [azsharestructure/s06-identity.json](azsharestructure/s06-identity.json) (3 users for `s06`). UPN = `<mailNickname>@<upnSuffix>`.

|          |                                                                                                              |
| -------- | ------------------------------------------------------------------------------------------------------------ |
| Run as   | **User Administrator** (or higher) in the tenant                                                             |
| Requires | `Microsoft.Graph.Users` module; the `upnSuffix` domain (`domstol.no`) verified in the tenant                 |
| Command  | `./scripts/New-EntraUsers.ps1 -ConfigPath azsharestructure/s01-identity.json -WhatIf`, then without `-WhatIf` |

| Parameter     | Default           | Purpose                                                    |
| ------------- | ----------------- | ---------------------------------------------------------- |
| `-ConfigPath` | required          | One or more identity JSON files, comma-separated           |
| `-Password`   | prompted (masked) | Same password for every new user; never stored in the repo |
| `-TenantId`   | current context   | Tenant to sign in to                                       |
| `-WhatIf`     | off               | Show which users would be created                          |

- Validates all files first (required fields, valid `mailNickname`, no duplicate UPNs across files).
- Skips users that already exist, so it can be rerun after adding users.
- `forceChangePasswordNextSignIn` is `false` in `s01-identity.json` (test setup). The shared password is for test only.

## Monitoring (monitoring.bicep)

[monitoring.bicep](monitoring.bicep) with [params/monitoring.bicepparam](params/monitoring.bicepparam) is a separate deployment in the same resource group; it does not change the storage account. It calls [modules/monitoring/shareCapacityAlert.bicep](modules/monitoring/shareCapacityAlert.bicep).

| Resource | Name | Behaviour |
| --- | --- | --- |
| Action group | `ag-azfileshare-prod-noe-001` | Email (common alert schema) to `emailReceivers` |
| Metric alert per share | `alert-stazfilespremprodnoe001-<share>-capacity` | `PercentFileShareUtilization` (dimension `FileShare = <share>`) on `fileServices/default`, Average over 6 h, evaluated every hour, `>= percentThreshold` (85 = 15 % or less left), severity 2. Resolved email when it drops below again |

The metric is used capacity in percent of the share quota, so the alert follows a quota change without a redeploy. Capacity metrics are hourly, so an alert can arrive 1–2 hours after the threshold is crossed. `s06` (test share) is not monitored.

| Parameter | Default | Description |
| --- | --- | --- |
| `storageAccountName` | – | Existing account in the resource group |
| `shares` | – | Share names to monitor (`s01`–`s05`) |
| `percentThreshold` | `85` | Alert at this percentage used |
| `emailReceivers` | – | Email addresses |
| `actionGroupName`, `actionGroupShortName` | – | Action group name; short name max 12 characters |
| `severity` | `2` | 0 Critical … 4 Verbose |

```bash
# From Bicep/
az deployment group what-if --subscription 790e87d4-13fd-4b81-88cc-1507b51f9a61 -g rg-azfileshare-prod-noe-001 \
  --template-file monitoring.bicep --parameters params/monitoring.bicepparam
az deployment group create --subscription 790e87d4-13fd-4b81-88cc-1507b51f9a61 -g rg-azfileshare-prod-noe-001 \
  --name monitoring-$(date +%Y%m%d%H%M) --template-file monitoring.bicep --parameters params/monitoring.bicepparam
```

To add a share, recipient or change the threshold: edit `params/monitoring.bicepparam` and redeploy. Removing a share from `shares` does not delete its alert (incremental deployment): delete it with `az monitor metrics alert delete -g rg-azfileshare-prod-noe-001 -n alert-stazfilespremprodnoe001-<share>-capacity`.

## Decisions

| Choice                                                       | Accepted cost                                                                                  | Alternative                                                                                                                                                      |
| ------------------------------------------------------------ | ---------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| AZ SKUs only (`VpnGw1AZ` default)                            | None vs non-AZ; VpnGw1-5 non-AZ are retired                                                    | `VpnGw2AZ`+ for > 650 Mbps or > 1000 VMs                                                                                                                         |
| No Azure Firewall / route tables                             | Spoke-to-spoke traffic is not possible (peering is not transitive); no central inspection      | Add Firewall + UDRs in the hub when inspection or spoke-to-spoke is required                                                                                     |
| Gateway transit via peering                                  | Spokes depend on the hub gateway                                                               | VPN per spoke (more cost, no central control)                                                                                                                    |
| Azure Files: private endpoint, public access off by default  | DNS must be right on-prem; endpoint costs per hour                                             | Public endpoint + firewall allowlist (SMB 445 over the internet, often blocked by ISPs). `enablePublicNetworkAccess` opens it from all networks for testing only |
| Azure Files: central `privatelink.file` zone in connectivity | Cross-subscription dependency                                                                  | Zone per workload RG (collides with the next workload); no zone (Azure-side clients would resolve the public IP and be blocked)                                  |
| Azure Files: static A record on-prem                         | One manual record per storage account                                                          | Azure DNS Private Resolver + conditional forwarder (worth it with many private endpoints)                                                                        |
| Azure Files: Standard ZRS, Hot                               | HDD latency                                                                                    | Premium ZRS (SSD) when IOPS or latency matter                                                                                                                    |
| Azure Files: Entra Kerberos on                               | Entra admin steps (consent, Conditional Access exclusion, client policy); account key disabled | Kerberos off: shared key = full access, no per-user control                                                                                                      |

## Flags: on vs off

| Flag (`main.bicep` parameter)                        | On                                                                   | Off (default unless noted)                                                                                 |
| ---------------------------------------------------- | -------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------- |
| `vpnGateway.activeActive`                            | 2 public IPs; on-prem device must build 2 tunnels                    | 1 public IP, active-standby failover (~10-90 s)                                                            |
| `vpnGateway.enableBgp` + `onPremSites[].bgpSettings` | Routes learned dynamically; site prefix can be just the BGP peer /32 | Static: every on-prem prefix in `addressPrefixes`, every new spoke prefix configured on the on-prem device |
| `spokes[].useHubGateway` (default **on**)            | Spoke reaches on-prem through the hub                                | Spoke reaches only the hub VNet; no on-prem route                                                          |

When using the modules directly, `enableBgp` must be set consistently on `vpnGateway`, `vpnConnection` and the local network gateway's `bgpSettings`; `main.bicep` derives it for you.

## Steps outside the IaC

| Step                                                                                                                         | Where / who                        | Why out of band                                      |
| ---------------------------------------------------------------------------------------------------------------------------- | ---------------------------------- | ---------------------------------------------------- |
| Configure the on-premises VPN device (peer IP(s) from `vpnGatewayPublicIps` output, PSK, IKE/IPsec proposal, Azure prefixes) | On-prem network team               | Outside Azure                                        |
| Add new spoke address ranges to the on-prem device and firewall (static routing only)                                        | On-prem network team               | Outside Azure                                        |
| Create the Key Vault (`enabledForTemplateDeployment`) and one PSK secret per site                                            | Platform team, before first deploy | Secret must not live in the repo                     |
| Grant the deployment identity Contributor on the connectivity and landing zone subscriptions                                 | Platform team                      | `main.bicep` creates RGs and peerings in all of them |
| Check ALZ policy assignments (NSG on subnets, deny public IP in LZs) do not block the hub                                    | Platform team                      | Policy is governed separately                        |

## Troubleshooting

| Symptom                                                                                                                                  | Likely cause                                                                                                                             | Fix                                                                                                                                                                                    |
| ---------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Users can browse the share and folders but cannot create, upload or delete files over SMB                                                | Share role only effective as Reader: the SMB Share Contributor assignment is on the wrong scope (`…/fileServices/default/shares/<share>` is ignored; it must be `…/fileshares/<share>`), or the user's Kerberos ticket predates the role/group (sign out and in, `klist purge`) |
| Upload fails in the Azure portal / Storage Explorer although the user has Modify on the folder                                           | REST ignores SMB roles and NTFS: it needs Storage File Data Privileged Contributor (bypasses folder ACLs). Users should work over SMB (mapped drive) |
| Mapped drive (script) can read but not write                                                                                             | Script maps with other credentials (`cmdkey`, `-Credential`, account key) instead of the user's Kerberos sign-in; check `net use`, `cmdkey /list`, `klist` |
| Spoke-to-hub peering fails on `useRemoteGateways`                                                                                        | Hub gateway not deployed yet, or hub side lacks `allowGatewayTransit`                                                                    | Deploy the gateway first; use `hubSpokePeering` so both sides are set together                                                                                                         |
| Peering fails with overlapping address space                                                                                             | Spoke range overlaps hub or another peered VNet                                                                                          | Fix the address plan before peering                                                                                                                                                    |
| Gateway deployment fails on subnet                                                                                                       | `GatewaySubnet` missing, misnamed or smaller than /27                                                                                    | Name it exactly `GatewaySubnet`, /27 or larger                                                                                                                                         |
| Gateway deployment fails on public IP                                                                                                    | Basic SKU or non-zonal IP in a zonal region                                                                                              | Use `publicIpAddress.bicep` (Standard); set `publicIpZones: []` only in regions without zones                                                                                          |
| Connection stays `NotConnected` / `Connecting`                                                                                           | PSK mismatch, IKE/IPsec proposal mismatch, wrong peer IP                                                                                 | Compare on-prem config with `ipsecPolicies` and the `publicIpAddresses` output; check `IKEDiagnosticLog` (needs diagnostic settings on the gateway, e.g. from ALZ policy)              |
| Connected, but spokes cannot reach on-prem                                                                                               | Static routing: spoke range not configured on the on-prem device; or NSG blocks                                                          | Add spoke ranges on-prem, or switch to BGP; check NSG rules                                                                                                                            |
| Need a bigger `GatewaySubnet`                                                                                                            | Subnet cannot be resized while the gateway is in it                                                                                      | Delete the gateway, resize, redeploy; plan the size up front                                                                                                                           |
| Deployment fails reading the PSK from Key Vault                                                                                          | `enabledForTemplateDeployment` is off, the identity lacks `vaults/deploy/action`, or the secret name differs from `sharedKeySecretName`  | Fix the vault setting, role or name                                                                                                                                                    |
| Redeploy fails on a subnet, or removes one                                                                                               | Subnets are defined inline; a subnet added in the portal is not in the template                                                          | Add every subnet to the parameter file, never in the portal                                                                                                                            |
| Deployment fails in a landing zone subscription with authorization error                                                                 | Identity has rights only in the connectivity subscription                                                                                | Grant Contributor on the landing zone subscription                                                                                                                                     |
| Preflight: `Requested value 'DHGroup20' was not found` on the connection                                                                 | Azure names DH group 20 `ECP384` (19 = `ECP256`)                                                                                         | Set `connection.ipsecPolicies[].dhGroup: 'ECP384'` in `params/main.bicepparam`                                                                                                         |
| `azfileshare.bicep` fails: subnet or resource group not found                                                                            | `main.bicep` not deployed yet                                                                                                            | Deploy `main.bicep` first                                                                                                                                                              |
| `createFolders = true needs enablePublicNetworkAccess = true`                                                                            | Folders requested while public access is off                                                                                             | Set `createFolders = false`, or turn public access on for the run                                                                                                                      |
| Deployment script `ds-stazfilespremprodnoe001-folders` fails with `AuthorizationPermissionMismatch` after 10 retries                         | Role assignment for the managed identity not yet active, or a policy blocks it                                                           | Rerun the deployment; check the role on the storage account. Logs: `az deployment-scripts show-log --resource-group rg-azfileshare-prod-noe-001 --name ds-stazfilespremprodnoe001-folders` |
| `PolicyDeployment_*` fails in `rg-azfileshare-prod-noe-001` a few minutes after a `createFolders` run: `x...azscripts ... was not found` | ALZ diagnostic-settings policy targets the temporary script storage account and container instance, which Azure already removed          | Harmless; ignore. The folder deployment itself succeeded                                                                                                                               |
| Private endpoint fails on IP                                                                                                             | `staticIp` outside `snet-pe`, in the reserved first four addresses, or already used                                                      | Pick a free address from .68 upward in `10.0.100.64/27`                                                                                                                                |
| Private endpoint fails on DNS zone group                                                                                                 | Identity lacks join rights on the central zone                                                                                           | Contributor or Private DNS Zone Contributor on the connectivity hub RG                                                                                                                 |
| `InvalidPrivateDnsZoneIds ... has invalid private dns zone ids`                                                                          | The zone in `privateDnsZoneId` does not exist: `main.bicep` has not completed with `privateDnsZoneNames` set                             | Deploy `main.bicep` successfully first; check with `az network private-dns zone show --subscription $CONN_SUB -g $HUB_RG -n privatelink.file.core.windows.net`                         |
| On-prem `Resolve-DnsName` returns a public IP                                                                                            | On-prem DNS record missing or under the wrong name                                                                                       | Create the zone `stazfilespremprodnoe001.file.core.windows.net` with the apex A record                                                                                                     |
| Resolves to 10.0.100.69 but port 445 fails                                                                                               | Spoke range not routed into the tunnel, on-prem firewall blocks 445, or NSG on `snet-pe`                                                 | Check the on-prem route and firewall; NSG allows 445 from `10.150.0.0/16` and the spoke                                                                                                |
| `net use` with the key fails with error 5 / 1326                                                                                         | Kerberos is on (NTLMv2 and shared key disabled) or wrong key                                                                             | Use identity-based mount, or check `enableEntraKerberos`                                                                                                                               |
| Kerberos mount prompts for credentials                                                                                                   | Admin consent/identifier URIs missing, MFA Conditional Access on the storage app, or client policy not applied (`klist get cifs/<host>`) | Run `Complete-EntraKerberosSetup.ps1`, exclude the app from MFA, apply the client policy                                                                                               |
| Windows 10 client cannot connect                                                                                                         | Channel encryption restricted to AES-256-GCM                                                                                             | Keep `AES-128-GCM;AES-256-GCM` (module default)                                                                                                                                        |
| `Connect-MgGraph` / `az ad`: `InteractiveBrowserCredential authentication failed:` with no reason                                        | Conditional Access blocks Microsoft Graph (`AADSTS53003`); see the inner error with `$Error[0].Exception.InnerException.Message` and the policy in the Entra sign-in logs (correlation ID) |
| `KeyBasedAuthenticationNotPermitted` in the portal, Storage Explorer or `New-AzStorageContext -StorageAccountKey`                        | Shared key is disabled (Kerberos mode); switch to Microsoft Entra auth (`--auth-mode login`, `-UseConnectedAccount`) |
| Share creation fails with `OutOfRangeInput` (name length)                                                                                | Share names need 3–63 characters (`s1` → `s01`) |
| `The specified parent path '/ALAG' does not exist` (RestSetAcls)                                                                         | Paths are relative to the share root: `-Path "ALAG"`, without a leading `/` |
