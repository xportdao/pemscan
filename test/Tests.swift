import Foundation
import CryptoKit

@main struct Tests {
    @MainActor static func main() async throws {
        var n = 0
        func check(_ condition: Bool, _ label: String) {
            n += 1
            if !condition { print("Failed: \(label)"); exit(1) }
        }
        func rejected(_ label: String, _ action: () throws -> Void) {
            do { try action(); check(false, label) } catch { check(true, label) }
        }
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".build/\(UUID())", isDirectory: true)
        let fm = FileManager.default
        let nested = root.appendingPathComponent("sub", isDirectory: true)
        try fm.createDirectory(at: nested, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }

        // Deterministic, publicly known all-zero test seed. Never read a user's wallet.
        let seed = Data(repeating: 0, count: 32)
        let pub = try Curve25519.Signing.PrivateKey(rawRepresentation: seed).publicKey.rawRepresentation
        let address = Address.encode(pub)
        let other = Address.encode(Data(repeating: 2, count: 32))
        check(Address.valid(address), "round trip")
        check(!Address.valid("klv1") && !Address.valid(String(address.dropLast()) + "i"), "checksum")
        check(Address.encode(Data(repeating: 0, count: 32)) == "klv1" + String(repeating: "q", count: 52) + "pgm89z", "Bech32 vector")
        func make(_ raw: Data, header: String? = nil, encrypted: Bool = false) -> Data {
            let text = raw.map { String(format: "%02x", $0) }.joined()
            let base = Data(text.utf8).base64EncodedString()
            let extra = encrypted ? "Proc-Type: 4,ENCRYPTED\r\nDEK-Info: AES-GCM,test\r\n\r\n" : ""
            let name = header ?? address
            return Data("-----BEGIN PRIVATE KEY for \(name)-----\r\n\(extra)\(base)\r\n-----END PRIVATE KEY for \(name)-----\r\n".utf8)
        }
        check(try PEM.parse(make(seed)).verified, "short PEM")
        check(try PEM.parse(make(seed+pub)).verified, "long PEM")
        rejected("corrupt public bytes") { _ = try PEM.parse(make(seed+seed)) }
        rejected("wrong address") { _ = try PEM.parse(make(seed, header: other)) }
        rejected("bad data") { _ = try PEM.parse(Data([0,1,2])) }
        let good = nested.appendingPathComponent("a.PEM")
        try make(seed + pub).write(to: good)
        try make(seed, encrypted: true).write(to: root.appendingPathComponent("locked.pem"))
        try make(seed, header: other).write(to: root.appendingPathComponent("different.pem"))
        try make(seed+seed).write(to: root.appendingPathComponent("tampered.pem"))
        try make(seed).write(to: root.appendingPathComponent("ignored.txt"))
        let link = root.appendingPathComponent("link.pem")
        try fm.createSymbolicLink(at: link, withDestinationURL: good)
        rejected("symbolic link") { _ = try PEM.load(link) }
        let result = try Search.run(in: root, address: address)
        print("Matched",result.matches.count, "checked",result.checked, "skipped",result.skipped)
        check(result.matches.count == 2 && result.checked == 4 && result.skipped == 1, "recursive search")
        check(result.matches.filter(\.wallet.verified).count == 1, "encrypted header distinct")
        rejected("invalid search") { _ = try Search.run(in: root, address: "wrong") }
        check(Asset.format(1,6) == "0.000001" && Asset.format(.max,0) == "18446744073709551615", "no rounding")

        let tx = """
        {"hash":"\(String(repeating:"a",count:64))","sender":"\(address)","timestamp":1700000000,
         "status":"success","receipts":[{"typeString":"CreateKDA","assetId":"TEST-1234"}]}
        """
        let base = """
        {"network":"mainnet","asOf":"2026-01-01T00:00:00Z","account":{"address":"\(address)","balance":0,"frozenBalance":5,
         "assets":{"KLV":{"assetId":"KLV","balance":0,"precision":6}}},"contracts":[{"deployer":"\(address)","contractAddress":"\(other)"}],
         "owned":[{"assetId":"XYZ-1234","ownerAddress":"\(address)"}]
        """
        func snap(_ extra: String) throws -> Snapshot { try Snapshot.parse(Data((base + extra + "}").utf8)) }
        let data = try snap(",\"direct\":[],\"smartCalls\":[\(tx)]")
        check(data.deployer == "Yes" && data.issues == ["TEST-1234"], "factory issuance")
        check(data.account.holdings.first?.frozenBalance == 5, "frozen balance")
        check(try snap(",\"direct\":[\(tx)],\"smartCalls\":[]").issues == ["TEST-1234"], "direct issuance")
        check(try snap(",\"transactions\":[\(tx.replacingOccurrences(of:"success",with:"fail"))]").issues.isEmpty, "failed issuance")
        check(try snap(",\"direct\":[],\"smartCalls\":[]").issuance == "Unknown", "incomplete")
        check(try snap(",\"direct\":[],\"smartCalls\":[],\"completeIssuance\":true").issuance == "None found", "complete")
        rejected("inconsistent completeness") { _ = try snap(",\"completeIssuance\":true") }
        rejected("wrong owner") { _ = try snap(",\"direct\":[\(tx.replacingOccurrences(of:address, with:other))]") }
        rejected("network") { _ = try Snapshot.parse(Data((base.replacingOccurrences(of:"mainnet",with:"testnet") + "}").utf8)) }

        let file = root.appendingPathComponent("test.json")
        try Data((base + "}").utf8).write(to: file)
        let m = Model()
        m.importFiles([good,file])
        check(m.wallet?.verified == true && m.snapshot != nil, "pair import")
        let publicAddress = try PublicAddress(address)
        rejected("no unvalidated request input") { _ = try PublicAddress("https://invalid.example/?key=123") }
        for section in Mainnet.Section.allCases {
            let request = section.request(publicAddress)
            let url = request.url!
            check(url.scheme == "https" && url.host == "api.mainnet.klever.org" && url.absoluteString.contains(address)
                && !url.absoluteString.contains(good.lastPathComponent) && request.httpBody == nil
                && request.httpMethod == "GET" && !request.httpShouldHandleCookies, "public GET only")
        }
        let liveTx = tx.replacingOccurrences(of: "\"sender\"", with: "\"chainID\":\"108\",\"contract\":[{\"type\":63}],\"sender\"")
        let client = Mainnet { request in
            let uri = request.url!.absoluteString
            if uri.contains("/address/") {
                return Data("""
                {"code":"successful","data":{"account":{"address":"\(address)","balance":10,"assets":{}}}}
                """.utf8)
            }
            let isCall = uri.contains("type=63")
            let key = uri.contains("/validator/") ? "validators" : uri.contains("/sc/") ? "sc" : uri.contains("/assets/") ? "assets" : "transactions"
            return Data("""
            {"code":"successful","pagination":{"self":1,"totalRecords":\(isCall ? 1 : 0)},"data":{"\(key)":[\(isCall ? liveTx : "")]}}
            """.utf8)
        }
        let live = Model(client: client)
        live.importFiles([good])
        check(live.loading && live.wallet?.verified == true, "open PEM starts lookup")
        await live.waitForLookup()
        check(!live.loading && live.networkNotice == nil && live.fromMainnet && live.snapshot?.account.balance == 10, "balance automatically loaded")
        check(live.snapshot?.issues == ["TEST-1234"] && live.snapshot?.coverage == true && live.snapshot?.deployer == "No", "independent sections")
        check(live.snapshot?.validatorTitle == "No", "successful empty validator list")
        let bls = String(repeating: "ab", count: 96)
        let validator = Validator(ownerAddress: address, name: "Test validator", blsPublicKey: bls, list: "eligible")
        var validatorData = try snap("")
        check(validatorData.validatorTitle == "Unknown", "missing validator data")
        validatorData.validators = [validator]
        check(try validatorData.validated().validatorTitle == "Test validator" && validator.status == "Eligible", "validator name and status")
        validatorData.validators = [Validator(ownerAddress: other, name: "Other", blsPublicKey: bls, list: "elected")]
        rejected("another owner") { _ = try validatorData.validated() }
        validatorData.validators = [Validator(ownerAddress: address, name: "Bad key", blsPublicKey: "zz", list: "eligible")]
        rejected("malformed BLS key") { _ = try validatorData.validated() }
        let byAddress = Model(client: client)
        byAddress.query = address
        check(!byAddress.loading, "typing is local")
        byAddress.viewAddress()
        await byAddress.waitForLookup()
        check(byAddress.address == address && byAddress.snapshot != nil && byAddress.wallet == nil, "explicit public lookup")
        byAddress.clear()
        check(byAddress.address == nil, "clear public address")
        live.importFiles([file])
        check(!live.fromMainnet && !live.loading && live.snapshot?.account.balance == 0, "offline import stays local")
        live.refresh()
        live.clear()
        try await Task.sleep(for: .milliseconds(15))
        check(!live.loading && live.snapshot == nil && live.address == nil, "clear cancels lookup")
        live.setMainnet(false)
        live.importFiles([good])
        check(!live.loading && live.snapshot == nil && live.address == address, "offline mode")
        live.setMainnet(true)
        live.select(Wallet(address: other, verified: true))
        try await Task.sleep(for: .milliseconds(15))
        check(live.address == other && live.snapshot == nil, "switch ignores old data")
        live.refresh()
        await live.waitForLookup()
        check(live.snapshot == nil && live.networkNotice != nil, "wrong account rejected")
        let partialClient = Mainnet { request in
            if request.url!.path.contains("/sc/") { throw MainnetError.limited }
            return try await client.fetch(request)
        }
        let partialModel = Model(client: partialClient)
        partialModel.importFiles([good])
        await partialModel.waitForLookup()
        check(partialModel.snapshot?.deployer == "Unknown" && partialModel.snapshot?.account.balance == 10 &&
              partialModel.networkNotice?.contains("contracts") == true, "partial data survives section outage")
        let failing = Model(client: Mainnet { _ in throw MainnetError.limited })
        failing.importFiles([good])
        await failing.waitForLookup()
        check(!failing.loading && failing.address == address && failing.networkNotice != nil && failing.snapshot == nil, "failure never fabricates a balance")
        let wrong = base.replacingOccurrences(of:address,with:other)
        try Data((wrong + "}").utf8).write(to: file)
        m.importFiles([file])
        check(m.message != nil && m.snapshot?.account.address == address, "mismatch retains previous state")
        m.result = result; m.query = address
        m.select(Wallet(address: other, verified: true))
        check(m.snapshot == nil && m.result == nil && m.query.isEmpty, "switch cleanup")
        m.clear()
        check(m.address == nil && m.page == .overview, "clear")
        let raw = root.appendingPathComponent("account.json")
        try Data("""
        {"code":"successful","data":{"account":{"address":"\(address)","balance":2,"assets":{}}}}
        """.utf8).write(to: raw)
        func page(_ name: String, _ i: Int, _ total: Int, _ entries: String) throws -> URL {
            let url = root.appendingPathComponent("\(name)-\(i).json")
            try Data("""
            {"code":"successful","pagination":{"totalRecords":\(total),"self":\(i)},"data":{"transactions":[\(entries)]}}
            """.utf8).write(to: url)
            return url
        }
        let first = try page("transactions", 1, 2, tx)
        let second = try page("transactions", 2, 2, tx.replacingOccurrences(of: String(repeating:"a",count:64), with:String(repeating:"b",count:64)))
        let direct = try page("direct", 1, 0, "")
        let calls = try page("smartCalls", 1, 0, "")
        let merged = try Export.merge([raw, first, second, direct, calls].map(Export.init))
        check(merged.transactions?.count == 2 && merged.coverage && merged.issues.count == 1, "merged responses")
        rejected("duplicate page") { _ = try Export.merge([raw, first, first].map(Export.init)) }
        rejected("no account") { _ = try Export.merge([first].map(Export.init)) }
        let partial = try page("direct", 1, 10, "")
        check(try !Export.merge([raw, partial, calls].map(Export.init)).coverage, "partial coverage")
        let foreign = try page("transactions", 1, 1, tx.replacingOccurrences(of: address, with: other))
        rejected("unrelated data") { _ = try Export.merge([raw,foreign].map(Export.init)) }
        let otherNetwork = try page("transactions", 1, 1, tx.replacingOccurrences(of: "\"sender\"", with: "\"chainID\":\"109\",\"sender\""))
        rejected("testnet raw") { _ = try Export.merge([raw,otherNetwork].map(Export.init)) }
        let destination = root.appendingPathComponent("sorted", isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
        let folder = try Destination(destination)
        let match = result.matches.first { $0.wallet.verified }!
        let move = FileMove(source: match, destination: folder)
        try fm.setAttributes([.posixPermissions:0o600], ofItemAtPath:good.path)
        try fm.setAttributes([.posixPermissions:0o777], ofItemAtPath:destination.path)
        rejected("shared destination") { _ = try move.perform() }
        try fm.setAttributes([.posixPermissions:0o700], ofItemAtPath:destination.path)
        try fm.setAttributes([.posixPermissions:0o644], ofItemAtPath:good.path)
        rejected("readable key") { _ = try move.perform() }
        try fm.setAttributes([.posixPermissions:0o600], ofItemAtPath:good.path)
        let sentinel = Data("occupied".utf8)
        try sentinel.write(to: move.target)
        rejected("don't replace") { _ = try move.perform() }
        check(try Data(contentsOf: move.target) == sentinel && fm.fileExists(atPath:good.path), "collision preserves both")
        try fm.removeItem(at: move.target)
        let destLink = root.appendingPathComponent("dest-link")
        try fm.createSymbolicLink(at:destLink, withDestinationURL:destination)
        rejected("target symlink") { _ = try Destination(destLink) }
        rejected("same directory") { _ = try FileMove(source:match, destination:Destination(nested)).perform() }
        let stale = nested.appendingPathComponent("stale.pem")
        try make(seed).write(to:stale)
        let previous = Match(url:stale,wallet:match.wallet)
        try make(seed).write(to:stale, options:.atomic)
        rejected("stale file") { _ = try FileMove(source:previous, destination:folder).perform() }
        m.destinations = [folder]
        m.result = result
        check(!m.prepare(UUID(),folder) && m.prepare(match.id,folder), "private drag identity")
        check(!fm.fileExists(atPath:move.target.path) && fm.fileExists(atPath:good.path), "no move before confirmation")
        m.confirm(m.pending!)
        check(!fm.fileExists(atPath:good.path) && fm.fileExists(atPath:move.target.path), "confirmed move")
        let updated = m.result!.matches.first { $0.wallet.verified }!
        check(updated.url == move.target && updated.identity == match.identity && m.moved == updated.id, "move preserves inode and updates path")
        check(try PEM.load(move.target)?.verified == true, "same key verifies")
        let perm = try fm.attributesOfItem(atPath:move.target.path)[.posixPermissions] as? NSNumber
        check(perm?.intValue == 0o600, "same permissions")
        m.clear()
        check(m.destinations.isEmpty && m.pending == nil && m.opened == nil, "clear organizer")
        print("\(n) checks passed")
    }
}
