import SwiftUI

@main struct Preview {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let checkLive = CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--public"
        let m = checkLive ? Model() : Model(client: Mainnet { _ in throw MainnetError.unavailable })
        func render(_ name: String) throws {
            let view = Dashboard(m: m).frame(width: 1180, height: 774).environment(\.colorScheme, .light)
                .environment(\.locale, Locale(identifier: "en_US"))
            let hosting = NSHostingView(rootView: view)
            let bounds = NSRect(x: 0, y: 0, width: 1180, height: 774)
            let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            hosting.frame = bounds
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: bounds) else { throw ScanError.file }
            hosting.cacheDisplay(in: bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ScanError.file }
            try png.write(to: URL(fileURLWithPath: ".build/\(name).png"))
        }
        try render("welcome")
        if checkLive {
            let address = try PublicAddress(CommandLine.arguments[2])
            m.query = address.value
            m.viewAddress()
            await m.waitForLookup()
            guard let data = m.snapshot, m.networkNotice == nil else { throw MainnetError.unavailable }
            print("Mainnet refresh complete.", data.account.holdings.count, "holdings.", data.totalTransactions ?? 0, "transactions.")
            try render("mainnet")
            m.page = .validator
            try render("validator")
            return
        }
        if CommandLine.arguments.count > 1 {
            m.importFiles(CommandLine.arguments.dropFirst().map { URL(fileURLWithPath: $0) })
            guard m.wallet?.verified == true, m.snapshot != nil, m.message == nil else { throw ScanError.snapshot }
            try render("overview")
            m.page = .find
            m.opened = nil
            m.query = m.address ?? ""
            let work = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent(".build/demo")
            let folders = ["Archive", "Development", "Mainnet"].map { work.appendingPathComponent($0) }
            for url in folders { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
            m.destinations = try folders.map(Destination.init)
            let sample = Match(url: work.appendingPathComponent("example.pem"), wallet: m.wallet!)
            m.result = SearchResult(checked: 1, matches: [sample])
            try render("search")
        }
    }
}
