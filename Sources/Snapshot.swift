import Foundation

struct Asset: Decodable {
    let assetId: String
    let assetName: String?
    let balance: UInt64
    let precision: Int
    let frozenBalance, unfrozenBalance: UInt64?
    var held: Bool { balance > 0 || frozenBalance ?? 0 > 0 || unfrozenBalance ?? 0 > 0 }
    var amount: String { Self.format(balance, precision) }
    static func format(_ value: UInt64, _ precision: Int) -> String {
        guard (0...18).contains(precision) else { return "—" }
        var digits = String(value)
        if digits.count <= precision { digits = String(repeating: "0", count: precision + 1 - digits.count) + digits }
        var fraction = String(digits.suffix(precision))
        while fraction.last == "0" { fraction.removeLast() }
        return String(digits.dropLast(precision)) + (fraction.isEmpty ? "" : "." + fraction)
    }
}

struct Account: Decodable {
    let address: String
    let balance: UInt64
    let frozenBalance, unfrozenBalance, nonce: UInt64?
    let assets: [String:Asset]?
    var holdings: [Asset] {
        var all = assets ?? [:]
        let coin = all["KLV"]
        all["KLV"] = Asset(assetId: "KLV", assetName: "Klever", balance: balance, precision: 6,
            frozenBalance: coin?.frozenBalance ?? frozenBalance, unfrozenBalance: coin?.unfrozenBalance ?? unfrozenBalance)
        return all.values.filter(\.held).sorted {
            if $0.assetId == "KLV" || $1.assetId == "KLV" { return $1.assetId != "KLV" }
            return $0.assetId < $1.assetId
        }
    }
}

struct Validator: Decodable {
    let ownerAddress, name, blsPublicKey: String
    let list: String?
    var title: String {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.isEmpty ? "Unnamed validator" : clean
    }
    var status: String {
        switch list {
        case "elected": "Elected"
        case "eligible": "Eligible"
        case "waiting": "Waiting"
        case "jailed": "Jailed"
        case "inactive": "Inactive"
        default: "Unknown"
        }
    }
}

struct Deployment: Decodable {
    let contractAddress, deployer: String
    let timestamp: Int64?
    let deployTxHash: String?
}
struct Owned: Decodable {
    let assetId, ownerAddress: String
}
struct Receipt: Decodable {
    let typeString: String
    let assetId, to, from: String?
    let value: UInt64?
    enum CodingKeys: CodingKey { case typeString, assetId, to, from, value }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        typeString = try c.decode(String.self, forKey: .typeString)
        assetId = try c.decodeIfPresent(String.self, forKey: .assetId)
        to = try c.decodeIfPresent(String.self, forKey: .to)
        from = try c.decodeIfPresent(String.self, forKey: .from)
        if let v = try? c.decode(String.self, forKey: .value) { value = UInt64(v) }
        else { value = try? c.decode(UInt64.self, forKey: .value) }
    }
}
struct Transaction: Decodable {
    struct Contract: Decodable { let type: Int? }
    struct Chain: Decodable {
        let value: String
        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            if let id = try? field.decode(String.self) { value = id }
            else { value = String(try field.decode(Int.self)) }
        }
    }
    let chainID: Chain?
    let contract: [Contract]?
    let hash, sender, status: String
    let timestamp: Int64
    let receipts: [Receipt]?
    var transfers: [Receipt] { (receipts ?? []).filter { $0.typeString == "Transfer" } }
    var created: [String] {
        guard status == "success" else { return [] }
        return (receipts ?? []).filter { $0.typeString == "CreateKDA" }.compactMap(\.assetId)
    }
}

struct Snapshot: Decodable {
    let rawExport: Bool?
    let network: String
    let asOf: Date
    let account: Account
    var validators: [Validator]?
    var validatorTitle: String {
        guard let validators else { return "Unknown" }
        if validators.isEmpty { return "No" }
        return validators.count == 1 ? validators[0].title : "\(validators.count) validators"
    }
    var contracts: [Deployment]?
    var owned: [Owned]?
    // Complete filtered lists, or nil if that query wasn't included.
    var direct, smartCalls: [Transaction]?
    var completeIssuance: Bool?
    var totalTransactions: Int?
    var transactions: [Transaction]?
    var issues: [String] {
        let all = (direct ?? []) + (smartCalls ?? []) + (transactions ?? [])
        return Set(all.filter { $0.sender == account.address }.flatMap(\.created)).sorted()
    }
    var coverage: Bool { completeIssuance == true && direct != nil && smartCalls != nil }
    // Only a complete owner registry result establishes the current issuer role.
    // CreateKDA receipts in issues describe past activity, including factory calls.
    var currentAssetIDs: [String]? { owned?.map(\.assetId).sorted() }
    var issuance: String { owned.map { $0.isEmpty ? "No" : "Yes" } ?? "Unknown" }
    var deployer: String { contracts.map { $0.isEmpty ? "No" : "Yes" } ?? "Unknown" }

    static func parse(_ bytes: Data) throws -> Snapshot {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let s = try? decoder.decode(Self.self, from: bytes) else { throw ScanError.snapshot }
        return try s.validated()
    }
    func validated() throws -> Snapshot {
        let s = self
        guard
              s.network == "mainnet", Address.valid(s.account.address),
              s.asOf.timeIntervalSince1970 > 0, s.asOf <= Date().addingTimeInterval(300)
        else { throw ScanError.snapshot }
        let address = s.account.address
        func safeID(_ id: String) -> Bool {
            !id.isEmpty && id.utf8.count <= 48 && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,47,95].contains($0)
            }
        }
        func hash(_ id: String) -> Bool { id.utf8.count == 64 && id.allSatisfy(\.isHexDigit) }
        for (id,a) in s.account.assets ?? [:] {
            guard safeID(id), id == a.assetId, (0...18).contains(a.precision),
                  (a.assetName ?? "").utf8.count <= 80,
                  id != "KLV" || (a.precision == 6 && a.balance == s.account.balance) else { throw ScanError.snapshot }
        }
        if let klv = s.account.assets?["KLV"] {
            if let frozen = klv.frozenBalance, let other = s.account.frozenBalance, frozen != other { throw ScanError.snapshot }
            if let unfrozen = klv.unfrozenBalance, let other = s.account.unfrozenBalance, unfrozen != other { throw ScanError.snapshot }
        }
        for row in s.validators ?? [] {
            guard row.ownerAddress == address, row.blsPublicKey.utf8.count == 192,
                  row.blsPublicKey.allSatisfy({ $0.isASCII && $0.isHexDigit }),
                  row.name.utf8.count <= 256,
                  !row.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl })
            else { throw ScanError.snapshot }
        }
        for c in s.contracts ?? [] {
            guard c.deployer == address, Address.valid(c.contractAddress),
                  c.deployTxHash.map(hash) ?? true, (0...4102444800).contains(c.timestamp ?? 0) else { throw ScanError.snapshot }
        }
        var ownedIDs = Set<String>()
        for o in s.owned ?? [] {
            guard o.ownerAddress == address, safeID(o.assetId), ownedIDs.insert(o.assetId).inserted else { throw ScanError.snapshot }
        }
        let recent = s.transactions ?? []
        let outgoing = (s.direct ?? []) + (s.smartCalls ?? [])
        if s.completeIssuance == true && !s.coverage { throw ScanError.snapshot }
        guard outgoing.allSatisfy({ $0.sender == address && $0.receipts != nil }),
              (s.totalTransactions ?? recent.count) >= recent.count,
              Set(recent.map(\.hash)).count == recent.count else { throw ScanError.snapshot }
        for tx in recent + outgoing {
            guard tx.chainID?.value ?? "108" == "108", hash(tx.hash), Address.valid(tx.sender), (0...4102444800).contains(tx.timestamp)
            else { throw ScanError.snapshot }
            for r in tx.receipts ?? [] {
                if let id = r.assetId, !id.isEmpty, !safeID(id) { throw ScanError.snapshot }
                if r.typeString == "CreateKDA", r.assetId?.isEmpty != false { throw ScanError.snapshot }
            }
        }
        return s
    }
}
