# PEMScan for macOS

Open a Klever PEM file to see its public address, available KLV, other assets, recent transactions, contract deployments, token issuance and validator ownership. PEMScan reads the key locally. No export, account setup or API key is required.

## Get started

On macOS 14 or later, install the Xcode Command Line Tools and run these commands in Terminal.

```sh
git clone https://github.com/xportdao/pemscan.git
cd pemscan
./build.sh test
./build.sh
open PEMScan.app
```

Keep wallet files and exports outside the repository. To try the app with a public address, enable **Mainnet lookup** and use **Find PEM → By address → View wallet**.

## Open a wallet

1. Open **PEMScan.app** in Finder. If an older version is running, quit it with ⌘Q and reopen the app.
2. Click **Open PEM** and choose the wallet file. Verify the address locally. To load balances and activity, turn on **Mainnet lookup** in the sidebar. This sends your public address to KleverChain.
3. Click **Assets** for available, frozen and unfrozen balances. **Transactions** shows up to 20 recent transactions. **Contracts** and **KDA issuer** show the wallet’s roles.
4. Click **Refresh** or press ⌘R to update the current wallet. A dash means the balance has not loaded. A zero is a reported available balance. If a request fails, the app offers a retry and labels incomplete results.
5. Use **Clear session** or ⌘K to cancel lookups and clear the wallet, search results and destination list. Any address you explicitly copied remains on the local clipboard.

**Mainnet lookup** is off on first launch. Leave it off to keep addresses local. The app remembers this preference across launches. Turning it back on with a PEM open starts a lookup. You can still search, organize files and open saved data while offline.

Do not post PEM files, wallet exports, local paths or screenshots containing account details in issues or pull requests. The tests generate synthetic wallets locally.

## Check a validator

Open **Validator** in the sidebar or click its card on **Overview**. You can also check an address without a PEM. Enable **Mainnet lookup**, go to **Find PEM → By address**, paste a public address, click **View wallet**, then **Validator**. Typing an address and searching folders stay local. **View wallet** sends the address to the Mainnet API.

PEMScan checks the registry for an exact match on `ownerAddress`. Delegation and reward payments alone do not establish ownership. The overview shows the validator name, **No** for a confirmed empty result or **Unknown** if data is missing. The detail screen shows the registry status, owner and full public **BLS Key**. **Copy BLS Key** copies the key as one line to the local clipboard. Registry status does not establish current node uptime or committee membership.

## Find and organize keys

1. Go to **Find PEM → All PEM files → Scan folder** and choose a local folder. No wallet address is needed. The scan includes hidden files and subfolders on the selected volume. It skips symbolic links and does not cross into other mounted volumes. Select another volume directly to scan it. **Verify during scan** is on by default. PEMScan checks each local file ending in `.pem` regardless of case and opens the **Verified** filter. The check reads up to 8 KiB per file on this Mac, without a Mainnet request. To list filenames and metadata only, turn off **Verify during scan** before choosing a folder. The app remembers this setting across launches.
2. Click a filename or **Review** to see the address, balances, assets, transactions, contracts, token issuance and validator details without leaving the list. Use **Previous** and **Next** (← and →) to browse the filtered results. The selected tab stays open. Press **Esc** to return to the list. Your wallet in **Overview** stays selected.
3. With **Mainnet lookup** on, previewing a wallet can send its public address to KleverChain. The preview reuses matching data from **Overview** and shows the source and time. Click **Refresh** for an update. To keep previews offline too, switch off **Mainnet lookup** before browsing. Folder scans and **Check** stay offline. Encrypted files are marked **Header only**. Unsupported files stay in the list with a message. Filter by filename, path or a previously checked address.
4. Click **Add folders** to select or create destination folders. The × button removes a folder from the list without deleting it. Once you have a destination, use **Move to…** directly in the preview or drag the handle on a checked row onto a folder in the list. The drag carries a random identifier visible only to this application.
5. Check both paths in the confirmation dialog. Confirm only if the original path is safe to retire. If macOS requests access to the source folder, select the directory containing the PEM.

While scanning, watch **items scanned**, **folders**, **PEM files** and the current folder. Items include files, directories and links, so the count advances even when no PEM files have been found. Results appear in batches. **Stop** lets you review the last displayed batch immediately. **Skipped** includes inaccessible items and folders excluded by safety checks. A skipped folder can contain additional files.

To find a specific wallet instead, choose **Find PEM → By address**, paste a public address or select **Use current address**, then click **Select folder and search**. This mode checks matching headers and verifies the corresponding unencrypted keys. Changing mode or the address clears the previous list. Starting another scan replaces it.

## Understand a file check

A file can be readable even when it fails wallet verification. Folder scans classify files automatically. **Verified** shows only wallets that passed the local key check. Check **Needs review** for encrypted files, address mismatches and files that could not be verified. **Other PEMs** groups recognized certificates and other key formats. **All** includes every result. When automatic verification is off, use **Check** on an individual file. The status filters and **Previous** / **Next** use the current search text.

| Status | What it means | What to do |
| --- | --- | --- |
| Verified | The public address derived from the key matches the header. Any embedded public key also matches. | Review the wallet. Verification does not establish whether a backup exists. |
| Needs review | The address conflicts with the key, the file is encrypted, or the file could not be verified. | Read the row and open **Details** for a mismatch or a read problem. Keep the original while you check a trusted backup. |
| Other PEMs | The envelope looks like a certificate, a certificate bundle or another key format. | Keep dependencies with the software that uses them. A different key format may still protect an important account. |

For an **Address mismatch**, the row shows the valid header address. **Details** and **Open PEM** show both the header address and the address derived from the key. The header can be displayed by a wallet tool even when the key fails verification. **By address** searches the header. The local text filter can match either displayed address. The app keeps conflicting files out of verified results and disables file changes for them.

Opening conflict details stays local. With Mainnet lookup on, **View header address** explicitly requests public activity for the header address. The derived address is never submitted by this action. Seeing an account balance does not establish control of that account.

The wallet reader has an 8 KiB limit. It can recognize certificate bundle markers in the first 8 KiB of a larger file. Envelope checks do not establish the validity of other key formats or the contents beyond the inspected prefix.

## Wallet counts and role filters

Open **Review** to see counts on the wallet tabs. **Transactions** uses the total reported by the index, even though the preview loads only the most recent 20 transactions. **Contracts** counts distinct deployed contracts. **KDA issuer** counts the tokens for which this address is the registered owner at the time of the lookup or snapshot. Transferring ownership removes the token from the previous owner's count and adds it to the new owner's count. Holding a balance alone does not grant the issuer role. **Validator** counts distinct BLS keys registered to the address.

A dash means that the count is unknown. A trailing **+** means at least that many records are known. For example, **3+** under **Issuance history** means that at least three different tokens were found in an incomplete history. A zero is a confirmed empty result.

1. Scan a folder locally. **Verified** and **All** show role filters for verified public addresses. Choose **Deployers**, **Issuers** or **Validators** to narrow the list. **All roles** clears the role filter. Counts on the role buttons refer to distinct addresses. The file list keeps every matching copy. The same address can have several roles.
2. **Mark** adds or removes a manual label for an address without a network request. A pin identifies a manual label. Removing a pin leaves any detected role visible. Wallet data from previews and saved snapshots also supplies role labels.
3. With **Mainnet lookup** on, use **Check roles…** to look up the verified addresses in the current filtered list. Review the number of addresses before confirming. The service can associate the public addresses with each other and your IP. No filenames, paths or private keys are included. Encrypted and conflicting files are excluded.
4. **Stop** cancels the remaining checks. Completed results stay available. **Incomplete** means some sections were unavailable. **Earlier data** marks a result retained from a previous check. Hover over the badge for its date. When the registry check fails, earlier ownership counts are excluded from the automatic **Issuers** filter. Manual pins still apply.

The app keeps labels and role counts in memory for this session. They apply to other PEM files with the same verified address. **Clear session** or quitting the app removes them. A new folder scan never sends addresses to Mainnet.

## Rename a PEM or move it to Trash

Open a recognized wallet in the **Find PEM** preview. Use the buttons beside its filename.

- **Rename…** keeps the file in its folder. Enter a new name and click **Rename**. PEMScan preserves the original extension and refuses to overwrite an existing path.
- **Move to Trash…** shows the path and public address. Check that you have a secure backup. Type **TRASH** and click **Move to Trash** to confirm. **Cancel** or **Esc** returns to the preview. After a successful operation, the preview closes and the file leaves the results. If macOS refuses the request, PEMScan reports the error without attempting permanent deletion. To restore a file, open Trash in Finder and choose **Put Back** if available. Scan the folder again after restoring it.

The file can remain readable in Trash until it is emptied. Losing the only copy of a private key can permanently prevent wallet access. An encrypted PEM shows only an unverified header address. Check the path carefully.

Moving or renaming a key can interrupt services or scripts that rely on its old path. To move it back, add the original folder as a destination and repeat the process.

Moves and renames use a single same-volume rename with `RENAME_EXCL`. All file changes require private local storage. Both directories must belong to you and disallow group and public writes. The file must belong to you, have one hard link and have no permissions for group or other users. Additional allow entries in extended ACLs block the move. Use trusted local folders outside repositories and cloud sync roots. Avoid directories where other processes may concurrently replace files.

## What stays local

The app uses App Sandbox with read/write access to user-selected files and permission to make outbound connections. When Mainnet lookup is enabled, opening a PEM, previewing a row, moving between previews, clicking **View wallet**, confirming **Check roles…** or refreshing a wallet can send the public address and fixed query parameters to `https://api.mainnet.klever.org`. The API also sees normal connection metadata such as the source IP. Requests use HTTPS GET with no body, redirects, cookies, stored credentials or disk cache. PEM contents, keys, filenames and paths stay local. Scanning folders, checking PEM files locally, moving, renaming and sending a file to Trash never trigger a lookup. The app does not sign transactions or run analytics. The app does not save session bookmarks or log keys. It skips symbolic links, remote volumes and detected offline placeholders. The app cannot control third-party sync tools, clipboard managers, macOS backups or system file pickers.

For an unencrypted koperator PEM, CryptoKit derives the Ed25519 public key from the 32-byte seed. PEMScan checks the Bech32 address and any appended public key. For an encrypted koperator PEM, the header provides an unverified address. The app never requests a password. Mutable temporary key buffers are cleared after use. Swift and system libraries may retain internal copies in memory.

## Optional saved data

To review data without a network request, choose **File → Open saved data…**. Use a combined JSON snapshot or select saved [Klever Proxy API responses](https://api.mainnet.klever.org/swagger/index.html) together. See the [Klever API documentation](https://docs.klever.org/api-and-sdk) for the response format. Importing saved files requires no network access. Select at most 32 MiB of JSON per import. Each PEM may be up to 8 KiB.

| Saved response | Expected contents |
| --- | --- |
| `account.json` | Required for raw imports. The response contains `data.account` from `/v1.0/address/{address}`. The file modification time approximates the snapshot time. |
| `transactions-1.json` | A page of `data.transactions` for this address, including receipts. |
| `contracts-1.json` | All pages of `data.sc` filtered by `deployer`. |
| `owned-1.json` | All pages of `data.assets` filtered by `owner`. |
| `direct-1.json` | Outgoing transactions with `type=1`, full contracts and receipts. |
| `smartCalls-1.json` | Outgoing transactions with `type=63`, including factory calls, full contracts and receipts. |

Name further pages with suffixes such as `-2.json` and `-3.json`. Page identity comes from `pagination.self`. Use files for the same address on Mainnet. Explicit chain IDs other than 108 in raw transaction exports are rejected. When the chain ID is absent, the app assumes Mainnet. Local checks cannot establish a snapshot’s authenticity, completeness or freshness.

A combined snapshot requires `network` set to `mainnet`, an ISO 8601 UTC timestamp `asOf` with second precision and an `account` object. Optional fields include `validators`, `transactions`, `totalTransactions`, `contracts`, `owned`, `direct` and `smartCalls`. Omit unavailable lists. Set `completeIssuance` to true only when both outgoing transaction lists are complete.

Both **KDA issuer** and **Check roles** use the Mainnet endpoint `/assets/list?owner=<address>&limit=50&page=1`. PEMScan checks every page for matching `ownerAddress` values and distinct asset IDs. A missing or incomplete ownership list leaves the role unknown. For saved data, include the entire `owned` list or omit it when unavailable.

**Issuance history** lists token IDs found in successful outgoing CreateKDA receipts. A token stays in this history after a transfer and appears as **Different owner** when another address owns it. Factory calls can also create tokens directly for someone else. Mainnet lookup checks up to 1,000 successful transactions in each issuance category. If the limit is reached before the end of a list, the app marks the result as incomplete. This limit affects history only.

## Build and test

Use macOS 14 or later and compatible Swift and macOS SDK versions from Command Line Tools. Run these commands in the project folder.

```sh
./build.sh test
./build.sh
codesign --verify --strict --verbose=2 PEMScan.app
codesign -d --entitlements - PEMScan.app
```

The tests use synthetic keys in a temporary build directory. Run `./build.sh preview` to render the welcome screen, folder search and wallet preview with synthetic data in the background. Preview accepts no file or address arguments and uses synthetic data only. Normal builds and app sessions do not take screenshots.

The build uses an ad hoc local signature and hardened runtime. It is not notarized for distribution.

## Copyright

© 2026 Xport Labs. All rights reserved.
