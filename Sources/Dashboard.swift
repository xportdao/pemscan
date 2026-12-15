import SwiftUI

extension Color {
    init(rgb: Int) {
        self.init(red: Double(rgb >> 16)/255, green: Double((rgb >> 8) & 255)/255, blue: Double(rgb & 255)/255)
    }
    static let ink = Color(rgb: 0x362330), muted = Color(rgb: 0x76665e)
    static let paper = Color(rgb: 0xf7f2eb), edge = Color(rgb: 0xe9ded0)
    static let clay = Color(rgb: 0xa64123), honey = Color(rgb: 0xffcc88)
    static let plum = Color(rgb: 0x301e2d), berry = Color(rgb: 0x824366)
}
extension View {
    func card() -> some View {
        self.padding(20).background(.white, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.edge, lineWidth: 1))
    }
    func caption() -> some View { font(.system(size: 13)).foregroundStyle(Color.muted) }
}
struct Action: View {
    let title, icon: String
    var primary = false
    let run: () -> Void
    var body: some View {
        Button(action: run) {
            Label(title, systemImage: icon).font(.system(size: 13, weight: .semibold))
                .padding(.horizontal, 15).frame(height: 39)
                .foregroundStyle(primary ? Color.white : Color.ink)
                .background(primary ? Color.clay : .white, in: RoundedRectangle(cornerRadius: 11))
                .overlay(RoundedRectangle(cornerRadius: 11).stroke(primary ? .clear : Color.edge))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct Dusk: View {
    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let sun = CGRect(x: w * 0.53, y: h * 0.24, width: 94, height: 94)
            ctx.fill(Path(ellipseIn: sun), with: .linearGradient(
                Gradient(colors: [Color(rgb: 0xffe3a0), Color(rgb: 0xf79a54)]),
                startPoint: CGPoint(x: 0, y: sun.minY), endPoint: CGPoint(x: 0, y: sun.maxY)))
            for i in 1...4 {
                let r = CGFloat(i * 8)
                ctx.stroke(Path(ellipseIn: sun.insetBy(dx: -r, dy: -r)), with: .color(.honey.opacity(0.22)), lineWidth: 0.7)
            }
            let colors = [0xd66c3d,0xb34830,0x88313b,0x632638,0x441f32]
            for i in 0..<colors.count {
                let y = h * (0.52 + 0.101 * CGFloat(i))
                let offset = i.isMultiple(of: 2) ? 1.0 : -1.0
                var path = Path()
                path.move(to: CGPoint(x: 0, y: y))
                path.addCurve(to: CGPoint(x: w, y: y - 31 * offset),
                    control1: CGPoint(x: w * 0.5, y: y - 105 * offset),
                    control2: CGPoint(x: w * 0.59, y: y + 125 * offset))
                path.addLine(to: CGPoint(x: w, y: h + 2))
                path.addLine(to: CGPoint(x: 0, y: h + 2))
                path.closeSubpath()
                ctx.fill(path, with: .color(Color(rgb: colors[i])))
                for step in 0..<5 {
                    ctx.stroke(path.offsetBy(dx: 0, dy: CGFloat(step * 5)), with: .color(.honey.opacity(step == 0 ? 0.4 : 0.14)), lineWidth: 0.65)
                }
            }
        }.mask(LinearGradient(colors: [.clear,.white,.white], startPoint: .leading, endPoint: .trailing))
    }
}

struct Dashboard: View {
    @ObservedObject var m: Model
    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Text(m.page == .overview ? "Wallet overview" : m.page.rawValue)
                        .font(.system(size: 27, weight: .bold))
                    Spacer()
                    if m.page != .find, m.result != nil {
                        Action(title: "Back to files", icon: "arrow.left") { m.page = .find }
                    }
                    if m.address != nil && m.page != .find {
                        if m.loading {
                            ProgressView().controlSize(.small)
                            Text("Updating…").caption()
                        } else if m.mainnetEnabled {
                            Action(title: "Refresh", icon: "arrow.clockwise") { m.refresh() }
                        } else {
                            Action(title: "Open saved data", icon: "arrow.down.doc") { m.openFiles(jsonOnly: true) }
                        }
                    }
                    Action(title: "Open PEM", icon: "folder", primary: true) { m.openFiles() }
                }.padding(.horizontal, 30).padding(.top, 32).padding(.bottom, 23)
                ScrollViewReader { reader in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            if let notice = m.networkNotice, m.snapshot != nil, m.page != .find {
                                Label(notice, systemImage: "exclamationmark.triangle").caption()
                            }
                            if m.page == .find {
                                SearchPage(m: m)
                            } else if m.address == nil {
                                welcome
                            } else if m.page == .overview {
                                hero
                                if let data = m.snapshot {
                                    stats(data)
                                    HStack(alignment: .top, spacing: 18) {
                                        AssetList(data: data, more: { m.page = .assets })
                                        History(data: data, more: { m.page = .history })
                                    }
                                    stamp(data)
                                } else { loadState }
                            } else if let data = m.snapshot {
                                switch m.page {
                                case .validator: ValidatorPanel(data: data, loading: m.loading)
                                case .assets: AssetList(data: data)
                                case .history: History(data: data)
                                case .issues, .contracts: Roles(data: data, contracts: m.page == .contracts)
                                default: EmptyView()
                                }
                                stamp(data)
                            } else { loadState }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 30).padding(.bottom, 24)
                    }
                    .onChange(of: m.returnToFile) { _, id in
                        guard let id else { return }
                        reader.scrollTo(id, anchor: .center)
                        m.returnToFile = nil
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.paper)
        }
        .frame(minWidth: 1020, minHeight: 680)
        .font(.system(size: 14)).foregroundStyle(Color.ink)
        .ignoresSafeArea(.container, edges: .top)
        .sheet(isPresented: Binding(get: { m.review != nil }, set: { if !$0 { m.closeReview() } })) {
            ReviewSheet(m: m)
        }
        .alert("PEMScan", isPresented: Binding(get: { m.message != nil }, set: { if !$0 { m.message = nil } })) {
            Button("OK") { m.message = nil }
        } message: { Text(m.message ?? "") }
    }

    private func nav(_ p: Page) -> some View {
        let active = p == m.page
        return Button {
            m.page = p
            if p == .find && m.findMode == .address && m.query.isEmpty { m.query = m.address ?? "" }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: p.symbol).frame(width: 20).font(.system(size: 16))
                Text(p.rawValue).fontWeight(active ? .semibold : .medium)
                Spacer()
                if p == .find && (m.searching || m.roleProgress != nil) { ProgressView().controlSize(.small) }
            }.padding(.horizontal, 14).frame(height: 44)
                .foregroundStyle(active ? Color.honey : Color(rgb: 0xdfcec7))
                .background(active ? Color.honey.opacity(0.11) : Color.clear, in: RoundedRectangle(cornerRadius: 11))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Image(systemName: "viewfinder.circle.fill").font(.system(size: 33)).foregroundStyle(Color.honey)
                Text("PEM").fontWeight(.bold) + Text("Scan").foregroundStyle(Color.honey).fontWeight(.medium)
            }.font(.system(size: 23)).foregroundStyle(.white).padding(.leading, 9).padding(.bottom, 30)
            ForEach(Page.allCases.filter { $0 != .find }, id: \.self) { nav($0) }
            Divider().overlay(.white.opacity(0.11)).padding(.vertical, 13)
            nav(.find)
            Spacer()
            if m.address != nil || m.result != nil || !m.query.isEmpty || m.searching || !m.destinations.isEmpty ||
                !m.roleCounts.isEmpty || !m.manualRoles.isEmpty {
                Button { m.clear() } label: {
                    Label("Clear session", systemImage: "xmark.circle").foregroundStyle(Color(rgb: 0xdfcec7))
                }.buttonStyle(.plain).padding(.leading, 12).padding(.bottom, 14)
            }
            HStack(spacing: 9) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Mainnet lookup").font(.system(size: 12, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.85).foregroundStyle(.white)
                    Text(m.mainnetEnabled ? "Address only" : "Offline mode").font(.system(size: 12)).foregroundStyle(Color.honey)
                }
                Spacer(minLength: 0)
                Toggle("Mainnet lookup", isOn: Binding(get: { m.mainnetEnabled }, set: m.setMainnet))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small).tint(Color.clay)
                    .help("Look up balances and activity on KleverChain using only the public address.")
            }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
            Text("© 2026 Xport Labs")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color(rgb: 0xd8c5bf))
                .frame(maxWidth: .infinity)
                .padding(.top, 7)
        }.padding(.horizontal, 15).padding(.top, 48).padding(.bottom, 20)
            .frame(width: 210).background(Color.plum)
    }
    private var backdrop: some View {
        ZStack(alignment: .trailing) {
            LinearGradient(colors: [Color(rgb: 0x472034), Color(rgb: 0xa64227)], startPoint: .leading, endPoint: .trailing)
            Dusk().frame(width: 400)
        }.clipShape(RoundedRectangle(cornerRadius: 21))
    }
    private var welcome: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 14) {
                Label("KleverChain   /   Mainnet", systemImage: "circle.hexagongrid.fill")
                    .foregroundStyle(Color.honey).fontWeight(.semibold)
                Text("Inspect a Klever wallet").font(.system(size: 30, weight: .bold))
                Text(m.mainnetEnabled ? "Open a PEM file to see balances, recent transactions\nand token activity on KleverChain." : "Open a PEM file to verify its address locally.\nMainnet lookup is turned off.")
                    .lineSpacing(5).foregroundStyle(.white.opacity(0.85))
                Action(title: "Open PEM", icon: "folder") { m.openFiles() }.padding(.top, 8)
            }.padding(32).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.white).background(backdrop)
            HStack(alignment: .top, spacing: 18) {
                intro("doc.text.magnifyingglass", "Find and organize PEM files", "Scan an entire folder without an address, or search for a specific wallet by its public address.", "Find PEM") { m.page = .find }
                intro("chart.bar.xaxis", "Have saved data?", "Review an existing wallet export offline. You can open it without a PEM file.", "Open saved data") { m.openFiles(jsonOnly: true) }
            }
            Label(m.mainnetEnabled ? "Only the public address is sent to api.mainnet.klever.org. Your PEM stays on this Mac." : "Mainnet lookup is off. Your files stay on this Mac.", systemImage: "lock.shield").caption()
        }
    }
    private func intro(_ icon: String, _ title: String, _ detail: String, _ action: String, run: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: icon).font(.system(size: 24)).foregroundStyle(Color.clay)
            Text(title).font(.system(size: 19, weight: .semibold))
            Text(detail).caption().lineSpacing(4).frame(height: 58, alignment: .topLeading)
            Button(action: run) { Label(action, systemImage: "arrow.right.circle").foregroundStyle(Color.clay).fontWeight(.semibold) }.buttonStyle(.plain)
        }.frame(maxWidth: .infinity, alignment: .leading).card()
    }
    @ViewBuilder private var loadState: some View {
        if m.loading {
            HStack(spacing: 15) {
                ProgressView().controlSize(.small)
                Text("Loading balances and activity from KleverChain…")
                Spacer()
            }.card()
        } else if !m.mainnetEnabled {
            intro("network.slash", "Offline mode", "Turn on Mainnet lookup to see balances and activity. Only the public address is sent to KleverChain.", "Enable Mainnet lookup") { m.setMainnet(true) }
        } else {
            intro("wifi.exclamationmark", "Wallet data unavailable", m.networkNotice ?? "Refresh to load balances and activity from KleverChain.", "Try again") { m.refresh() }
        }
    }
    private var hero: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Text("Available balance").fontWeight(.medium)
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(Color.honey).frame(width: 7, height: 7)
                    Text("KleverChain Mainnet").font(.system(size: 12, weight: .medium))
                }.padding(.horizontal, 11).padding(.vertical, 6).background(Color.plum.opacity(0.84), in: Capsule())
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(m.snapshot.map { Asset.format($0.account.balance, 6) } ?? "—")
                    .font(.system(size: 40, weight: .semibold, design: .rounded)).monospacedDigit()
                Text("KLV").font(.system(size: 21, weight: .medium)).foregroundStyle(Color.honey)
                if let coin = m.snapshot?.account.holdings.first(where: { $0.assetId == "KLV" }) {
                    if let locked = coin.frozenBalance, locked > 0 {
                        Text("Frozen · " + Asset.format(locked, 6) + " KLV").fontWeight(.medium)
                    }
                    if let pending = coin.unfrozenBalance, pending > 0 {
                        Text("Unfrozen · " + Asset.format(pending, 6) + " KLV").fontWeight(.medium)
                    }
                }
            }
            HStack(spacing: 10) {
                Text(m.address ?? "").font(.system(size: 13, design: .monospaced)).lineLimit(1).minimumScaleFactor(0.8)
                Button { m.copyAddress() } label: {
                    Image(systemName: m.copied ? "checkmark" : "doc.on.doc").foregroundStyle(Color.honey)
                }.buttonStyle(.plain).help("Copy public address on this Mac only")
            }.padding(.horizontal, 12).padding(.vertical, 9).background(Color.plum.opacity(0.62), in: RoundedRectangle(cornerRadius: 8))
            if let w = m.wallet {
                Label(w.verified ? "Address verified against PEM" : "Encrypted PEM · header only",
                      systemImage: w.verified ? "checkmark.shield" : "exclamationmark.triangle")
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(w.verified ? Color.honey : .yellow)
            } else { Text(m.fromMainnet || m.publicLookup != nil ? "Public address · no PEM loaded" : "Snapshot only · no PEM loaded").font(.system(size: 12)).foregroundStyle(Color.honey) }
        }.padding(.horizontal, 24).padding(.vertical, 18).foregroundStyle(.white).background(backdrop)
    }
    private func stats(_ data: Snapshot) -> some View {
        HStack(spacing: 16) {
            stat(.assets, "Assets", data.account.assets == nil ? "Unknown" : "\(data.account.holdings.count)", .clay)
            stat(.contracts, "Deployer", data.deployer, .berry)
            stat(.issues, "KDA issuer", data.issuance, Color(rgb: 0x9b5802))
            stat(.validator, "Validator", m.loading && data.validators == nil ? "Checking…" : data.validatorTitle, Color(rgb: 0x675239))
        }
    }
    private func stat(_ page: Page, _ label: String, _ value: String, _ color: Color) -> some View {
        Button { m.page = page } label: {
            HStack(spacing: 8) {
                Image(systemName: page.symbol).font(.system(size: 19)).foregroundStyle(color)
                    .frame(width: 33, height: 36).background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 13))
                VStack(alignment: .leading, spacing: 5) {
                    Text(label).caption()
                    Text(verbatim: value).font(.system(size: 18, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").caption()
            }.card().contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func stamp(_ data: Snapshot) -> some View {
        HStack {
            Label((m.fromMainnet ? "Updated · " : "Snapshot · ") + localStamp(data.asOf), systemImage: "clock")
            Spacer()
            Text(m.fromMainnet ? "KleverChain Mainnet" : (data.rawExport == true ? "File date · Mainnet assumed" : "Saved data"))
        }.caption()
    }
}
