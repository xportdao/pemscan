import Foundation

// The network boundary accepts a checksummed public address and fixed query types.
// It has no access to a file URL, a PEM buffer, or a user-supplied endpoint.
struct PublicAddress: Sendable {
    let value: String
    init(_ value: String) throws {
        guard Address.valid(value) else { throw ScanError.badAddress }
        self.value = value
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let tls = challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
        completionHandler(tls ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum MainnetError: Error {
    case response, unavailable, limited, missing
    var hint: String {
        switch self {
        case .missing: "This address has no indexed Mainnet account yet."
        case .limited: "KleverChain is limiting requests. Wait a minute and try again."
        case .response: "KleverChain returned unexpected data. Please try again."
        case .unavailable: "Could not reach KleverChain. Check your connection and try again."
        }
    }
}

struct Mainnet: Sendable {
    enum Section: String, CaseIterable, Sendable {
        case account = "balance", recent = "transactions", contracts = "contracts"
        case validator = "validator"
        case owned = "token ownership", direct = "direct issuance", calls = "contract issuance"

        func request(_ address: PublicAddress, page: Int = 1) -> URLRequest {
            let a = address.value
            let route: String
            switch self {
            case .account: route = "address/\(a)"
            case .recent: route = "transaction/list?address=\(a)&withInternal=true&orderBy=desc&minify=false&limit=20&page=1"
            case .contracts: route = "sc/list?deployer=\(a)&limit=50&page=\(page)"
            case .validator: route = "validator/list?ownerAddress=\(a)&limit=50&page=\(page)"
            case .owned: route = "assets/list?owner=\(a)&limit=50&page=\(page)"
            case .direct, .calls:
                let type = self == .direct ? 1 : 63
                route = "transaction/list?fromAddress=\(a)&type=\(type)&status=success&minify=false&limit=50&page=\(page)"
            }
            var request = URLRequest(url: URL(string: "https://api.mainnet.klever.org/v1.0/" + route)!)
            request.httpMethod = "GET"
            request.httpShouldHandleCookies = false
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            return request
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 25
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    typealias Fetch = @Sendable (URLRequest) async throws -> Data
    let fetch: Fetch
    init(fetch: @escaping Fetch = { request in
        let (stream, response) = try await Mainnet.session.bytes(for: request)
        defer { stream.task.cancel() }
        guard let http = response as? HTTPURLResponse, http.url == request.url else { throw MainnetError.response }
        switch http.statusCode {
        case 200: break
        case 429: throw MainnetError.limited
        case 404: throw MainnetError.missing
        default: throw MainnetError.unavailable
        }
        let limit = 16 * 1024 * 1024
        guard response.expectedContentLength <= limit else { throw MainnetError.response }
        var data = Data()
        for try await byte in stream {
            guard data.count < limit else { throw MainnetError.response }
            data.append(byte)
        }
        return data
    }) { self.fetch = fetch }

    private struct Response: Decodable {
        struct Body: Decodable {
            let account: Account?
            let transactions: [Transaction]?
            let sc: [Deployment]?
            let validators: [Validator]?
            let assets: [Owned]?
        }
        struct Paging: Decodable {
            let totalRecords: Int
            let index: Int
            enum CodingKeys: String, CodingKey { case totalRecords, index = "self" }
        }
        let code: String
        let data: Body?
        let pagination: Paging?
    }

    private func read(_ section: Section, _ address: PublicAddress, page: Int = 1) async throws -> Response {
        try Task.checkCancellation()
        let bytes = try await fetch(section.request(address, page: page))
        try Task.checkCancellation()
        guard let response = try? JSONDecoder().decode(Response.self, from: bytes),
              response.code == "successful", response.data != nil else { throw MainnetError.response }
        return response
    }

    func balance(_ address: PublicAddress) async throws -> Snapshot {
        let response = try await read(.account, address)
        guard let account = response.data?.account, account.address == address.value else { throw MainnetError.response }
        let data = Snapshot(rawExport: nil, network: "mainnet", asOf: Date(), account: account,
                            contracts: nil, owned: nil, direct: nil, smartCalls: nil,
                            completeIssuance: nil, totalTransactions: nil, transactions: nil)
        return try data.validated()
    }

    struct Result: Sendable {
        let section: Section
        var contracts: [Deployment] = []
        var owned: [Owned] = []
        var validators: [Validator] = []
        var transactions: [Transaction] = []
        var total = 0
        var incomplete = false

        func applying(to snapshot: Snapshot) throws -> Snapshot {
            var s = snapshot
            switch section {
            case .contracts: s.contracts = contracts
            case .validator: s.validators = validators
            case .owned: s.owned = owned
            case .recent: s.transactions = transactions; s.totalTransactions = total
            case .direct: s.direct = transactions
            case .calls: s.smartCalls = transactions
            case .account: throw MainnetError.response
            }
            if incomplete { s.completeIssuance = false }
            else if s.direct != nil && s.smartCalls != nil && s.completeIssuance == nil { s.completeIssuance = true }
            return try s.validated()
        }
    }

    func list(_ section: Section, _ address: PublicAddress) async throws -> Result {
        var result = Result(section: section)
        var seen = Set<String>()
        for page in 1...20 {
            let response = try await read(section, address, page: page)
            guard let data = response.data, let paging = response.pagination,
                  paging.index == page, paging.totalRecords >= 0,
                  page == 1 || result.total == paging.totalRecords else { throw MainnetError.response }
            result.total = paging.totalRecords
            let before = seen.count
            switch section {
            case .contracts:
                guard let rows = data.sc else { throw MainnetError.response }
                for row in rows {
                    guard row.deployer == address.value, seen.insert(row.contractAddress).inserted else { throw MainnetError.response }
                }
                result.contracts += rows
            case .validator:
                guard let rows = data.validators else { throw MainnetError.response }
                for row in rows {
                    guard row.ownerAddress == address.value, seen.insert(row.blsPublicKey).inserted
                    else { throw MainnetError.response }
                }
                result.validators += rows
            case .owned:
                guard let rows = data.assets else { throw MainnetError.response }
                for row in rows {
                    guard row.ownerAddress == address.value, seen.insert(row.assetId).inserted else { throw MainnetError.response }
                }
                result.owned += rows
            case .recent, .direct, .calls:
                guard let rows = data.transactions else { throw MainnetError.response }
                for tx in rows {
                    guard seen.insert(tx.hash).inserted, tx.chainID?.value == "108" else { throw MainnetError.response }
                    if section == .recent {
                        result.transactions.append(tx)
                    } else {
                        let type = section == .direct ? 1 : 63
                        guard tx.sender == address.value, tx.status == "success", tx.receipts != nil,
                              tx.contract?.contains(where: { $0.type == type }) == true else { throw MainnetError.response }
                        // Only issuance evidence is needed from older outgoing calls.
                        if !tx.created.isEmpty { result.transactions.append(tx) }
                    }
                }
            case .account: throw MainnetError.response
            }
            guard seen.count <= result.total, seen.count > before || result.total == 0 else { throw MainnetError.response }
            if section == .recent || seen.count == result.total { return result }
        }
        // Avoid claiming full coverage when an active account exceeds the scan budget.
        guard section == .direct || section == .calls else { throw MainnetError.response }
        result.incomplete = true
        return result
    }
}
