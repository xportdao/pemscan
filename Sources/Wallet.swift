import Foundation
import CryptoKit
import Darwin

enum ScanError: String, Error {
    case format = "Select a Klever wallet PEM file in koperator format."
    case mismatch = "The key does not match the address or public key in the PEM file."
    case file = "Unable to read the local file. Check its permissions, size and type."
    case snapshot = "Invalid Mainnet snapshot. Check the file format, address and export pages."
    case wrongAddress = "This snapshot belongs to a different address. Clear the current session first."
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

    static func read(_ url: URL, limit: Int, matching: String? = nil) throws -> Data? {
        guard local(url) else { throw ScanError.file }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ScanError.file }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0, info.st_size <= limit, info.st_size > 0
        else { throw ScanError.file }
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

enum PEM {
    static func load(_ url: URL, matching: String? = nil) throws -> Wallet? {
        guard url.pathExtension.lowercased() == "pem",
              var data = try LocalFile.read(url, limit: 8192, matching: matching) else { return nil }
        defer { data.resetBytes(in: 0..<data.count) }
        let result = try parse(data)
        guard matching == nil || matching == result.address else { return nil }
        return result
    }

    static func parse(_ bytes: Data) throws -> Wallet {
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
        guard Address.encode(pub) == address, raw.count == 32 || raw.suffix(32) == pub else { throw ScanError.mismatch }
        return Wallet(address: address, verified: true)
    }
}

struct Match: Identifiable {
    let url: URL
    let wallet: Wallet
    let id = UUID()
    let scope: URL
    let identity: Identity?
    init(url: URL, wallet: Wallet, scope: URL? = nil) {
        self.url = url
        self.wallet = wallet
        self.scope = scope ?? url
        self.identity = Identity(url)
    }
}
struct SearchResult {
    var checked = 0, skipped = 0
    var matches: [Match] = []
    var cancelled = false
}

enum Search {
    static func run(in folder: URL, address: String, progress: (Int) -> Void = { _ in }) throws -> SearchResult {
        guard Address.valid(address) else { throw ScanError.badAddress }
        guard LocalFile.local(folder) else { throw ScanError.folder }
        var inaccessible = 0
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .volumeIsLocalKey, .isUbiquitousItemKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
            options: [], errorHandler: { _,_ in inaccessible += 1; return true }) else { throw ScanError.folder }
        var result = SearchResult()
        for case let url as URL in files {
            if Task.isCancelled { result.cancelled = true; break }
            autoreleasepool {
                guard let meta = try? url.resourceValues(forKeys: keys) else {
                    result.skipped += 1; files.skipDescendants(); return
                }
                // DirectoryEnumerator never descends into symlinks. Calling skipDescendants
                // on a non-directory can accidentally skip the next real subtree.
                guard meta.isSymbolicLink != true else { return }
                if meta.isDirectory == true {
                    if meta.volumeIsLocal != true || meta.isUbiquitousItem == true || !LocalFile.materialized(url) {
                        files.skipDescendants(); result.skipped += 1
                    }
                    return
                }
                guard url.pathExtension.lowercased() == "pem" else { return }
                result.checked += 1
                if result.checked % 25 == 0 { progress(result.checked) }
                do {
                    if let wallet = try PEM.load(url, matching: address) {
                        result.matches.append(Match(url: url, wallet: wallet, scope: folder))
                    }
                } catch { result.skipped += 1 }
            }
        }
        result.skipped += inaccessible
        return result
    }
}
