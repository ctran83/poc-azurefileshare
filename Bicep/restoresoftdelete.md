# Restoring deleted files, folders and shares

A step-by-step guide for restoring data on the Azure Files shares deployed with [azfileshare.bicep](./azfileshare.bicep). It is written for someone who has not used the Azure portal before: every click is described. The examples use the baseline names: storage account **`stafsprodnoe001`**, share **`share01`**, Log Analytics workspace **`law-azfileshare`** and the folder `DEPT1/SITE1/room01`; replace them with the customer's names.

The pictures are illustrations of the screens, not screenshots, and the data in them is made up. The **red numbers** match the step numbers in the text, and the **red boxes** show where to click. The real portal can look slightly different, but the names of the menus and buttons are the same.

## Contents

- [Read this first: what can be restored](#read-this-first-what-can-be-restored)
- [Which guide do I need?](#which-guide-do-i-need)
- [Before you start](#before-you-start)
- [Step 0: Find out what was deleted, when and by whom](#step-0-find-out-what-was-deleted-when-and-by-whom)
- [Guide A: A whole share was deleted (soft delete)](#guide-a-a-whole-share-was-deleted-soft-delete)
- [Guide B: Restore files or folders yourself in Windows (Previous Versions)](#guide-b-restore-files-or-folders-yourself-in-windows-previous-versions)
- [Guide C: Restore a file from a snapshot in the Azure portal](#guide-c-restore-a-file-from-a-snapshot-in-the-azure-portal)
- [Guide D: Restore files or folders from Azure Backup](#guide-d-restore-files-or-folders-from-azure-backup)
- [Guide E: A structure folder is gone and there is no backup](#guide-e-a-structure-folder-is-gone-and-there-is-no-backup)
- [After every restore: check the permissions](#after-every-restore-check-the-permissions)
- [Troubleshooting](#troubleshooting)
- [Turning on protection for files and folders](#turning-on-protection-for-files-and-folders)

## Read this first: what can be restored

Fill in this table for the customer when the solution is handed over (**REVIEW**). The middle column shows what this baseline deploys:

| Protection | Baseline | What it protects |
| --- | --- | --- |
| Share soft delete | **On, 14 days** (`shareSoftDeleteDays` in [storageAccount.bicep](./modules/storage/storageAccount.bicep)) | A **whole share** that was deleted. Nothing smaller |
| Share snapshots | **Not deployed** | Files and folders inside a share |
| Azure Backup | **Not deployed** (see [Turning on protection](#turning-on-protection-for-files-and-folders)) | Files, folders and whole shares |
| Delete logging | **Not deployed**: diagnostic setting on the storage account's `file` service (category `StorageDelete`) to a Log Analytics workspace | Nothing is restored, but you can see **what** was deleted, **when** and **by whom** (Step 0) |
| Delete protection for structure folders | **On** when the share JSON has `protectFolders` (applied by `Set-FolderAccessRest.ps1`) | Ordinary users cannot delete or rename the folders from `<share>.json` (for example `DEPT1/SITE1/room01`) |

> **Important:** soft delete in Azure Files works **only for whole shares**. A single file or folder that is deleted inside a share **cannot be restored by soft delete**. Guides B, C and D only work once snapshots or Azure Backup have been turned on (see [Turning on protection](#turning-on-protection-for-files-and-folders)). Without them, only Guide A (whole share) and Guide E (recreate an empty structure folder) are possible.
>
> Files deleted from a network drive (`P:`, `Q:`, …) do **not** go to the Windows Recycle Bin.

## Which guide do I need?

| What happened | Guide | Who can do it | Time limit |
| --- | --- | --- | --- |
| A whole share (for example `share01`) is gone | [A](#guide-a-a-whole-share-was-deleted-soft-delete) | Azure administrator | 14 days after the deletion |
| A file or folder is gone, and the user wants it back themselves | [B](#guide-b-restore-files-or-folders-yourself-in-windows-previous-versions) | The user or the service desk, in Windows | As long as a snapshot or backup exists from before the deletion (*needs snapshots or Azure Backup*) |
| One or a few files are gone | [C](#guide-c-restore-a-file-from-a-snapshot-in-the-azure-portal) | Azure administrator | Same as B (*needs snapshots or Azure Backup*) |
| Many files or whole folders are gone | [D](#guide-d-restore-files-or-folders-from-azure-backup) | Azure administrator | Backup retention (*needs Azure Backup*) |
| A folder from the structure JSON (for example `DEPT1/SITE1/room01`) is gone and there is no backup | [E](#guide-e-a-structure-folder-is-gone-and-there-is-no-backup) | Azure administrator | None; the folder comes back **empty** |

Always start with [Step 0](#step-0-find-out-what-was-deleted-when-and-by-whom). It tells you exactly what was deleted and when, and you need the time to choose the right snapshot or restore point.

## Before you start

**Information to collect from the person who reports the problem:**

1. Which share or drive: for example `P:` = `share01`. The drive letters are set per share in the drive-mapping script (see [azsharestructure.md](./azsharestructure.md)).
2. The full path: for example `DEPT1\SITE1\room01\Report.docx`.
3. Roughly when the file was last seen, and when it was found missing.

**What you need:**

| Need | Details |
| --- | --- |
| An account in the customer's Entra tenant | For example your admin account |
| Access to the storage account | For Guides A and E: *Contributor* (or *Storage Account Contributor*) on the resource group `rg-azfileshare-prod-noe-001`. For browsing and restoring files in the portal (Guide C): also *Storage File Data Privileged Contributor* on the storage account |
| Access to the logs (Step 0) | *Log Analytics Reader* on the workspace that receives the storage logs (here `law-azfileshare`) |
| Network | Guides A and D work from anywhere. Guides C (browsing files in the portal) and E (`az storage`, scripts) need public network access on the storage account (off by default), or a PC on the VPN/VNet. Guide B needs a PC on the on-premises network or VPN with the drive mapped |

**Opening the Azure portal:**

1. Open a browser and go to **https://portal.azure.com**.
2. Sign in with your admin account.
3. At the top of the page there is a **search box** ("Search resources, services, and docs"). You will use it in every guide below: type the name of what you are looking for (1) and click it under **Services** (2).

   ![Azure portal search box with Storage accounts under Services](./docs/images/restore/01-portal-search.svg)

## Step 0: Find out what was deleted, when and by whom

When delete logging is on (see the table at the top), every delete on the shares is written to a log. This step shows the exact path, the time and the user.

1. In the portal search box, type **Log Analytics workspaces** and click it under *Services*.
2. Click the workspace (here **`law-azfileshare`**) in the list. If you do not see it, the subscription filter at the top may hide it: click **Subscription equals …** and select all subscriptions.
3. In the left menu, click **Logs**. If a window with sample queries opens, close it with the **X** at the top right.
4. If the editor shows **Simple mode**, switch it to **KQL mode** (top right of the editor).
5. Paste the query below into the editor. Change the text inside `has '...'` to a part of the path that was deleted, for example `room01` or `Report.docx`.

   ```kusto
   StorageFileLogs
   | where TimeGenerated > ago(30d)
   | where AccountName == 'stafsprodnoe001' and Category == 'StorageDelete'
   | where Uri has 'room01'
   | project TimeNorway = datetime_utc_to_local(TimeGenerated, 'Europe/Oslo'), OperationName, AuthenticationType, Uri, RequesterUpn, SmbPrimarySID, CallerIpAddress
   | order by TimeNorway asc
   ```

6. Click **Run**. Each row is one deleted file or folder:

   | Column | Meaning |
   | --- | --- |
   | `TimeNorway` | When it was deleted (Norwegian time) |
   | `OperationName` | `Close` = deleted from Windows (Explorer, drive letter). `DeleteFile` / `DeleteDirectory` = deleted in the Azure portal or with a script |
   | `Uri` | Full path of what was deleted |
   | `RequesterUpn` | Who deleted it, for deletions in the portal or with a script |
   | `SmbPrimarySID` | Who deleted it, for deletions from Windows (a SID, see below) |
   | `CallerIpAddress` | The address it came from |

   ![Log Analytics workspace: Logs, KQL mode, the query, Run and the results](./docs/images/restore/02-log-analytics-logs.svg)

7. **Turning a SID into a name.** Users and groups from the identity files are listed with their SID in `azsharestructure/<share>-identity.json`: search the file for the SID. For other users (`S-1-5-21-…`), run this in a terminal where you are signed in with `az login`:

   ```bash
   az rest --method get --headers ConsistencyLevel=eventual \
     --url "https://graph.microsoft.com/v1.0/users?\$filter=onPremisesSecurityIdentifier eq '<SID>'&\$select=displayName,userPrincipalName" \
     --query "value[].{name:displayName,upn:userPrincipalName}" -o table
   ```

> Note the deletion time. When you choose a snapshot or restore point (Guides B–D), pick the **last one before** that time.

## Guide A: A whole share was deleted (soft delete)

Use this guide when a whole share (for example `share01`) has disappeared. Users see that their drive letter no longer works. A deleted share is kept for **14 days**, with all files, folders and permissions, and can be restored in full.

1. In the portal search box, type **Storage accounts** and click it.
2. Click the storage account (here **`stafsprodnoe001`**).
3. In the left menu, under **Data storage**, click **File shares**.
4. Above the list, turn on **Show deleted shares**. Deleted shares are shown with the status *Deleted*.
5. On the row of the deleted share, click **…** (three dots) at the far right and choose **Undelete**.

   ![File shares with Show deleted shares on, the three dots on the deleted share and Undelete](./docs/images/restore/03-file-shares-undelete.svg)

6. Confirm. After a short time the status changes back to normal (*Available*).
7. Check that the share has its normal size: click the share. **Quota** should match [params/azfileshareprem.bicepparam](./params/azfileshareprem.bicepparam) (`quotaGiB` per share).
8. Ask a user to open the drive again; they may need to sign out and in, or restart the PC.

Everything comes back as it was: files, folders and permissions. The share roles (who may open the share) are kept as well.

**If Undelete is greyed out or fails:** a new share with the same name already exists, for example because someone redeployed Bicep. Contact the person responsible for the Bicep code before deleting anything: the new share must be removed first, and that removes its contents.

## Guide B: Restore files or folders yourself in Windows (Previous Versions)

> **Needs snapshots or Azure Backup:** this only works once snapshots or Azure Backup are turned on for the shares. With no snapshots, the **Previous Versions** tab is empty.

This guide can be done by the user or the service desk on a Windows PC that is on the on-premises network or VPN, with the drive mapped.

1. Open **File Explorer** and go to the drive, for example `P:`.
2. Go to the folder **that contained** the deleted item. Example: `DEPT1\SITE1\room01\Report.docx` was deleted, so go to `P:\DEPT1\SITE1\room01`. If the whole `room01` folder is gone, go to `P:\DEPT1\SITE1`.
3. **Right-click** on an empty area in the folder (or on the folder itself) and choose **Properties**.
4. Open the **Previous Versions** tab. You see a list of dates and times.
5. Select the **last version before the deletion** (see [Step 0](#step-0-find-out-what-was-deleted-when-and-by-whom)) and click **Open**. A window opens showing the folder as it was at that time.

   ![Windows: right-click, Properties, Previous Versions tab, pick a version and click Open](./docs/images/restore/04-previous-versions.svg)

6. Find the file or folder, right-click it and choose **Copy**.
7. Go back to the real folder (for example `P:\DEPT1\SITE1\room01`), right-click and choose **Paste**.

> Use **Open → Copy → Paste**, not the **Restore** button. **Restore** puts back the **whole folder** as it was and overwrites newer changes made by others.

## Guide C: Restore a file from a snapshot in the Azure portal

> **Needs snapshots or Azure Backup:** without snapshots there is nothing to browse.

Use this for one or a few files. For whole folders, use Guide B or D.

1. In the portal search box, type **Storage accounts**, click it and click the storage account (here **`stafsprodnoe001`**).
2. In the left menu, click **Data storage** → **File shares**, then click the share (for example `share01`).
3. If the page says that you do not have access to the files, click **Switch to Microsoft Entra user account** at the top (the account key is turned off on this storage account).
4. In the share's left menu, click **Operations** → **Snapshots**.
5. Click the **last snapshot before the deletion** (the time is shown in your local time).
6. Click through the folders to the deleted file.
7. Click **…** on the file's row and choose **Restore**.
8. Choose **Restore as copy** and give it a name (safest), or **Overwrite original file**, and click **OK**.

   ![Share snapshots: switch to Entra account, Snapshots, browse to the file, three dots, Restore, Restore as copy](./docs/images/restore/05-snapshot-restore.svg)

9. Check that the file is back in the share (**Browse** in the share's left menu).

## Guide D: Restore files or folders from Azure Backup

> **Needs Azure Backup:** the baseline does not configure it (see [Turning on protection](#turning-on-protection-for-files-and-folders)).

Use this for many files or whole folders.

1. In the portal search box, type **Recovery Services vaults** and click it.
2. Click the vault that backs up the shares.
3. In the left menu, click **Protected items** → **Backup items**, then **Azure Storage (Azure Files)**.
4. Click the share (for example `share01`).
5. Click **File Recovery** at the top (to restore the whole share instead, use **Restore Share**).
6. **Restore Point:** click **Select**, choose the **last restore point before the deletion** and click **OK**.
7. **Recovery destination:** choose **Original location**.
8. **In case of conflicts:** choose **Skip**, so that files that still exist are not overwritten.
9. **Restore ACLs:** keep **Original** (the permissions are restored as well).
10. Click **Add File**, browse to the deleted file or folder, tick it and click **Select**. Repeat for more items.
11. Click **Restore**.

    ![Recovery Services vault backup item: File Recovery with restore point, Original location, Skip, Original ACLs, Add File and Restore](./docs/images/restore/06-backup-file-recovery.svg)

12. Follow progress in the vault: left menu **Monitoring** → **Backup jobs**. Wait until the status is **Completed**, then check the share.

## Guide E: A structure folder is gone and there is no backup

The structure folders come from the JSON files in [azsharestructure/](./azsharestructure/) (for example `DEPT1/SITE1/room01` from `share01.json`). If one is deleted and cannot be restored, recreate it **empty**, with the right permissions. The files that were in it are lost.

This needs a terminal with the Azure CLI and PowerShell 7 (`pwsh`), opened in the `Bicep/scripts` folder of this repository, and `az login` with an admin account. Example `share01/DEPT1/SITE1/room01`:

1. Check that the folder really is missing (expected: `"exists": false`):

   ```bash
   az storage directory exists --account-name stafsprodnoe001 --share-name share01 \
     --name DEPT1/SITE1/room01 --auth-mode login --enable-file-backup-request-intent
   ```

2. Create the folder (expected: `"created": true`):

   ```bash
   az storage directory create --account-name stafsprodnoe001 --share-name share01 \
     --name DEPT1/SITE1/room01 --auth-mode login --enable-file-backup-request-intent
   ```

3. Preview the permissions (expected: only the new folder is listed as changed):

   ```bash
   pwsh -NoProfile -File ./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/share01.json -StorageAccountName stafsprodnoe001 -WhatIf
   ```

4. Apply the permissions:

   ```bash
   pwsh -NoProfile -File ./Set-FolderAccessRest.ps1 -ConfigPath ../azsharestructure/share01.json -StorageAccountName stafsprodnoe001 -Confirm:$false
   ```

5. Run step 3 again. Expected: `Folders changed: 0`.

Replace `stafsprodnoe001`, `share01` and `DEPT1/SITE1/room01` with the storage account, share and folder. The scripts write backup files (`acl-backup-<share>-<time>.json`) in `scripts/`; you can delete the ones from `-WhatIf` runs.

## After every restore: check the permissions

Restored files and folders normally keep or inherit the right permissions. To be sure, run the preview from Guide E, step 3, for the share. `Folders changed: 0` means the permissions match the JSON. If folders are listed, apply the script (Guide E, step 4). For files with wrong permissions, see [Repair-AclInheritance.ps1](./azsharestructure.md#repairing-inheritance-after-a-rest-upload--repair-aclinheritanceps1).

Then ask the user to open the folder and check the file.

## Troubleshooting

| Problem | Cause and fix |
| --- | --- |
| **Show deleted shares** lists nothing | More than 14 days have passed (the share is gone for good), or the share was not deleted: check the name and the storage account |
| The portal says *You do not have permissions to list the data* / *This request is not authorized* | Click **Switch to Microsoft Entra user account**. You need *Storage File Data Privileged Contributor* (or *Reader* to only look) on the storage account. New role assignments can take up to 10 minutes |
| The portal cannot open the files (network error) | Public network access is off on the storage account. Use a PC on the VPN/VNet, or Guide D |
| The **Previous Versions** tab is empty | There are no snapshots or backups |
| The user still cannot see the restored file | Ask them to press **F5** in Explorer, or sign out and in again. Check the permissions as described above |
| Log query in Step 0 returns no rows | Widen `ago(30d)` (for example `ago(90d)`), or search for a shorter part of the path |

## Turning on protection for files and folders

To make Guides B, C and D possible, the shares need snapshots. The recommended way is **Azure Backup** for the production shares: daily snapshots with a retention you choose, restorable from the portal and from **Previous Versions** in Windows. In short: create (or pick) a Recovery Services vault in Norway East → **+ Backup** → *Azure Files* → select the storage account and the shares → choose or create a backup policy (for example daily, kept 30 days) → **Enable backup**. Keep the share soft delete (14 days) on: it also protects the backup snapshots if a share is deleted.

For Step 0, add a diagnostic setting on the storage account's **file** service (*Diagnostic settings* → *Add diagnostic setting* → category **StorageDelete** → *Send to Log Analytics workspace*).
