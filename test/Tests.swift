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
        let listing = try Search.run(in: root, verifyFiles: false)
        check(listing.checked == 4 && listing.files.count == 4, "folder scan without address")
        check(listing.files.allSatisfy { $0.match == nil && $0.problem == nil }, "metadata-only scan leaves PEM contents unchecked")
        check(listing.filtered(by: "sub/a.pem").count == 1 && listing.filtered(by: "missing").isEmpty, "path filter")
        let inventory = Model(client: Mainnet { _ in fatalError("Local scan/check must never use Mainnet") })
        inventory.setMainnet(true)
        inventory.verifyDuringScan = false
        inventory.scan(root)
        await inventory.waitForScan()
        check(inventory.result?.files.count == 4 && !inventory.searching, "folder picker flow")
        let goodItem = inventory.result!.files.first { $0.url == good }!
        inventory.checkFile(goodItem)
        check(inventory.result?.matches.count == 1 && inventory.address == nil && !inventory.loading, "one local check")
        check(inventory.result?.filtered(by: address).count == 1, "filter checked public address")
        let badItem = inventory.result!.files.first { $0.displayName == "tampered.pem" }!
        inventory.checkFile(badItem)
        check(inventory.result?.files.first(where: { $0.id == badItem.id })?.problem == .mismatch, "bad file stays listed")
        let lockedItem = inventory.result!.files.first { $0.displayName == "locked.pem" }!
        inventory.checkFile(lockedItem)
        check(inventory.result?.matches.contains { !$0.wallet.verified } == true, "encrypted file remains unverified")
        inventory.setMainnet(false)
        inventory.fileFilter = "sub"
        inventory.page = .find
        inventory.beginReview(goodItem)
        inventory.stepReview(-1)
        inventory.stepReview(1)
        check(inventory.review?.detail.address == address && inventory.page == .find && inventory.address == nil && inventory.review?.detail.loading == false, "isolated offline review")
        check(inventory.review?.order == [goodItem.id], "navigation respects filter and bounds")
        inventory.closeReview()
        check(inventory.review == nil && inventory.returnToFile == nil && inventory.lastReviewed == goodItem.id, "close in place")
        check(inventory.result?.files.count == 4 && inventory.fileFilter == "sub", "review preserves list and filter")
        inventory.fileFilter = ""
        let rows = inventory.result!.files
        inventory.beginReview(rows[0])
        for row in rows {
            check(inventory.review?.item.id == row.id, "follow visible order")
            if row.id == badItem.id {
                check(inventory.review?.item.problem == .mismatch && inventory.review?.detail.address == nil, "no stale address on invalid file")
            }
            inventory.stepReview(1)
        }
        inventory.stepReview(-1)
        inventory.closeReview()
        check(inventory.returnToFile == rows[rows.count - 2].id, "return to reviewed row")
        let old = inventory.result!.files.first { $0.displayName == "different.pem" }!
        try make(seed).write(to: old.url, options: .atomic)
        inventory.checkFile(old)
        check(inventory.result?.files.first(where: { $0.id == old.id })?.problem == .changed, "replacement rejected")
        inventory.checkFile(old)
        check(inventory.result?.files.first(where: { $0.id == old.id })?.match == nil, "changed match requires rescan")
        inventory.findMode = .address
        check(inventory.result == nil, "mode change clears old files")
        inventory.query = address
        inventory.scan(root, matching: address)
        await inventory.waitForScan()
        let replaced = inventory.result!.files.first { $0.url == old.url }!
        try make(seed, header: other, encrypted: true).write(to: replaced.url)
        inventory.checkFile(replaced)
        inventory.checkFile(replaced)
        check(inventory.result?.files.first(where: { $0.id == replaced.id })?.match == nil, "retry cannot bypass address filter")
        inventory.query = other
        check(inventory.result == nil, "new address clears old search")
        inventory.clear()
        check(inventory.result == nil && inventory.fileFilter.isEmpty, "clear folder results")
        let multi = root.appendingPathComponent("extra", isDirectory: true)
        try fm.createDirectory(at: multi, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        let repeated = multi.appendingPathComponent("a.PEM")
        try make(seed).write(to: repeated)
        try Data("certificate".utf8).write(to: multi.appendingPathComponent(".hidden.PeM"))
        let multiList = try Search.run(in: root)
        check(multiList.files.filter { $0.displayName == "a.PEM" }.count == 2, "same name in separate folders")
        check(multiList.files.contains { $0.displayName == ".hidden.PeM" }, "hidden mixed-case PEM")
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
        let acquired = try snap(",\"direct\":[],\"smartCalls\":[],\"completeIssuance\":true")
        check(acquired.issues.isEmpty && acquired.issuance == "Yes", "new owner need not have created the token")
        let secondTx = tx.replacingOccurrences(of: "TEST-1234", with: "XYZ-1234")
            .replacingOccurrences(of: String(repeating: "a", count: 64), with: String(repeating: "b", count: 64))
        var transfer = try snap(",\"direct\":[],\"smartCalls\":[\(tx),\(secondTx)],\"completeIssuance\":true")
        check(transfer.issues == ["TEST-1234", "XYZ-1234"] && transfer.currentAssetIDs == ["XYZ-1234"] &&
              RoleCounts(transfer).label(.issuer) == "1", "two creations with only one remaining owner right")
        let currentRoles = RoleCounts(transfer)
        transfer.owned = nil
        check(transfer.issuance == "Unknown" && !RoleCounts(transfer).has(.issuer) && RoleCounts(transfer).label(.issuer) == "—",
              "complete history cannot replace missing ownership")
        let retained = RoleCounts(transfer).keepingEarlier(currentRoles)
        check(!retained.known(.issuer) && retained.retained[.issuer] == currentRoles.date, "mark prior ownership if unavailable")
        check(!retained.has(.issuer) && retained.label(.issuer) == "—", "prior ownership cannot confirm current issuer")
        transfer.owned = []
        let refreshed = RoleCounts(transfer).keepingEarlier(retained)
        check(transfer.issuance == "No" && refreshed.label(.issuer) == "0" && !refreshed.has(.issuer) && refreshed.known(.issuer),
              "fresh empty owner list removes a previous issuer despite creation history")
        transfer.owned = [Owned(assetId: "XYZ-1234", ownerAddress: other)]
        rejected("foreign asset owner") { _ = try transfer.validated() }
        transfer.owned = (data.owned ?? []) + (data.owned ?? [])
        rejected("duplicate ownership") { _ = try transfer.validated() }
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
            if uri.contains("/assets/list?owner=\(address)&") {
                return Data("""
                {"code":"successful","pagination":{"self":1,"totalRecords":1},"data":{"assets":[{"assetId":"XYZ-1234","ownerAddress":"\(address)"}]}}
                """.utf8)
            }
            let isCall = uri.contains("type=63")
            let key = uri.contains("/validator/") ? "validators" : uri.contains("/sc/") ? "sc" : uri.contains("/assets/") ? "assets" : "transactions"
            return Data("""
            {"code":"successful","pagination":{"self":1,"totalRecords":\(isCall ? 1 : 0)},"data":{"\(key)":[\(isCall ? liveTx : "")]}}
            """.utf8)
        }
        let browser = Model(client: client)
        browser.setMainnet(true)
        browser.page = .find
        browser.result = multiList
        browser.fileFilter = "a.PEM"
        let duplicates = multiList.filtered(by: browser.fileFilter)
        browser.beginReview(duplicates[0])
        let firstDetail = browser.review!.detail
        browser.stepReview(1)
        check(browser.review?.detail === firstDetail && browser.review?.item.id == duplicates[1].id, "same address reuses request")
        await firstDetail.waitForLookup()
        check(firstDetail.snapshot?.account.balance == 10 && firstDetail.snapshot?.issues == ["TEST-1234"] && browser.snapshot == nil, "review loads independent wallet data")
        browser.closeReview()
        browser.importFiles([good])
        browser.page = .find
        browser.result = multiList
        browser.beginReview(multiList.files.first(where: { $0.url == good })!)
        await browser.review?.detail.waitForLookup()
        check(browser.review?.detail.snapshot?.account.balance == 10 && browser.opened?.url == good, "reuse active overview lookup")
        browser.closeReview()
        browser.beginReview(multiList.files.first(where: { $0.url == good })!)
        check(browser.review?.detail.loading == false && browser.review?.detail.fromMainnet == true, "reuse loaded overview")
        browser.clear()

        // Simulate out-of-order responses without using the network.
        let (started, signal) = AsyncStream<Void>.makeStream()
        let (release, resume) = AsyncStream<Void>.makeStream()
        let (finished, done) = AsyncStream<Void>.makeStream()
        let delayed = Model(client: Mainnet { request in
            if request.url!.absoluteString.contains(other) {
                signal.yield(())
                // The stub deliberately ignores cancellation.
                await Task.detached { for await _ in release { break } }.value
                done.yield(())
                return Data("""
                {"code":"successful","data":{"account":{"address":"\(other)","balance":99,"assets":{}}}}
                """.utf8)
            }
            return try await client.fetch(request)
        })
        delayed.setMainnet(true)
        delayed.page = .find
        delayed.result = SearchResult(files: [multiList.files.first { $0.url == replaced.url }!, multiList.files.first(where: { $0.url == good })!])
        delayed.beginReview(delayed.result!.files[0])
        check(delayed.review?.detail.address == other && delayed.review?.detail.loading == true, "first address loading")
        let oldDetail = delayed.review!.detail
        for await _ in started { break }
        delayed.stepReview(1)
        await delayed.review?.detail.waitForLookup()
        resume.yield(())
        for await _ in finished { break }
        await Task.yield()
        check(oldDetail.snapshot == nil && !oldDetail.loading && delayed.review?.detail.snapshot?.account.address == address &&
              delayed.review?.detail.snapshot?.account.balance == 10, "late response cannot replace current preview")
        delayed.clear()
        let live = Model(client: client)
        live.setMainnet(true)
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
        byAddress.setMainnet(true)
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
        partialModel.setMainnet(true)
        partialModel.importFiles([good])
        await partialModel.waitForLookup()
        check(partialModel.snapshot?.deployer == "Unknown" && partialModel.snapshot?.account.balance == 10 &&
              partialModel.networkNotice?.contains("contracts") == true, "partial data survives section outage")
        let failing = Model(client: Mainnet { _ in throw MainnetError.limited })
        failing.setMainnet(true)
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
        inventory.scan(root)
        await inventory.waitForScan()
        let listed = inventory.result!.files.first { $0.url == move.target }!
        let back = try Destination(nested)
        inventory.destinations = [back]
        check(!inventory.prepare(listed.id, back), "unchecked file cannot move")
        inventory.checkFile(listed)
        let localMatch = inventory.result!.matches.first!
        check(inventory.prepare(localMatch.id, back), "checked file can be sorted")
        inventory.confirm(inventory.pending!)
        check(inventory.result?.matches.first?.url == good && fm.fileExists(atPath:good.path), "inventory move updates path")
        let perm = try fm.attributesOfItem(atPath:good.path)[.posixPermissions] as? NSNumber
        check(perm?.intValue == 0o600, "same permissions")
        inventory.destinations = [folder]
        inventory.fileFilter = "sub/"
        inventory.beginReview(inventory.result!.files.first { $0.url == good }!)
        let request = FileMove(source: inventory.review!.item.match!, destination: folder)
        let step = inventory.review!.position > 0 ? -1 : 1
        inventory.stepReview(step)
        check(inventory.confirm(request, inReview: true) != nil && fm.fileExists(atPath: good.path), "reject stale preview move")
        inventory.stepReview(-step)
        let current = FileMove(source: inventory.review!.item.match!, destination: folder)
        check(inventory.confirm(current, inReview: true) == nil && inventory.review?.item.url == move.target, "move from preview")
        inventory.stepReview(step)
        inventory.stepReview(-step)
        check(inventory.review?.item.match?.url == move.target, "navigate back to moved file")
        inventory.closeReview()
        check(inventory.returnToFile == inventory.result?.files.first(where: { $0.url == stale })?.id, "return to visible neighbor after filtered move")
        inventory.clear()
        check(inventory.review == nil && inventory.lastReviewed == nil, "clear review")
        m.clear()
        check(m.destinations.isEmpty && m.pending == nil && m.opened == nil, "clear organizer")
        // Edit only synthetic fixtures. The recycle stub never touches the system Trash.
        let editor = Model(client: Mainnet { _ in fatalError("File edits must stay offline") })
        editor.setMainnet(false)
        editor.page = .find
        editor.result = try Search.run(in: destination)
        editor.beginReview(editor.result!.files.first { $0.url == move.target }!)
        let original = editor.review!.item.match!
        editor.opened = original
        editor.wallet = original.wallet
        let originalDetail = editor.review!.detail
        for invalid in ["", ".", "..", ".hidden", "a", " bad", "end ", "../escaped", "folder/key",
                        "a:b", "a\u{202e}b", "a\nb", "test.pem.pem", String(repeating: "a", count: 252)] {
            rejected("unsafe or unchanged filename") { _ = try original.renameTarget(invalid) }
        }
        let taken = destination.appendingPathComponent("taken.PEM")
        try sentinel.write(to: taken)
        rejected("rename collision") { try editor.renameReviewed(original, to: "taken") }
        check(try Data(contentsOf: taken) == sentinel && fm.fileExists(atPath: original.url.path), "rename preserves both files")
        try editor.renameReviewed(original, to: "Wallet 2.pem")
        let renamed = editor.review!.item.match!
        check(renamed.url.lastPathComponent == "Wallet 2.PEM" && renamed.identity == original.identity &&
              !fm.fileExists(atPath: original.url.path), "same inode and extension after rename")
        check(editor.result?.files.first?.url == renamed.url && editor.opened?.url == renamed.url &&
              editor.review?.detail === originalDetail && editor.review?.order.first == editor.review?.item.id, "rename updates preview, dashboard and list")
        check(try PEM.load(renamed.url)?.address == address, "renamed file verifies")
        rejected("stale rename") { try editor.renameReviewed(original, to: "wrong") }
        var recycleCount = 0
        let bin = root.appendingPathComponent("mock-bin", isDirectory: true)
        try fm.createDirectory(at: bin, withIntermediateDirectories: false)
        let recycled = bin.appendingPathComponent(renamed.url.lastPathComponent)
        func recycle(_ url: URL) throws {
            recycleCount += 1
            guard url == renamed.url else { throw MoveError.changed }
            try fm.moveItem(at: url, to: recycled)
        }
        for word in ["", "trash", "TRASH "] {
            rejected("explicit trash confirmation required") { try editor.trashReviewed(renamed, confirmation: word, recycle: recycle) }
        }
        rejected("old confirmation") { try editor.trashReviewed(original, confirmation: "TRASH", recycle: recycle) }
        check(recycleCount == 0, "no trash operation before confirmation")
        rejected("Trash unavailable") {
            try editor.trashReviewed(renamed, confirmation: "TRASH") { _ in throw MoveError.inaccessible }
        }
        check(editor.review?.item.match?.id == renamed.id && fm.fileExists(atPath: renamed.url.path), "no permanent deletion fallback")
        try editor.trashReviewed(renamed, confirmation: "TRASH", recycle: recycle)
        check(recycleCount == 1 && Identity(recycled) == original.identity && editor.result?.files.isEmpty == true &&
              editor.review == nil && editor.opened == nil && editor.address == nil, "trash clears selected file and its dashboard")
        check(try Data(contentsOf: taken) == sentinel, "unrelated file intact")

        let altered = destination.appendingPathComponent("altered.pem")
        try make(seed).write(to: altered)
        try fm.setAttributes([.posixPermissions:0o600], ofItemAtPath: altered.path)
        editor.result = try Search.run(in: destination)
        editor.beginReview(editor.result!.files.first { $0.url == altered }!)
        let selected = editor.review!.item.match!
        try make(seed + pub).write(to: altered)
        rejected("same address edited in place") { try editor.renameReviewed(selected, to: "unsafe") }
        rejected("edited file never trashed") { try editor.trashReviewed(selected, confirmation: "TRASH", recycle: recycle) }
        try make(seed).write(to: altered, options: .atomic)
        rejected("replacement never trashed") { try editor.trashReviewed(selected, confirmation: "TRASH", recycle: recycle) }
        check(recycleCount == 1 && fm.fileExists(atPath: altered.path), "stale file never reaches recycler")
        editor.closeReview()
        let encrypted = destination.appendingPathComponent("locked.pem")
        try make(seed, encrypted: true).write(to: encrypted)
        editor.result = try Search.run(in: destination)
        let protectedItem = editor.result!.files.first { $0.url == encrypted }!
        editor.checkFile(protectedItem)
        try make(seed + pub, encrypted: true).write(to: encrypted)
        editor.beginReview(protectedItem)
        check(editor.review?.item.problem == .changed && editor.review?.item.match == nil, "rewritten encrypted file requires rescan")
        editor.closeReview()
        editor.importFiles([altered])
        try make(seed, header: other, encrypted: true).write(to: altered, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: altered.path)
        editor.result = try Search.run(in: destination)
        editor.beginReview(editor.result!.files.first { $0.url == altered }!)
        try editor.renameReviewed(editor.review!.item.match!, to: "replacement")
        check(editor.opened == nil && editor.address == nil && editor.review?.detail.address == other, "replacement cannot rebind dashboard")
        let sparse = root.appendingPathComponent("sparse", isDirectory: true)
        let subdir = sparse.appendingPathComponent("deep 🪴.pem", isDirectory: true)
        try fm.createDirectory(at: subdir, withIntermediateDirectories: true)
        for index in 0..<300 { try Data().write(to: sparse.appendingPathComponent("file-\(index).txt")) }
        let candidate = subdir.appendingPathComponent("один.PeM")
        try Data("ignored contents".utf8).write(to: candidate)
        try fm.createSymbolicLink(at: sparse.appendingPathComponent("loop"), withDestinationURL: sparse)
        var batches: [SearchResult] = []
        let small = try Search.run(in: sparse, verifyFiles: false) { batches.append($0) }
        check(small.visited == 303 && small.directories == 2 && small.files.count == 1 && small.files[0].url == candidate, "sparse Unicode directory and symlink loop")
        check(batches.contains { $0.visited >= 128 && $0.checked == 0 }, "progress before any PEM")
        check(batches.contains { $0.files.count == 1 && $0.currentFolder == subdir } && small.currentFolder == nil, "first PEM published during scan")
        check(small.matches.isEmpty && small.files.first?.problem == nil, "partial inventory never reads keys")
        rejected("file cannot be scan root") { _ = try Search.run(in: candidate) }
        inventory.scan(sparse)
        inventory.stop()
        check(!inventory.searching && inventory.result?.cancelled == true && inventory.result?.currentFolder == nil, "immediate stop")
        inventory.scan(subdir)
        await inventory.waitForScan()
        check(inventory.result?.folder == subdir && inventory.result?.visited == 1 && inventory.result?.cancelled == false, "cancelled scan cannot replace new results")
        let inspectDir = root.appendingPathComponent("formats", isDirectory: true)
        try fm.createDirectory(at: inspectDir, withIntermediateDirectories: true)
        let certificate = "-----BEGIN CERTIFICATE-----\nZGVtbw==\n-----END CERTIFICATE-----\n"
        let formats: [(String, String, ScanError)] = [
            ("cert", certificate, .certificate),
            ("bundle", String(repeating: certificate, count: 160), .bundle),
            ("rsa", "-----BEGIN RSA PRIVATE KEY-----\n", .rsa),
            ("protected", "-----BEGIN RSA PRIVATE KEY-----\nProc-Type: 4,ENCRYPTED\n", .encryptedRSA),
            ("public", "-----BEGIN PUBLIC KEY-----\n", .publicKey),
            ("empty", "", .empty),
            ("unknown", "unrecognized", .format),
            ("mixed", certificate + "-----BEGIN PRIVATE KEY-----\n", .mixed),
            ("large", String(repeating: "x", count: 8193), .oversized)
        ]
        for (name, content, expected) in formats {
            let url = inspectDir.appendingPathComponent(name + ".pem")
            try Data(content.utf8).write(to: url)
            do { _ = try PEM.load(url); check(false, "not a wallet") }
            catch { check(error as? ScanError == expected, "classify " + name) }
        }
        let disputed = inspectDir.appendingPathComponent("disputed.pem")
        try make(seed, header: other).write(to: disputed)
        let diagnostics = Model(client: Mainnet { _ in fatalError("No automatic request for diagnostics") })
        diagnostics.setMainnet(true)
        diagnostics.result = try Search.run(in: inspectDir)
        for item in diagnostics.result!.files { diagnostics.checkFile(item) }
        let checked = diagnostics.result!
        check(checked.filtered(by: "", group: .other).count == 5 && checked.filtered(by: "", group: .attention).count == 5, "status categories")
        let row = checked.files.first { $0.url == disputed }!
        check(row.match == nil && row.problem == .addressMismatch && row.conflict?.header == other && row.conflict?.derived == address, "separate valid header and derived address")
        check(checked.filtered(by: other).count == 1 && checked.matches.isEmpty, "header searchable separately from wallet matches")
        check(checked.filtered(by: address).count == 1, "local text filter includes the derived address")
        diagnostics.fileGroup = .attention
        diagnostics.beginReview(row)
        check(diagnostics.review?.order.count == 5 && diagnostics.review?.detail.address == nil && diagnostics.review?.detail.loading == false, "diagnostics preview filtered and local")
        diagnostics.closeReview()
        diagnostics.importFiles([disputed])
        check(diagnostics.review?.item.conflict?.header == other && diagnostics.address == nil, "direct open shows unverified header")
        diagnostics.clear()
        let reverse = try Search.run(in: inspectDir, address: other)
        check(reverse.files.count == 1 && reverse.files.first?.conflict?.header == other && reverse.matches.isEmpty, "reverse search retains header conflict without granting verified status")
        check(try Search.run(in: inspectDir, address: address).files.isEmpty, "reverse search never substitutes the derived address")
        let headerFile = inspectDir.appendingPathComponent("header.pem")
        let differentSeed = Data(repeating: 5, count: 32)
        try make(differentSeed, header: address).write(to: headerFile)
        let explicit = Model(client: Mainnet { request in
            guard request.url?.absoluteString.contains(address) == true else {
                fatalError("Only the explicitly chosen header address may be queried")
            }
            return try await client.fetch(request)
        })
        explicit.setMainnet(true)
        explicit.importFiles([headerFile])
        let preview = explicit.review!.detail
        check(preview.address == nil && !preview.loading && explicit.review?.item.match == nil, "no automatic conflict lookup")
        preview.query = explicit.review!.item.conflict!.header
        preview.viewAddress()
        await preview.waitForLookup()
        check(preview.snapshot?.account.address == address && preview.wallet == nil && explicit.opened == nil &&
              explicit.review?.item.match == nil, "public activity does not grant file actions")
        // Most PEM files under a development folder may belong to dependencies.
        let mixed = root.appendingPathComponent("mixed-200", isDirectory: true)
        let hidden = mixed.appendingPathComponent(".hidden", isDirectory: true)
        try fm.createDirectory(at: hidden, withIntermediateDirectories: true)
        for index in 0..<200 {
            let location = index.isMultiple(of: 2) ? hidden : mixed
            let data: Data
            switch index {
            case 0..<18: data = make(index.isMultiple(of: 2) ? seed : seed + pub)
            case 18..<20: data = make(seed, encrypted: true)
            case 20..<22: data = make(seed, header: other)
            case 22: data = Data("unrecognized".utf8)
            default: data = Data(certificate.utf8)
            }
            try data.write(to: location.appendingPathComponent("sample-\(index).PeM"))
        }
        let auto = Model(client: Mainnet { _ in fatalError("Folder verification must never call Mainnet") })
        auto.setMainnet(true)
        check(auto.verifyDuringScan && auto.mainnetEnabled, "local verification defaults on even when lookup is enabled")
        auto.scan(mixed)
        await auto.waitForScan()
        let batch = auto.result!
        check(auto.fileGroup == .verified && batch.checked == 200 && batch.files.count == 200 &&
              batch.files.allSatisfy { $0.group != nil }, "all 200 files classified before any preview")
        let verified = batch.filtered(by: "", group: auto.fileGroup)
        check(verified.count == 18 && verified.allSatisfy { $0.match?.wallet.verified == true }, "verified-only default")
        check(batch.filtered(by: "", group: .attention).count == 5 && batch.filtered(by: "", group: .other).count == 177, "encrypted, mismatched and unknown files retained separately")
        check(batch.files.filter { $0.conflict?.header == other }.count == 2 && batch.files.filter { $0.match?.wallet.verified == false }.count == 2, "unverified addresses remain available")
        check(auto.address == nil && auto.review == nil && !auto.loading, "scan does not open a wallet")
        auto.setMainnet(false)
        auto.beginReview(verified.first!)
        check(auto.review?.order == verified.map(\.id), "navigation skips certificates and unverified keys")
        auto.closeReview()
        auto.fileGroup = .other
        auto.scan(mixed, matching: other)
        await auto.waitForScan()
        check(auto.fileGroup == .all && auto.result?.files.count == 2 && auto.result?.matches.isEmpty == true, "address search keeps conflicting headers visible")
        auto.verifyDuringScan = false
        auto.scan(mixed)
        await auto.waitForScan()
        check(auto.fileGroup == .all && auto.result?.files.allSatisfy { $0.group == nil } == true, "opt out preserves metadata-only scan")
        var readyBatches = 0
        _ = try Search.run(in: mixed) { progress in
            if !progress.files.isEmpty {
                readyBatches += 1
                check(progress.files.allSatisfy { $0.group != nil }, "partial result already classified")
            }
        }
        check(readyBatches > 0, "first batch arrives before completion")
        let settingsKey = "PEMScan-Tests-" + UUID().uuidString
        let options = UserDefaults(suiteName: settingsKey)!
        defer { options.removePersistentDomain(forName: settingsKey) }
        let privateScan = Model(client: Mainnet { _ in fatalError("Fresh install must be offline") }, settings: options)
        privateScan.importFiles([verified[0].url])
        check(!privateScan.mainnetEnabled && privateScan.address == address && !privateScan.loading, "offline on first open")
        privateScan.clear()
        privateScan.setMainnet(true)
        check(Model(settings: options).mainnetEnabled, "explicit lookup preference survives restart")
        privateScan.setMainnet(false)
        check(!Model(settings: options).mainnetEnabled, "offline preference survives restart")
        privateScan.verifyDuringScan = false
        check(!Model(settings: options).verifyDuringScan, "metadata-only preference survives restart")
        let changedFile = verified[0]
        auto.result = batch
        auto.opened = changedFile.match
        auto.wallet = changedFile.match?.wallet
        let i = auto.result!.files.firstIndex { $0.id == changedFile.id }!
        auto.result?.files[i].match = nil
        auto.result?.files[i].problem = .file
        try make(seed, encrypted: true).write(to: changedFile.url)
        auto.checkFile(changedFile)
        check(auto.result?.files[i].problem == .changed && auto.result?.files[i].match == nil,
              "retry cannot approve a rewritten file")
        check(auto.address == nil && auto.opened == nil, "failed recheck clears stale dashboard")
        var stats = try snap(",\"transactions\":[\(tx)],\"totalTransactions\":50012,\"direct\":[\(tx)],\"smartCalls\":[\(tx)],\"completeIssuance\":true")
        stats.validators = [validator]
        let totals = RoleCounts(stats)
        check(totals.complete && totals.label(.deployer) == "1" && totals.label(.validator) == "1", "distinct contract and validator counts")
        check(stats.transactionLabel == "50012" && totals.label(.issuer) == "1", "index total and current ownership")
        stats.totalTransactions = nil
        stats.completeIssuance = false
        stats.validators = nil
        check(stats.transactionLabel == "1+" && RoleCounts(stats).label(.issuer) == "1" && RoleCounts(stats).label(.validator) == "—", "partial counts")
        var missing = try snap("")
        missing.owned = nil
        check(RoleCounts(missing).label(.issuer) == "—" && missing.transactionLabel == "—", "missing data is not zero")
        var zero = try snap(",\"transactions\":[],\"totalTransactions\":0,\"direct\":[],\"smartCalls\":[],\"completeIssuance\":true,\"validators\":[]")
        zero.owned = []
        check(RoleCounts(zero).label(.issuer) == "0" && RoleCounts(zero).label(.validator) == "0" && zero.transactionLabel == "0", "confirmed empty sections")

        actor Requests {
            var paths = [String]()
            func seen(_ path: String) { paths.append(path) }
        }
        let requests = Requests()
        let rolesClient = Mainnet { request in
            guard let uri = request.url?.absoluteString, uri.contains(address), !uri.contains(other) else { fatalError("Unexpected address") }
            await requests.seen(uri)
            if uri.contains("/validator/") {
                return Data("""
                {"code":"successful","pagination":{"self":1,"totalRecords":1},"data":{"validators":[{"ownerAddress":"\(address)","blsPublicKey":"\(bls)","name":"Example"}]}}
                """.utf8)
            }
            if uri.contains("/sc/") {
                return Data("""
                {"code":"successful","pagination":{"self":1,"totalRecords":1},"data":{"sc":[{"deployer":"\(address)","contractAddress":"\(other)"}]}}
                """.utf8)
            }
            return try await client.fetch(request)
        }
        let labels = Model(client: rolesClient)
        labels.result = multiList
        labels.fileGroup = .verified
        labels.fileFilter = "a.PEM"
        check(labels.visibleAddresses == [address] && labels.visibleFiles(multiList).count == 2, "unique address among duplicate files")
        labels.setMainnet(false)
        labels.toggleRole(.issuer, address: address)
        labels.roleFilter = .issuer
        check(labels.visibleFiles(multiList).count == 2 && labels.roleCounts.isEmpty, "offline manual label and filter")
        labels.checkRoles([address])
        check(labels.roleProgress == nil && labels.roleTask == nil, "offline role check blocked")
        labels.toggleRole(.issuer, address: address)
        check(labels.visibleFiles(multiList).isEmpty, "manual unmark")
        labels.roleFilter = nil
        labels.setMainnet(true)
        labels.checkRoles([address, address, other])
        await labels.roleTask?.value
        let paths = await requests.paths
        check(paths.count == 4 && paths.filter { $0.contains("/address/") }.count == 1, "one lookup per confirmed visible verified address")
        check(paths.contains { $0.contains("/assets/list?owner=\(address)&") } &&
              !paths.contains { $0.contains("/transaction/") }, "batch queries ownership without fetching history")
        check(labels.roleCounts[address]?.complete == true && labels.roleCounts[other] == nil, "all three roles classified")
        for role in WalletRole.allCases {
            labels.roleFilter = role
            check(labels.visibleFiles(multiList).count == 2 && labels.hasRole(role, address: address), "filter by " + role.rawValue)
        }
        labels.toggleRole(.issuer, address: address)
        labels.toggleRole(.issuer, address: address)
        check(labels.hasRole(.issuer, address: address), "unmarking keeps detected role")
        labels.roleFilter = .issuer
        var changed = try await client.balance(publicAddress)
        changed.owned = []
        let late = RoleCounts(changed)
        var newer = try await client.balance(publicAddress)
        newer.contracts = []
        let mergedCheck = late.keepingEarlier(RoleCounts(newer).keepingEarlier(currentRoles))
        check(mergedCheck.ownedAssets == 0 && !mergedCheck.has(.issuer), "late result supersedes older retained ownership")
        labels.rememberRoles(changed)
        check(labels.visibleFiles(multiList).isEmpty, "issuer filter drops all copies after last ownership transfer")
        labels.clear()
        check(labels.roleCounts.isEmpty && labels.manualRoles.isEmpty && labels.roleFilter == nil, "session clears roles")
        let previewRoles = Model(client: rolesClient)
        previewRoles.setMainnet(true)
        previewRoles.result = multiList
        previewRoles.beginReview(duplicates[0])
        await previewRoles.review?.detail.waitForLookup()
        previewRoles.closeReview()
        check(previewRoles.roleCounts[address]?.has(.issuer) == true && previewRoles.hasRole(.validator, address: address), "preview populates address labels")
        let limitedRoles = Model(client: Mainnet { _ in throw MainnetError.limited })
        limitedRoles.setMainnet(true)
        limitedRoles.result = multiList
        limitedRoles.checkRoles([address])
        await limitedRoles.roleTask?.value
        check(limitedRoles.roleProgress == nil && limitedRoles.roleNotice != nil && limitedRoles.roleCounts.isEmpty, "throttling stops batch with notice")
        let partialRoles = try await Mainnet { request in
            if request.url!.path.contains("/sc/") { throw MainnetError.unavailable }
            return try await client.fetch(request)
        }.roles(publicAddress)
        check(!partialRoles.complete && partialRoles.contracts == nil && partialRoles.has(.issuer), "partial check preserves positive evidence")
        let mergedRoles = partialRoles.keepingEarlier(totals)
        check(mergedRoles.has(.deployer) && mergedRoles.retained[.deployer] == totals.date &&
              !mergedRoles.complete && !mergedRoles.has(.validator), "reuse only unavailable sections")
        let outage = Model(client: Mainnet { request in
            guard request.url!.path.contains("/address/") else { throw MainnetError.unavailable }
            return try await client.fetch(request)
        })
        outage.setMainnet(true)
        outage.result = multiList
        outage.roleCounts[address] = totals
        outage.checkRoles([address])
        await outage.roleTask?.value
        check(outage.hasRole(.deployer, address: address) && outage.roleCounts[address]?.complete == false &&
              outage.roleCounts[address]?.retained.count == 3, "empty response cannot erase earlier roles")
        outage.roleFilter = .issuer
        check(outage.visibleFiles(multiList).isEmpty, "outage does not count old issuer in filter")
        let stopped = Model(client: rolesClient)
        stopped.setMainnet(true)
        stopped.result = multiList
        stopped.checkRoles([address])
        let cancelled = stopped.roleTask
        stopped.setMainnet(false)
        await cancelled?.value
        check(stopped.roleProgress == nil && stopped.roleCounts.isEmpty, "going offline cancels batch")
        print("\(n) checks passed")
    }
}
