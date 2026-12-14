import SwiftUI
import UniformTypeIdentifiers

enum Page: String, CaseIterable {
    case overview = "Overview", assets = "Assets", history = "Transactions", contracts = "Contracts", issues = "KDA issuance", validator = "Validator", find = "Find PEM"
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
    private let client: Mainnet

    private let settings: UserDefaults?
    init(client: Mainnet = Mainnet(), settings: UserDefaults? = nil) {
        self.client = client
        self.settings = settings
        self.mainnetEnabled = settings?.object(forKey: "mainnetEnabled") as? Bool ?? true
    }

    private func cancelLookup() {
        lookup?.cancel()
        lookup = nil
        lookupID = UUID()
        loading = false
        networkNotice = nil
    }

    func setMainnet(_ enabled: Bool) {
        mainnetEnabled = enabled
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
            defer { if self?.lookupID == id { self?.loading = false; self?.lookup = nil } }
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

    @Published var destinations: [Destination] = []
    @Published var pending: FileMove?
    @Published var moved: UUID?
    @Published var opened: Match?
    @Published var query = ""
    @Published var result: SearchResult?
    @Published var count = 0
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

    func resetSearch() {
        task?.cancel()
        generation = UUID()
        searching = false
        result = nil
        pending = nil
        moved = nil
        query = ""
    }
    func clear() {
        cancelLookup()
        fromMainnet = false
        resetSearch()
        publicLookup = nil
        wallet = nil
        destinations = []
        opened = nil
        snapshot = nil
        copied = false
        page = .overview
    }
    func copyAddress() {
        guard let address else { return }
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
                    guard let key = try PEM.load(url) else { throw ScanError.format }
                    incoming = Match(url: url, wallet: key)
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
            }
            page = .overview
        } catch { message = (error as? ScanError)?.rawValue ?? ScanError.file.rawValue }
    }
    func show(_ match: Match, automatic: Bool = true) {
        select(match.wallet)
        opened = match
        if automatic { refresh() }
    }
    func select(_ key: Wallet) {
        cancelLookup()
        opened = nil
        if address != key.address && normalized != key.address { resetSearch() }
        if snapshot?.account.address != key.address { snapshot = nil; fromMainnet = false }
        publicLookup = nil
        wallet = key
        copied = false
        page = .overview
    }
    func chooseFolder() {
        guard Address.valid(normalized) else { message = ScanError.badAddress.rawValue; return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.resolvesAliases = false
        panel.prompt = "Search folder"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        scan(url)
    }
    func stop() { task?.cancel() }
    func scan(_ url: URL) {
        task?.cancel()
        let id = UUID(), address = normalized
        generation = id
        result = nil
        count = 0
        searching = true
        task = Task.detached(priority: .userInitiated) { [self] in
            let active = url.startAccessingSecurityScopedResource()
            defer { if active { url.stopAccessingSecurityScopedResource() } }
            do {
                let found = try Search.run(in: url, address: address) { n in
                    Task { @MainActor in
                        if self.generation == id && self.searching { self.count = n }
                    }
                }
                await MainActor.run {
                    guard self.generation == id else { return }
                    self.result = found
                    self.searching = false
                }
            } catch {
                await MainActor.run {
                    guard self.generation == id else { return }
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
                Button("Open PEM…") { model.openFiles() }.keyboardShortcut("o")
                Button("Open saved data…") { model.openFiles(jsonOnly: true) }
                Button("Refresh Mainnet data") { model.refresh() }.keyboardShortcut("r")
                    .disabled(!model.mainnetEnabled || model.address == nil || model.loading)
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
