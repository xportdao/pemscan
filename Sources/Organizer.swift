import SwiftUI
import UniformTypeIdentifiers

// Only an in-process, single-session identifier can be dragged, never a file URL.
private struct DragID: Codable, Transferable {
    let id: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "local.pemscan.row", conformingTo: .data))
            .visibility(.ownProcess)
    }
}

extension Model {
    func chooseTargets() {
        let panel = NSOpenPanel()
        panel.title = "Choose destination folders"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = true
        panel.resolvesAliases = false
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let active = url.startAccessingSecurityScopedResource()
            defer { if active { url.stopAccessingSecurityScopedResource() } }
            do {
                let folder = try Destination(url)
                if !destinations.contains(where: { $0.identity == folder.identity }) {
                    destinations.append(folder)
                }
            } catch { message = MoveError.cloud.rawValue }
        }
    }
    func prepare(_ id: UUID, _ folder: Destination) -> Bool {
        let source = result?.matches.first { $0.id == id } ?? (opened?.id == id ? opened : nil)
        guard pending == nil, !searching, let source, destinations.contains(where: { $0.id == folder.id })
        else { return false }
        pending = FileMove(source: source, destination: folder)
        return true
    }
    func confirm(_ request: FileMove) {
        do {
            let updated: Match
            do {
                updated = try request.perform()
            } catch MoveError.needFolder {
                let parent = request.source.url.deletingLastPathComponent()
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.resolvesAliases = false
                panel.directoryURL = parent
                panel.message = MoveError.needFolder.rawValue
                panel.prompt = "Select source folder"
                guard panel.runModal() == .OK, let folder = panel.url else { pending = nil; return }
                guard folder.standardizedFileURL.path == parent.standardizedFileURL.path else { throw MoveError.inaccessible }
                updated = try request.perform(authorizedParent: folder)
            }
            if opened?.url == request.source.url { opened = updated }
            if let i = result?.matches.firstIndex(where: { $0.url == request.source.url }) {
                result?.matches[i] = updated
            }
            moved = updated.id
        } catch {
            message = (error as? MoveError)?.rawValue ?? MoveError.inaccessible.rawValue
        }
        pending = nil
    }
}

struct FileRow: View {
    @ObservedObject var m: Model
    let match: Match
    var body: some View {
        HStack(spacing: 13) {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal").foregroundStyle(Color.muted)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Image(systemName: match.wallet.verified ? "checkmark.shield" : "lock.fill")
                        Text(verbatim: match.url.lastPathComponent).fontWeight(.semibold).lineLimit(1).truncationMode(.middle)
                        if !match.wallet.verified { Text("Header only").foregroundStyle(.orange) }
                        if match.id == m.moved { Text("Moved").foregroundStyle(Color.clay) }
                    }
                    Text(verbatim: displayPath(match.url)).caption().lineLimit(3).truncationMode(.middle)
                }
                Spacer()
            }.contentShape(Rectangle()).draggable(DragID(id: match.id)) {
                Label("PEM file", systemImage: "doc").padding(12).background(.white, in: RoundedRectangle(cornerRadius: 10))
            }
            Button("Review") { m.show(match) }.buttonStyle(.link)
            Menu("Move to…") {
                ForEach(m.destinations) { folder in
                    Button(displayPath(folder.url)) { _ = m.prepare(match.id, folder) }
                }
                Divider()
                Button("Add folder…") { m.chooseTargets() }
            }.fixedSize().disabled(m.searching)
        }
    }
}

private struct DropFolder: View {
    @ObservedObject var m: Model
    let folder: Destination
    @State private var over = false
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: over ? "folder.fill.badge.plus" : "folder.fill").font(.system(size: 20)).foregroundStyle(Color.clay)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: folder.url.lastPathComponent).fontWeight(.semibold).lineLimit(1)
                Text(verbatim: displayPath(folder.url)).caption().lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button { m.destinations.removeAll { $0.id == folder.id } } label: {
                Image(systemName: "xmark.circle").foregroundStyle(Color.muted)
            }.buttonStyle(.plain).help("Remove from this list and keep the folder on disk")
        }.padding(12).background(over ? Color.honey.opacity(0.6) : Color.paper, in: RoundedRectangle(cornerRadius: 11))
            .overlay(RoundedRectangle(cornerRadius: 11).stroke(over ? Color.clay : Color.edge, style: StrokeStyle(lineWidth: 1.4, dash: [5,4])))
            .help(displayPath(folder.url))
            .dropDestination(for: DragID.self) { items, _ in
                guard items.count == 1, let item = items.first else { return false }
                return m.prepare(item.id, folder)
            } isTargeted: { over = $0 }
    }
}

struct SortPanel: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Organize PEM files").font(.system(size: 18, weight: .semibold))
                Spacer()
                Action(title: "Add folders", icon: "folder.badge.plus") { m.chooseTargets() }
            }
            Text(m.destinations.isEmpty ? "Choose local folders on the same volume. Avoid folders that sync to the cloud." : "Drag a file onto a folder or choose “Move to…”. You’ll be asked to confirm before anything moves.").caption()
            if !m.destinations.isEmpty {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 230))], spacing: 9) {
                    ForEach(m.destinations) { folder in DropFolder(m: m, folder: folder) }
                }
            }
            if let file = m.opened, m.result?.matches.contains(where: { $0.url == file.url }) != true {
                Divider()
                Text("Open file").caption()
                FileRow(m: m, match: file)
            }
        }.card()
        .alert("Move this PEM file?", isPresented: Binding(get: { m.pending != nil }, set: { if !$0 { m.pending = nil } }), presenting: m.pending) { request in
            Button("Cancel", role: .cancel) {}
            Button("Move") { m.confirm(request) }
        } message: { request in
            Text(verbatim: "Source\n\(displayPath(request.source.url))\n\nDestination\n\(displayPath(request.target))\n\nThe original path will stop working. Make sure the destination is private and does not sync to the cloud.")
        }
    }
}
