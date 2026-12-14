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
                CardHeader(title: "KDA issuer · \(data.issuance)")
                Text("We count a token when the wallet sent a successful transaction with a CreateKDA receipt. The issuer and current owner may differ.").caption()
                if !data.issues.isEmpty { Text(data.issues.joined(separator: ", ")).fontWeight(.semibold) }
                Divider()
                coverage("Direct issuance", data.direct)
                coverage("Issued through smart contracts", data.smartCalls)
                if !data.coverage {
                    Label("History is incomplete. Other tokens may have been issued.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(Color(rgb: 0x975200))
                }
                Divider()
                Text("Tokens currently owned").fontWeight(.semibold)
                Text(data.owned.map { $0.isEmpty ? "No token ownership rights found" : $0.map(\.assetId).joined(separator: ", ") } ?? "Unknown").caption()
            }
        }.card()
    }
    func coverage(_ title: String, _ list: [Transaction]?) -> some View {
        HStack {
            Text(title).fontWeight(.medium)
            Spacer()
            Text(list.map { "Issued · \(Set($0.flatMap(\.created)).count)" } ?? "Unknown").caption()
        }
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
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader(title: "Search by public address")
                TextField("klv1…", text: $m.query).textFieldStyle(.plain).autocorrectionDisabled().noWritingTools()
                    .font(.system(size: 15, design: .monospaced)).padding(15)
                    .background(Color.paper, in: RoundedRectangle(cornerRadius: 11))
                    .disabled(m.searching)
                    .onChange(of: m.query) { _,_ in m.result = nil }
                if !m.normalized.isEmpty && !Address.valid(m.normalized) {
                    Text(ScanError.badAddress.rawValue).foregroundStyle(.orange)
                }
                HStack(spacing: 12) {
                    if m.searching {
                        ProgressView().controlSize(.small)
                        Text("PEM files checked · \(m.count)").caption()
                        Spacer()
                        Action(title: "Stop", icon: "stop") { m.stop() }
                    } else {
                        Action(title: "Select folder and search", icon: "folder", primary: true) { m.chooseFolder() }
                        if m.mainnetEnabled && Address.valid(m.normalized) {
                            Action(title: "View wallet", icon: "chart.bar") { m.viewAddress() }
                                .help("Look up this public address on KleverChain Mainnet")
                        }
                        if let address = m.address { Button("Use current address") { m.query = address }.buttonStyle(.link) }
                    }
                }
                Text("Search includes subfolders. PEMScan checks the key only when the header matches. Encrypted files can only be matched by their header.").caption().lineSpacing(4)
            }.card()
            SortPanel(m: m)
            if let result = m.result {
                VStack(alignment: .leading, spacing: 12) {
                    CardHeader(title: result.cancelled ? "Search stopped" : "Matches · \(result.matches.count)")
                    Text("PEM files checked · \(result.checked)     Files or folders skipped · \(result.skipped)").caption()
                    ForEach(result.matches) { match in
                        Divider()
                        FileRow(m: m, match: match)
                    }
                }.card()
            }
        }
    }
}
