import SwiftUI

func localStamp(_ date: Date) -> String {
    date.formatted(.dateTime.day(.twoDigits).month(.abbreviated).year().hour().minute().locale(Locale(identifier: "en_US")))
}

struct CardHeader: View {
    let title: String
    var link = "View all"
    var more: (() -> Void)?
    var body: some View {
        HStack {
            Text(title).font(.system(size: 18, weight: .semibold))
            Spacer()
            if let more {
                Button(action: more) { Text(link + "  ›").foregroundStyle(Color.clay).fontWeight(.medium) }.buttonStyle(.plain)
            }
        }.padding(.bottom, 10)
    }
}

struct AssetList: View {
    let data: Snapshot
    var more: (() -> Void)?
    var body: some View {
        let items = data.account.holdings
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: "Assets", more: more)
            if data.account.assets == nil { Text("Token list unavailable").caption() }
            else if items.isEmpty { Text("No assets with a positive balance").caption() }
            LazyVStack(spacing: 0) {
                ForEach(items.prefix(more == nil ? items.count : 3), id: \.assetId) { asset in
                    Divider()
                    HStack(spacing: 11) {
                        let color: Color = asset.assetId == "KLV" ? .berry : asset.assetId.first == "G" ? .clay : Color(rgb: 0xa06519)
                        Text(String(asset.assetId.prefix(1))).font(.system(size: 17, weight: .bold, design: .rounded))
                            .foregroundStyle(.white).frame(width: 34, height: 34).background(color, in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(asset.assetId).fontWeight(.semibold)
                            Text(asset.assetName ?? "KDA").caption().lineLimit(1)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(asset.amount).monospacedDigit().fontWeight(.semibold)
                            if more == nil {
                                let frozen = asset.frozenBalance.map { Asset.format($0, asset.precision) } ?? "—"
                                let unfrozen = asset.unfrozenBalance.map { Asset.format($0, asset.precision) } ?? "—"
                                Text("Frozen \(frozen) · Unfrozen \(unfrozen)").caption()
                            }
                        }
                    }.frame(minHeight: 62)
                }
            }
        }.frame(maxWidth: .infinity, minHeight: more == nil ? 0 : 220, alignment: .topLeading).card()
    }
}

struct History: View {
    let data: Snapshot
    var more: (() -> Void)?
    var body: some View {
        let list = (data.transactions ?? []).sorted { $0.timestamp > $1.timestamp }
        VStack(alignment: .leading, spacing: 0) {
            CardHeader(title: more == nil ? "History" : "Recent transactions", link: "View recent", more: more)
            if list.isEmpty { Text(data.totalTransactions == 0 ? "No transactions" : "History unavailable").caption() }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(list.prefix(more == nil ? list.count : 3), id: \.hash) { tx in
                    Divider()
                    let sent = tx.sender == data.account.address
                    let success = tx.status == "success"
                    HStack(spacing: 10) {
                        Image(systemName: sent ? "arrow.up.right" : "arrow.down.left")
                            .foregroundStyle(sent ? Color.berry : Color.clay)
                            .frame(width: 34, height: 34).background(Color.paper, in: Circle())
                        VStack(alignment: .leading, spacing: 4) {
                            Text(sent ? "Outgoing" : "Incoming or related").fontWeight(.semibold)
                            Text(localStamp(Date(timeIntervalSince1970: Double(tx.timestamp)))).caption()
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(success ? "Success" : tx.status == "pending" ? "Pending" : "Failed")
                                .foregroundStyle(success ? Color.clay : .orange).font(.system(size: 13, weight: .medium))
                            Text(String(tx.hash.prefix(6)) + "…" + tx.hash.suffix(5)).caption().monospaced()
                        }
                    }.frame(minHeight: 62)
                    if more == nil {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(tx.hash).monospaced()
                            ForEach(Array(tx.transfers.enumerated()), id: \.offset) { _, transfer in
                                let id = transfer.assetId ?? ""
                                let precision = id == "KLV" ? 6 : data.account.assets?[id]?.precision
                                let amount = transfer.value.map { value in precision.map { Asset.format(value, $0) } ?? "\(value) base units" } ?? "—"
                                HStack {
                                    Text("\(amount) \(id)").fontWeight(.medium)
                                    if let to = transfer.to, Address.valid(to) {
                                        Text("→ \(to)").monospaced()
                                    }
                                }
                            }
                        }.caption().padding(.bottom, 15)
                    }
                }
            }
            if !list.isEmpty {
                Divider()
                Text("Showing \(more == nil ? list.count : min(list.count, 3))" + (data.totalTransactions.map { " of \($0)" } ?? ""))
                    .caption().padding(.top, 14)
            }
        }.frame(maxWidth: .infinity, minHeight: more == nil ? 0 : 220, alignment: .topLeading).card()
    }
}

struct Roles: View {
    let data: Snapshot
    let contracts: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            if contracts {
                CardHeader(title: "Contract deployer · \(data.deployer)")
                Text(data.contracts == nil ? "Deployment data is unavailable." : "Contracts deployed by this address · \(data.contracts?.count ?? 0).").caption()
                ForEach(data.contracts ?? [], id: \.contractAddress) { item in
                    Divider()
                    Text(item.contractAddress).monospaced()
                    if let hash = item.deployTxHash { Text(hash).caption().monospaced() }
                    if let time = item.timestamp { Text(Date(timeIntervalSince1970: Double(time)), style: .date).caption() }
                }
            } else {
                let current = data.currentAssetIDs
                let history = data.issues
                CardHeader(title: "KDA issuer · \(RoleCounts(data).label(.issuer))")
                Text("Only tokens that list this address as their current owner count toward the issuer role.").caption()
                if let current {
                    if current.isEmpty {
                        Text("This address has no KDA ownership rights.")
                    } else {
                        Text(current.joined(separator: ", ")).fontWeight(.semibold).textSelection(.enabled)
                    }
                } else {
                    Text("Current ownership is unavailable.").foregroundStyle(.secondary)
                }
                Divider()
                let count = data.coverage ? String(history.count) : (history.isEmpty ? "—" : "\(history.count)+")
                Text("Issuance history · \(count)").font(.headline)
                Text("Successful token creations initiated by this address, including factory calls.").caption()
                let owners = current.map { Set($0) }
                ForEach(history, id: \.self) { id in
                    HStack {
                        Text(id).monospaced().textSelection(.enabled)
                        Spacer()
                        if let owners {
                            Text(owners.contains(id) ? "Current owner" : "Different owner").caption()
                        } else {
                            Text("Owner unknown").caption()
                        }
                    }
                }
                if !data.coverage {
                    Label("Issuance history is incomplete.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color(rgb: 0x975200))
                }
            }
        }.card()
    }
}

extension View {
    @ViewBuilder func noWritingTools() -> some View {
        if #available(macOS 15.0, *) { self.writingToolsBehavior(.disabled) } else { self }
    }
}

struct SearchPage: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 12) {
                    Picker("Search mode", selection: $m.findMode) {
                        ForEach(FindMode.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 280, alignment: .leading).disabled(m.searching)
                    Spacer()
                    if m.searching {
                        ProgressView().controlSize(.small)
                        Text("Scanning…").caption()
                        Action(title: "Stop", icon: "stop") { m.stop() }
                    } else if m.findMode == .folder {
                        Action(title: "Scan folder", icon: "folder", primary: true) { m.chooseFolder() }
                    } else if let address = m.address {
                        Button("Use current address") { m.query = address }.buttonStyle(.link)
                    }
                }
                if m.searching, let scan = m.result {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack(spacing: 18) {
                            Text("\(scan.visited) items scanned")
                            Text("\(scan.directories) folders")
                            Text("\(scan.checked) PEM files").foregroundStyle(Color.clay)
                            if scan.filterAddress != nil { Text("\(scan.files.count) header matches") }
                            if scan.skipped > 0 { Text("\(scan.skipped) skipped").caption() }
                        }.monospacedDigit().fontWeight(.medium)
                        if let current = scan.currentFolder {
                            Label {
                                Text(verbatim: displayPath(current)).lineLimit(1).truncationMode(.middle)
                            } icon: { Image(systemName: "folder") }.caption()
                        }
                        Text("Results appear as files are found. Stop to review the current list.").caption()
                    }
                } else if m.findMode == .folder {
                    HStack(spacing: 12) {
                        Toggle("Verify during scan", isOn: $m.verifyDuringScan)
                            .toggleStyle(.switch).controlSize(.small).tint(Color.clay).fixedSize()
                        Text(m.verifyDuringScan
                             ? "Checks each PEM on this Mac and shows verified wallets first. No network requests."
                             : "The next scan lists files without reading their contents. Use Check to verify one file.")
                            .caption().fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    TextField("Public address · klv1…", text: $m.query).textFieldStyle(.plain)
                        .autocorrectionDisabled().noWritingTools()
                        .font(.system(size: 15, design: .monospaced)).padding(13)
                        .background(Color.paper, in: RoundedRectangle(cornerRadius: 11))
                        .disabled(m.searching)
                    if !m.normalized.isEmpty && !Address.valid(m.normalized) {
                        Text(ScanError.badAddress.rawValue).foregroundStyle(Color.clay)
                    }
                    if !m.searching {
                        HStack(spacing: 12) {
                            Action(title: "Select folder and search", icon: "folder", primary: true) { m.chooseFolder() }
                            if m.mainnetEnabled && Address.valid(m.normalized) {
                                Action(title: "View wallet", icon: "chart.bar") { m.viewAddress() }
                                    .help("Look up this public address on KleverChain Mainnet")
                            }
                        }
                    }
                }
            }.card()
            if !m.searching { SortPanel(m: m) }
            if let result = m.result, !m.searching || !result.files.isEmpty {
                FileResults(m: m, result: result).disabled(m.searching)
            }
        }

    }
}

private struct FileResults: View {
    @ObservedObject var m: Model
    let result: SearchResult

    private var title: String {
        if result.filterAddress != nil { return "Header matches" }
        switch m.fileGroup {
        case .all: return "PEM files"
        case .verified: return "Verified wallets"
        case .attention: return "Needs review"
        case .other: return "Other PEMs"
        }
    }

    var body: some View {
        let filtered = result.filtered(by: m.fileFilter)
        let files = m.visibleFiles(result)
        let addresses = Set(filtered.compactMap(\.verifiedAddress))
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("\(title) · \(files.count)")
                    .font(.system(size: 18, weight: .semibold))
                if result.cancelled { Text("Stopped · partial results").caption() }
                Spacer()
                if !m.searching && !result.files.isEmpty {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(Color.muted)
                        TextField("Filter by name, path or address", text: $m.fileFilter)
                            .textFieldStyle(.plain).autocorrectionDisabled().noWritingTools()
                        if !m.fileFilter.isEmpty {
                            Button { m.fileFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
                                .buttonStyle(.plain).help("Clear filter")
                        }
                    }.padding(9).frame(width: 282).background(Color.paper, in: RoundedRectangle(cornerRadius: 9))
                }
            }
            if let folder = result.folder {
                Text(verbatim: displayPath(folder)).caption().lineLimit(1).truncationMode(.middle)
            }
            if let target = result.filterAddress {
                Text(target).caption().monospaced().lineLimit(1).truncationMode(.middle)
            }
            if !m.searching {
                HStack {
                    Text("Items · \(result.visited)     PEM · \(result.checked)     Checked · \(result.files.filter { $0.match != nil || $0.problem != nil }.count)     Skipped · \(result.skipped)")
                    Spacer()
                    Text(m.mainnetEnabled ? "Preview uses the public address on Mainnet." : "Preview stays offline.")
                }.caption()
            }
            if result.filterAddress == nil && !result.files.isEmpty {
                Picker("File status", selection: $m.fileGroup) {
                    ForEach(FileGroup.allCases, id: \.self) { group in
                        let count = group == .all ? filtered.count : filtered.filter { $0.group == group }.count
                        Text("\(group.rawValue) · \(count)").tag(group)
                    }
                }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
                if !m.searching && m.fileGroup == .verified && filtered.contains(where: { $0.group == .attention }) {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.circle").foregroundStyle(Color.clay)
                        Text("Check Needs review for encrypted files, address mismatches and read errors.").caption()
                        Button("Review files") { m.fileGroup = .attention }.buttonStyle(.link).fixedSize()
                    }
                } else if !m.searching && filtered.contains(where: { $0.group == nil }) {
                    Text("Unchecked files appear in All. Choose Check to identify a file locally.").caption()
                }
            }
            if !m.searching && (m.fileGroup == .all || m.fileGroup == .verified) &&
                (!addresses.isEmpty || m.roleFilter != nil) {
                RoleControls(m: m, addresses: addresses)
            } else if let progress = m.roleProgress {
                HStack {
                    Text("Checking wallet roles · \(progress.done) of \(progress.total)").caption()
                    Spacer()
                    Button("Stop") { m.stopRoleCheck() }
                }
            }
            if files.isEmpty {
                Divider()
                if m.roleFilter != nil {
                    Text("No matching roles yet. Choose All roles to check or mark more addresses.").caption()
                } else if m.searching && m.fileGroup == .verified {
                    Text("Looking for verified Klever wallets…").caption()
                } else if result.files.isEmpty {
                    Text("No matching PEM files found.").caption()
                } else if m.fileGroup == .verified && !filtered.isEmpty {
                    Text("No verified wallets in these results. Select All to see every PEM file.").caption()
                } else {
                    Text("No files match this filter.").caption()
                }
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(files) { item in
                    Divider()
                    Group {
                        if m.searching {
                            Label {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: item.displayName).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                                    Text(verbatim: item.location).caption().lineLimit(1).truncationMode(.middle)
                                }
                            } icon: {
                                Image(systemName: item.group == .verified ? "checkmark.shield" : "doc")
                                    .foregroundStyle(Color.clay)
                            }
                        } else if let match = item.match {
                            FileRow(m: m, match: match, item: item)
                        } else {
                            HStack(spacing: 12) {
                                Image(systemName: item.problem == nil ? "doc" : item.group == .other ? "info.circle" : "exclamationmark.triangle")
                                    .foregroundStyle(item.group == .attention ? Color.clay : Color.muted)
                                    .frame(width: 23)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: item.displayName).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                                    Text(verbatim: item.location).caption().lineLimit(1).truncationMode(.middle).help(displayPath(item.url))
                                    if let conflict = item.conflict {
                                        Text(conflict.header).font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(Color.berry).lineLimit(1).truncationMode(.middle).help(conflict.header)
                                    }
                                    if item.problem != nil {
                                        Text(item.summary).font(.system(size: 12))
                                            .foregroundStyle(item.group == .other ? Color.muted : Color.clay)
                                    }
                                }
                                Spacer()
                            }.padding(.trailing, 108).frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                             .contentShape(Rectangle())
                             .onTapGesture { m.beginReview(item) }
                             .accessibilityAction(named: "Review") { m.beginReview(item) }
                             .help(item.problem != nil ? "Show local file details" : m.mainnetEnabled ? "Preview wallet using its public address" : "Preview wallet offline")
                             .overlay(alignment: .trailing) {
                                if item.problem == nil || item.problem == .file {
                                    Action(title: item.problem == nil ? "Check" : "Retry", icon: "checkmark.shield") {
                                        m.checkFile(item)
                                    }.help("Check this file locally. No Mainnet request.")
                                } else {
                                    Action(title: "Details", icon: "info.circle") { m.beginReview(item) }
                                }
                            }
                        }
                    }.frame(minHeight: 60).padding(.vertical, 7)
                        .background(m.lastReviewed == item.id ? Color.honey.opacity(0.18) : .clear,
                                    in: RoundedRectangle(cornerRadius: 9))
                        .id(item.id)
                }
            }
        }.card()
    }
}
