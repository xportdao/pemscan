import Foundation
import Darwin

enum MoveError: String, Error {
    case cloud = "Choose a local folder outside cloud storage without symbolic links."
    case needFolder = "Select the folder containing the original file to authorize the move."
    case inaccessible = "Access denied. Search the source folder and try again."
    case changed = "The file or folder changed after selection. Run the search again."
    case invalidName = "Enter a different, visible filename without slashes, colons or control characters."
    case trash = "macOS could not move this file to Trash. Check folder access and try again."
    case confirmation = "Type TRASH to confirm."
    case same = "The file is already in this folder."
    case collision = "A file with this name already exists. The original PEM is unchanged."
    case volume = "Choose a folder on the same volume. Moving across volumes would require copying the key."
    case permissions = "Check permissions on the PEM and both folders. You must own them. The file must be private, with no hard links. Shared write access and additional access grants are blocked."
}

func displayPath(_ url: URL) -> String {
    url.path.unicodeScalars.map {
        CharacterSet.controlCharacters.contains($0) || $0.properties.isBidiControl ? "�" : String($0)
    }.joined()
}

struct Identity: Equatable {
    let device: dev_t
    let inode: ino_t
    init(_ s: stat) { device = s.st_dev; inode = s.st_ino }
    init?(_ url: URL) {
        var s = stat()
        guard lstat(url.path, &s) == 0 else { return nil }
        self.init(s)
    }
}

struct Destination: Identifiable {
    let id = UUID()
    let url: URL
    let identity: Identity
    init(_ url: URL) throws {
        guard FileMove.allowed(url), let identity = Identity(url),
              (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        else { throw MoveError.cloud }
        self.url = url
        self.identity = identity
    }
}

struct FileMove: Identifiable {
    let id = UUID()
    let source: Match
    let destination: Destination
    var target: URL { destination.url.appendingPathComponent(source.url.lastPathComponent) }

    static func allowed(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path + "/"
        return !["/Library/CloudStorage/", "/Library/Mobile Documents/", "/Library/CloudDocs/"].contains(where: path.contains)
            && LocalFile.local(url)
    }

    fileprivate static func privateACL(_ fd: Int32) -> Bool {
        guard let acl = acl_get_fd_np(fd, ACL_TYPE_EXTENDED) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        var index = ACL_FIRST_ENTRY
        while acl_get_entry(acl, Int32(index.rawValue), &entry) == 0 {
            var tag = ACL_UNDEFINED_TAG
            guard let entry, acl_get_tag_type(entry, &tag) == 0, tag == ACL_EXTENDED_DENY else { return false }
            index = ACL_NEXT_ENTRY
        }
        return true
    }

    func perform(authorizedParent: URL? = nil) throws -> Match {
        let to = destination.url.startAccessingSecurityScopedResource()
        defer { if to { destination.url.stopAccessingSecurityScopedResource() } }
        guard Self.allowed(destination.url) else { throw MoveError.cloud }
        let dst = open(destination.url.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard dst >= 0 else { throw MoveError.inaccessible }
        defer { close(dst) }
        return try source.withCheckedSource(authorizedParent) { src, fromDir in
            var toDir = stat()
            guard fstat(dst, &toDir) == 0, Identity(toDir) == destination.identity else { throw MoveError.changed }
            guard Self.privateACL(dst), toDir.st_uid == getuid(), toDir.st_mode & 0o022 == 0 else { throw MoveError.permissions }
            guard Identity(fromDir) != Identity(toDir) else { throw MoveError.same }
            guard source.identity?.device == toDir.st_dev else { throw MoveError.volume }
            return try source.renameExclusive(src, dst, to: target, scope: destination.url, authorizedParent: authorizedParent)
        }
    }
}

// Reject in-place edits as well as path replacement, including a rewritten encrypted PEM.
struct FileRevision: Equatable {
    let identity: Identity
    let size: off_t
    let modified: timespec

    init(_ info: stat) {
        identity = Identity(info)
        size = info.st_size
        modified = info.st_mtimespec
    }
    init?(_ url: URL) {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        self.init(info)
    }
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.identity == rhs.identity && lhs.size == rhs.size &&
        lhs.modified.tv_sec == rhs.modified.tv_sec && lhs.modified.tv_nsec == rhs.modified.tv_nsec
    }
}

extension Match {
    fileprivate func withCheckedSource<T>(_ authorizedParent: URL?, _ action: (Int32, stat) throws -> T) throws -> T {
        let extra = authorizedParent?.startAccessingSecurityScopedResource() ?? false
        let active = scope.startAccessingSecurityScopedResource()
        defer {
            if extra { authorizedParent?.stopAccessingSecurityScopedResource() }
            if active { scope.stopAccessingSecurityScopedResource() }
        }
        let parent = url.deletingLastPathComponent()
        guard FileMove.allowed(url) else { throw MoveError.cloud }
        guard let revision, revision == FileRevision(url),
              let current = try? PEM.load(url, matching: wallet.address), current == wallet else { throw MoveError.changed }
        let src = open(parent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard src >= 0 else { throw authorizedParent == nil ? MoveError.needFolder : MoveError.inaccessible }
        defer { close(src) }
        let name = url.lastPathComponent
        let input = openat(src, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard input >= 0 else { throw MoveError.changed }
        defer { close(input) }
        var opened = stat(), file = stat(), fromDir = stat()
        guard fstat(input, &opened) == 0, FileRevision(opened) == revision,
              fstat(src, &fromDir) == 0, Identity(fromDir) == Identity(parent) else { throw MoveError.changed }
        guard FileMove.privateACL(src), FileMove.privateACL(input) else { throw MoveError.permissions }
        guard fstatat(src, name, &file, AT_SYMLINK_NOFOLLOW) == 0,
              file.st_mode & S_IFMT == S_IFREG, FileRevision(file) == revision else { throw MoveError.changed }
        guard fromDir.st_uid == getuid(), fromDir.st_mode & 0o022 == 0,
              file.st_uid == getuid(), file.st_mode & 0o077 == 0, file.st_nlink == 1 else { throw MoveError.permissions }
        return try action(src, fromDir)
    }

    fileprivate func renameExclusive(_ src: Int32, _ dst: Int32, to target: URL, scope newScope: URL,
                                     authorizedParent: URL?) throws -> Match {
        guard renameatx_np(src, url.lastPathComponent, dst, target.lastPathComponent, UInt32(RENAME_EXCL)) == 0 else {
            switch errno {
            case EPERM, EACCES:
                throw authorizedParent == nil && scope == url ? MoveError.needFolder : MoveError.inaccessible
            case EEXIST: throw MoveError.collision
            case EXDEV: throw MoveError.volume
            default: throw MoveError.inaccessible
            }
        }
        return Match(url: target, wallet: wallet, scope: newScope)
    }

    func renameTarget(_ name: String) throws -> URL {
        let stem = name.lowercased().hasSuffix(".pem") ? String(name.dropLast(4)) : name
        let filename = stem + "." + url.pathExtension
        guard !stem.isEmpty, !stem.hasPrefix("."), !stem.hasSuffix("."), !stem.lowercased().hasSuffix(".pem"),
              stem == stem.trimmingCharacters(in: .whitespacesAndNewlines),
              !stem.unicodeScalars.contains(where: {
                  $0 == "/" || $0 == ":" || $0.properties.isBidiControl || CharacterSet.controlCharacters.contains($0)
              }), filename.utf8.count <= 255, filename != url.lastPathComponent else { throw MoveError.invalidName }
        let parent = url.deletingLastPathComponent()
        let target = parent.appendingPathComponent(filename, isDirectory: false)
        guard target.lastPathComponent == filename, target.deletingLastPathComponent().path == parent.path else {
            throw MoveError.invalidName
        }
        return target
    }

    func rename(to name: String, authorizedParent: URL?) throws -> Match {
        let target = try renameTarget(name)
        if scope == url && authorizedParent == nil { throw MoveError.needFolder }
        return try withCheckedSource(authorizedParent) { src, _ in
            try renameExclusive(src, src, to: target, scope: authorizedParent ?? scope, authorizedParent: authorizedParent)
        }
    }

    func sendToTrash(authorizedParent: URL?, recycle: (URL) throws -> Void) throws {
        if scope == url && authorizedParent == nil { throw MoveError.needFolder }
        try withCheckedSource(authorizedParent) { _, _ in
            guard !url.pathComponents.contains(where: { [".trash", ".trashes"].contains($0.lowercased()) }),
                  FileRevision(url) == revision else { throw MoveError.changed }
            do { try recycle(url) } catch { throw MoveError.trash }
        }
    }
}
