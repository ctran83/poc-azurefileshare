# Azure File Share – folder structure and permissions

This document describes the share definition files `s01.json` … `s05.json` in [azsharestructure/](./azsharestructure/) (deployed as shares `s01` … `s05`): how they are structured, how permissions are set on each level, how to apply them, and how to create the Entra ID users for `s01`.

## Files

| File                                                                  | Share name   | Content                                                                                              |
| --------------------------------------------------------------------- | ------------ | ---------------------------------------------------------------------------------------------------- |
| [s01.json](./azsharestructure/s01.json)                                 | `s01`        | `TOSL` with 42 folders (39 `salNNN` + `FPC`, `KPC`, `SPC`), one user per folder (`s01.tosl.<folder>`) |
| [s01-identity.json](./azsharestructure/s01-identity.json)               | `s01`        | The 42 Entra ID users for `s01`, input for [New-EntraUsers.ps1](./scripts/New-EntraUsers.ps1)         |
| [s02-identity.json](./azsharestructure/s02-identity.json)               | `s02`        | Groups (principals) + 59 Entra ID users `s02.<top>.<location>.<room>`, one per courtroom folder (parked in `s02.json`) |
| s03-identity.json … s05-identity.json                                  | `s02` … `s05` | The groups used in the share file: object ID, SID, share role (see [Identity files](#identity-files--s0x-identityjson)) |
| [s02.json](./azsharestructure/s02.json)                                 | `s02`        | 6 courts / 17 locations / 59 courtrooms (`level1/level2/level3`)                                     |
| [s03.json](./azsharestructure/s03.json)                                 | `s03`        | 6 courts / 17 locations / 58 courtrooms (`level1/level2/level3`)                                     |
| [s04.json](./azsharestructure/s04.json)                                 | `s04`        | 8 courts / 21 locations / 62 courtrooms (`level1/level2/level3`)                                     |
| [s05.json](./azsharestructure/s05.json)                                 | `s05`        | 7 courts / 16 locations / 64 courtrooms (`level1/level2/level3`)                                     |
| [s06.json](./azsharestructure/s06.json) / [s06-identity.json](./azsharestructure/s06-identity.json) | `s06` | Test share: `DATR` with `sal1`–`sal3`; `afs.users.datr_test`, `VisningsPC-KioskUserPool` (cloud-only groups) = ReadWrite |
| [sharedaccess.json](./azsharestructure/sharedaccess.json) | `s02` … `s05` | 30 courtrooms shared with another court (**Premium account only**), see [Shared courtrooms](#shared-courtrooms--sharedaccessjson) |

All share files use the same schema. The folders are created by `azfileshare.bicep` (`createFolders`); permissions on `s01` … `s06` are applied with [Set-FolderAccessRest.ps1](./scripts/Set-FolderAccessRest.ps1) (REST, any OS). Users in identity files are created with [New-EntraUsers.ps1](./scripts/New-EntraUsers.ps1). The same files also define the shares `s01`–`s06` on the Premium account `stazfilespremprodnoe001` (`params/azfileshareprem.bicepparam`); `Set-FolderAccessRest.ps1` applies them to that account (`-StorageAccountName stazfilespremprodnoe001`, the script default).

## Current state (2026-12-04)

| Item | State |
| --- | --- |
| Premium account | `stazfilespremprodnoe001` (Premium_ZRS): `s01` 500 GiB, `s02`–`s05` 300 GiB, `s06` 100 GiB; folders, share roles and permissions from the JSON files (2026-12-04). See [Runbook](#runbook-share-roles-and-folder-permissions) |
| Courtroom users | `s01` 42, `s02` 59, `s03` 58, `s04` 62, `s05` 64, `s06` 3 cloud-only users, each ReadWrite on its own folder and SMB Share Contributor on its share |
| Duplicates | Removed: each top-level folder lives in exactly one share (see note below) |
| Inheritance | On for every folder below the top level; the top-level folders carry their own ACL |
| Top-level ACL | `BUILTIN\Administrators`, `SYSTEM` (Full control), `CREATOR OWNER` (Full control, subfolders and files) plus the folder's group. `BUILTIN\Users` and `Authenticated Users` removed |
| Groups | Every top-level folder in `s01` … `s05` gives `r.users.<folder>_alle` = ReadWrite (`s01/TOSL` also `r.users.tsol_alle` and the cloud-only test users; `s03/GULA` also the cloud-only test user `gula.bergen.sal1`). **Applied 2026-12-02**; everything below the top level only inherits (verified: no explicit entries, no `Authenticated Users` / `BUILTIN\Users`) |
| `r.users.da_brukersenteret` | AD-synced group (Brukersenteret / service desk): **Modify on everything** in `s01`–`s06`. In each `s0X.json` it is `ReadWrite` on `root` and on every top-level folder (REST changes do not flow down from the root, so the top-level folders need their own entry; everything below inherits). SMB Share Contributor on each share via `s0X-identity.json`. **Applied 2026-12-07** (Bicep share roles, `Set-FolderAccessRest.ps1` on all shares, `Repair-AclInheritance.ps1` for existing files: 2 in `s01/TOSL`, 8 in `s06/DATR`); rerun preview: 0 changes. Existing files uploaded over REST keep their own ACL: push down with [Repair-AclInheritance.ps1](./scripts/Repair-AclInheritance.ps1) if needed |
| Protected folders | `"protectFolders": { "exempt": [...] }` on a share in `s0X.json` (`s01`–`s06`, 2026-12-11): every folder from the JSON gets an explicit Deny `DELETE` (this folder only) for each identity with ReadWrite on it (directly or from a JSON ancestor), except the exempt ones (`r.users.da_brukersenteret`). Users keep Modify: they can create, change and delete files and any folder that is not in the JSON, including colleagues', but cannot delete or rename the JSON folders. Applied by `Set-FolderAccessRest.ps1`; without the property nothing changes |
| `VisningsPC-KioskUserPool` | Cloud-only Entra group (kiosk / viewing PCs): SMB Share Contributor on the **storage account** (all shares, default of `accountRoleAssignments` in `azfileshare.bicep`) and on `s01`–`s06`. **Share level only**: no entries in folder or file ACLs (removed 2026-12-04). Members include the 42 `s01.tosl.*` users |
| Share roots | Azure default ACL (`Administrators`, `SYSTEM`, `CREATOR OWNER`, `Authenticated Users` = Modify, `BUILTIN\Users` = Read & execute) + List for the share's groups. Restored 2026-12-03 after users could not open the share without them. See [Share root permissions](#share-root-permissions) |
| Share-level roles | SMB Share Contributor for every principal with `shareRole` in `s0X-identity.json` (groups, `VisningsPC-KioskUserPool`, courtroom users), on the `fileshares/<share>` scope, deployed by Bicep. `VisningsPC-KioskUserPool` also on the storage account (`accountRoleAssignments`) |
| Backups | Every `Set-FolderAccessRest.ps1` run writes the previous ACLs to `acl-backup-<share>-<timestamp>.json` |

## Folder structure – s1

```text
s01                       access: (baseline only)
└─ TOSL                   access: r.users.tosl_alle, r.users.tsol_alle, tsol.oslo.sal1, gula.bergen.sal1 = ReadWrite
   ├─ sal127              access: s01.tosl.sal127 = ReadWrite
   ├─ sal164              access: s01.tosl.sal164 = ReadWrite
   ├─ ...                 (one folder per user, same pattern)
   ├─ sal828              access: s01.tosl.sal828 = ReadWrite
   ├─ FPC                 access: s01.tosl.fpc = ReadWrite
   ├─ KPC                 access: s01.tosl.kpc = ReadWrite
   └─ SPC                 access: s01.tosl.spc = ReadWrite
```

`s01.json` sets `"inheritance": true`: the share root gets the baseline with inheritance off, and every folder below inherits it from its parent and adds its own `access` entries.

The per-user entries are **parked**: they are stored as `"_access"` (ignored by the scripts) until the `s01.tosl.*` users exist in AD. Rename them back to `"access"` to apply them.

Folders under `TOSL`, each with `s01.tosl.<folder>` (lower case) = `ReadWrite` (Modify):

| Range | Folders                                                                        |
| ----- | ------------------------------------------------------------------------------ |
| 1xx   | `sal127`, `sal164`                                                             |
| 2xx   | `sal207`, `sal227`, `sal250`, `sal257`, `sal269`, `sal275`, `sal277`           |
| 3xx   | `sal316`, `sal317`, `sal327`, `sal328`, `sal353`, `sal369`, `sal375`, `sal383` |
| 4xx   | `sal416`, `sal417`, `sal418`, `sal419`, `sal428`, `sal429`                     |
| 5xx   | `sal517`, `sal518`, `sal519`, `sal526`, `sal527`, `sal528`, `sal529`           |
| 6xx   | `sal616`, `sal627`                                                             |
| 7xx   | `sal716`, `sal719`, `sal727`, `sal729`                                         |
| 8xx   | `sal817`, `sal818`, `sal828`                                                   |
| Other | `FPC`, `KPC`, `SPC`                                                            |

> **Open point:** once the per-user entries are active, users who are not in `r.users.tsol_alle` cannot browse into `TOSL` to reach their own `salNNN` folder. Give them `List` on `TOSL`, or let them map their folder directly (`\\stazfilespremprodnoe001.file.core.windows.net\s01\TOSL\sal127`).

## Identity file – s01-identity.json

Lists the 42 users to create in Entra ID for share `s01`, one per folder under `TOSL`. **Activated 2026-12-04** (principals with share role Contributor, `access` ReadWrite on each user's folder in `s01.json`); applied on the Premium account `stazfilespremprodnoe001`. Passwords are not stored; [New-EntraUsers.ps1](./scripts/New-EntraUsers.ps1) asks for one when it runs.

```json
{
  "upnSuffix": "domstol.no",
  "defaults": {
    "accountEnabled": true,
    "usageLocation": "NO",
    "forceChangePasswordNextSignIn": false
  },
  "users": [
    {
      "mailNickname": "s01.tosl.sal127",
      "displayName": "s01.tosl.sal127",
      "share": "s01",
      "folder": "TOSL/sal127"
    }
  ]
}
```

| Field             | Description                                                                                                            |
| ----------------- | ---------------------------------------------------------------------------------------------------------------------- |
| `upnSuffix`       | Domain for the UPN: `<mailNickname>@<upnSuffix>`. Verify before use.                                                   |
| `defaults`        | Applied to every user; a value on a single user overrides it. `forceChangePasswordNextSignIn` is `false` (test setup). |
| `mailNickname`    | User name; must match the `identity` used in `s01.json`.                                                                |
| `displayName`     | Display name in Entra ID; same as `mailNickname` (e.g. `s01.tosl.sal127`). |
| `share`, `folder` | Metadata only: the folder the user gets `ReadWrite` on (path relative to the share root).                              |

> `s01.json` resolves identities as AD `sAMAccountName`. Cloud-only Entra users do not have one, so the ACL script must be adapted (SID/object ID) if the users are not synced from on-prem AD.

### Creating the users – New-EntraUsers.ps1

Run from [scripts/](./scripts/). Preview with `-WhatIf` first.

```powershell
# Preview
./New-EntraUsers.ps1 -ConfigPath ../azsharestructure/s01-identity.json -WhatIf

# Create (prompts for the shared test password, masked)
./New-EntraUsers.ps1 -ConfigPath ../azsharestructure/s01-identity.json

# Several identity files in one run
./New-EntraUsers.ps1 -ConfigPath ../azsharestructure/s01-identity.json, ../azsharestructure/s02-identity.json
```

| Parameter     | Required | Description                                                                |
| ------------- | -------- | -------------------------------------------------------------------------- |
| `-ConfigPath` | Yes      | One or more identity JSON files.                                           |
| `-Password`   | Yes      | `SecureString`, the same password for every new user. Prompted if omitted. |
| `-TenantId`   | No       | Tenant to sign in to.                                                      |
| `-WhatIf`     | No       | Show which users would be created without creating them.                   |

- All files are validated first (required fields, valid `mailNickname`, no duplicate UPNs across files); nothing is created if a check fails.
- Existing users are skipped, so the script can be rerun after adding users to a file.
- Failures are listed per user; the script exits with code 1 if any user failed.
- Requires the `Microsoft.Graph.Users` module and **User Administrator** (or higher). The `upnSuffix` domain must be verified in the tenant.
- The shared password is for test only. Do not use it in production.

> Each top-level folder lives in exactly one share. Duplicates were merged on 2026-11-30: `ELAG` and `TGUD` in `s02`, `THEL` and `TOVT` in `s03`, `TVOV` in `s05`. `TSOL` and `TVOV` were then moved from `s02` to `s05`. `TSHH` exists under both `s03/GULA` and `s04/TSRO` with different courtrooms, so both are kept.

### Resetting passwords – Reset-EntraUserPasswords.ps1

Gives every user in the identity file its own random passphrase (three words, a number, hyphens and a special character, at least 16 characters, with no fixed pattern: random order of words and number, random case per word, 1–4 digits, special character at a random position, e.g. `maling-15-Jakke-arena%` or `479-KANO-pann@e-loppe`; `-Length` raises the minimum), with no forced change at next sign-in, and writes them to `s0X-identitypass.csv` next to the identity file (UTF-8 for Excel, ignored by git, `chmod 600`). **`-Csv` is required**: without it the script stops before anything is reset. Delete the file once the passwords are handed out.

```powershell
./Reset-EntraUserPasswords.ps1 -ConfigPath ../azsharestructure/s06-identity.json -Csv -WhatIf
./Reset-EntraUserPasswords.ps1 -ConfigPath ../azsharestructure/s06-identity.json -Csv
# Only some users
./Reset-EntraUserPasswords.ps1 -ConfigPath ../azsharestructure/s01-identity.json -User s01.tosl.sal127, s01.tosl.sal164 -Csv
```

**Unlocking the CSV for reading or export.** The script creates the CSV readable by your user only (`chmod 600`). To open or download it from another account or tool, make it readable for all users, then lock it again (or delete it) after handout. On macOS/Linux, from `scripts/`:

```bash
# Unlock: readable for all users (contains plain-text passwords)
chmod 644 ../azsharestructure/s01-identitypass.csv
ls -l ../azsharestructure/s01-identitypass.csv     # expected: -rw-r--r--

# Lock again: your user only
chmod 600 ../azsharestructure/s01-identitypass.csv

# Or delete it after handout
rm ../azsharestructure/s01-identitypass.csv
```

Replace `s01` with the share. Every new run of the script creates the CSV locked again (`chmod 600`). On Windows no `chmod` is applied; the file gets the folder's permissions.

Single user with a password you choose: `-UserPrincipalName`, or `-ConfigPath` with exactly **one** `-User`, prompts once for the password (hidden) unless `-Password` (SecureString) is given. No password file is written. `-UserPrincipalName` works for any cloud-only user, without an identity file. The password must have 8–256 characters and 3 of upper case, lower case, digits and symbols. `-ForceChangePassword` makes the user change it at the next sign-in.

```powershell
./Reset-EntraUserPasswords.ps1 -ConfigPath ../azsharestructure/s06-identity.json -User s06.datr.sal3
./Reset-EntraUserPasswords.ps1 -UserPrincipalName s06.datr.sal1@domstol.no -WhatIf
./Reset-EntraUserPasswords.ps1 -UserPrincipalName s06.datr.sal1@domstol.no
```

### Adding users to a group – Add-EntraGroupMembers.ps1

Adds the users of an identity file to `VisningsPC-KioskUserPool` (or `-Group`). Existing members are skipped.

```powershell
./Add-EntraGroupMembers.ps1 -ConfigPath ../azsharestructure/s02-identity.json -WhatIf
./Add-EntraGroupMembers.ps1 -ConfigPath ../azsharestructure/s02-identity.json
```

## Identity files – s0X-identity.json

Each share file `s0X.json` has an identity file `s0X-identity.json` that lists every identity used in its `access` entries, already resolved:

```json
{
  "share": "s03",
  "principals": [
    { "name": "r.users.borg_alle", "type": "Group", "objectId": "081b6c42-…", "sid": "S-1-5-21-…-28708", "source": "AD (synced)", "shareRole": "Contributor" }
  ]
}
```

| Field       | Used by                                                                                                     |
| ----------- | ----------------------------------------------------------------------------------------------------------- |
| `name`      | Must match `identity` in `s0X.json`                                                                         |
| `sid`       | NTFS entries. `Set-FolderAccessRest.ps1` and `Repair-AclInheritance.ps1` use it, so no Graph lookup is needed (Conditional Access often blocks Graph). Synced identities have their AD SID, cloud-only ones their Entra SID (`S-1-12-1-…`) |
| `objectId`, `type` | Share role assignment                                                                                 |
| `shareRole` | `Reader`, `Contributor` or `ElevatedContributor` on the share. [azfileshareprem.bicepparam](./params/azfileshareprem.bicepparam) turns every principal with a `shareRole` into a role assignment (`roleAssignments`), and `Set-FolderAccessRest.ps1 -AssignShareRole` uses it too. Leave it out for no share role |

Names that are not in the identity file are still looked up in Microsoft Graph. `s01-identity.json` also keeps its `users` list for [New-EntraUsers.ps1](./scripts/New-EntraUsers.ps1); the other identity files have no `users` and are skipped by that script.

**Adding a group:** add the access entry to `s0X.json`, add the principal (with `objectId` and `sid` from Entra ID: *Groups → Properties*, or `az ad group show`) to `s0X-identity.json`, then run `Set-FolderAccessRest.ps1` and redeploy `azfileshare.bicep` for the share role.

## Share role vs folder permissions

Every group or user in `s0X.json` needs **both** a share role (`shareRole` in `s0X-identity.json`) and NTFS permissions (`access` in `s0X.json`). Azure Files checks two layers, and a user always gets the **most restrictive** of the two:

| Layer                 | Where it is set                                              | Scope                                         | What it does                                                                          |
| --------------------- | ------------------------------------------------------------ | --------------------------------------------- | ------------------------------------------------------------------------------------- |
| 1. Share role (RBAC)  | `shareRole` in `s0X-identity.json` → `azfileshareprem.bicepparam` | **The whole share**; cannot be set per folder | Gate and ceiling: may the user open the share at all, and the most they can ever do  |
| 2. NTFS permissions   | `access` in `s0X.json` → folder ACLs                         | Per folder and file                           | Narrows it down: where in the tree the user can actually do something                 |

What this means here:

- **No share role = no access.** `defaultSharePermission = None`, so without a role the user cannot open `\\stazfilespremprodnoe001.file.core.windows.net\s0X` at all, whatever the NTFS permissions say.
- **Reader would cap them at read.** A group with *Reader* and `ReadWrite` (Modify) on its folder can only read there.
- **Contributor + NTFS gives the intended result.** Contributor is the ceiling (read, write, delete); NTFS limits it to the group's own top-level folder and everything below. Outside that folder there is no NTFS entry for them, so they get nothing there.
- **Elevated Contributor is not needed** for users or groups. It is only for changing permissions (the ACL admin).
- **Scope matters.** Role assignments must be on the scope `.../fileServices/default/fileshares/<share>`; assignments on `.../fileServices/default/shares/<share>` (the ARM share resource) are **ignored** for SMB access (found 2026-12-03: users could read via a manual Reader role but not write). `modules/identity/shareRoleAssignment.bicep` uses `fileshares`.

| Share role | NTFS on the folder | Result in that folder | Result elsewhere in the share |
| ---------- | ------------------ | --------------------- | ----------------------------- |
| Contributor | ReadWrite (Modify) | Read and write | No access (no NTFS entry) |
| Reader | ReadWrite (Modify) | Read only | No access |
| Contributor | Read | Read only | No access |
| none | ReadWrite (Modify) | No access (cannot open the share) | No access |

So `shareRole: "Contributor"` is right for every principal with `ReadWrite` (all `r.users.<folder>_alle` groups and the `s01` test users). Use `Reader` only for a principal that should read everywhere it has NTFS access; leave `shareRole` out for no access.

> **Alternative: no per-group share roles.** With `defaultSharePermission = 'StorageFileDataSmbShareContributor'` every signed-in user passes layer 1 and NTFS alone decides, so `shareRole` is not needed. Do this only after the share roots are cleaned: they still have the Azure default ACL with `Authenticated Users` = Modify, so every user could write at the root of every share. With per-group roles (current setup) that risk is limited to the group members.

## Users – s02

`s02-identity.json` also has a `users` list (same format as `s01-identity.json`): 59 users `s02.<top>.<location>.<room>` (lower case), one per courtroom folder, e.g. `s02.alag.lard.sal8` → `ALAG/LARD/sal8`, display name = `mailNickname`.

**Activated 2026-12-04:** each courtroom folder gives its user ReadWrite (`"access": [{ "identity": "s02.alag.lard.sal8", "access": "ReadWrite" }]`), every user has List on the share root and SMB Share Contributor on `fileshares/s02` (from `principals` in `s02-identity.json`, deployed with Bicep). The users are cloud-only, each with its own random password (no forced change), handed out from `s02-identitypass.json` / `.csv` (git-ignored, delete after handout). The users can't list `<top>` or `<location>`, so map their courtroom folder directly, e.g. `\\stazfilespremprodnoe001.file.core.windows.net\s02\ALAG\LARD\sal8`.

How it was activated (same steps for other shares):

1. Create the users: `./New-EntraUsers.ps1 -ConfigPath ../azsharestructure/s02-identity.json -WhatIf`, then without `-WhatIf` (cloud-only users; synced users must be created in AD instead).
2. Add them to `principals` in `s02-identity.json` with `objectId`, `sid` and `shareRole`.
3. Rename `_access` to `access` in `s02.json`, deploy Bicep (share roles) and run `Set-FolderAccessRest.ps1 … -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU`.

## Folder structure – s2

Three levels: `<level 1>/<level 2>/<courtroom>`. Each top-level folder gives `r.users.<folder>_alle` = ReadWrite (Modify), inherited by everything below it. The groups are listed in [s02-identity.json](./azsharestructure/s02-identity.json).

```text
s02                       access: List for the share's groups
├─ ALAG                   access: r.users.alag_alle = ReadWrite
│  ├─ LARD                sal8
│  ├─ LKRI                sal4, sal5
│  ├─ LSKN                sal01, sal02, sal14
│  └─ LTON                sal5, sal6
├─ ELAG                   access: r.users.elag_alle = ReadWrite
│  ├─ LEID                jurysal, sal1
│  ├─ LSUN                sundet
│  ├─ LGJO                sal302
│  ├─ LHAM                sal1, sal4, sal9
│  └─ LLHM                sal1
├─ TGUD                   access: r.users.tgud_alle = ReadWrite
│  ├─ TLHM                sal2, sal3, sal4
│  └─ TVAG                sal1
├─ TFNO                   access: r.users.tfno_alle = ReadWrite
│  ├─ TMYS                sal1, sal2, sal3, sal4
│  └─ TSKI                sal2, sal3, sal4, sal5, sal6, sal8
├─ TROG                   access: r.users.trog_alle = ReadWrite
│  ├─ TEID                sal1, sal2, sal3, sal4, sal5, sal6
│  ├─ TKON                sal1, sal2, sal3, sal4
│  └─ TLST                sal101, sal102, sal103, sal301, sal302, sal303, sal304, sal305, sal309, sal01, sal02
└─ TNET                   access: r.users.tnet_alle = ReadWrite
   └─ TSKN                sal03, sal04, sal05, sal06, sal07, sal08, sal09, sal11
```

| Level 1   | Level 2 folders | Level 3 folders |
| --------- | --------------- | --------------- |
| `ALAG`    | 4               | 8               |
| `ELAG`    | 5               | 8               |
| `TGUD`    | 2               | 4               |
| `TFNO`    | 2               | 10              |
| `TROG`    | 3               | 21              |
| `TNET`    | 1               | 8               |
| **Total** | **17**          | **59**          |

## Folder structure – s3

Same layout as `s2`: `<level 1>/<level 2>/<courtroom>`. Each top-level folder gives `r.users.<folder>_alle` = ReadWrite (Modify), inherited by everything below it. The groups are listed in [s03-identity.json](./azsharestructure/s03-identity.json).

```text
s03                       access: (baseline only)
├─ BORG                   access: r.users.borg_alle = ReadWrite
│  ├─ LDRA                sal1, sal7
│  ├─ LOST                K11, K12, K21, K22, K31, K32, K41, K42, K43, K44, M01, M11, M21, M22, M31, M32
│  ├─ LSAR                sal1
│  └─ LFRE                sal5
├─ GULA                   access: r.users.gula_alle, gula.bergen.sal1 = ReadWrite
│  ├─ LBER                sal1a, sal1b, sal1c, sal2a, sal2b
│  ├─ LHAU                sal25
│  └─ LSTA                sal1, sal2, sal3, hhsal1
├─ THOO                   access: r.users.thoo_alle = ReadWrite
│  ├─ TELV                sal1, sal2, sal3
│  ├─ THAM                sal2, sal3, sal6, sal7, sal8
│  └─ TTYN                sal1, sal2
├─ THEL                   access: r.users.thel_alle = ReadWrite
│  ├─ TBRO                salb1, salb2
│  ├─ TMRA                salr1, salr2, salr3, salr4
│  └─ TSNS                sals1, sals2
├─ TNOR                   access: r.users.tnor_alle = ReadWrite
│  ├─ TKRU                sal1, sal2, sal3
│  └─ TMOL                sal1, sal2, sal3
└─ TOVT                   access: r.users.tovt_alle = ReadWrite
   ├─ TKVI                sal1
   └─ TNOT                sal1, sal2, sal3
```

| Level 1   | Level 2 folders | Level 3 folders |
| --------- | --------------- | --------------- |
| `BORG`    | 4               | 20              |
| `GULA`    | 4               | 10              |
| `THOO`    | 3               | 10              |
| `THEL`    | 3               | 8               |
| `TNOR`    | 2               | 6               |
| `TOVT`    | 2               | 4               |
| **Total** | **18**          | **58**          |

Users (activated 2026-12-04): `s03-identity.json` has 58 users `s03.<top>.<location>.<room>` (`s03.gula.lsta.hhsal1` → `GULA/LSTA/hhsal1` added 2026-12-08) (lower case), one per courtroom folder, e.g. `s03.borg.ldra.sal1` → `BORG/LDRA/sal1`, each with ReadWrite on its folder (`access` in `s03.json`) and SMB Share Contributor on `fileshares/s03` (`principals`, Bicep). Unlike `s02` they have **no** List entry on the share root; they open the root through the default Authenticated Users entry and map their courtroom folder directly, e.g. `\\stazfilespremprodnoe001.file.core.windows.net\s03\BORG\LDRA\sal1`. Cloud-only users, own random password (no forced change), in `s03-identitypass.json` / `.csv` (git-ignored); members of `VisningsPC-KioskUserPool`.

## Folder structure – s4

Same layout as `s2`: `<level 1>/<level 2>/<courtroom>`. Each top-level folder gives `r.users.<folder>_alle` = ReadWrite (Modify), inherited by everything below it. The groups are listed in [s04-identity.json](./azsharestructure/s04-identity.json).

```text
s04                       access: List for the share's groups
├─ TBSK                   access: r.users.tbsk_alle = ReadWrite
│  ├─ THOK                sal1, sal2, sal3
│  ├─ TDRA                sal02, sal03, sal04, sal05, sal06, sal08, sal09, sal10
│  └─ TKOB                sal1
├─ TMHA                   access: r.users.tmha_alle = ReadWrite
│  ├─ THAR                sal1, sal3
│  ├─ TNAR                sal1
│  └─ TSOR                sal1
├─ TNTS                   access: r.users.tnts_alle = ReadWrite
│  ├─ TFIN                sal1, sal2, sal3
│  └─ TTRM                sal02, sal05, sal06, sal07, sal08, sal09, sal10
├─ TROH                   access: r.users.troh_alle = ReadWrite
│  ├─ THON                sal1, sal4
│  └─ TNES                sal1
├─ TSUN                   access: r.users.tsun_alle = ReadWrite
│  ├─ TVOL                sal1, sal2
│  └─ TALE                sal119, sal139, sal162, sal163, sal263
├─ TSRO                   access: r.users.tsro_alle = ReadWrite
│  ├─ TEGE                sal1, sal2
│  ├─ TSDN                sal1, sal2, sal3, sal4, sal5, sal6, sal7
│  ├─ TSTA                sal101, sal102, sal202, sal501, sal503, sal504, sal505, sal506
│  └─ TSHH                hhsal2
├─ HALO                   access: r.users.halo_alle = ReadWrite
│  ├─ LBOD                sal202
│  ├─ LMOS                sal1
│  └─ LTRM                sal1, sal3, sal4
└─ TIOF                   access: r.users.tiof_alle = ReadWrite
   ├─ TTAN                sal1
   └─ TVAD                sal1, sal2
```

| Level 1   | Level 2 folders | Level 3 folders |
| --------- | --------------- | --------------- |
| `TBSK`    | 3               | 12              |
| `TMHA`    | 3               | 4               |
| `TNTS`    | 2               | 10              |
| `TROH`    | 2               | 3               |
| `TSUN`    | 2               | 7               |
| `TSRO`    | 4               | 18              |
| `HALO`    | 3               | 5               |
| `TIOF`    | 2               | 3               |
| **Total** | **21**          | **62**          |

Users (activated 2026-12-04): `s04-identity.json` has 62 users `s04.<top>.<location>.<room>` (lower case), one per courtroom folder, e.g. `s04.tbsk.tdra.sal02` → `TBSK/TDRA/sal02`, each with ReadWrite on its folder (`access` in `s04.json`) and SMB Share Contributor on `fileshares/s04` (`principals`, Bicep). Like `s03` they have **no** List entry on the share root; map the courtroom folder directly, e.g. `\\stazfilespremprodnoe001.file.core.windows.net\s04\TBSK\TDRA\sal02`. Cloud-only users, own random password (no forced change), in `s04-identitypass.json` / `.csv` (git-ignored).

## Folder structure – s5

Same layout as `s2`: `<level 1>/<level 2>/<courtroom>`. Each top-level folder gives `r.users.<folder>_alle` = ReadWrite (Modify), inherited by everything below it. The groups are listed in [s05-identity.json](./azsharestructure/s05-identity.json).

```text
s05                       access: List for the share's groups
├─ TAOB                   access: r.users.taob_alle = ReadWrite
│  └─ TSAV                sal1, sal2, sal3, sal4, sal5, sal6, sal7, sal8, sal9
├─ TTRO                   access: r.users.ttro_alle = ReadWrite
│  ├─ TBRE                sal1, sal2
│  ├─ TNAM                sal1, sal2
│  ├─ TSTE                sal2, sal3, sal4, sal5
│  └─ TTRD                sal309, sal310, sal411, sal412, sal413, sal414, sal415, sal416, sal417
├─ TVES                   access: r.users.tves_alle = ReadWrite
│  └─ TVES                sal01, sal02, sal03, sal04, sal07, sal08, sal09, sal10, sal12, sal13, sal14, sal15, sal11
├─ TSOL                   access: r.users.tsol_alle = ReadWrite
│  ├─ TBOD                sal101, sal102, sal103, sal104, sal201
│  └─ TSVO                sal1, sal2
├─ TVOV                   access: r.users.tvov_alle = ReadWrite
│  ├─ TFAG                sal01
│  └─ TGJO                sal101, sal109, sal110, sal140
├─ TVFI                   access: r.users.tvfi_alle = ReadWrite
│  ├─ TALT                sal1, sal2, sal3
│  └─ THAF                sal1, sal2
└─ FROS                   access: r.users.fros_alle = ReadWrite
   ├─ LKRU                sal1
   ├─ LMOL                sal1
   ├─ LTRD                sal101, sal102, sal103, sal104, sal206
   └─ LALE                sal138
```

| Level 1   | Level 2 folders | Level 3 folders |
| --------- | --------------- | --------------- |
| `TAOB`    | 1               | 9               |
| `TTRO`    | 4               | 17              |
| `TVES`    | 1               | 13              |
| `TSOL`    | 2               | 7               |
| `TVOV`    | 2               | 5               |
| `TVFI`    | 2               | 5               |
| `FROS`    | 4               | 8               |
| **Total** | **16**          | **64**          |

Users (activated 2026-12-04): `s05-identity.json` has 64 users `s05.<top>.<location>.<room>` (lower case), one per courtroom folder, e.g. `s05.taob.tsav.sal1` → `TAOB/TSAV/sal1`, each with ReadWrite on its folder (`access` in `s05.json`) and SMB Share Contributor on `fileshares/s05` (`principals`, Bicep). Like `s03`/`s04` they have **no** List entry on the share root; map the courtroom folder directly, e.g. `\\stazfilespremprodnoe001.file.core.windows.net\s05\TAOB\TSAV\sal1`. Cloud-only users, own random password (no forced change), in `s05-identitypass.json` / `.csv` (git-ignored).

## Folder structure – s6

Test share. `afs.users.datr_test` is a **cloud-only** Entra group (no AD SID; its Entra SID `S-1-12-1-…` is in `s06-identity.json`). Over SMB it only works when Entra Kerberos cloud-only group support is enabled on the storage app and the user signs in on an Entra-joined client.

```text
s06                       access: List for afs.users.datr_test (+ Azure default root ACL)
└─ DATR                   access: afs.users.datr_test = ReadWrite
   sal1, sal2, sal3
```

Share role: SMB Share Contributor on `fileshares/s06` for `afs.users.datr_test`, `VisningsPC-KioskUserPool` (cloud-only security group, kiosk/viewing PCs) and the users `s06.datr.sal1`–`sal3` (deployed 2026-12-03).

`VisningsPC-KioskUserPool` has SMB Share Contributor on **all shares `s01`–`s06`** (share level only). It has **no** NTFS entries on folders, files or share roots (removed 2026-12-04), so its members get only what the folder ACLs give them in other ways (their own groups/users, or Authenticated Users on the share root). Its members (managed in Entra, not in the JSON) include the 42 users `s01.tosl.*`.

Users: `s06-identity.json` has 3 users `s06.datr.sal1` … `sal3` (one per folder, e.g. `s06.datr.sal1` → `DATR/sal1`), **parked** as `_access` in `s06.json`. Activate as for `s02` (see [Users – s02](#users--s02)).

## JSON schema

Format of `s01.json` … `s06.json` (one share per file). Who reads which key:

| Key | Used by | Meaning |
| --- | --- | --- |
| `_comment` | nobody | Free text |
| `shares[0].name` | Bicep, `Set-FolderAccessRest.ps1` | Share name; must match the share in the param file |
| `shares[0].folders[]` (`name`, nested `folders`) | Bicep (`createFolders`), `Set-FolderAccessRest.ps1` | Folder tree: level 1 = top-level folder, level 2 = location, level 3 = courtroom |
| `access[]` on a folder | `Set-FolderAccessRest.ps1` | Explicit entries on that folder (see [Access entry](#access-entry)) |
| `_access[]` on a folder | nobody (parked) | Entries waiting until the identity exists; rename to `access` to activate |
| `shares[0].root.access[]` | `Set-FolderAccessRest.ps1 -IncludeRoot` | Entries **added** to the share root (List) |
| `baseline`, `inheritance` | nobody | Left over from `New-FolderStructure.ps1` (SMB script, removed 2026-12-04); changing them has no effect |

```jsonc
{
  "_comment": "...",
  "inheritance": true,          // not used (left over)
  "baseline": [ /* ... */ ],    // not used (left over)
  "shares": [
    {
      "name": "s03",
      "root": {
        "access": [ { "identity": "r.users.borg_alle", "access": "List" } ]
      },
      "folders": [
        {                                   // level 1: top-level folder
          "name": "BORG",
          "access": [ { "identity": "r.users.borg_alle", "access": "ReadWrite" } ],
          "folders": [
            {                               // level 2: location
              "name": "LDRA",
              "access": [],
              "folders": [
                {                           // level 3: courtroom
                  "name": "sal1",
                  "access": [ { "identity": "s03.borg.ldra.sal1", "access": "ReadWrite" } ],
                  "folders": []
                }
              ]
            }
          ]
        }
      ]
    }
  ]
}
```

The principals behind the names (object ID, SID, share role) are in `s0X-identity.json`, see [Identity files](#identity-files--s0x-identityjson).

### Access entry

```json
{ "identity": "r.users.borg_alle", "access": "ReadWrite" }
```

| Field      | Required | Description |
| ---------- | -------- | ----------- |
| `identity` | Yes      | Entra group (display name) or user (mailNickname or UPN). The SID is taken from `s0X-identity.json`; names missing there are looked up in Microsoft Graph (with a warning) |
| `sid`      | No       | SID to use as is, without any lookup (e.g. a well-known SID) |
| `access`   | Yes      | `Read`, `ReadWrite` or `List` |

### Access levels

| `access`    | NTFS rights (mask)        | Applies to                        | Effect |
| ----------- | ------------------------- | --------------------------------- | ------ |
| `Read`      | Read & execute (`0x1200a9`) | This folder, subfolders and files | Open, list and read from this folder down |
| `ReadWrite` | Modify (`0x1301bf`)       | This folder, subfolders and files | Read, create, change and delete from this folder down |
| `List`      | Read & execute (`0x1200a9`) | This folder only                  | See the folder's contents and open it; nothing below |

### Protected folders (`protectFolders`)

Users with `ReadWrite` can delete and rename the folders from the JSON, because Modify includes `DELETE`. To keep the structure, add `protectFolders` to the share in `s0X.json` (next to `name`; `s01`–`s06`, applied 2026-12-11 (`s06` first as test)):

```json
"name": "s06",
"protectFolders": { "exempt": [ "r.users.da_brukersenteret" ] },
```

| Item | Behaviour |
| --- | --- |
| Folders from the JSON (every level) | Explicit Deny `DELETE` (`(D;;SD;;;<SID>)`, this folder only) for every identity with `ReadWrite` on the folder, directly or inherited from a JSON ancestor, except the `exempt` identities |
| ACE order | Deny ACEs come first, so they win over the inherited Modify |
| Everything else (files, folders not in the JSON) | Unchanged: full Modify, so users can create, change and delete files and folders, including colleagues' |
| Result | The JSON folders cannot be deleted or renamed (rename needs `DELETE`); users keep create, write and delete below them |
| Exempt identities | No deny, e.g. `r.users.da_brukersenteret` (full Modify, can restructure) |
| Without `protectFolders` | Nothing changes; existing deny ACEs are not removed |

#### What it looks like on a folder (example `s01/TOSL/sal269`)

| Identity | ACE (SDDL) | Portal (Manage access) | Purpose |
| --- | --- | --- | --- |
| `r.users.tosl_alle`, `r.users.tsol_alle`, `tsol.oslo.sal1`, `gula.bergen.sal1` | `(D;;SD;;;<SID>)` | All columns **Not set**, *Applies to this folder* | Deny `DELETE` on the folder: they inherit Modify from `TOSL` and could otherwise delete or rename **any** `salNNN` folder |
| `s01.tosl.sal269` | `(D;;SD;;;<SID>)` | All columns **Not set**, *Applies to this folder* | Deny `DELETE`: the courtroom user cannot delete or rename its own folder (and break its mapped drive) |
| `s01.tosl.sal269` | `(A;OICI;0x1301bf;;;<SID>)` | Modify = Allow, this folder, subfolders and files | `ReadWrite` from `s01.json` |
| `r.users.tosl_alle`, `r.users.tsol_alle`, `tsol.oslo.sal1`, `gula.bergen.sal1`, `r.users.da_brukersenteret` | `(A;OICIID;0x1301bf;;;<SID>)` | Modify = Allow, *Inherited* | `ReadWrite` on `TOSL`, inherited |
| `BUILTIN\Administrators`, `NT AUTHORITY\SYSTEM`, `CREATOR OWNER` | `(A;OICIID;FA;;;…)` | Full control, *Inherited* | Baseline |

The portal cannot show a Deny that only holds `DELETE`, so these rows appear as **Not set** in every column and look like empty duplicates. They are **not** duplicates and **must stay**:

- **Required for the structure.** Modify (`0x1301bf`) includes `DELETE`, and deleting or renaming a folder only needs `DELETE` on the folder itself. Without the deny ACEs, everyone with `ReadWrite` on `TOSL` can delete or rename every courtroom folder, and each courtroom user its own. The rest of the ACL is not affected: removing them does not change what users can read or write, only that the JSON folders can then be deleted.
- **They protect nothing else.** Files and subfolders inside the folder are not protected (Deny applies to *this folder only*), so users can still empty the folder.
- **Users cannot remove them.** Changing an ACL needs *Change permissions* (`WRITE_DAC`, part of Full control); every JSON identity, `r.users.da_brukersenteret` included, only has Modify. Only `BUILTIN\Administrators` and *SMB Share Elevated Contributor* (over SMB), and *Storage File Data Privileged Contributor* or the account key (portal, REST, `az`; bypasses the ACL) can remove them. These, and the `exempt` identities, can also still delete the folder. Example: `s01/TOSL/sal127` was missing on 2026-12-15 and was recreated (`az storage directory create`) and reapplied with the script.
- **Removed by hand = drift.** While `protectFolders` is in the JSON, the next run of the script adds them back; check with `-WhatIf` (expected `Folders changed: 0`). Do not delete them in the portal: to drop the protection for good, remove `protectFolders` from `s0X.json` **and** remove the deny ACEs from the folders (the script does not remove existing deny ACEs).

Apply with the standard command (`Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s06.json -IncludeRoot`); it is idempotent, so rerun it after changing `access` or the folder tree. Limits: folder contents can still be emptied by users (use share snapshots or Azure Backup as protection), and a folder added to the JSON is only protected after the script has run.

Test as a normal user over SMB: create and delete your own file and folder (allowed); delete or rename `sal1` or `DATR` (Access Denied); delete a colleague's file or folder that is not in the JSON (allowed).

## How permissions are applied

[Set-FolderAccessRest.ps1](./scripts/Set-FolderAccessRest.ps1) (standard command: `-IncludeRoot -NormalizeTopLevel -RemovePrincipal AU`, see the [Runbook](#runbook-share-roles-and-folder-permissions)) sets the ACLs over REST. It never creates folders (Bicep does) and **does not turn inheritance off anywhere**:

| Level | Inheritance | Result |
| --- | --- | --- |
| Share root | – (top of the share) | Keeps its current entries (Azure default: Administrators, SYSTEM, CREATOR OWNER, Authenticated Users = Modify, BUILTIN\Users = Read & execute) and gets the missing `root.access` entries added. Nothing is removed unless `-RemoveFromRoot` is used |
| Level 1 (top-level folder) | Not blocked, but nothing is inherited: changes made over REST don't flow down from the root | Only explicit entries: Administrators, SYSTEM (Full control), CREATOR OWNER (Full control, subfolders and files) plus the folder's `access` entries (e.g. `r.users.borg_alle` = Modify). Authenticated Users and BUILTIN\Users are removed |
| Level 2 and 3 | **On** | Everything from the top-level folder is inherited; the folder's own `access` entries (e.g. the courtroom user) are its only explicit entries. Other explicit entries are removed |

Verified on `s02/ALAG` (4 explicit, 0 inherited), `s02/ALAG/LARD` (0 explicit, 4 inherited) and `s02/ALAG/LARD/sal8` (1 explicit, 4 inherited).

What this means in practice:

- **Access flows down.** A group with `ReadWrite` on `BORG` can read and write in every folder and file below it; an empty `access` list (`[]`) below the top level means "inherit only".
- **Extra access on a deep folder** is added to what it inherits: the courtroom user gets `ReadWrite` on its own folder only.
- **Navigating to a deep folder** needs read access on the folders above it. Users who only have rights on their courtroom folder map that folder directly (e.g. `\\stazfilespremprodnoe001.file.core.windows.net\s03\BORG\LDRA\sal1`); add `List` on the parent folders if they should browse from the root.
- **Never change the root ACL over SMB** (Explorer, `icacls`): Windows would push Authenticated Users = Modify into the top-level folders because their inheritance isn't blocked. See [Share root permissions](#share-root-permissions).
- A rerun makes the folders match the JSON again; manual changes on folders in the JSON are overwritten, see [Manual changes and the scripts](#manual-changes-and-the-scripts).

### Example: read access to `BORG/LDRA/sal1` only

```json
{
  "name": "BORG",
  "access": [ { "identity": "SG-Sal1-Readers", "access": "List" } ],
  "folders": [
    {
      "name": "LDRA",
      "access": [ { "identity": "SG-Sal1-Readers", "access": "List" } ],
      "folders": [
        { "name": "sal1", "access": [ { "identity": "SG-Sal1-Readers", "access": "Read" } ], "folders": [] }
      ]
    }
  ]
}
```

`List` on `BORG` and `LDRA` lets the group open them and see their subfolders (nothing below is inherited from a `List` entry); `Read` on `sal1` applies to `sal1` and everything in it. Give the group the share role as well, in `s03-identity.json`.

## Prerequisites

1. **The shares exist** (Bicep, `shares` in [azfileshareprem.bicepparam](./params/azfileshareprem.bicepparam)) and the folders exist (`createFolders = true`). `Set-FolderAccessRest.ps1` doesn't create folders.
2. **Share-level permission (RBAC).** NTFS permissions only take effect after a user is allowed in at share level. With `defaultSharePermission = 'None'` every principal needs a share role: `"shareRole"` in `s0X-identity.json`, deployed with Bicep.
3. **`enableEntraKerberos = true`** (identity-based SMB), with the post-deploy steps in the [README](./README.md) completed.
4. **Running user:** `az login`, with _Storage File Data Privileged Contributor_ on the storage account. Network: HTTPS to the account (public access on, or the private endpoint over the tunnel).
5. **Real identities:** every `identity` in an `access` list must exist in Entra ID (or have a `sid`); park entries as `_access` until they do.

> Share names must be 3–63 characters (lowercase letters, numbers, hyphens), hence `s01` … `s06`.

> The Bicep `createFolders` deployment script reads the folder trees from `azsharestructure/s01.json` … `s06.json` (folders only, no permissions) for the shares in the `shares` parameter.

## Usage – Set-FolderAccessRest.ps1

[Set-FolderAccessRest.ps1](./scripts/Set-FolderAccessRest.ps1) applies the `access` entries from a share file to **existing** folders over the Azure Files REST API with your Azure CLI (Entra) login. It runs on macOS, Linux or Windows and needs no SMB, domain controller or account key.

- Identities are resolved through Microsoft Graph: groups by `displayName`, users by `mailNickname` or UPN. Synced identities use their on-prem AD SID; cloud-only identities use their Entra SID (`S-1-12-1-…`, derived from the object ID) with a warning. Cloud-only identities only work over SMB when Entra Kerberos cloud-only support is enabled (see Microsoft Learn: *Enable cloud-only groups support*).
- Top-level folders keep their current ACL; missing JSON entries are added.
- Every folder below gets inheritance turned on and its inherited ACEs rebuilt from the parent, so a group on a top-level folder reaches all folders below it. Below the top level only the folder's own JSON entries stay explicit; other explicit entries (e.g. the Azure default ACL with `Authenticated Users` and `BUILTIN\Users` on folders created over REST) are removed. Files are not changed: use `Repair-AclInheritance.ps1` for files uploaded over REST.
- `-IncludeRoot` also applies the **share root**: missing `root.access` entries (List for the share's groups) are added; nothing is removed there, so Authenticated Users and BUILTIN\Users stay. See [Share root permissions](#share-root-permissions). Without it the root is not changed.
- A folder is only written when its ACL changes, and the previous ACLs (root as `(root)`) are saved to `acl-backup-<share>-<timestamp>.json`.
- `-NormalizeTopLevel` cleans the Azure default ACL on top-level folders: removes `BUILTIN\Users` and the duplicate SYSTEM *this folder only* entry and converts generic rights, so each subfolder shows one entry per principal.
- `-RemovePrincipal AU` removes a principal (here Authenticated Users; SDDL alias or SID) from the top-level folders and so from everything below.
- `-AssignShareRole` also gives every identity in the file *Storage File Data SMB Share Contributor* on the share (`-ShareRole` to change).

Run from [scripts/](./scripts/) after `az login`, as a user with *Storage File Data Privileged Contributor* on the storage account:

```powershell
./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s02.json -WhatIf
./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s02.json
./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s02.json -AssignShareRole
./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s02.json -NormalizeTopLevel -RemovePrincipal AU

# Standard run (root + top-level folders + everything below) – see the procedure below
./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s02.json -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU -WhatIf
./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s02.json -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU
```

> Over REST the share root is addressed as `<share>/` (trailing slash): `https://<account>.file.core.windows.net/<share>/?restype=directory&comp=properties`. Until it has been set once it has no stored ACL (no permission key) and Azure applies an implicit default with `Authenticated Users` and `BUILTIN\Users`; the script treats that as the current ACL.

## Share root permissions

The share root (`\\stazfilespremprodnoe001.file.core.windows.net\s0X`) keeps the **Azure default ACL**, plus List for the share's groups:

| Entry                                                       | Rights                                          |
| ----------------------------------------------------------- | ----------------------------------------------- |
| `BUILTIN\Administrators`, `NT AUTHORITY\SYSTEM`            | Full control                                    |
| `CREATOR OWNER`                                             | Full control (subfolders and files only)        |
| `NT AUTHORITY\Authenticated Users`                          | Modify                                          |
| `BUILTIN\Users`                                             | Read & execute                                  |
| Every group/user of the share (`root.access` in `s0X.json`) | List (read & execute, this folder only)         |

- **Authenticated Users and BUILTIN\Users must stay on the root.** On 2026-12-02 they were removed (first with admins only, then with List for the groups); users could not sign in to / open the share, so they were put back on 2026-12-03.
- Only users with a **share role** on the share get in at all, so Authenticated Users effectively means "every member of the share's groups". They can create and change files directly at the root.
- The folders are not affected: every top-level folder has its own explicit ACL (group + Administrators, SYSTEM, CREATOR OWNER), and everything below only inherits from its top-level folder. Changes made to the root over REST do not flow down.
- `Set-FolderAccessRest.ps1 -IncludeRoot` only **adds** missing `root.access` entries; it never removes anything at the root (`-RemovePrincipal` / `-NormalizeTopLevel` only apply to the folders).
- **Never change the root over SMB** (Explorer, `icacls`). The top-level folders do not block inheritance, so Windows would push the root's inheritable entries, **including Authenticated Users = Modify**, into every folder and file, undoing the per-group restriction. If the root must be changed from Windows, first turn inheritance off on the top-level folders (they already carry a complete explicit ACL).

## Shared courtrooms – sharedaccess.json

Some courtrooms are used by two courts: the folder belongs to the owning court (`s0X.json`), and a second court gets access to it. [sharedaccess.json](./azsharestructure/sharedaccess.json) lists them as a tree, **share → owning court → location → rooms**; every room under a location is shared with the same court (`sharedWith`, group `identity`, `access`). `principals` holds the shared-with groups (object ID, SID) and the shares they need a role on.

Applied to the accounts in `storageAccounts` only: currently **`stazfilespremprodnoe001` (Premium)**, since 2026-12-08.

| Layer | Where | What |
| ----- | ----- | ---- |
| Share role | [params/azfileshareprem.bicepparam](./params/azfileshareprem.bicepparam) (`s0XShared`) | SMB Share Contributor for every shared-with group on its share, unless the identity file already gives it one (9 extra roles: `tves`/`tvov` on `s02`, `tbsk`/`tosl` on `s03`, `thel`/`tsol` on `s04`, `halo`/`tnor`/`tsun` on `s05`) |
| Folder permissions | [Set-FolderAccessRest.ps1](./scripts/Set-FolderAccessRest.ps1) (merges the file automatically, `-SharedAccessPath` to override) | `ReadWrite` on the room (inherited by everything in it), `List` on the location, the court folder and, with `-IncludeRoot`, the share root, so users can browse to the room |

Because the script merges the file on every run, the standard command (see the [Runbook](#runbook-share-roles-and-folder-permissions)) keeps the shared access in place; nothing has to be added to `s0X.json`. Users of the shared court see the other location names under the court folder but can only open their shared rooms.

To change a shared room: edit `sharedaccess.json` (folder names as in `s0X.json`; the script stops if a folder does not exist), redeploy `azfileshareprem.bicepparam` if a new group/share pair is added (also add the share to the group's `shares` in `principals`), then run the script for that share with `-StorageAccountName stazfilespremprodnoe001`. Removing an entry does not remove the ACE that was already written: remove it with `Repair-AclInheritance.ps1` or by hand.

## Drive mapping at logon – usermappings01.ps1 … usermappings06.ps1

One logon script per share in [scripts/](./scripts/). **Intune decides who gets which script** (assignment to the share's groups); the scripts do not check group membership. Each script only maps its share on `\\stazfilespremprodnoe001.file.core.windows.net\<share>` and creates the Start menu shortcut once the drive exists.

| Script | Share | Drive | Start menu shortcut |
| ------ | ----- | ----- | ------------------- |
| [usermappings01.ps1](./scripts/usermappings01.ps1) | `s01` | `P:` | Salmappe share 01 |
| [usermappings02.ps1](./scripts/usermappings02.ps1) | `s02` | `Q:` | Salmappe share 02 |
| [usermappings03.ps1](./scripts/usermappings03.ps1) | `s03` | `T:` | Salmappe share 03 |
| [usermappings04.ps1](./scripts/usermappings04.ps1) | `s04` | `U:` | Salmappe share 04 |
| [usermappings05.ps1](./scripts/usermappings05.ps1) | `s05` | `V:` | Salmappe share 05 |
| [usermappings06.ps1](./scripts/usermappings06.ps1) | `s06` | `W:` | Salmappe share 06 |

Each script, in this order:

1. Waits up to 60 s (`-WaitSeconds`) for TCP 445 on the storage account (VPN, DNS).
2. Maps the drive to the share (persistent). Already mapped to the share: left as it is. Drive letter used for another path: nothing is changed.
3. Checks that the drive is mapped to the share **and exists** (e.g. `P:\` opens; retried up to 15 s).
4. Only then creates the Start menu shortcut → the drive (e.g. `P:\`). Drive does not exist: no shortcut, an existing one is removed.

- Intune: platform script, **Run this script using the logged on credentials = Yes**, assigned to the groups with access to the share (e.g. the `r.users.<court>_alle` groups of the share and, on Premium, the shared-court groups from `sharedaccess.json`). A user in several groups gets several scripts and drives.
- The share must also be accessible: share role and folder permissions are set by Bicep and `Set-FolderAccessRest.ps1`, not by these scripts.
- `-StorageAccountName stazfilespremprodnoe001` (the default). `-WhatIf` previews.
- Log: `%LOCALAPPDATA%\UserMapping\usermapping.log` (shared by the six scripts; each line starts with the share name).
- The six scripts are identical apart from `$Share`, `$DriveLetter` and `$ShortcutName`: change all six when the logic changes.

### Testing

Run on a Windows client (VPN up) as a user with access to the share, in a normal (not elevated) PowerShell window. Example `s01`; for another share use its script, drive and shortcut name.

```powershell
# Preview (changes nothing): expected "What if: ... Map \\...\s01" and "What if: ... Create shortcut -> P:\"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Temp\usermappings01.ps1 -WhatIf

# Run
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Temp\usermappings01.ps1

# Verify: all True
$lnk = Join-Path ([Environment]::GetFolderPath('Programs')) 'Salmappe share 01.lnk'
[pscustomobject]@{
  'P: mapped to s01' = (Get-ItemProperty HKCU:\Network\P -ErrorAction SilentlyContinue).RemotePath -eq '\\stazfilespremprodnoe001.file.core.windows.net\s01'
  'P:\ exists'       = Test-Path 'P:\'
  'Shortcut -> P:\'  = (Test-Path $lnk) -and (New-Object -ComObject WScript.Shell).CreateShortcut($lnk).TargetPath -eq 'P:\'
} | Format-List
Get-Content "$env:LOCALAPPDATA\UserMapping\usermapping.log" -Tail 10
```

| Test | Expected |
| ---- | -------- |
| Run as a user with access | All `True`; Start menu shows **Salmappe share 01**, opens `P:\` |
| Rerun | Log says `already mapped` and `already in place` |
| `P:` used for another path (`net use P: \\...\s02` first) | Log says `WARNING P: is already used for ...; not changed` and `no shortcut` |
| VPN off (`-WaitSeconds 10`) | Log says `not reachable within 10 s` and `no shortcut` |
| User without access to the share | `net use` fails (log `ERROR mapping ...`), no shortcut: check the Intune assignment |

If it fails: `Resolve-DnsName stazfilespremprodnoe001.file.core.windows.net` must return `10.0.100.69`, `Test-NetConnection stazfilespremprodnoe001.file.core.windows.net -Port 445` must succeed, and `klist get cifs/stazfilespremprodnoe001.file.core.windows.net` must return a ticket.

Reset a test client:

```powershell
foreach ($d in 'P','Q','T','U','V','W') { net use "$($d):" /delete /yes 2>$null }
Get-ChildItem ([Environment]::GetFolderPath('Programs')) -Filter 'Salmappe share *.lnk' | Remove-Item
Remove-Item "$env:LOCALAPPDATA\UserMapping\usermapping.log" -ErrorAction SilentlyContinue
```

## Runbook: share roles and folder permissions

The JSON files drive the Premium storage account. Every change to a share file or identity file has to be applied to it.

| Account | Param file | Shares | Private endpoint |
| --- | --- | --- | --- |
| `stazfilespremprodnoe001` (Premium, SSD, ZRS, provisioned) | [params/azfileshareprem.bicepparam](./params/azfileshareprem.bicepparam) | `s01` (500 GiB), `s02`–`s05` (300 GiB each), `s06` (100 GiB, test) | 10.0.100.69 |

Access is set in two layers, by two different tools:

| Layer | Source | Applied by | What it does |
| --- | --- | --- | --- |
| 1. Share role (Azure RBAC) | `principals[].shareRole` in `s0X-identity.json` | **Bicep deployment** of the param file | Storage File Data SMB Share Contributor on `fileServices/default/fileshares/<share>`: the user or group may connect to the share |
| 2. Folder permissions (NTFS ACLs) | `access` / `root.access` in `s0X.json`, SIDs from `s0X-identity.json` | **[Set-FolderAccessRest.ps1](./scripts/Set-FolderAccessRest.ps1)** (REST, any OS) | Who may list, read or write in which folder |

A user needs **both**: a share role (directly or through a group), and an entry on the folder (directly or through a group).

### Sign-in and rights

```bash
az login --use-device-code --tenant 393307ec-c3cc-4b86-9450-3913c933d3bc
```

| Task | Role needed |
| --- | --- |
| Bicep deployment (share roles) | Owner or User Access Administrator on the resource group |
| `Set-FolderAccessRest.ps1`, `Repair-AclInheritance.ps1` | Storage File Data Privileged Contributor on the storage account) |
| Creating users, passwords, group members | User Administrator in Entra ID (PIM: activate first, then sign in again) |

### 1. Share roles – Bicep

Preview, deploy, check. Run from `Bicep/`.

```bash
SUB=790e87d4-13fd-4b81-88cc-1507b51f9a61; RG=rg-azfileshare-prod-noe-001
PARAMS=params/azfileshareprem.bicepparam

az deployment group what-if --subscription $SUB -g $RG --template-file azfileshare.bicep --parameters $PARAMS
az deployment group create  --subscription $SUB -g $RG --name azfileshare-$(date +%Y%m%d%H%M) \
  --template-file azfileshare.bicep --parameters $PARAMS --query properties.provisioningState -o tsv
```

- Expect `Create` for new role assignments only. Always present and harmless: `Modify` on the private endpoint and DNS zone group, on role assignment `34ba6f46…` / `85f15af6…` (folder-script identity), and on Premium shares `accessTier` / `multichannel` (Premium defaults the template doesn't set).
- With `createFolders = true` the deployment also creates missing folders from `s0X.json` (deployment script, needs public access on). It never changes permissions.
- Check the roles of a share:
  ```bash
  az role assignment list --scope /subscriptions/$SUB/resourceGroups/$RG/providers/Microsoft.Storage/storageAccounts/<account>/fileServices/default/fileshares/s0X \
    --query "[].{role:roleDefinitionName, who:description}" -o table
  ```

### 2. Folder permissions – Set-FolderAccessRest.ps1

Run from `scripts/`. The standard command, the same for every share (the script default account is `stazfilespremprodnoe001`):

```powershell
# Preview (nothing written)
./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s0X.json -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU -WhatIf
# Apply (writes acl-backup-<share>-<timestamp>.json first)
./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s0X.json -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU
# Verify: must say "Folders changed: 0"
./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s0X.json -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU -WhatIf
```

What the standard command does:

| Where | Result |
| --- | --- |
| Share root (`-IncludeRoot`) | Adds missing `root.access` entries (List). Never removes anything, so Authenticated Users / BUILTIN\Users stay. To remove a principal from the root: `-RemoveFromRoot <name or SID>` |
| Top-level folders (`-NormalizeTopLevel -RemovePrincipal AU`) | Own explicit ACL: Administrators, SYSTEM, CREATOR OWNER + the `access` entries; Authenticated Users and BUILTIN\Users removed |
| Everything below | Inheritance on; only the folder's own `access` entries are explicit (e.g. a courtroom user); anything else, such as the Azure default ACL of folders created by hand, is removed |

- The identity file is found automatically (`s02.json` → `s02-identity.json`). Names missing from it are looked up in Microsoft Graph, with a warning; a warning also appears for principals without `shareRole`.
- `_access` instead of `access` = **parked**: ignored by the script. Used for users that don't exist yet; the script stops on names it can't resolve.
- Only folders in the JSON are walked. Files and folders created by users below them keep what they inherit; to fix files uploaded over REST (portal, Storage Explorer, AzCopy): `./Repair-AclInheritance.ps1 -ShareName s0X -Path <top-level folder> -Remove AU, BU`.
- Undo: `./Repair-AclInheritance.ps1 -RestoreFrom <acl-backup file>`.

### Order of work

1. Edit `s0X.json` / `s0X-identity.json`.
2. Bicep what-if + deploy.
3. `Set-FolderAccessRest.ps1` preview → apply → verify.
4. Users sign out and in (or `klist purge`), so their Kerberos ticket has the new role and groups.
5. Update this document and [todo.md](./todo.md).

## Procedure: adding courtroom users (one user per folder)

Used for `s01`–`s05` (2026-12-04). Naming: `s0X.<top>.<location>.<room>` in lower case, e.g. `s03.borg.ldra.sal1` → `BORG/LDRA/sal1`; UPN `<name>@domstol.no`, display name = name.

1. **Map (JSON only, nothing in Azure).**
   - `s0X-identity.json`: add `upnSuffix`, `defaults` (`forceChangePasswordNextSignIn: false`) and a `users` list (`mailNickname`, `displayName`, `share`, `folder`).
   - `s0X.json`: on each courtroom folder add the user **parked**: `"_access": [{ "identity": "s0X.<top>.<loc>.<room>", "access": "ReadWrite" }]`.
   - Check: `Set-FolderAccessRest.ps1 … -WhatIf` → 0 changes.
2. **Create the users** (User Administrator). [New-EntraUsers.ps1](./scripts/New-EntraUsers.ps1) needs `Connect-MgGraph`, which Conditional Access blocks from this Mac; the users were created with `az rest` instead (cloud-only, enabled, usage location NO, random throwaway password, no forced change):
   ```powershell
   $cfg = Get-Content -Raw ../azsharestructure/s0X-identity.json | ConvertFrom-Json
   foreach ($u in $cfg.users) {
     $pw = -join ((1..12 | % { [char](Get-Random -Min 97 -Max 123) }) + 'A9!x' + (1..8 | % { [char](Get-Random -Min 65 -Max 91) }))
     $body = @{ accountEnabled = $true; displayName = $u.displayName; mailNickname = $u.mailNickname
       userPrincipalName = "$($u.mailNickname)@$($cfg.upnSuffix)"; usageLocation = 'NO'
       passwordProfile = @{ password = $pw; forceChangePasswordNextSignIn = $false } }
     $tmp = New-TemporaryFile; ($body | ConvertTo-Json -Compress) | Set-Content $tmp -NoNewline
     az rest --method POST --url https://graph.microsoft.com/v1.0/users --headers Content-Type=application/json --body "@$tmp" --query userPrincipalName -o tsv
     Remove-Item $tmp
   }
   ```
   "Insufficient privileges" = the PIM role has expired: activate User Administrator and `az login` again.
3. **Passwords**: `./Reset-EntraUserPasswords.ps1 -ConfigPath ../azsharestructure/s0X-identity.json -Csv` gives every user its own random passphrase (no forced change) and writes `s0X-identitypass.csv` for handout (opens in Excel).
   The file is secret, git-ignored (`*-identitypass.csv`) and `chmod 600`; delete it after handout.
4. **Group (optional)**: `./Add-EntraGroupMembers.ps1 -ConfigPath ../azsharestructure/s0X-identity.json` (default group `VisningsPC-KioskUserPool`; share level only, gives no folder access).
5. **Principals**: add every user to `principals` in `s0X-identity.json` with `objectId`, `sid` and `"shareRole": "Contributor"`. The SID of a cloud-only user is its Entra SID, derived from the object ID:
   ```powershell
   $id  = az ad user show --id s0X.<top>.<loc>.<room>@domstol.no --query id -o tsv
   $b   = ([guid]$id).ToByteArray()
   $sid = 'S-1-12-1-' + ((0..3 | % { [BitConverter]::ToUInt32($b, $_ * 4) }) -join '-')
   ```
   Entry: `{ "name": "<mailNickname>", "type": "User", "objectId": "<id>", "sid": "<sid>", "source": "Entra (cloud-only)", "shareRole": "Contributor" }`.
6. **Activate**: rename `_access` → `access` in `s0X.json`. Root List for the users is optional (`s02` has it, `s01`, `s03`–`s05` don't; users map their folder directly, e.g. `\\stazfilespremprodnoe001.file.core.windows.net\s03\BORG\LDRA\sal1`).
7. **Apply**: Bicep (share roles) and `Set-FolderAccessRest.ps1` (folders), see the runbook above. Expect `+1 ACE` on each courtroom folder and 0 changes on the verify run.

## Procedure: adding a top-level folder or a group

Run from [scripts/](./scripts/) after `az login` (*Storage File Data Privileged Contributor* on the storage account; Owner or User Access Administrator for the share role deployment).

1. **Share file `s0X.json`**
   - add the folder tree under `folders` (level 1 = top-level folder, e.g. `FROS/LTRD/sal101`);
   - on the top-level folder: `"access": [ { "identity": "r.users.<folder>_alle", "access": "ReadWrite" } ]`;
   - on the root: `{ "identity": "r.users.<folder>_alle", "access": "List" }` in `root.access` (added to the existing root ACL; Authenticated Users and BUILTIN\Users stay).
2. **Identity file `s0X-identity.json`**: add the principal with `objectId` and `sid` (Entra ID → *Groups* → the group → *Properties*, or `az ad group show`) and `"shareRole": "Contributor"`.
3. **Deploy Bicep** (creates the folders and the share role on scope `fileServices/default/fileshares/<share>`):
   ```bash
   az deployment group create --subscription 790e87d4-13fd-4b81-88cc-1507b51f9a61 -g rg-azfileshare-prod-noe-001 \
     --template-file azfileshare.bicep --parameters params/azfileshareprem.bicepparam
   ```
4. **Apply the permissions** (root, top-level folder, inheritance below); preview first, then apply, then rerun the preview (expect 0 changes and no warnings – the script warns when a principal has no `shareRole` in the identity file):
   ```powershell
   ./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s0X.json -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU -WhatIf
   ./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/s0X.json -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU
   ```
5. **Files** uploaded over REST (portal, Storage Explorer, AzCopy) into the share: `./Repair-AclInheritance.ps1 -ShareName s0X -Path <top-level folder> -Remove AU, BU`.
6. Users sign out and in (or `klist purge`) so their Kerberos ticket contains the new group and role; test creating a file in their folder over SMB.
7. Update the tree and counts in this document.

## Repairing inheritance after a REST upload – Repair-AclInheritance.ps1

Content uploaded with the portal, Storage Explorer or AzCopy, and permissions changed in the portal, do **not** inherit: Azure Files only calculates inheritance for changes made over SMB. New items get the Azure default ACL (`Authenticated Users` = Modify, `BUILTIN\Users`) and nothing from their parent. [Repair-AclInheritance.ps1](./scripts/Repair-AclInheritance.ps1) pushes the permissions of one folder down to all subfolders and files below it:

```powershell
./Repair-AclInheritance.ps1 -ShareName s01 -Path Demofiler -Remove AU, BU -WhatIf
./Repair-AclInheritance.ps1 -ShareName s01 -Path Demofiler -Remove AU, BU
```

Children keep their own explicit entries unless `-ReplaceChildExplicit` is used. See the [README](./README.md#script-repair-aclinheritanceps1) for all parameters. Applied to `s01/Demofiler` on 2026-12-01 (6 folders, 30 files).

## Granting access later – what is inherited

Everything below the top-level folders has inheritance turned on. Whether a new permission reaches the subfolders and files depends on **how** it is added.

### Where the permission is granted

| How                                                                                          | Subfolders              | Files   |
| -------------------------------------------------------------------------------------------- | ----------------------- | ------- |
| **Windows Explorer** (mapped share → Properties → Security), *This folder, subfolders and files* | ✅ pushed down at once  | ✅      |
| **`icacls`** with `(OI)(CI)`, e.g. `icacls \\…\s02\ELAG /grant "ADS\group:(OI)(CI)M"`         | ✅                      | ✅      |
| **Azure portal** (File shares → Browse → Manage access)                                      | ❌ that folder only     | ❌      |
| **`Set-FolderAccessRest.ps1`** (entry in `s0X.json` + `s0X-identity.json`)                    | ✅                      | ❌ folders only |
| **`Repair-AclInheritance.ps1 -Grant …`**                                                      | ✅                      | ✅      |

- Windows (Explorer, `icacls`) calculates inheritance on the client and writes it down the tree. It needs SMB: VPN, a Kerberos ticket and *Storage File Data SMB Share Elevated Contributor*.
- Name lookup in Explorer and `icacls` needs a domain controller. With Entra Kerberos and no `adDomainName`/`adDomainGuid`, adding names in Explorer may not work; use `icacls` with `ADS\<name>`.
- The portal and the REST API change only the item itself; run `Repair-AclInheritance.ps1` afterwards to push the change down.

### New files and folders

| Created via                                        | Result                                                                                                                              |
| -------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| **SMB** (mapped drive, Explorer, `robocopy`)       | ✅ inherit the parent folder's permissions automatically                                                                            |
| **REST** (portal upload, Storage Explorer, AzCopy) | ❌ get the Azure default ACL (`Authenticated Users` = Modify, `BUILTIN\Users`) and inherit nothing: run `Repair-AclInheritance.ps1` |
| **`az storage directory create --auth-mode login --backup-intent`** (empty folders) | ✅ inherited the parent's permissions directly (observed 2026-12-03); still verify with `Set-FolderAccessRest.ps1 -WhatIf` |

### Manual changes and the scripts

| Granted by hand on…                       | Next `Set-FolderAccessRest.ps1` run                                        | `Repair-AclInheritance.ps1`                                     |
| ----------------------------------------- | -------------------------------------------------------------------------- | --------------------------------------------------------------- |
| a **top-level folder** (e.g. `ELAG`)      | **kept** (only missing JSON entries are added there)                      | kept and pushed down                                            |
| a **subfolder** (e.g. `ELAG/LHAM`)        | **removed** (below the top level only JSON entries stay explicit)         | kept by default; **removed** with `-ReplaceChildExplicit`      |

A permission added by hand on a subfolder is therefore lost at the next `Set-FolderAccessRest.ps1` run.

### Recommended way to grant access

1. Add the access entry (and `List` in `root.access`) to `s0X.json` and the principal (`objectId`, `sid`, `shareRole`) to `s0X-identity.json`; the JSON files are the source of truth.
2. Redeploy `azfileshare.bicep` so the principal gets its share role; without it the NTFS permission has no effect (see [Share role vs folder permissions](#share-role-vs-folder-permissions)).
3. Run `Set-FolderAccessRest.ps1 -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU` (root and folders), then `Repair-AclInheritance.ps1` on folders that contain files. Full steps: [Procedure: adding a top-level folder or a group](#procedure-adding-a-top-level-folder-or-a-group).
4. Grant on the **top-level folder** where possible: it flows down and survives script runs.
5. Change the **share root** only with `-IncludeRoot`, not over SMB (see [Share root permissions](#share-root-permissions)).

## Changing the structure

- **Add a folder:** add `{ "name": "...", "access": [], "folders": [] }` to the right `folders` array.
- **Add a level:** put folders in a leaf's `folders` array (max 4 levels below the root).
- **Change permissions:** edit the folder's `access` list and rerun.
- **Remove a permission:** delete the entry and rerun; the ACE is removed from that folder.
- **Remove a folder:** removing it from the JSON does **not** delete it from the share; delete it manually (only when empty).
- **Rename a folder** (e.g. `sal8` → `sal08`): Azure Files cannot rename over REST. Rename it in `s0X.json`, create the new folder (`az storage directory create --account-name stazfilespremprodnoe001 --share-name s0X --name "<path>" --auth-mode login --backup-intent`), run `Set-FolderAccessRest.ps1 … -IncludeRoot -NormalizeTopLevel -RemovePrincipal AU`, check the old folder is empty, delete it, rerun `-WhatIf` (expect 0 changes) and update the tree in this document. Over SMB (Explorer) a rename keeps the content and the inherited permissions.

## Verification against the source lists (2026-12-03)

The folder lists of all shares were compared path by path with the lists from the courts:

| Share | Result |
| ----- | ------ |
| `s01` | **Open:** list has `TOSL/sal1`, `sal2`, `sal3`; `s01.json` has `TOSL/FPC`, `KPC`, `SPC` instead (39 `salNNN` match) |
| `s02` | Matches after renaming `ALAG/LSKN/sal1`, `sal2` → `sal01`, `sal02` and `ELAG/LHAM/sal01`, `sal04`, `sal09`, `ELAG/LLHM/sal01` → `sal1`, `sal4`, `sal9`, `sal1`. `TGUD/TLHM/sal1` (not in the list) removed from `s02.json` and the share |
| `s03` | Matches (58 paths) |
| `s04` | Matches after renaming `TNTS/TTRM/sal2`, `5`–`9` → `sal02`, `sal05`–`sal09` |
| `s05` | Matches after renaming `TAOB/TSAV/sal01`–`sal09` → `sal1`–`sal9` and `TVOV/TFAG/sal1` → `sal01` |

All renames were done on the share as well (new folder created, old empty folder deleted); `Set-FolderAccessRest.ps1 -WhatIf` shows 0 changes on `s02`, `s04` and `s05`.
