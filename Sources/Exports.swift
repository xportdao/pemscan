import Foundation

// Also accept saved Klever proxy responses. No transport code, API credentials or URLs.
struct Export {
    let role: String
    let bytes: Data
    let date: Date

    init(_ url: URL) throws {
        guard url.pathExtension.lowercased() == "json",
              let file = try LocalFile.read(url, limit: 32*1024*1024),
              let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { throw ScanError.file }
        role = String(url.deletingPathExtension().lastPathComponent.prefix(while: { $0 != "-" })).lowercased()
        bytes = file
        date = modified
    }

    static func merge(_ files: [Export]) throws -> Snapshot {
        if files.count == 1, let first = files.first, let combined = try? Snapshot.parse(first.bytes) { return combined }
        typealias Object = [String:Any]
        var groups = [String:[Object]]()
        var counts = [String:Int]()
        var pages = [String:Set<Int>]()
        var combined: Object = ["network":"mainnet", "rawExport": true]
        let fields = ["contracts":"sc", "owned":"assets", "transactions":"transactions", "direct":"transactions", "smartcalls":"transactions"]
        for file in files {
            guard let root = try? JSONSerialization.jsonObject(with: file.bytes) as? Object,
                  root["code"] as? String == "successful", let data = root["data"] as? Object
            else { throw ScanError.snapshot }
            if let account = data["account"] as? Object, combined["account"] == nil {
                combined["account"] = account
                combined["asOf"] = ISO8601DateFormatter().string(from: file.date)
                continue
            }
            let role = file.role
            guard let key = fields[role], let entries = data[key] as? [Object],
                  let pagination = root["pagination"] as? Object,
                  let total = pagination["totalRecords"] as? Int, total >= entries.count,
                  let page = pagination["self"] as? Int, page > 0,
                  counts[role, default: total] == total, pages[role, default: []].insert(page).inserted
            else { throw ScanError.snapshot }
            groups[role, default: []].append(contentsOf: entries)
            counts[role] = total
        }
        guard let account = combined["account"] as? Object, let address = account["address"] as? String else {
            throw ScanError.snapshot
        }
        for (role, entries) in groups {
            let idKey = role == "contracts" ? "contractAddress" : role == "owned" ? "assetId" : "hash"
            let ids = Set(entries.compactMap { $0[idKey] as? String })
            guard ids.count == entries.count, let count = counts[role], entries.count <= count else { throw ScanError.snapshot }
            if idKey == "hash" {
                for tx in entries {
                    if let chain = tx["chainID"], String(describing: chain) != "108" { throw ScanError.snapshot }
                }
            }
            if role == "transactions" {
                combined["totalTransactions"] = count
                for tx in entries {
                    let receipts = tx["receipts"] as? [Object] ?? []
                    let called = (tx["contract"] as? [Object] ?? []).contains { item in
                        let parameter = item["parameter"] as? Object
                        return parameter?["address"] as? String == address || parameter?["toAddress"] as? String == address
                    }
                    guard called || tx["sender"] as? String == address || receipts.contains(where: {
                        $0["to"] as? String == address || $0["from"] as? String == address
                    }) else { throw ScanError.snapshot }
                }
            } else if count != entries.count && (role == "contracts" || role == "owned") {
                throw ScanError.snapshot
            }
            if role == "direct" || role == "smartcalls" {
                let type = role == "direct" ? 1 : 63
                guard entries.allSatisfy({ entry in
                    let contracts = entry["contract"] as? [Object] ?? []
                    return contracts.contains(where: { $0["type"] as? Int == type })
                }) else { throw ScanError.snapshot }
            }
            combined[role == "smartcalls" ? "smartCalls" : role] = entries
        }
        combined["completeIssuance"] = ["direct","smartcalls"].allSatisfy {
            counts[$0] != nil && counts[$0] == groups[$0]?.count
        }
        return try Snapshot.parse(JSONSerialization.data(withJSONObject: combined))
    }
}
