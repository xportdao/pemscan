import SwiftUI

// The selected file changes inside one sheet. The search view never leaves the hierarchy.
struct ReviewSheet: View {
    @ObservedObject var m: Model
    @State private var section = Page.assets
    @State private var move: FileMove?
    @State private var moveError: String?
    @State private var edit: FileEdit?

    var body: some View {
        VStack(spacing: 0) {
            if let edit {
                FileEditPanel(m: m, edit: edit) { self.edit = nil }
            } else if let review = m.review {
                header(review)
                ReviewContents(detail: review.detail, item: review.item, section: $section, files: m.result?.files ?? [])
                    .id(review.item.id)
                footer(review)
            }
        }
        .frame(width: 834, height: 604)
        .font(.system(size: 14)).foregroundStyle(Color.ink).background(Color.paper)
        .preferredColorScheme(.light)
        .alert("Move this PEM file?", isPresented: Binding(get: { move != nil }, set: { if !$0 { move = nil } }), presenting: move) { request in
            Button("Cancel", role: .cancel) {}
            Button("Move") { moveError = m.confirm(request, inReview: true) }
        } message: { request in
            Text(verbatim: request.confirmation)
        }
    }

    private func header(_ review: Model.FileReview) -> some View {
        HStack(spacing: 13) {
            Image(systemName: "doc.text").font(.system(size: 19, weight: .medium))
                .foregroundStyle(Color.clay).frame(width: 39, height: 39)
                .background(Color.paper, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: review.item.displayName).font(.system(size: 18, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Text(verbatim: displayPath(review.item.url.deletingLastPathComponent()))
                    .caption().lineLimit(1).truncationMode(.middle)
            }.help(displayPath(review.item.url))
            Spacer()
            if let source = review.item.match {
                Button {
                    moveError = nil
                    edit = FileEdit(source: source, action: .rename)
                } label: { Label("Rename…", systemImage: "pencil") }.fixedSize()
                Button {
                    moveError = nil
                    edit = FileEdit(source: source, action: .trash)
                } label: { Label("Move to Trash…", systemImage: "trash").foregroundStyle(Color.clay) }
                    .fixedSize()
            }
            Button { m.closeReview() } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 22)).foregroundStyle(Color.muted)
            }.buttonStyle(.plain).keyboardShortcut(.cancelAction).help("Close preview (Esc)")
        }.padding(.horizontal, 22).padding(.vertical, 15).background(.white)
    }

    private func footer(_ review: Model.FileReview) -> some View {
        HStack(spacing: 12) {
            if let match = review.item.match {
                if !m.destinations.isEmpty {
                    Menu("Move to…") {
                        ForEach(m.destinations) { destination in
                            Button(displayPath(destination.url)) {
                                moveError = nil
                                move = FileMove(source: match, destination: destination)
                            }
                        }
                    }.fixedSize()
                }
                if let moveError {
                    Text(moveError).caption().lineLimit(2).help(moveError)
                } else if m.moved == match.id {
                    Label("Moved", systemImage: "checkmark.circle").foregroundStyle(Color.clay)
                } else {
                    Label(match.wallet.verified ? "Address verified" : "Encrypted · header only",
                          systemImage: match.wallet.verified ? "checkmark.shield" : "lock").caption()
                }
            }
            if review.item.problem != nil {
                Label(review.item.conflict != nil ? "Header address · Key unverified" : "Local file details",
                      systemImage: "info.circle").caption()
            }
            Spacer()
            Button { step(-1) } label: {
                Label("Previous", systemImage: "chevron.left")
            }.keyboardShortcut(.leftArrow, modifiers: []).disabled(review.position == 0)
            Text("\(review.position + 1) of \(review.order.count)").caption().monospacedDigit()
            Button { step(1) } label: {
                HStack { Text("Next"); Image(systemName: "chevron.right") }
            }.keyboardShortcut(.rightArrow, modifiers: []).disabled(review.position + 1 == review.order.count)
                .buttonStyle(.borderedProminent).tint(Color.clay)
        }.controlSize(.large).padding(.horizontal, 22).frame(height: 64).background(.white)
    }

    private func step(_ delta: Int) {
        guard move == nil else { return }
        moveError = nil
        m.stepReview(delta)
    }
}

struct FileEdit {
    enum Action { case rename, trash }
    let source: Match
    let action: Action
}

struct FileEditPanel: View {
    @ObservedObject var m: Model
    let edit: FileEdit
    let dismiss: () -> Void
    @State private var input = ""
    @State private var errorText: String?
    @FocusState private var focused: Bool

    private var trash: Bool { edit.action == .trash }
    private var target: URL? { try? edit.source.renameTarget(input) }
    private var ready: Bool { trash ? input == "TRASH" : target != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(trash ? "Move this PEM to Trash?" : "Rename PEM file",
                  systemImage: trash ? "trash" : "pencil")
                .font(.system(size: 22, weight: .semibold)).foregroundStyle(Color.clay)
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: displayPath(edit.source.url)).fontWeight(.semibold)
                    .lineLimit(4).truncationMode(.middle).help(displayPath(edit.source.url))
                Text(edit.source.wallet.address).font(.system(size: 13, design: .monospaced))
                if !edit.source.wallet.verified { Text("Encrypted · header address only").caption() }
            }.frame(maxWidth: .infinity, alignment: .leading).card()
            if trash {
                Text("Make sure you have a secure backup. If this is your only key, emptying Trash could permanently lock you out of this wallet.")
                Text("Type TRASH to confirm.").fontWeight(.semibold)
            } else {
                Text("Enter a new name. The file stays in this folder and keeps its extension. Update any scripts that use its old path.")
                Text("New filename").fontWeight(.semibold)
            }
            TextField(trash ? "TRASH" : "Filename", text: $input)
                .textFieldStyle(.roundedBorder).controlSize(.large)
                .autocorrectionDisabled().noWritingTools().focused($focused)
                .onChange(of: input) { _, value in if !value.isEmpty { errorText = nil } }
            if let errorText {
                Text(errorText).foregroundStyle(Color.clay)
            } else if !trash {
                if let target {
                    Text(verbatim: "New name · " + target.lastPathComponent).lineLimit(2).truncationMode(.middle)
                } else if input != edit.source.url.deletingPathExtension().lastPathComponent {
                    Text(MoveError.invalidName.rawValue).foregroundStyle(Color.clay)
                }
            }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button("Cancel", action: dismiss).keyboardShortcut(.cancelAction)
                if trash {
                    Button("Move to Trash", role: .destructive, action: apply)
                        .buttonStyle(.borderedProminent).tint(Color.clay).disabled(!ready)
                } else {
                    Button("Rename", action: apply).keyboardShortcut(.defaultAction).disabled(!ready)
                }
            }.controlSize(.large)
        }.padding(34).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onAppear {
                if !trash { input = edit.source.url.deletingPathExtension().lastPathComponent }
                focused = true
            }
    }

    private func apply() {
        guard ready else { return }
        do {
            if trash {
                try m.trashReviewed(edit.source, confirmation: input)
            } else {
                try m.renameReviewed(edit.source, to: input)
            }
            dismiss()
        } catch is CancellationError {
            if trash { input = "" }
        } catch {
            if trash { input = "" }
            errorText = (error as? MoveError)?.rawValue ?? MoveError.inaccessible.rawValue
        }
    }
}

private struct ReviewContents: View {
    @ObservedObject var detail: Model
    let item: ListedPEM
    @Binding var section: Page
    let files: [ListedPEM]

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if let problem = item.problem, detail.publicLookup == nil {
                diagnostics(problem)
            } else if let address = item.match?.wallet.address ?? detail.publicLookup {
                if item.conflict != nil {
                    HStack {
                        Text("Viewing the public address from the header. Key verification failed.").caption()
                        Spacer()
                        Button("File details") { detail.clear() }.buttonStyle(.link)
                    }
                }
                summary(address)
                if let data = detail.snapshot {
                    HStack(spacing: 6) {
                        Image(systemName: "clock")
                        Text(detail.fromMainnet ? "KleverChain Mainnet" : (data.rawExport == true ? "Saved data · file date" : "Saved data"))
                        Text("· " + localStamp(data.asOf))
                    }.caption()
                    if let notice = detail.networkNotice {
                        Text(notice).caption().lineLimit(2).help(notice)
                    }
                    let counts = RoleCounts(data)
                    Picker("Wallet details", selection: $section) {
                        Text("Assets · \(data.account.holdings.count)").tag(Page.assets)
                        Text((data.transactionLabel.count > 6 ? "Tx · " : "Transactions · ") + data.transactionLabel).tag(Page.history)
                        Text("Contracts · \(counts.label(.deployer))").tag(Page.contracts)
                        Text("KDA issuer · \(counts.label(.issuer))").tag(Page.issues)
                        Text("Validator · \(counts.label(.validator))").tag(Page.validator)
                    }.labelsHidden().pickerStyle(.segmented).controlSize(.large)
                        .help("Transactions use the total reported by the index. + means at least this many. A dash means the count is unknown.")
                    ScrollView {
                        Group {
                            switch section {
                            case .assets: AssetList(data: data)
                            case .history: History(data: data)
                            case .issues, .contracts: Roles(data: data, contracts: section == .contracts)
                            case .validator: ValidatorPanel(data: data, loading: detail.loading)
                            default: EmptyView()
                            }
                        }.padding(1)
                    }.id(section)
                } else if detail.loading {
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("Loading balances and activity…").caption()
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if !detail.mainnetEnabled {
                    problemView("Offline mode is on. Enable Mainnet lookup in the sidebar to load wallet activity.", icon: "network.slash")
                } else {
                    problemView(detail.networkNotice ?? "Wallet data unavailable.")
                }
            }
        }.padding(.horizontal, 20).padding(.vertical, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func diagnostics(_ problem: ScanError) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 17) {
                Label(problem.title, systemImage: problem.otherPEM ? "info.circle" : "exclamationmark.triangle")
                    .font(.system(size: 21, weight: .semibold)).foregroundStyle(problem.otherPEM ? Color.berry : Color.clay)
                Text(item.explanation).fixedSize(horizontal: false, vertical: true)
                if let conflict = item.conflict {
                    VStack(alignment: .leading, spacing: 9) {
                        HStack {
                            Text("Public address in the PEM header").fontWeight(.semibold)
                            Spacer()
                            Button { detail.copyAddress(conflict.header) } label: {
                                Label(detail.copied ? "Copied" : "Copy address", systemImage: "doc.on.doc")
                            }.buttonStyle(.link)
                        }
                        Text(conflict.header).monospaced().foregroundStyle(Color.berry)
                        Divider()
                        Text("Address derived locally from the key").fontWeight(.semibold)
                        Text(conflict.derived).monospaced().foregroundStyle(Color.berry)
                        let related = files.filter {
                            $0.url != item.url && ($0.conflict?.derived == conflict.derived ||
                                ($0.match?.wallet.verified == true && $0.match?.wallet.address == conflict.derived))
                        }
                        if !related.isEmpty {
                            Text("Other checked files with the same derived address · \(related.count)").caption()
                        }
                    }.card()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("What to do").fontWeight(.semibold)
                    Text(item.guidance).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).card()
                if let conflict = item.conflict, detail.mainnetEnabled {
                    HStack {
                        Action(title: "View header address", icon: "chart.bar", primary: true) {
                            detail.query = conflict.header
                            detail.viewAddress()
                        }
                        Text("This sends only the header address to KleverChain Mainnet.").caption()
                    }
                } else {
                    Label("Local check only. No wallet lookup was sent.", systemImage: "lock").caption()
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
        }
    }

    private func problemView(_ message: String, icon: String = "exclamationmark.triangle") -> some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 25)).foregroundStyle(Color.clay)
            Text(message).multilineTextAlignment(.center)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func summary(_ address: String) -> some View {
        let data = detail.snapshot
        let pending = detail.loading ? "Checking…" : "Unknown"
        let frozen = data?.account.assets?["KLV"]?.frozenBalance ?? data?.account.frozenBalance ?? 0
        return VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 10) {
                Text(address).font(.system(size: 13, design: .monospaced))
                Button { detail.copyAddress() } label: {
                    Image(systemName: detail.copied ? "checkmark" : "doc.on.doc")
                }.help("Copy public address on this Mac")
                Spacer()
                if detail.loading {
                    ProgressView().controlSize(.small).colorScheme(.dark)
                } else if detail.mainnetEnabled {
                    Button { detail.refresh() } label: {
                        Label("Refresh", systemImage: "arrow.clockwise")
                    }.keyboardShortcut("r")
                } else { Text("Offline") }
            }.buttonStyle(.plain).foregroundStyle(Color.honey)
            Divider().overlay(.white.opacity(0.20))
            HStack(alignment: .top, spacing: 14) {
                metric("Available KLV", data.map { Asset.format($0.account.balance, 6) } ?? "—")
                if frozen > 0 { metric("Frozen KLV", Asset.format(frozen, 6)) }
                metric("Deployer", data.map { $0.contracts == nil ? pending : $0.deployer } ?? pending)
                metric("KDA issuer", data.map { $0.owned == nil ? pending : $0.issuance } ?? pending)
                metric("Validator", data.map { $0.validators == nil ? pending : $0.validatorTitle } ?? pending)
            }
        }.padding(18).background(LinearGradient(colors: [Color.plum, Color(rgb: 0x77302c)],
            startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 16))
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 12)).foregroundStyle(.white.opacity(0.78))
            Text(verbatim: value).font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.68).help(value)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
