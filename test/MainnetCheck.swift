import Foundation

// Opt-in smoke test. Only a public address can be passed, never a file.
@main struct MainnetCheck {
    static func main() async throws {
        guard CommandLine.arguments.count == 2 else { throw ScanError.badAddress }
        let address = try PublicAddress(CommandLine.arguments[1])
        let client = Mainnet()
        var data = try await client.balance(address)
        print("Holdings", data.account.holdings.count, "available KLV", Asset.format(data.account.balance, 6))
        var failures = 0
        await withTaskGroup(of: (Mainnet.Section, Mainnet.Result?).self) { group in
            for section in Mainnet.Section.allCases where section != .account {
                group.addTask { (section, try? await client.list(section, address)) }
            }
            for await (section, result) in group {
                guard let result, let updated = try? result.applying(to: data) else {
                    print("Unavailable", section.rawValue)
                    failures += 1
                    continue
                }
                data = updated
                print(section.rawValue, result.total, "partial", result.incomplete)
            }
        }
        print("Recent", data.transactions?.count ?? 0, "Issuer", data.issuance, "Deployer", data.deployer)
        if failures != 0 { exit(1) }
    }
}
