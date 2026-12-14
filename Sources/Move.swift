import Foundation
import Darwin

enum MoveError: String, Error {
    case cloud = "Choose a local folder outside cloud storage without symbolic links."
    case needFolder = "Select the folder containing the original file to authorize the move."
    case inaccessible = "Access denied. Search the source folder and try again."
    case changed = "The file or folder changed after selection. Run the search again."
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

    private func privateACL(_ fd: Int32) -> Bool {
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
        let extra = authorizedParent?.startAccessingSecurityScopedResource() ?? false
        defer { if extra { authorizedParent?.stopAccessingSecurityScopedResource() } }
        let from = source.scope.startAccessingSecurityScopedResource()
        let to = destination.url.startAccessingSecurityScopedResource()
        defer {
            if from { source.scope.stopAccessingSecurityScopedResource() }
            if to { destination.url.stopAccessingSecurityScopedResource() }
        }
        let parent = source.url.deletingLastPathComponent()
        guard Self.allowed(source.url), Self.allowed(destination.url) else { throw MoveError.cloud }
        guard let original = source.identity,
              let current = try? PEM.load(source.url, matching: source.wallet.address),
              current == source.wallet else { throw MoveError.changed }

        let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC
        let src = open(parent.path, flags)
        guard src >= 0 else { throw authorizedParent == nil ? MoveError.needFolder : MoveError.inaccessible }
        defer { close(src) }
        let dst = open(destination.url.path, flags)
        guard dst >= 0 else { throw MoveError.inaccessible }
        defer { close(dst) }
        let name = source.url.lastPathComponent
        let input = openat(src, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard input >= 0 else { throw MoveError.changed }
        defer { close(input) }
        var opened = stat()
        guard fstat(input, &opened) == 0, Identity(opened) == original else { throw MoveError.changed }
        guard privateACL(src), privateACL(dst), privateACL(input) else { throw MoveError.permissions }
        var file = stat(), fromDir = stat(), toDir = stat()
        guard fstat(src, &fromDir) == 0, fstat(dst, &toDir) == 0,
              Identity(toDir) == destination.identity,
              fstatat(src, name, &file, AT_SYMLINK_NOFOLLOW) == 0,
              file.st_mode & S_IFMT == S_IFREG, Identity(file) == original else { throw MoveError.changed }
        guard fromDir.st_uid == getuid(), toDir.st_uid == getuid(),
              fromDir.st_mode & 0o022 == 0, toDir.st_mode & 0o022 == 0,
              file.st_uid == getuid(), file.st_mode & 0o077 == 0, file.st_nlink == 1 else { throw MoveError.permissions }
        guard Identity(fromDir) != Identity(toDir) else { throw MoveError.same }
        guard file.st_dev == toDir.st_dev else { throw MoveError.volume }
        // Atomic same-volume rename. No copy/delete fallback and no replacement.
        guard renameatx_np(src, name, dst, name, UInt32(RENAME_EXCL)) == 0 else {
            switch errno {
            case EPERM, EACCES:
                throw authorizedParent == nil && source.scope == source.url ? MoveError.needFolder : MoveError.inaccessible
            case EEXIST: throw MoveError.collision
            case EXDEV: throw MoveError.volume
            default: throw MoveError.inaccessible
            }
        }
        return Match(url: target, wallet: source.wallet, scope: destination.url)
    }
}
