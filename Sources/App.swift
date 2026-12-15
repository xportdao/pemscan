import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable {
    case overview = "Overview", assets = "Assets", history = "Transactions", contracts = "Contracts", issues = "KDA issuer", validator = "Validator", find = "Find PEM"
    var symbol: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .assets: "circle.hexagongrid"
        case .history: "arrow.left.arrow.right"
        case .contracts: "shippingbox"
        case .issues: "seal"
        case .validator: "server.rack"
        case .find: "doc.text.magnifyingglass"
        }
    }
}

enum FindMode: String, CaseIterable {
    case folder = "All PEM files"
    case address = "By address"
}

@MainActor
final class Model: ObservableObject {
    @Published var page: Page = .overview
    @Published var wallet: Wallet?
    @Published var snapshot: Snapshot?
    @Published private(set) var mainnetEnabled: Bool
    @Published private(set) var loading = false
    @Published private(set) var networkNotice: String?
    @Published private(set) var fromMainnet = false
    private var lookup: Task<Void,Never>?
    private var lookupID = UUID()
    let client: Mainnet
    @Published var roleFilter: WalletRole?
    @Published var roleCounts: [String: RoleCounts] = [:]
    @Published var manualRoles: [String: Set<WalletRole>] = [:]
    @Published var roleProgress: (done: Int, total: Int)?
    @Published var roleNotice: String?
    var roleTask: Task<Void, Never>?
    var roleGeneration = UUID()

    private let settings: UserDefaults?
    init(client: Mainnet = Mainnet(), settings: UserDefaults? = nil) {
        self.client = client
        self.settings = settings
        self.mainnetEnabled = settings?.bool(forKey: "mainnetEnabled") ?? false
        self.verifyDuringScan = settings?.object(forKey: "verifyDuringScan") as? Bool ?? true
    }

    private func cancelLookup() {
        lookup?.cancel()
        lookup = nil
        lookupID = UUID()
        loading = false
        networkNotice = nil
    }

    func setMainnet(_ enabled: Bool) {
        if !enabled { stopRoleCheck(); roleNotice = nil }
        mainnetEnabled = enabled
        review?.detail.setMainnet(enabled)
        settings?.set(enabled, forKey: "mainnetEnabled")
        if enabled && (wallet != nil || publicLookup != nil) { refresh() }
        else { cancelLookup() }
    }

    func refresh() {
        guard mainnetEnabled, let address, let account = try? PublicAddress(address) else { return }
        cancelLookup()
        let id = lookupID
        loading = true
        lookup = Task { [weak self, client] in
            defer {
                if let self, self.lookupID == id {
                    self.loading = false
                    self.lookup = nil
                    if let data = self.snapshot { self.rememberRoles(data) }
                }
            }
            do {
                let first = try await client.balance(account)
                guard self?.lookupID == id, !Task.isCancelled else { return }
                self?.snapshot = first
                self?.fromMainnet = true
                await withTaskGroup(of: (Mainnet.Section, Mainnet.Result?).self) { group in
                    for section in Mainnet.Section.allCases where section != .account {
                        group.addTask { (section, try? await client.list(section, account)) }
                    }
                    var missing: [String] = []
                    for await (section, value) in group {
                        guard self?.lookupID == id, !Task.isCancelled, let current = self?.snapshot else { return }
                        if let value, let updated = try? value.applying(to: current) {
                            self?.snapshot = updated
                            if value.incomplete { missing.append(section.rawValue) }
                        } else { missing.append(section.rawValue) }
                    }
                    if self?.lookupID == id && !missing.isEmpty {
                        self?.networkNotice = "Incomplete data for " + missing.sorted().joined(separator: ", ") + "."
                    }
                }
            } catch {
                guard self?.lookupID == id, !Task.isCancelled else { return }
                let hint = (error as? MainnetError ?? .unavailable).hint
                self?.networkNotice = hint + (self?.snapshot == nil ? "" : " Showing the previous data.")
            }
        }
    }

    #if TESTING
    func waitForLookup() async { await lookup?.value }
    #endif

    @Published private(set) var review: FileReview?
    @Published private(set) var lastReviewed: UUID?
    @Published var returnToFile: UUID?
    @Published var destinations: [Destination] = []
    @Published var pending: FileMove?
    @Published var moved: UUID?
    @Published var opened: Match?
    @Published var findMode: FindMode = .folder {
        didSet { if findMode != oldValue { clearResults() } }
    }
    @Published var fileFilter = ""
    @Published var fileGroup: FileGroup = .all {
        didSet { if oldValue != fileGroup { roleFilter = nil } }
    }
    @Published var verifyDuringScan: Bool {
        didSet { settings?.set(verifyDuringScan, forKey: "verifyDuringScan") }
    }
    @Published var query = "" {
        didSet {
            if findMode == .address && normalized != oldValue.trimmingCharacters(in: .whitespacesAndNewlines) {
                clearResults()
            }
        }
    }
    @Published var result: SearchResult?
    @Published var searching = false
    @Published var message: String?
    @Published var copied = false
    private var task: Task<Void,Never>?
    private var generation = UUID()
    @Published private(set) var publicLookup: String?
    var address: String? { wallet?.address ?? publicLookup ?? snapshot?.account.address }

    func viewAddress() {
        guard mainnetEnabled, Address.valid(normalized) else { return }
        let target = normalized
        if address != target {
            cancelLookup()
            wallet = nil
            opened = nil
            snapshot = nil
            fromMainnet = false
            copied = false
            publicLookup = target
        }
        page = .overview
        refresh()
    }
    var normalized: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func clearResults() {
        stopRoleCheck()
        roleFilter = nil
        roleNotice = nil
        closeReview()
        lastReviewed = nil
        returnToFile = nil
        task?.cancel()
        generation = UUID()
        searching = false
        result = nil
        pending = nil
        moved = nil
        fileFilter = ""
        fileGroup = .all
    }
    func resetSearch() {
        clearResults()
        query = ""
    }
    func clear() {
        cancelLookup()
        fromMainnet = false
        resetSearch()
        roleCounts = [:]
        manualRoles = [:]
        publicLookup = nil
        wallet = nil
        findMode = .folder
        destinations = []
        opened = nil
        snapshot = nil
        copied = false
        page = .overview
    }
    func copyAddress(_ value: String? = nil) {
        guard let address = value ?? self.address, Address.valid(address) else { return }
        let paste = NSPasteboard.general
        paste.prepareForNewContents(with: .currentHostOnly)
        paste.setString(address, forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.6)); copied = false }
    }
    func openFiles(jsonOnly: Bool = false) {
        let panel = NSOpenPanel()
        panel.title = jsonOnly ? "Open a local snapshot" : "Choose a Klever PEM file"
        panel.prompt = "Open"
        panel.allowedContentTypes = jsonOnly ? [.json] : [UTType(filenameExtension: "pem") ?? .data]
        panel.allowsMultipleSelection = jsonOnly
        panel.resolvesAliases = false
        guard panel.runModal() == .OK else { return }
        importFiles(panel.urls)
    }
    func importFiles(_ files: [URL]) {
        do {
            var incoming: Match?
            var exports: [Export] = []
            var remaining = 32*1024*1024
            for url in files {
                let active = url.startAccessingSecurityScopedResource()
                defer { if active { url.stopAccessingSecurityScopedResource() } }
                switch url.pathExtension.lowercased() {
                case "pem" where incoming == nil:
                    guard var item = ListedPEM(url: url, scope: url) else { throw ScanError.file }
                    do {
                        incoming = try item.inspect()
                    } catch let problem as ScanError where files.count == 1 {
                        item.problem = problem
                        presentReview(item, order: [item.id], position: 0, navigated: false)
                        return
                    }
                case "json":
                    let file = try Export(url)
                    remaining -= file.bytes.count
                    guard remaining >= 0 else { throw ScanError.snapshot }
                    exports.append(file)
                default: throw ScanError.format
                }
            }
            let data = exports.isEmpty ? nil : try Export.merge(exports)
            if let data, let current = incoming?.wallet.address ?? wallet?.address,
               data.account.address != current { throw ScanError.wrongAddress }
            if let incoming { show(incoming, automatic: data == nil) }
            if let data {
                cancelLookup()
                fromMainnet = false
                if address != data.account.address { resetSearch() }
                publicLookup = nil
                snapshot = data
                rememberRoles(data)
            }
            page = .overview
        } catch { message = (error as? ScanError)?.rawValue ?? ScanError.file.rawValue }
    }
    func show(_ match: Match, automatic: Bool = true) {
        let inResults = result?.files.contains { $0.match?.id == match.id } == true
        select(match.wallet, keepingResults: inResults)
        opened = match
        if automatic { refresh() }
    }
    func select(_ key: Wallet, keepingResults: Bool = false) {
        cancelLookup()
        opened = nil
        if !keepingResults && address != key.address && normalized != key.address { resetSearch() }
        if snapshot?.account.address != key.address { snapshot = nil; fromMainnet = false }
        publicLookup = nil
        wallet = key
        copied = false
        page = .overview
    }
    func checkFile(_ file: ListedPEM) {
        guard !searching, let index = result?.files.firstIndex(where: { $0.id == file.id }) else { return }
        guard var current = result?.files[index], current.problem != .changed else { return }
        let previousID = current.match?.id
        current.checkLocally(expectedAddress: result?.filterAddress)
        result?.files[index] = current
        if let previousID, moved == previousID { moved = current.match?.id }
        if current.match == nil, let opened, opened.url == file.url || opened.identity == file.identity {
            updateOpenedFile(opened, replacement: nil)
        }
    }

    // Keep the dashboard and its network task independent of the browsing session.
    struct FileReview {
        let order: [UUID]
        let position: Int
        let item: ListedPEM
        let detail: Model
        let navigated: Bool
    }

    func beginReview(_ item: ListedPEM) {
        guard !searching, let result else { return }
        let order = visibleFiles(result).map(\.id)
        guard let position = order.firstIndex(of: item.id) else { return }
        loadReview(order: order, position: position, navigated: false)
    }

    func reviewOpened(_ match: Match) {
        guard !searching, opened?.id == match.id,
              var item = ListedPEM(url: match.url, scope: match.scope, match: match) else { return }
        do {
            let checked = try item.inspect()
            guard checked.wallet == match.wallet, checked.revision == match.revision else { throw ScanError.changed }
        } catch {
            item.match = nil
            item.problem = error as? ScanError ?? .file
        }
        presentReview(item, order: [item.id], position: 0, navigated: false)
    }

    func stepReview(_ delta: Int) {
        guard let review, delta == 1 || delta == -1, pending == nil else { return }
        loadReview(order: review.order, position: review.position + delta, navigated: true)
    }

    private func loadReview(order: [UUID], position: Int, navigated: Bool) {
        guard order.indices.contains(position),
              let index = result?.files.firstIndex(where: { $0.id == order[position] }),
              let item = result?.files[index] else { return }
        // A diagnostics click must never start a lookup, even after an on-disk change.
        if item.problem == nil { checkFile(item) }
        guard let checked = result?.files[index] else { return }
        presentReview(checked, order: order, position: position, navigated: navigated)
    }

    private func presentReview(_ item: ListedPEM, order: [UUID], position: Int, navigated: Bool) {
        rememberPreview()
        let detail: Model
        if let current = review?.detail, let wallet = item.match?.wallet, current.address == wallet.address {
            // Different files can contain the same address, including encrypted copies.
            detail = current
            detail.wallet = wallet
        } else {
            review?.detail.cancelLookup()
            detail = Model(client: client)
            detail.setMainnet(mainnetEnabled)
            if let wallet = item.match?.wallet {
                detail.select(wallet)
                if address == wallet.address {
                    detail.copyData(from: self)
                    if let lookup { detail.follow(lookup, from: self) }
                }
                if mainnetEnabled && !detail.loading && detail.snapshot == nil { detail.refresh() }
            }
        }
        lastReviewed = item.id
        review = FileReview(order: order, position: position, item: item, detail: detail, navigated: navigated)
    }

    private func copyData(from dashboard: Model) {
        guard address == dashboard.address else { return }
        snapshot = dashboard.snapshot
        fromMainnet = dashboard.fromMainnet
        networkNotice = dashboard.networkNotice
    }

    // An active dashboard request can finish independently if the sheet closes.
    private func follow(_ request: Task<Void, Never>, from dashboard: Model) {
        let id = lookupID
        loading = true
        lookup = Task { [weak self, weak dashboard] in
            await request.value
            guard let self, self.lookupID == id, !Task.isCancelled else { return }
            if let dashboard { self.copyData(from: dashboard) }
            self.loading = false
            self.lookup = nil
        }
    }

    func reviewDidMove(_ item: ListedPEM) {
        guard let review else { return }
        var order = review.order
        order[review.position] = item.id
        lastReviewed = item.id
        self.review = FileReview(order: order, position: review.position, item: item,
                                 detail: review.detail, navigated: review.navigated)
    }

    func updateOpenedFile(_ source: Match, replacement: Match?) {
        guard let current = opened, current.url == source.url || current.identity == source.identity else { return }
        if let replacement, current.revision == source.revision, current.wallet == source.wallet {
            opened = replacement
            return
        }
        // A path reused by a different wallet must never rebind the previous dashboard.
        cancelLookup()
        opened = nil
        wallet = nil
        snapshot = nil
        fromMainnet = false
        copied = false
    }

    func reviewDidTrash(_ source: Match) {
        result?.files.removeAll { $0.url == source.url || $0.identity == source.identity }
        updateOpenedFile(source, replacement: nil)
        if moved == source.id { moved = nil }
        lastReviewed = nil
        closeReview()
    }

    func closeReview() {
        guard let review else { return }
        rememberPreview()
        review.detail.cancelLookup()
        if review.navigated, let result {
            let visible = Set(visibleFiles(result).map(\.id))
            // Moving a file can remove it from a path-filtered list.
            returnToFile = review.order.indices.filter { visible.contains(review.order[$0]) }
                .min { abs($0 - review.position) < abs($1 - review.position) }
                .map { review.order[$0] }
        }
        self.review = nil
    }

    func chooseFolder() {
        if findMode == .address && !Address.valid(normalized) { message = ScanError.badAddress.rawValue; return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.resolvesAliases = false
        panel.prompt = findMode == .folder ? "Scan folder" : "Search folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scan(url, matching: findMode == .address ? normalized : nil)
    }
    #if TESTING
    func waitForScan() async { await task?.value }
    #endif
    func stop() {
        guard searching else { return }
        task?.cancel()
        // The drive can be blocked in a system call. Keep the last published batch usable.
        generation = UUID()
        task = nil
        result?.currentFolder = nil
        result?.cancelled = true
        searching = false
    }
    func scan(_ url: URL, matching address: String? = nil) {
        clearResults()
        let id = generation
        let verifyFiles = verifyDuringScan
        fileGroup = address == nil && verifyFiles ? .verified : .all
        result = SearchResult(currentFolder: url, folder: url, filterAddress: address)
        searching = true
        task = Task.detached(priority: .userInitiated) { [self] in
            let active = url.startAccessingSecurityScopedResource()
            defer { if active { url.stopAccessingSecurityScopedResource() } }
            do {
                let found = try Search.run(in: url, address: address, verifyFiles: verifyFiles) { batch in
                    Task { @MainActor in
                        guard self.generation == id, self.searching,
                              batch.visited >= (self.result?.visited ?? 0) else { return }
                        self.result = batch
                    }
                }
                await MainActor.run {
                    guard self.generation == id else { return }
                    self.result = found
                    self.task = nil
                    self.searching = false
                }
            } catch {
                await MainActor.run {
                    guard self.generation == id else { return }
                    if let count = self.result?.visited, count > 0 {
                        self.result?.currentFolder = nil
                        self.result?.cancelled = true
                    } else {
                        self.result = nil
                    }
                    self.task = nil
                    self.message = (error as? ScanError)?.rawValue ?? ScanError.folder.rawValue
                    self.searching = false
                }
            }
        }
    }
}

#if !TESTING
final class Delegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { false }
}
@main struct PEMScan: App {
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate
    @StateObject private var model = Model(settings: .standard)
    var body: some Scene {
        Window("PEMScan", id: "dashboard") {
            Dashboard(m: model)
                .background(WindowPolicy())
                .preferredColorScheme(.light)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 774)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open PEM…") { model.openFiles() }.keyboardShortcut("o").disabled(model.review != nil)
                Button("Open saved data…") { model.openFiles(jsonOnly: true) }.disabled(model.review != nil)
                Button("Refresh Mainnet data") { model.refresh() }.keyboardShortcut("r")
                    .disabled(model.review != nil || !model.mainnetEnabled || model.address == nil || model.loading)
                Button("Clear session") { model.clear() }.keyboardShortcut("k")
            }
        }
    }
}
struct WindowPolicy: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            view.window?.isRestorable = false
            view.window?.isMovableByWindowBackground = false
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif
