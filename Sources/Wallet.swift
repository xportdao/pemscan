import Foundation
import CryptoKit
import Darwin

enum ScanError: String, Error {
    case format = "Readable file with an unrecognized or incomplete Klever PEM format."
    case addressMismatch = "The address derived from this key differs from the header. Keep the file."
    case mismatch = "The embedded public key differs from the key derived from the seed. Keep the file."
    case empty = "This file is empty."
    case oversized = "This file exceeds the 8 KiB Klever wallet limit."
    case certificate = "Certificate PEM"
    case bundle = "Certificate bundle"
    case rsa = "RSA private key"
    case encryptedRSA = "Encrypted RSA private key"
    case publicKey = "Public key PEM"
    case otherPrivateKey = "Private key in another format"
    case encryptedPrivateKey = "Encrypted private key in another format"
    case mixed = "Multiple PEM types detected. Keep the file for review."
    case file = "Unable to read the local file. Check its permissions, size and type."
    case snapshot = "Invalid Mainnet snapshot. Check the file format, address and export pages."
    case wrongAddress = "This snapshot belongs to a different address. Clear the current session first."
    case changed = "This file has changed since the scan. Scan the folder again."
    case folder = "Choose an accessible local folder without symbolic links."
    case badAddress = "Check the length and checksum of the klv1 address."
}

// Klever uses the original Bech32 checksum over a 32-byte Ed25519 public key.
enum Address {
    static let alphabet = Array("qpzry9x8gf2tvdw0s3jn54khce6mua7l".utf8)
    static let generators: [UInt32] = [0x3b6a57b2, 0x26508e6d, 0x1ea119fa, 0x3d4233dd, 0x2a1462b3]
    static func polymod(_ words: [UInt8]) -> UInt32 {
        var value: UInt32 = 1
        for word in [3, 3, 3, 0, 11, 12, 22] + words {
            let hi = value >> 25
            value = (value & 0x1ffffff) << 5 ^ UInt32(word)
            for i in 0..<5 where hi & (1 << i) != 0 { value ^= generators[i] }
        }
        return value
    }
    static func encode(_ bytes: Data) -> String {
        var words = [UInt8](), bits = 0, buffer: UInt16 = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt16(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                words.append(UInt8((buffer >> bits) & 31))
            }
        }
        if bits > 0 { words.append(UInt8((buffer << (5 - bits)) & 31)) }
        let sum = polymod(words + [0,0,0,0,0,0]) ^ 1
        for i in (0...5).reversed() { words.append(UInt8((sum >> (5 * i)) & 31)) }
        return "klv1" + String(decoding: words.map { alphabet[Int($0)] }, as: UTF8.self)
    }
    static func valid(_ string: String) -> Bool {
        guard string.hasPrefix("klv1"), string.utf8.count == 62 else { return false }
        let words = string.utf8.dropFirst(4).compactMap { alphabet.firstIndex(of: $0).map(UInt8.init) }
        return words.count == 58 && words[51] & 15 == 0 && polymod(words) == 1
    }
}

struct Wallet: Equatable {
    let address: String
    let verified: Bool
}

enum LocalFile {
    static func materialized(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else { return false }
        return [S_IFREG, S_IFDIR].contains(info.st_mode & S_IFMT)
    }
    static func local(_ url: URL) -> Bool {
        guard url.isFileURL, materialized(url),
              let info = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .isSymbolicLinkKey, .isUbiquitousItemKey])
        else { return false }
        return info.volumeIsLocal == true && info.isSymbolicLink != true && info.isUbiquitousItem != true
    }

    static func read(_ url: URL, limit: Int, matching: String? = nil,
                     inspectOversize: ((Data) -> ScanError)? = nil) throws -> Data? {
        guard local(url) else { throw ScanError.file }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ScanError.file }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0 else { throw ScanError.file }
        guard info.st_size > 0 else { throw ScanError.empty }
        if info.st_size > limit {
            guard let inspectOversize, matching == nil else { throw ScanError.file }
            var prefix = Data(count: limit)
            defer { prefix.resetBytes(in: 0..<prefix.count) }
            let n = prefix.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, limit, 0) }
            guard n == limit else { throw ScanError.file }
            // An oversized prefix is only for classification, never for wallet verification.
            throw inspectOversize(prefix)
        }
        if let matching {
            let header = Array("-----BEGIN PRIVATE KEY for \(matching)-----".utf8)
            var probe = [UInt8](repeating: 0, count: header.count)
            defer { probe.withUnsafeMutableBytes { _ = memset_s($0.baseAddress!, $0.count, 0, $0.count) } }
            guard pread(fd, &probe, header.count, 0) == header.count, probe == header else { return nil }
        }
        var bytes = Data(count: Int(info.st_size))
        let count = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress!, $0.count, 0) }
        guard count == bytes.count else { bytes.resetBytes(in: 0..<bytes.count); throw ScanError.file }
        return bytes
    }
}

struct AddressConflict {
    let header: String
    let derived: String
}

enum PEM {
    static func load(_ url: URL, matching: String? = nil,
                     conflict: (AddressConflict) -> Void = { _ in }) throws -> Wallet? {
        guard url.pathExtension.lowercased() == "pem",
              var data = try LocalFile.read(url, limit: 8192, matching: matching, inspectOversize: { prefix in
                  otherType(prefix) == .bundle ? .bundle : .oversized
              }) else { return nil }
        defer { data.resetBytes(in: 0..<data.count) }
        let result = try parse(data, conflict: conflict)
        guard matching == nil || matching == result.address else { return nil }
        return result
    }

    // Recognize fixed envelope labels without decoding non-wallet keys or displaying arbitrary bytes.
    static func otherType(_ bytes: Data) -> ScanError? {
        let lines = bytes.split { $0 == 10 || $0 == 13 }
        let labels = lines.filter { $0.starts(with: "-----BEGIN ".utf8) }
        guard let first = labels.first else { return nil }
        if labels.count > 1 {
            return labels.allSatisfy { $0.elementsEqual("-----BEGIN CERTIFICATE-----".utf8) } ? .bundle : .mixed
        }
        let encrypted = lines.contains { $0.starts(with: "Proc-Type: 4,ENCRYPTED".utf8) }
        if first.elementsEqual("-----BEGIN CERTIFICATE-----".utf8) { return .certificate }
        if first.elementsEqual("-----BEGIN RSA PRIVATE KEY-----".utf8) { return encrypted ? .encryptedRSA : .rsa }
        if first.elementsEqual("-----BEGIN ENCRYPTED PRIVATE KEY-----".utf8) { return .encryptedPrivateKey }
        if ["PRIVATE KEY", "EC PRIVATE KEY", "OPENSSH PRIVATE KEY", "DSA PRIVATE KEY"].contains(where: {
            first.elementsEqual("-----BEGIN \($0)-----".utf8)
        }) { return encrypted ? .encryptedPrivateKey : .otherPrivateKey }
        if ["PUBLIC KEY", "RSA PUBLIC KEY"].contains(where: {
            first.elementsEqual("-----BEGIN \($0)-----".utf8)
        }) { return .publicKey }
        return nil
    }

    static func parse(_ bytes: Data, conflict: (AddressConflict) -> Void = { _ in }) throws -> Wallet {
        if let other = otherType(bytes) { throw other }
        let lines = bytes.split(whereSeparator: { $0 == 10 || $0 == 13 })
        let prefix = "-----BEGIN PRIVATE KEY for "
        guard bytes.starts(with: prefix.utf8), lines.count >= 3, let first = lines.first, first.count == 94,
              first.starts(with: prefix.utf8), first.suffix(5).elementsEqual("-----".utf8)
        else { throw ScanError.format }
        let address = String(decoding: first.dropFirst(prefix.utf8.count).prefix(62), as: UTF8.self)
        guard Address.valid(address),
              lines.last!.elementsEqual("-----END PRIVATE KEY for \(address)-----".utf8) else { throw ScanError.format }
        if lines[1].starts(with: "Proc-Type: 4,ENCRYPTED".utf8) {
            guard lines.count >= 5, lines[2].starts(with: "DEK-Info:".utf8) else { throw ScanError.format }
            return Wallet(address: address, verified: false)
        }
        var encoded = Data()
        encoded.reserveCapacity(bytes.count)
        defer { encoded.resetBytes(in: 0..<encoded.count) }
        for line in lines.dropFirst().dropLast() { encoded.append(line) }
        guard var hex = Data(base64Encoded: encoded) else { throw ScanError.format }
        defer { hex.resetBytes(in: 0..<hex.count) }
        guard hex.count == 64 || hex.count == 128 else { throw ScanError.format }
        func digit(_ byte: UInt8) throws -> UInt8 {
            switch byte {
            case 48...57: return byte - 48
            case 65...70: return byte - 55
            case 97...102: return byte - 87
            default: throw ScanError.format
            }
        }
        var raw = Data(count: hex.count/2)
        defer { raw.resetBytes(in: 0..<raw.count) }
        for i in raw.indices { raw[i] = try digit(hex[i*2]) << 4 | digit(hex[i*2+1]) }
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: raw.prefix(32))
        let pub = key.publicKey.rawRepresentation
        let derived = Address.encode(pub)
        guard derived == address else {
            conflict(AddressConflict(header: address, derived: derived))
            throw ScanError.addressMismatch
        }
        guard raw.count == 32 || raw.suffix(32) == pub else { throw ScanError.mismatch }
        return Wallet(address: address, verified: true)
    }
}

struct Match: Identifiable {
    let url: URL
    let wallet: Wallet
    let id = UUID()
    let scope: URL
    let revision: FileRevision?
    var identity: Identity? { revision?.identity }
    init(url: URL, wallet: Wallet, scope: URL? = nil) {
        self.url = url
        self.wallet = wallet
        self.scope = scope ?? url
        self.revision = FileRevision(url)
    }
}
// Only public wallet information and local file metadata survive a check.
struct ListedPEM: Identifiable {
    let id = UUID()
    let url: URL
    let scope: URL
    let revision: FileRevision
    var identity: Identity { revision.identity }
    var match: Match?
    var problem: ScanError?
    var conflict: AddressConflict?

    init?(url: URL, scope: URL, match: Match? = nil) {
        guard let revision = match?.revision ?? FileRevision(url) else { return nil }
        self.url = url
        self.scope = scope
        self.revision = revision
        self.match = match
    }

    // Shared by background folder scans, manual checks and revalidation before preview.
    mutating func checkLocally(expectedAddress: String? = nil) {
        guard problem != .changed else { return }
        do {
            let checked = try inspect()
            if let expectedAddress, checked.wallet.address != expectedAddress { throw ScanError.changed }
            if let previous = match, previous.wallet != checked.wallet || previous.revision != checked.revision {
                throw ScanError.changed
            }
            match = checked
            problem = nil
        } catch {
            match = nil
            problem = (error as? ScanError) ?? .file
            if problem != .addressMismatch { conflict = nil }
        }
    }

    mutating func inspect() throws -> Match {
        conflict = nil
        let active = scope.startAccessingSecurityScopedResource()
        defer { if active { scope.stopAccessingSecurityScopedResource() } }
        // Retain the original metadata even if a transient read error clears the match.
        guard FileRevision(url) == revision else { throw ScanError.changed }
        let wallet: Wallet
        do {
            guard let parsed = try PEM.load(url, conflict: { conflict = $0 }) else { throw ScanError.format }
            wallet = parsed
        } catch {
            guard FileRevision(url) == revision else { conflict = nil; throw ScanError.changed }
            throw error
        }
        let checked = Match(url: url, wallet: wallet, scope: scope)
        guard checked.revision == revision else { throw ScanError.changed }
        return checked
    }
}

struct SearchResult {
    var visited = 0, directories = 0
    var currentFolder: URL?
    var checked = 0, skipped = 0
    var files: [ListedPEM] = []
    var cancelled = false
    var folder: URL?
    var filterAddress: String?
    var matches: [Match] { files.compactMap(\.match) }
}

enum Search {
    static func run(in folder: URL, address: String? = nil, verifyFiles: Bool = true,
                    progress: (SearchResult) -> Void = { _ in }) throws -> SearchResult {
        if let address, !Address.valid(address) { throw ScanError.badAddress }
        guard LocalFile.local(folder), let root = Identity(folder),
              let nameOffset = MemoryLayout<dirent>.offset(of: \.d_name) else { throw ScanError.folder }
        var result = SearchResult(folder: folder, filterAddress: address)
        var stack = [(folder, root)]
        var nextUpdate: UInt64 = 0
        func report(_ current: URL, force: Bool = false) {
            let now = DispatchTime.now().uptimeNanoseconds
            guard force || now >= nextUpdate else { return }
            nextUpdate = now + 250_000_000
            result.currentFolder = current
            progress(result)
        }

        // Read directory entries first. Fetch full file metadata only for PEM candidates.
        // Keep one directory descriptor open, even on deeply nested volumes.
        while !Task.isCancelled, let (directory, expected) = stack.popLast() {
            report(directory)
            try autoreleasepool {
                let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
                guard fd >= 0, let stream = fdopendir(fd) else {
                    if fd >= 0 { close(fd) }
                    if directory == folder { throw ScanError.folder }
                    result.skipped += 1
                    return
                }
                defer { closedir(stream) }
                var info = stat()
                guard fstat(fd, &info) == 0, Identity(info) == expected,
                      info.st_flags & UInt32(SF_DATALESS) == 0 else {
                    if directory == folder { throw ScanError.folder }
                    result.skipped += 1
                    return
                }
                result.directories += 1
                while !Task.isCancelled {
                    errno = 0
                    guard let entry = readdir(stream) else {
                        if errno != 0 {
                            if directory == folder { throw ScanError.folder }
                            result.skipped += 1
                        }
                        break
                    }
                    let type = Int32(entry.pointee.d_type)
                    let length = Int(entry.pointee.d_namlen)
                    // Darwin returns variable-length records. Only read this record's name.
                    guard length > 0, nameOffset + length < Int(entry.pointee.d_reclen) else {
                        result.skipped += 1
                        continue
                    }
                    let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(entry).advanced(by: nameOffset), count: length)
                    if bytes[0] == 46 && (length == 1 || (length == 2 && bytes[1] == 46)) { continue }
                    result.visited += 1
                    if result.visited % 128 == 0 { report(directory, force: result.visited == 128) }
                    guard type == DT_DIR || type == DT_REG || type == DT_UNKNOWN else { continue }
                    // Avoid allocating a URL or a string for unrelated regular files.
                    if type == DT_REG && (length <= 4 || bytes[length - 4] != 46) { continue }
                    guard let name = String(bytes: bytes, encoding: .utf8) else {
                        result.skipped += 1
                        continue
                    }
                    var child = stat()
                    if type != DT_REG {
                        guard fstatat(fd, name, &child, AT_SYMLINK_NOFOLLOW) == 0,
                              child.st_dev == root.device, child.st_flags & UInt32(SF_DATALESS) == 0 else {
                            result.skipped += 1
                            continue
                        }
                        if child.st_mode & S_IFMT == S_IFDIR {
                            let subfolder = directory.appendingPathComponent(name, isDirectory: true)
                            guard let meta = try? subfolder.resourceValues(forKeys: [.isUbiquitousItemKey]),
                                  meta.isUbiquitousItem != true else { result.skipped += 1; continue }
                            stack.append((subfolder, Identity(child)))
                            continue
                        }
                        guard child.st_mode & S_IFMT == S_IFREG else { continue }
                    }
                    guard name.lowercased().hasSuffix(".pem") else { continue }
                    let url = directory.appendingPathComponent(name, isDirectory: false)
                    guard url.pathExtension.lowercased() == "pem", LocalFile.local(url),
                          let meta = try? url.resourceValues(forKeys: [.isRegularFileKey]), meta.isRegularFile == true,
                          var item = ListedPEM(url: url, scope: folder), item.identity.device == root.device
                    else { result.skipped += 1; continue }
                    result.checked += 1
                    if let address {
                        do {
                            guard let wallet = try PEM.load(url, matching: address, conflict: { item.conflict = $0 }) else { continue }
                            let match = Match(url: url, wallet: wallet, scope: folder)
                            guard item.revision == match.revision else { result.skipped += 1; continue }
                            item.match = match
                        } catch ScanError.addressMismatch {
                            guard item.conflict?.header == address, item.revision == FileRevision(url) else {
                                result.skipped += 1
                                continue
                            }
                            item.problem = .addressMismatch
                        } catch { result.skipped += 1; continue }
                    } else if verifyFiles {
                        // One bounded local read at a time. No dashboard or Mainnet client here.
                        autoreleasepool { item.checkLocally() }
                    }
                    result.files.append(item)
                    report(directory, force: result.files.count == 1)
                }
            }
        }
        result.cancelled = Task.isCancelled
        result.currentFolder = nil
        result.files.sort { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
        return result
    }
}

extension ListedPEM {
    var displayName: String { String(displayPath(url).split(separator: "/").last ?? "PEM") }
    var location: String {
        let parent = displayPath(url.deletingLastPathComponent())
        let root = displayPath(scope)
        if parent == root { return "Selected folder" }
        if parent.hasPrefix(root + "/") { return String(parent.dropFirst(root.count + 1)) }
        return parent
    }
}

extension SearchResult {
    func filtered(by query: String, group: FileGroup = .all) -> [ListedPEM] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let subset = group == .all ? files : files.filter { $0.group == group }
        guard !text.isEmpty else { return subset }
        return subset.filter {
            $0.url.path.localizedCaseInsensitiveContains(text) ||
            $0.match?.wallet.address.localizedCaseInsensitiveContains(text) == true ||
            $0.conflict?.header.localizedCaseInsensitiveContains(text) == true ||
            $0.conflict?.derived.localizedCaseInsensitiveContains(text) == true
        }
    }
}

enum FileGroup: String, CaseIterable {
    case all = "All", verified = "Verified", attention = "Needs review", other = "Other PEMs"
}

extension ScanError {
    var otherPEM: Bool {
        switch self {
        case .certificate, .bundle, .rsa, .encryptedRSA, .publicKey, .otherPrivateKey, .encryptedPrivateKey: true
        default: false
        }
    }
    var title: String {
        switch self {
        case .addressMismatch: "Address mismatch"
        case .mismatch: "Public key mismatch"
        case .file: "Read failed"
        case .empty: "Empty file"
        case .changed: "File changed"
        case .oversized: "Larger than 8 KiB"
        case .mixed: "Mixed PEM contents"
        case .format: "Unrecognized format"
        default: rawValue
        }
    }
}

extension ListedPEM {
    var group: FileGroup? {
        if let match { return match.wallet.verified ? .verified : .attention }
        guard let problem else { return nil }
        return problem.otherPEM ? .other : .attention
    }

    private var testDependency: Bool {
        let parts = url.pathComponents
        return parts.contains("node_modules") && (parts.contains("test") || parts.contains("tests"))
    }
    private var pythonBundle: Bool {
        problem == .bundle && url.pathComponents.contains("certifi") && url.pathComponents.contains("site-packages")
    }

    var summary: String {
        guard let problem else { return "" }
        let hint: String
        switch problem {
        case .addressMismatch: hint = "Header address shown · Keep for review"
        case .mismatch: hint = "Keep this file and verify your backup"
        case .file: hint = "Check local access"
        case .changed: hint = "Scan the folder again"
        case .empty: hint = "Look for a backup"
        case .oversized: hint = "Wallet check skipped"
        default:
            if problem.otherPEM {
                if testDependency { hint = "Likely dependency test file" }
                else if pythonBundle { hint = "Python trust store" }
                else { hint = "Other PEM format" }
            } else { hint = "Keep for review" }
        }
        return problem.title + " · " + hint
    }

    var explanation: String {
        guard let problem else { return "" }
        switch problem {
        case .addressMismatch:
            return "The file is readable. Its key produces a different public address from the one written in the PEM header. This check cannot establish which wallet you intended to use."
        case .mismatch:
            return "The file is readable. Its address matches the derived key, but the extra public key stored in the file disagrees. Wallet verification failed."
        case .bundle:
            return "Multiple certificate markers were found in the first 8 KiB. PEMScan does not validate these certificates or inspect the rest of a large bundle."
        case .certificate, .publicKey, .rsa, .encryptedRSA, .otherPrivateKey, .encryptedPrivateKey:
            return "The file is readable. Its PEM label identifies a different format from a Klever wallet. PEMScan does not validate or decrypt the contents of this format."
        case .empty: return "The file has zero bytes. There is no key data to verify."
        case .oversized: return "The file is readable. It exceeds the 8 KiB wallet limit, so only the beginning was inspected. Its contents could still be important."
        case .format: return "Could not recognize a complete Klever wallet. This may be another format or an incomplete export."
        default: return problem.rawValue
        }
    }

    var guidance: String {
        guard let problem else { return "" }
        if problem.otherPEM {
            if testDependency { return "This path looks like a package’s test directory. Leave the file with the dependency. Removing it individually may break tests." }
            if pythonBundle { return "This appears to be a certifi trust store. Keep it with the Python environment. Removing it may break HTTPS certificate checks." }
            return "Keep the file until you know which application uses it. A private key may protect another service or wallet."
        }
        switch problem {
        case .addressMismatch, .mismatch:
            return "Keep this file. Compare against a trusted backup and the public address you recorded independently. Do not edit the header or send funds based on this check."
        case .file, .changed:
            return "Confirm that the drive is connected and the file is available locally. Select its folder again to refresh access."
        default: return "Keep the original while you check its source and look for a verified backup. An unsuccessful wallet check does not mean a file is safe to delete."
        }
    }
}
