# Azure File Share baseline

Advania's standard delivery for **Azure Files over a site-to-site VPN**: on-premises Windows clients reach SMB file shares through a private endpoint in a landing zone spoke, with Entra Kerberos (identity-based access, no account key), share-level RBAC and NTFS folder permissions managed as code.

| What | Where |
| --- | --- |
| Hub-spoke network, VPN gateway, S2S connection, private DNS zone | [Bicep/main.bicep](Bicep/main.bicep) + [Bicep/params/main.bicepparam](Bicep/params/main.bicepparam) |
| Storage account, shares, private endpoint, share roles, folder creation | [Bicep/azfileshare.bicep](Bicep/azfileshare.bicep) + [Bicep/params/azfileshareprem.bicepparam](Bicep/params/azfileshareprem.bicepparam) |
| Capacity alerts | [Bicep/monitoring.bicep](Bicep/monitoring.bicep) + [Bicep/params/monitoring.bicepparam](Bicep/params/monitoring.bicepparam) |
| Folder structure and permissions (JSON) | [Bicep/azsharestructure/](Bicep/azsharestructure/), documented in [Bicep/azsharestructure.md](Bicep/azsharestructure.md) |
| Post-deployment, permission, user and drive-mapping scripts | [Bicep/scripts/](Bicep/scripts/) |
| Restore guide (soft delete, snapshots, Azure Backup) | [Bicep/restoresoftdelete.md](Bicep/restoresoftdelete.md) |

Full documentation: [Bicep/README.md](Bicep/README.md).

## Using this baseline for a new customer

1. Create a new repository from this one.
2. Fill in [CODEOWNERS](CODEOWNERS) and [CONTRIBUTORS.md](CONTRIBUTORS.md).
3. Replace every value marked **REVIEW** in `Bicep/params/*.bicepparam`, such as subscription IDs, on-prem IP and ranges, storage account name, private endpoint IP and alert recipients.
4. Replace the example share in `Bicep/azsharestructure/` (`share01.json`, `share01-identity.json`, `sharedaccess.json`) with the customer's shares, groups and users. Every ID in the examples is a placeholder.
5. Copy `Bicep/scripts/Set-ShareDriveMapping.ps1` once per share and set its defaults.
6. Deploy in the order described in [Bicep/README.md](Bicep/README.md#deployment).

Never commit passwords, pre-shared keys or generated password files (see [.gitignore](.gitignore)).
