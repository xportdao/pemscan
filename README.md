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

Keep wallet files and exports outside the repository. You can try the app with a public address through **Find PEM → View wallet**.

## Open a wallet

1. Open **PEMScan.app** in Finder. If an older version is running, quit it with ⌘Q and reopen the app.
2. Click **Open PEM** and choose the wallet file. Balances load automatically. The other sections fill in as KleverChain responds.
3. Click **Assets** for available, frozen and unfrozen balances. **Transactions** shows up to 20 recent transactions. **Contracts** and **KDA issuance** show the wallet’s roles.
4. Click **Refresh** or press ⌘R to update the current wallet. A dash means the balance has not loaded. A zero is a reported available balance. If a request fails, the app offers a retry and labels incomplete results.
5. Use **Clear session** or ⌘K to cancel lookups and clear the wallet, search results and destination list. Any address you explicitly copied remains on the local clipboard.

**Mainnet lookup** is on by default. Switch it off before opening a wallet to keep the address offline. The app remembers this preference across launches. Turning it back on with a PEM open starts a lookup. You can still search, organize files and open saved data while offline.

Do not post PEM files, wallet exports, local paths or screenshots containing account details in issues or pull requests. The tests generate synthetic wallets locally.

## Check a validator

Open **Validator** in the sidebar or click its card on **Overview**. You can also check an address without a PEM. Go to **Find PEM**, paste a public address, click **View wallet**, then **Validator**. Typing an address and searching folders stay local. **View wallet** sends the address to the Mainnet API.

PEMScan checks the registry for an exact match on `ownerAddress`. Delegation and reward payments alone do not establish ownership. The overview shows the validator name, **No** for a confirmed empty result or **Unknown** if data is missing. The detail screen shows the registry status, owner and full public **BLS Key**. **Copy BLS Key** copies the key as one line to the local clipboard. Registry status does not establish current node uptime or committee membership.

## Find and organize keys

1. Open **Find PEM**. Paste a public `klv1…` address or select **Use current address**.
2. Click **Select folder and search**. The search includes subfolders and hidden files under the selected directory. You can stop it and inspect partial results. Encrypted files are marked **Header only**.
3. Click **Add folders** to select or create destination folders. Add multiple folders at once or in separate steps. The × button removes a folder from the list without deleting it.
4. Drag the handle on the left of a result or the open file onto a folder. You can also use **Move to…**. The drag carries a random identifier visible only to this application.
5. Check both paths in the confirmation dialog. Confirm only if the original path is safe to retire. If macOS requests access to the source folder, select the directory containing the PEM.

Moving a key can interrupt services or scripts that rely on its old path. To move it back, add the original folder as a destination and repeat the process.

Moves use a single same-volume rename with `RENAME_EXCL`. The app does not copy, overwrite, rename the basename, change permissions or delete an existing destination. Both directories must belong to you and disallow group and public writes. The file must belong to you, have one hard link and have no permissions for group or other users. Additional allow entries in extended ACLs block the move. Use trusted local folders outside repositories and cloud sync roots. Avoid directories where other processes may concurrently replace files.

## What stays local

The app uses App Sandbox with read/write access to user-selected files and permission to make outbound connections. When Mainnet lookup is enabled, opening a PEM, clicking **Review** or **View wallet**, or refreshing a wallet sends the public address and fixed query parameters to `https://api.mainnet.klever.org`. The API also sees normal connection metadata such as the source IP. Requests use HTTPS GET with no body, redirects, cookies, stored credentials or disk cache. PEM contents, keys, filenames and paths stay local. Searching and moving files never trigger a lookup. The app does not sign transactions or run analytics. The app does not save session bookmarks or log keys. It skips symbolic links, remote volumes and detected offline placeholders. The app cannot control third-party sync tools, clipboard managers, macOS backups or system file pickers.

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

Mainnet lookup checks up to 1,000 successful transactions in each issuance category. If the limit is reached before the end of a list, the app marks the result as incomplete. The issuer view counts successful outgoing transactions containing a CreateKDA receipt. This identifies the wallet initiating issuance. A factory may assign ownership to someone else. The dashboard separates issuance, current token ownership and positive asset balances.

## Build and test

Use macOS 14 or later and compatible Swift and macOS SDK versions from Command Line Tools. Run these commands in the project folder.

```sh
./build.sh test
./build.sh
codesign --verify --strict --verbose=2 PEMScan.app
codesign -d --entitlements - PEMScan.app
```

The tests use synthetic keys in a temporary build directory. Run `./build.sh preview` to render the welcome screen without bringing a window forward. Passing a test PEM and a matching snapshot as two explicit arguments also saves previews containing the public address and balances in `.build`. The opt-in command `./build.sh preview --public <address>` queries Mainnet using the supplied public address and renders a local dashboard preview. Normal builds and app sessions do not take screenshots.

The build uses an ad hoc local signature and hardened runtime. It is not notarized for distribution.

## Copyright

© 2026 Xport Labs. All rights reserved.
