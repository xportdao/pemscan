import SwiftUI

enum WalletRole: String, CaseIterable {
    case deployer = "Deployer", issuer = "Issuer", validator = "Validator"
    var icon: String {
        switch self {
        case .deployer: "cube"
        case .issuer: "seal"
        case .validator: "server.rack"
        }
    }
    var color: Color {
        switch self {
        case .deployer: .berry
        case .issuer: .clay
        case .validator: Color(rgb: 0x276357)
        }
    }
}

// Counts, never full transaction histories, are retained for the current session.
struct RoleCounts: Sendable {
    private(set) var contracts: Int?
    private(set) var validators: Int?
    private(set) var ownedAssets: Int?
    private(set) var retained: [WalletRole: Date] = [:]
    let date: Date

    init(_ data: Snapshot) {
        contracts = data.contracts.map { Set($0.map(\.contractAddress)).count }
        validators = data.validators.map { Set($0.map { $0.blsPublicKey.lowercased() }).count }
        ownedAssets = data.owned?.count
        date = data.asOf
    }

    var hasEvidence: Bool { contracts != nil || validators != nil || ownedAssets != nil }
    var complete: Bool { retained.isEmpty && contracts != nil && validators != nil && ownedAssets != nil }

    func keepingEarlier(_ old: RoleCounts?) -> Self {
        guard let old else { return self }
        // Overlapping checks can finish out of order. Compare the time of each
        // section, including retained data, instead of discarding a whole check.
        var updated = date >= old.date ? self : old
        let other = date >= old.date ? old : self
        func merge(_ role: WalletRole, _ field: WritableKeyPath<Self, Int?>) {
            guard let value = other[keyPath: field] else { return }
            let timestamp = other.retained[role] ?? other.date
            let existing = updated.retained[role] ?? updated.date
            if updated[keyPath: field] == nil || timestamp > existing {
                updated[keyPath: field] = value
                updated.retained[role] = timestamp
            }
        }
        merge(.deployer, \.contracts)
        merge(.validator, \.validators)
        merge(.issuer, \.ownedAssets)
        return updated
    }

    mutating func markEarlier() {
        for role in WalletRole.allCases where retained[role] == nil { retained[role] = date }
    }

    func known(_ role: WalletRole) -> Bool {
        guard retained[role] == nil else { return false }
        switch role {
        case .deployer: return contracts != nil
        case .validator: return validators != nil
        case .issuer: return ownedAssets != nil
        }
    }
    func has(_ role: WalletRole) -> Bool {
        switch role {
        case .deployer: (contracts ?? 0) > 0
        case .issuer: known(.issuer) && (ownedAssets ?? 0) > 0
        case .validator: (validators ?? 0) > 0
        }
    }
    func label(_ role: WalletRole) -> String {
        switch role {
        case .deployer: return contracts.map(String.init) ?? "—"
        case .validator: return validators.map(String.init) ?? "—"
        case .issuer: return retained[.issuer] == nil ? (ownedAssets.map(String.init) ?? "—") : "—"
        }
    }
}

extension Snapshot {
    var transactionLabel: String {
        if let totalTransactions { return String(totalTransactions) }
        if let transactions, !transactions.isEmpty { return "\(transactions.count)+" }
        return "—"
    }
}

extension Mainnet {
    func roles(_ address: PublicAddress) async throws -> RoleCounts {
        var data = try await balance(address)
        for section in [Section.contracts, .validator, .owned] {
            try Task.checkCancellation()
            do {
                let result = try await list(section, address)
                data = try result.applying(to: data)
            } catch MainnetError.limited { throw MainnetError.limited }
            catch { try Task.checkCancellation() }
        }
        let counts = RoleCounts(data)
        guard counts.hasEvidence else { throw MainnetError.unavailable }
        return counts
    }
}

extension ListedPEM {
    var verifiedAddress: String? {
        guard let wallet = match?.wallet, wallet.verified else { return nil }
        return wallet.address
    }
}

extension Model {
    func rememberRoles(_ snapshot: Snapshot) {
        let address = snapshot.account.address
        let counts = RoleCounts(snapshot)
        guard counts.hasEvidence || roleCounts[address] != nil else { return }
        roleCounts[address] = counts.keepingEarlier(roleCounts[address])
    }

    func rememberPreview() {
        guard let review, let data = review.detail.snapshot,
              review.item.verifiedAddress == data.account.address else { return }
        if review.detail.loading && data.owned == nil && roleCounts[data.account.address] != nil { return }
        rememberRoles(data)
    }

    func hasRole(_ role: WalletRole, address: String) -> Bool {
        roleCounts[address]?.has(role) == true || manualRoles[address]?.contains(role) == true
    }

    func toggleRole(_ role: WalletRole, address: String) {
        guard result?.files.contains(where: { $0.verifiedAddress == address }) == true else { return }
        if manualRoles[address]?.contains(role) == true {
            manualRoles[address]?.remove(role)
        } else {
            manualRoles[address, default: []].insert(role)
        }
    }

    func visibleFiles(_ result: SearchResult) -> [ListedPEM] {
        let files = result.filtered(by: fileFilter, group: fileGroup)
        guard let roleFilter else { return files }
        return files.filter { file in
            guard let address = file.verifiedAddress else { return false }
            return hasRole(roleFilter, address: address)
        }
    }

    var visibleAddresses: [String] {
        guard let result else { return [] }
        return Set(visibleFiles(result).compactMap(\.verifiedAddress)).sorted()
    }

    func stopRoleCheck() {
        roleTask?.cancel()
        roleTask = nil
        roleGeneration = UUID()
        roleProgress = nil
    }

    // Only called by the confirmation dialog. Never expand a confirmed selection.
    func checkRoles(_ selection: [String]) {
        guard mainnetEnabled, !searching, roleProgress == nil else { return }
        let addresses = Set(selection).intersection(visibleAddresses).sorted().compactMap { try? PublicAddress($0) }
        guard !addresses.isEmpty else { return }
        let id = UUID()
        roleGeneration = id
        roleProgress = (0, addresses.count)
        roleNotice = nil
        roleTask = Task { [weak self, client] in
            var partial = 0
            var failed = 0
            defer {
                if self?.roleGeneration == id {
                    self?.roleProgress = nil
                    self?.roleTask = nil
                }
            }
            for (offset, address) in addresses.enumerated() {
                guard self?.roleGeneration == id, !Task.isCancelled else { return }
                do {
                    let counts = try await client.roles(address)
                    guard self?.roleGeneration == id, !Task.isCancelled else { return }
                    if !counts.complete { partial += 1 }
                    let prior = self?.roleCounts[address.value]
                    self?.roleCounts[address.value] = counts.keepingEarlier(prior)
                } catch MainnetError.limited {
                    if self?.roleGeneration == id {
                        self?.roleCounts[address.value]?.markEarlier()
                        self?.roleNotice = MainnetError.limited.hint
                    }
                    return
                } catch {
                    guard self?.roleGeneration == id, !Task.isCancelled else { return }
                    self?.roleCounts[address.value]?.markEarlier()
                    failed += 1
                }
                self?.roleProgress = (offset + 1, addresses.count)
            }
            self?.roleNotice = failed + partial == 0
                ? "Roles updated for \(addresses.count) unique addresses."
                : "Partial results · \(partial)    Failed · \(failed). Earlier results are kept for failed requests."
        }
    }
}

struct RoleControls: View {
    @ObservedObject var m: Model
    let addresses: Set<String>
    @State private var request: [String]?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                roleButton(nil, "All roles", String(addresses.count))
                ForEach(WalletRole.allCases, id: \.self) { role in
                    roleButton(role, role.rawValue + "s", countLabel(role))
                }
                Spacer(minLength: 3)
                if let progress = m.roleProgress {
                    Text("\(progress.done)/\(progress.total)").monospacedDigit().caption()
                    Button("Stop") { m.stopRoleCheck() }
                } else if m.mainnetEnabled {
                    Button { request = m.visibleAddresses } label: {
                        Label("Check roles…", systemImage: "arrow.triangle.2.circlepath")
                    }.disabled(m.visibleAddresses.isEmpty)
                }
            }
            let checked = addresses.filter { m.roleCounts[$0]?.complete == true }.count
            Text("Unique addresses · \(checked) of \(addresses.count) fully checked. Use Mark for a session-only label.")
                .caption()
            if let notice = m.roleNotice { Text(notice).caption() }
        }
        .alert("Check wallet roles on Mainnet?", isPresented: Binding(get: { request != nil },
              set: { if !$0 { request = nil } }), presenting: request) { selection in
            Button("Cancel", role: .cancel) {}
            Button("Check roles") { m.checkRoles(selection) }
        } message: { selection in
            Text("PEMScan will send \(selection.count) distinct public addresses from the visible verified files to api.mainnet.klever.org. The service may associate these addresses with one another and your IP. Keys, filenames and paths stay on this Mac.")
        }
    }

    private func countLabel(_ role: WalletRole) -> String {
        let count = addresses.filter { m.hasRole(role, address: $0) }.count
        let unknown = addresses.contains {
            !m.hasRole(role, address: $0) && m.roleCounts[$0]?.known(role) != true
        }
        if unknown { return count == 0 ? "—" : "\(count)+" }
        return String(count)
    }

    private func roleButton(_ role: WalletRole?, _ title: String, _ count: String) -> some View {
        let selected = m.roleFilter == role
        return Button { m.roleFilter = selected ? nil : role } label: {
            HStack(spacing: 5) {
                if let role { Image(systemName: role.icon) }
                Text("\(title) · \(count)").monospacedDigit()
            }.font(.system(size: 12, weight: .semibold)).fixedSize()
                .foregroundStyle(selected ? .white : Color.ink)
                .padding(.horizontal, 10).frame(height: 30)
                .background(selected ? Color.plum : Color.paper, in: Capsule())
                .contentShape(Capsule())
        }.buttonStyle(.plain)
    }
}

struct RoleBadges: View {
    @ObservedObject var m: Model
    let address: String

    var body: some View {
        let data = m.roleCounts[address]
        let roles = WalletRole.allCases.filter { m.hasRole($0, address: address) }
        HStack(spacing: 6) {
            ForEach(roles, id: \.self) { role in
                let manual = m.manualRoles[address]?.contains(role) == true
                let count = data?.has(role) == true ? " · " + (data?.label(role) ?? "") : ""
                Label(role.rawValue + count, systemImage: manual ? "pin.fill" : role.icon)
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(role.color)
                    .padding(.horizontal, 8).padding(.vertical, 4)
                    .background(role.color.opacity(0.09), in: Capsule())
                    .help(manual ? "Manually marked for this session" : (role == .issuer ? "Current KDA owner on KleverChain" : "Detected from wallet data"))
            }
            if let data, roles.isEmpty || !data.complete {
                if let oldest = data.retained.values.min() {
                    let prior = data.retained[.issuer] != nil ? data.ownedAssets : nil
                    Label("Earlier data", systemImage: "clock").caption()
                        .help("Includes results from " + localStamp(oldest) +
                              (prior.map { "\nPreviously owned tokens · \($0). Current ownership unknown." } ?? ""))
                } else {
                    Text(data.complete ? "No roles found" : "Incomplete").caption()
                }
            }
        }.help(data.map { "Wallet data · " + localStamp($0.date) } ?? "Manual labels only")
    }
}

struct RoleMenu: View {
    @ObservedObject var m: Model
    let address: String
    var body: some View {
        Menu("Mark") {
            ForEach(WalletRole.allCases, id: \.self) { role in
                let marked = m.manualRoles[address]?.contains(role) == true
                Button {
                    m.toggleRole(role, address: address)
                } label: {
                    Label((marked ? "Unmark " : "Mark as ") + role.rawValue, systemImage: marked ? "pin.slash" : role.icon)
                }
            }
        }.fixedSize().help("Add or remove session labels for this public address. Detected roles stay visible.")
    }
}
