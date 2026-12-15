import SwiftUI
import CryptoKit

@main struct Preview {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        guard CommandLine.arguments.count == 1 else { throw ScanError.format }
        let m = Model(client: Mainnet { _ in throw MainnetError.unavailable })
        func render(_ name: String, sheet: Bool = false, edit: FileEdit? = nil, dashboard: Model? = nil) throws {
            let width: CGFloat = sheet ? 834 : 1180
            let height: CGFloat = sheet ? 604 : 774
            let content: AnyView
            if let edit {
                content = AnyView(FileEditPanel(m: m, edit: edit, dismiss: {})
                    .font(.system(size: 14)).foregroundStyle(Color.ink).background(Color.paper))
            } else {
                content = sheet ? AnyView(ReviewSheet(m: m)) : AnyView(Dashboard(m: dashboard ?? m))
            }
            let view = content.frame(width: width, height: height).environment(\.colorScheme, .light)
                .environment(\.locale, Locale(identifier: "en_US"))
            let hosting = NSHostingView(rootView: view)
            let bounds = NSRect(x: 0, y: 0, width: width, height: height)
            let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = hosting
            hosting.frame = bounds
            hosting.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
            guard let bitmap = hosting.bitmapImageRepForCachingDisplay(in: bounds) else { throw ScanError.file }
            hosting.cacheDisplay(in: bounds, to: bitmap)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { throw ScanError.file }
            try png.write(to: URL(fileURLWithPath: ".build/\(name).png"), options: .atomic)
        }
        try render("welcome")
        // Use an isolated path so rendered examples never show a developer's home directory.
        do {
            let fm = FileManager.default
            let temp = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
                .appendingPathComponent("PEMScan-" + UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: temp) }
            let source = temp.appendingPathComponent("Wallets", isDirectory: true)
            let destinations = ["Mainnet", "Development", "Archive"].map { temp.appendingPathComponent($0) }
            for dir in [source] + destinations { try fm.createDirectory(at: dir, withIntermediateDirectories: false) }
            for index in 1...36 {
                let name = String(format: "wallet-%02d.pem", index)
                let text = index < 34 ? "-----BEGIN CERTIFICATE-----\nZGVtbw==\n-----END CERTIFICATE-----\n" : "demo"
                try Data(text.utf8).write(to: source.appendingPathComponent(name))
            }
            let key = try Curve25519.Signing.PrivateKey(rawRepresentation: Data(repeating: 0, count: 32))
            let address = Address.encode(key.publicKey.rawRepresentation)
            let encoded = Data(String(repeating: "0", count: 64).utf8).base64EncodedString()
            let demo = source.appendingPathComponent("wallet-12.pem")
            try Data("-----BEGIN PRIVATE KEY for \(address)-----\n\(encoded)\n-----END PRIVATE KEY for \(address)-----\n".utf8).write(to: demo)
            m.setMainnet(false)
            m.page = .find
            m.destinations = try destinations.map(Destination.init)
            m.scan(source)
            await m.waitForScan()
            try render("folder")
            m.result?.visited = 153240
            m.result?.directories = 14470
            m.result?.currentFolder = source
            m.searching = true
            try render("scanning")
            m.searching = false
            m.result?.currentFolder = nil
            guard let item = m.result?.files.first(where: { $0.url.lastPathComponent == demo.lastPathComponent }) else { throw ScanError.file }
            m.beginReview(item)
            guard let detail = m.review?.detail, detail.address == address else { throw ScanError.file }
            detail.snapshot = try Snapshot.parse(Data("""
                {"network":"mainnet","asOf":"2026-01-01T00:00:00Z","account":{"address":"\(address)","balance":1725000000,"frozenBalance":120000000,
                "assets":{"KLV":{"assetId":"KLV","balance":1725000000,"precision":6},"TEST-1234":{"assetId":"TEST-1234","balance":8200000,"precision":6}}},
                "contracts":[{"deployer":"\(address)","contractAddress":"\(Address.encode(Data(repeating: 2, count: 32)))"}],"owned":[{"assetId":"DEMO-1234","ownerAddress":"\(address)"}],
                "direct":[],"smartCalls":[{"hash":"\(String(repeating:"a",count:64))","sender":"\(address)","timestamp":1700000000,"status":"success","receipts":[{"typeString":"CreateKDA","assetId":"DEMO-1234"},{"typeString":"CreateKDA","assetId":"DEMO-5678"}]}],"completeIssuance":true,"validators":[{"ownerAddress":"\(address)","name":"Test validator","blsPublicKey":"\(String(repeating: "ab",count: 96))"}],"totalTransactions":123456789,"transactions":[]}
                """.utf8))
            try render("review", sheet: true)
            detail.page = .issues
            try render("issuer", dashboard: detail)
            if let source = m.review?.item.match {
                try render("rename", sheet: true, edit: FileEdit(source: source, action: .rename))
                try render("trash", sheet: true, edit: FileEdit(source: source, action: .trash))
            }
            m.closeReview()
            m.toggleRole(.issuer, address: address)
            m.destinations = []
            m.setMainnet(true)
            try render("role-list")
            let source2 = temp.appendingPathComponent("Examples", isDirectory: true)
            try fm.createDirectory(at: source2, withIntermediateDirectories: false)
            let other = Address.encode(Data(repeating: 2, count: 32))
            let mismatched = Data("-----BEGIN PRIVATE KEY for \(other)-----\n\(encoded)\n-----END PRIVATE KEY for \(other)-----\n".utf8)
            try mismatched.write(to: source2.appendingPathComponent("account.pem"))
            try mismatched.write(to: source2.appendingPathComponent("backup.pem"))
            try Data("-----BEGIN CERTIFICATE-----\n".utf8).write(to: source2.appendingPathComponent("service.pem"))
            m.fileGroup = .all
            m.result = try Search.run(in: source2)
            m.destinations = []
            m.setMainnet(true)
            try render("categories")
            m.beginReview(m.result!.files[0])
            try render("conflict", sheet: true)
            m.stepReview(1)
            m.stepReview(1)
            try render("certificate", sheet: true)
            m.closeReview()
        }
    }
}
