import SwiftUI

struct ValidatorPanel: View {
    let data: Snapshot
    let loading: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let rows = data.validators, !rows.isEmpty {
                ForEach(rows, id: \.blsPublicKey) { row in
                    ValidatorDetails(row: row)
                }
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    Label(data.validators != nil ? "No validator found" : loading ? "Checking validator ownership…" : "Validator status unknown",
                          systemImage: "server.rack").font(.system(size: 19, weight: .semibold))
                    Text(data.validators != nil ? "This address is not listed as a validator owner on Mainnet." :
                         loading ? "Waiting for the KleverChain registry." : "Refresh the wallet to check the Mainnet registry.").caption()
                    Text(data.account.address).font(.system(size: 13, design: .monospaced))
                }.frame(maxWidth: .infinity, alignment: .leading).card()
            }
            Label("Ownership matches the registered owner address. Delegation and reward payments alone do not count.",
                  systemImage: "info.circle").caption()
        }
    }
}

private struct ValidatorDetails: View {
    let row: Validator
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: "server.rack").font(.system(size: 23)).foregroundStyle(Color.clay)
                    .frame(width: 48, height: 48).background(Color.paper, in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Validator name").caption()
                    Text(verbatim: row.title).font(.system(size: 23, weight: .semibold))
                }
                Spacer()
                Text(row.status).fontWeight(.semibold).padding(.horizontal, 14).padding(.vertical, 7)
                    .foregroundStyle(Color.plum).background(Color.honey.opacity(0.38), in: Capsule())
            }
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                Text("Owner address").caption()
                Text(row.ownerAddress).font(.system(size: 14, design: .monospaced))
            }
            HStack {
                Text("BLS Key").font(.system(size: 17, weight: .semibold))
                Spacer()
                Action(title: copied ? "Copied" : "Copy BLS Key", icon: copied ? "checkmark" : "doc.on.doc") {
                    let board = NSPasteboard.general
                    board.prepareForNewContents(with: .currentHostOnly)
                    copied = board.setString(row.blsPublicKey, forType: .string)
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                }
            }
            let key = Array(row.blsPublicKey.utf8)
            let lines = stride(from: 0, to: key.count, by: 64).map {
                String(decoding: key[$0..<min($0 + 64, key.count)], as: UTF8.self)
            }
            Text(verbatim: lines.joined(separator: "\n"))
                .font(.system(size: 15, design: .monospaced)).lineSpacing(7)
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 12))
            Label("Public BLS key from the KleverChain validator registry.", systemImage: "checkmark.shield").caption()
        }.card()
    }
}
