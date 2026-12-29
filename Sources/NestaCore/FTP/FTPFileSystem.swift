import CNestaCurl
import CryptoKit
import Foundation
import Security

/// FTP / FTPS (explicit TLS, AUTH TLS) via the system libcurl (§3.5).
///
/// Directory and file operations reuse one control handle (curl keeps the logged-in connection alive).
/// Every transfer stream uses its own handle on its own thread, bridged through a bounded buffer so
/// server-to-server copies never hold a whole file in memory or on disk (§8).
public final class FTPFileSystem: FileSystem, @unchecked Sendable {
    public enum CertificateError: Error {
        /// The certificate could not be verified; `pin` is its public-key pin for "trust and remember".
        case untrusted(pin: String, subject: String)
    }

    public let host: String
    public let port: Int
    let username: String
    let password: Secret?
    let tls: Bool
    let verifyCertificate: Bool
    public var pinnedKey: String?
    let timeout: Int
    public let displayName: String
    public let isLocal = false
    public var supportsModificationTime: Bool { features.contains("MFMT") }
    public var log: (String) -> Void = { _ in }

    private let queue = DispatchQueue(label: "nesta.ftp.control", qos: .userInitiated)
    private var control: UnsafeMutableRawPointer?
    public private(set) var features: Set<String> = []
    public private(set) var home = "/"

    /// Debug aid: set NESTA_CURL_VERBOSE=1 to print the FTP dialogue (passwords are masked by curl).
    static let verbose = ProcessInfo.processInfo.environment["NESTA_CURL_VERBOSE"] == "1"
    private static let globalInit: Void = { curl_global_init(Int(CURL_GLOBAL_DEFAULT)) }()

    public init(host: String, port: Int, username: String, password: Secret?, tls: Bool,
                verifyCertificate: Bool, pinnedKey: String?, timeout: Int, displayName: String) {
        _ = Self.globalInit
        self.host = host; self.port = port; self.username = username; self.password = password
        self.tls = tls; self.verifyCertificate = verifyCertificate; self.pinnedKey = pinnedKey
        self.timeout = timeout > 0 ? timeout : 20; self.displayName = displayName
    }

    deinit { if let control { curl_easy_cleanup(control) } }

    // MARK: - Connect

    /// Logs in, detects features (FEAT: MLSD / MLST / MFMT / MDTM / UTF8, §7.3) and the home directory.
    public func connect() async throws {
        let replies: [String]
        do {
            replies = try await controlCommand(["FEAT", "PWD"], allowFailure: true)
        } catch let e as CurlFailure where e.isCertificateProblem && tls && pinnedKey == nil {
            throw try await probeCertificate()
        }
        var feats = Set<String>()
        var inFeat = false
        for line in replies {
            if line.hasPrefix("211-") { inFeat = true; continue }
            if line.hasPrefix("211 ") { inFeat = false; continue }
            if inFeat, let word = line.trimmingCharacters(in: .whitespaces).split(separator: " ").first {
                feats.insert(word.uppercased())
            }
            if line.hasPrefix("257 "), let q1 = line.firstIndex(of: "\""), let q2 = line[line.index(after: q1)...].firstIndex(of: "\"") {
                home = String(line[line.index(after: q1)..<q2])
            }
        }
        features = feats
        log("FEAT: MLSD \(yn("MLSD")), MLST \(yn("MLST")), MFMT \(yn("MFMT")), MFCT \(yn("MFCT")), MDTM \(yn("MDTM")), UTF8 \(yn("UTF8"))")
        if !features.contains("MFMT") { log("Server does not support MFMT: modification times cannot be preserved on upload") }
    }

    private func yn(_ f: String) -> String { features.contains(f) ? "yes" : "no" }

    public func close() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if let control { curl_easy_cleanup(control); self.control = nil }
                c.resume()
            }
        }
    }

    // MARK: - FileSystem

    public func list(_ path: String) async throws -> [RemoteItem] {
        let useMLSD = features.contains("MLSD") || features.contains("MLST")   // RFC 3659: MLST implies MLSD
        let dir = path.hasSuffix("/") ? path : path + "/"
        let body = try await controlTransfer(url: url(for: dir), customRequest: useMLSD ? "MLSD" : "LIST -a")
        let text = String(data: body, encoding: .utf8) ?? String(decoding: body, as: UTF8.self)
        let lines = text.components(separatedBy: CharacterSet(charactersIn: "\r\n")).filter { !$0.isEmpty }
        return lines.compactMap { useMLSD ? Self.parseMLSD($0, dir: path) : Self.parseLIST($0, dir: path) }
    }

    public func stat(_ path: String) async throws -> RemoteItem {
        if features.contains("MLST") {
            let replies = try await controlCommand(["MLST \(path)"], pathForErrors: path)
            for line in replies where line.hasPrefix(" ") {
                if var item = Self.parseMLSD(String(line.dropFirst()), dir: RemotePath.parent(path)) {
                    item = RemoteItem(path: path, name: RemotePath.name(path), isDirectory: item.isDirectory,
                                      size: item.size, modified: item.modified)
                    return item
                }
            }
        }
        if let r = try? await controlCommand(["SIZE \(path)"]), let sizeLine = r.last(where: { $0.hasPrefix("213 ") }) {
            let size = UInt64(sizeLine.dropFirst(4).trimmingCharacters(in: .whitespaces))
            var mtime: Date?
            if let m = try? await controlCommand(["MDTM \(path)"]), let l = m.last(where: { $0.hasPrefix("213 ") }) {
                mtime = Self.parseFTPTime(String(l.dropFirst(4)))
            }
            return RemoteItem(path: path, name: RemotePath.name(path), isDirectory: false, size: size, modified: mtime)
        }
        if (try? await controlCommand(["CWD \(path)"])) != nil {
            return RemoteItem(path: path, name: RemotePath.name(path), isDirectory: true, size: nil, modified: nil)
        }
        throw NestaError.noSuchFile(path)
    }

    public func realpath(_ path: String) async throws -> String {
        if path.isEmpty || path == "." || path == "~" { return home }
        if path.hasPrefix("~/") { return RemotePath.join(home, String(path.dropFirst(2))) }
        return RemotePath.normalize(path, relativeTo: home)
    }

    public func mkdir(_ path: String) async throws { _ = try await controlCommand(["MKD \(path)"], pathForErrors: path) }

    public func remove(_ path: String, isDirectory: Bool) async throws {
        _ = try await controlCommand([isDirectory ? "RMD \(path)" : "DELE \(path)"], pathForErrors: path)
    }

    public func rename(_ from: String, to: String) async throws {
        _ = try await controlCommand(["RNFR \(from)", "RNTO \(to)"], pathForErrors: from)
    }

    public var supportsCreationTime: Bool { features.contains("MFCT") }

    /// MFCT (draft-somers-ftp-mfxx) with UTC YYYYMMDDHHMMSS. Few servers support it.
    public func setCreationDate(_ date: Date, path: String) async throws {
        guard features.contains("MFCT") else { throw NestaError.unsupported("MFCT") }
        _ = try await controlCommand(["MFCT \(Self.formatFTPTime(date)) \(path)"], pathForErrors: path)
    }

    /// MFMT with UTC YYYYMMDDHHMMSS (§7.3). Unsupported servers → warning by the caller.
    public func setModificationDate(_ date: Date, path: String) async throws {
        guard features.contains("MFMT") else { throw NestaError.unsupported("MFMT") }
        _ = try await controlCommand(["MFMT \(Self.formatFTPTime(date)) \(path)"], pathForErrors: path)
    }

    public func freeSpace(_ path: String) async -> UInt64? { nil }

    public func openRead(_ path: String, offset: UInt64) async throws -> ReadStream {
        let s = FTPStream(fs: self, url: url(for: path), upload: false, offset: offset, path: path)
        try s.start()
        return s
    }

    public func openWrite(_ path: String, offset: UInt64) async throws -> WriteStream {
        let s = FTPStream(fs: self, url: url(for: path), upload: true, offset: offset, path: path)
        try s.start()
        return s
    }

    // MARK: - curl plumbing

    func url(for path: String) -> String {
        let scheme = "ftp"
        let trailing = path.hasSuffix("/") && path != "/"
        let comps = path.split(separator: "/").map { String($0).addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#;"))) ?? String($0) }
        let h = host.contains(":") ? "[\(host)]" : host
        return "\(scheme)://\(h):\(port)/%2F" + comps.joined(separator: "/") + (trailing ? "/" : "")
    }

    /// Applies connection, login and TLS options to a handle.
    func configure(_ h: UnsafeMutableRawPointer, url: String) {
        nesta_curl_setopt_str(h, CURLOPT_URL, url)
        nesta_curl_setopt_str(h, CURLOPT_USERNAME, username)
        nesta_curl_setopt_str(h, CURLOPT_PASSWORD, password?.value ?? "")
        nesta_curl_setopt_long(h, CURLOPT_CONNECTTIMEOUT, timeout)
        nesta_curl_setopt_long(h, CURLOPT_FTP_FILEMETHOD, Int(CURLFTPMETHOD_NOCWD.rawValue))
        nesta_curl_setopt_long(h, CURLOPT_FTP_USE_EPSV, 1)          // passive mode (EPSV, then PASV)
        nesta_curl_setopt_long(h, CURLOPT_SERVER_RESPONSE_TIMEOUT, max(timeout, 30))
        nesta_curl_setopt_long(h, CURLOPT_NOSIGNAL, 1)
        nesta_curl_setopt_long(h, CURLOPT_TCP_KEEPALIVE, 1)
        if Self.verbose { nesta_curl_setopt_long(h, CURLOPT_VERBOSE, 1) }
        if tls {
            nesta_curl_setopt_long(h, CURLOPT_USE_SSL, Int(CURLUSESSL_ALL.rawValue))
            nesta_curl_setopt_long(h, CURLOPT_FTPSSLAUTH, Int(CURLFTPAUTH_TLS.rawValue))
            if let pin = pinnedKey {
                // Trusted self-signed certificate: accept only this public key.
                nesta_curl_setopt_long(h, CURLOPT_SSL_VERIFYPEER, 0)
                nesta_curl_setopt_long(h, CURLOPT_SSL_VERIFYHOST, 0)
                nesta_curl_setopt_str(h, CURLOPT_PINNEDPUBLICKEY, pin)
            } else {
                nesta_curl_setopt_long(h, CURLOPT_SSL_VERIFYPEER, verifyCertificate ? 1 : 0)
                nesta_curl_setopt_long(h, CURLOPT_SSL_VERIFYHOST, verifyCertificate ? 2 : 0)
            }
        }
    }

    private func controlHandle() -> UnsafeMutableRawPointer {
        if let control { curl_easy_reset(control); return control }
        let h = curl_easy_init()!
        control = h
        return h
    }

    /// Runs FTP commands (QUOTE) on the control connection and returns all server reply lines.
    func controlCommand(_ commands: [String], allowFailure: Bool = false, pathForErrors: String = "") async throws -> [String] {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                let h = controlHandle()
                configure(h, url: url(for: "/"))
                let collector = Collector()
                let box = Unmanaged.passRetained(collector)
                defer { box.release() }
                var list: UnsafeMutablePointer<curl_slist>?
                for c in commands { list = curl_slist_append(list, (allowFailure ? "*" : "") + c) }
                defer { curl_slist_free_all(list) }
                nesta_curl_setopt_ptr(h, CURLOPT_QUOTE, list)
                nesta_curl_setopt_long(h, CURLOPT_NOBODY, 1)
                nesta_curl_setopt_header(h, Collector.headerCallback)
                nesta_curl_setopt_ptr(h, CURLOPT_HEADERDATA, box.toOpaque())
                let rc = curl_easy_perform(h)
                let lines = collector.headerLines
                if rc == CURLE_OK || (allowFailure && rc == CURLE_QUOTE_ERROR) {
                    cont.resume(returning: lines)
                } else {
                    cont.resume(throwing: CurlFailure(code: rc, replies: lines, path: pathForErrors))
                }
            }
        }
    }

    /// Runs a listing (MLSD / LIST) on the control handle and returns the data.
    private func controlTransfer(url: String, customRequest: String) async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                let h = controlHandle()
                configure(h, url: url)
                let collector = Collector()
                let box = Unmanaged.passRetained(collector)
                defer { box.release() }
                nesta_curl_setopt_str(h, CURLOPT_CUSTOMREQUEST, customRequest)
                nesta_curl_setopt_write(h, Collector.writeCallback)
                nesta_curl_setopt_ptr(h, CURLOPT_WRITEDATA, box.toOpaque())
                nesta_curl_setopt_header(h, Collector.headerCallback)
                nesta_curl_setopt_ptr(h, CURLOPT_HEADERDATA, box.toOpaque())
                let rc = curl_easy_perform(h)
                if rc == CURLE_OK { cont.resume(returning: collector.body) }
                else { cont.resume(throwing: CurlFailure(code: rc, replies: collector.headerLines, path: url).nesta) }
            }
        }
    }

    /// Connects without verification and with throw-away credentials, only to read the certificate.
    private func probeCertificate() async throws -> Error {
        try await withCheckedThrowingContinuation { cont in
            queue.async { [self] in
                let h = curl_easy_init()!
                defer { curl_easy_cleanup(h) }
                nesta_curl_setopt_str(h, CURLOPT_URL, url(for: "/"))
                nesta_curl_setopt_str(h, CURLOPT_USERNAME, "anonymous")
                nesta_curl_setopt_str(h, CURLOPT_PASSWORD, "certificate-probe@")
                nesta_curl_setopt_long(h, CURLOPT_CONNECTTIMEOUT, timeout)
                nesta_curl_setopt_long(h, CURLOPT_USE_SSL, Int(CURLUSESSL_ALL.rawValue))
                nesta_curl_setopt_long(h, CURLOPT_SSL_VERIFYPEER, 0)
                nesta_curl_setopt_long(h, CURLOPT_SSL_VERIFYHOST, 0)
                nesta_curl_setopt_long(h, CURLOPT_CERTINFO, 1)
                nesta_curl_setopt_long(h, CURLOPT_NOBODY, 1)
                _ = curl_easy_perform(h)
                var info: UnsafeMutablePointer<curl_certinfo>?
                nesta_curl_getinfo_certinfo(h, &info)
                guard let info, info.pointee.num_of_certs > 0, let first = info.pointee.certinfo?[0] else {
                    cont.resume(returning: NestaError.handshakeFailed("certificate verification failed"))
                    return
                }
                var pem = "", subject = host
                var node: UnsafeMutablePointer<curl_slist>? = first
                while let n = node {
                    let s = String(cString: n.pointee.data)
                    if s.hasPrefix("Cert:") { pem = String(s.dropFirst(5)) }
                    if s.hasPrefix("Subject:") { subject = String(s.dropFirst(8)) }
                    node = n.pointee.next
                }
                if let pin = Self.publicKeyPin(pem: pem) {
                    cont.resume(returning: CertificateError.untrusted(pin: pin, subject: subject))
                } else {
                    cont.resume(returning: NestaError.handshakeFailed("certificate verification failed"))
                }
            }
        }
    }

    // MARK: - Parsing

    static func parseMLSD(_ line: String, dir: String) -> RemoteItem? {
        guard let sp = line.firstIndex(of: " ") else { return nil }
        let facts = line[..<sp].split(separator: ";")
        let name = String(line[line.index(after: sp)...])
        guard !name.isEmpty else { return nil }
        var type = "", size: UInt64?, modify: Date?, create: Date?
        for f in facts {
            let kv = f.split(separator: "=", maxSplits: 1)
            guard kv.count == 2 else { continue }
            switch kv[0].lowercased() {
            case "type": type = kv[1].lowercased()
            case "size", "sizd": size = UInt64(kv[1])
            case "modify": modify = parseFTPTime(String(kv[1]))
            case "create": create = parseFTPTime(String(kv[1]))
            default: break
            }
        }
        if type == "cdir" || type == "pdir" || name == "." || name == ".." { return nil }
        let isDir = type == "dir"
        let isLink = type.hasPrefix("os.unix=slink") || type.hasPrefix("os.unix=symlink")
        let base = RemotePath.name(name) == name ? name : RemotePath.name(name)
        return RemoteItem(path: RemotePath.join(dir, base), name: base, isDirectory: isDir, isSymlink: isLink,
                          size: isDir ? nil : size, modified: modify, created: create)
    }

    private static let listMonth: [String: Int] = ["jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
                                                    "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12]

    /// Unix `ls -l` style LIST line (fallback when MLSD is missing; times are approximate).
    static func parseLIST(_ line: String, dir: String) -> RemoteItem? {
        let parts = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true)
        guard parts.count >= 9, let perm = parts.first, perm.count >= 10 else { return nil }
        var name = String(parts[8])
        let kind = perm.first!
        if kind == "l", let r = name.range(of: " -> ") { name = String(name[..<r.lowerBound]) }
        if name == "." || name == ".." { return nil }
        let size = UInt64(parts[4])
        var comps = DateComponents()
        comps.timeZone = TimeZone(identifier: "UTC")
        comps.month = listMonth[parts[5].lowercased()]
        comps.day = Int(parts[6])
        if parts[7].contains(":") {
            let hm = parts[7].split(separator: ":")
            comps.hour = Int(hm[0]); comps.minute = Int(hm.count > 1 ? hm[1] : "0")
            let now = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: Date())
            comps.year = now.year
            if let m = comps.month, let nm = now.month, m > nm { comps.year = (now.year ?? 2000) - 1 }
        } else {
            comps.year = Int(parts[7])
        }
        let date = Calendar(identifier: .gregorian).date(from: comps)
        return RemoteItem(path: RemotePath.join(dir, name), name: name, isDirectory: kind == "d", isSymlink: kind == "l",
                          size: kind == "d" ? nil : size, modified: date)
    }

    static func parseFTPTime(_ s: String) -> Date? {
        let digits = s.trimmingCharacters(in: .whitespaces).prefix(14)
        guard digits.count == 14 else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss"
        return f.date(from: String(digits))
    }

    static func formatFTPTime(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMddHHmmss"
        return f.string(from: d)
    }

    // MARK: - Certificate pin (SPKI SHA-256, the format curl's PINNEDPUBLICKEY expects)

    static func publicKeyPin(pem: String) -> String? {
        let b64 = pem.components(separatedBy: .newlines).filter { !$0.hasPrefix("-----") }.joined()
        guard let der = Data(base64Encoded: b64),
              let cert = SecCertificateCreateWithData(nil, der as CFData),
              let key = SecCertificateCopyKey(cert),
              let raw = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              let attrs = SecKeyCopyAttributes(key) as? [String: Any] else { return nil }
        let type = attrs[kSecAttrKeyType as String] as? String
        let bits = attrs[kSecAttrKeySizeInBits as String] as? Int ?? 0
        var algorithm: [UInt8]
        if type == (kSecAttrKeyTypeRSA as String) {
            algorithm = DER.sequence(DER.oid([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]) + [0x05, 0x00])
        } else {
            let curve: [UInt8]
            switch bits {
            case 384: curve = [0x2B, 0x81, 0x04, 0x00, 0x22]
            case 521: curve = [0x2B, 0x81, 0x04, 0x00, 0x23]
            default: curve = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]
            }
            algorithm = DER.sequence(DER.oid([0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]) + DER.oid(curve))
        }
        let spki = DER.sequence(algorithm + DER.bitString([UInt8](raw)))
        return "sha256//" + Data(SHA256.hash(data: Data(spki))).base64EncodedString()
    }
}

enum DER {
    static func length(_ n: Int) -> [UInt8] {
        if n < 0x80 { return [UInt8(n)] }
        var bytes: [UInt8] = []
        var v = n
        while v > 0 { bytes.insert(UInt8(v & 0xff), at: 0); v >>= 8 }
        return [0x80 | UInt8(bytes.count)] + bytes
    }
    static func sequence(_ c: [UInt8]) -> [UInt8] { [0x30] + length(c.count) + c }
    static func oid(_ c: [UInt8]) -> [UInt8] { [0x06] + length(c.count) + c }
    static func bitString(_ c: [UInt8]) -> [UInt8] { [0x03] + length(c.count + 1) + [0x00] + c }
}

// MARK: - Errors

struct CurlFailure: Error {
    let code: CURLcode
    let replies: [String]
    let path: String

    var isCertificateProblem: Bool {
        [CURLE_PEER_FAILED_VERIFICATION, CURLE_SSL_CACERT_BADFILE, CURLE_SSL_CERTPROBLEM, CURLE_SSL_ISSUER_ERROR].contains(code)
            || code.rawValue == 60
    }

    var lastReply: String { replies.last(where: { $0.count >= 3 && $0.prefix(3).allSatisfy(\.isNumber) }) ?? "" }

    var nesta: NestaError {
        let reply = lastReply
        let replyCode = Int(reply.prefix(3)) ?? 0
        switch code {
        case CURLE_COULDNT_RESOLVE_HOST: return .hostNotFound(path)
        case CURLE_COULDNT_CONNECT: return .connectionFailed(String(cString: curl_easy_strerror(code)))
        case CURLE_OPERATION_TIMEDOUT: return .timeout
        case CURLE_LOGIN_DENIED: return .authenticationFailed(reply)
        case CURLE_USE_SSL_FAILED: return .handshakeFailed("server does not support AUTH TLS")
        case CURLE_SSL_PINNEDPUBKEYNOTMATCH: return .handshakeFailed("certificate changed since it was trusted")
        case CURLE_REMOTE_FILE_NOT_FOUND: return .noSuchFile(path)
        case CURLE_REMOTE_ACCESS_DENIED: return .permissionDenied(path)
        case CURLE_REMOTE_DISK_FULL: return .diskFull
        case CURLE_SEND_ERROR, CURLE_RECV_ERROR, CURLE_GOT_NOTHING, CURLE_PARTIAL_FILE, CURLE_FTP_ACCEPT_TIMEOUT:
            return .disconnected(String(cString: curl_easy_strerror(code)))
        default:
            switch replyCode {
            case 550:
                return reply.lowercased().contains("permission") || reply.lowercased().contains("denied") ? .permissionDenied(path) : .noSuchFile(path)
            case 553, 532, 530: return .permissionDenied(path)
            case 452, 552: return .diskFull
            case 421: return .disconnected(reply)
            default:
                if code == CURLE_ABORTED_BY_CALLBACK { return .cancelled }
                if isCertificateProblem { return .handshakeFailed("certificate verification failed") }
                return .protocolError("\(String(cString: curl_easy_strerror(code)))\(reply.isEmpty ? "" : " — \(reply)")")
            }
        }
    }
}


/// Collects body and server reply lines from curl callbacks.
final class Collector {
    var body = Data()
    var headerLines: [String] = []

    static let writeCallback: @convention(c) (UnsafeMutablePointer<CChar>?, Int, Int, UnsafeMutableRawPointer?) -> Int = { ptr, size, n, ud in
        guard let ptr, let ud else { return 0 }
        let c = Unmanaged<Collector>.fromOpaque(ud).takeUnretainedValue()
        c.body.append(UnsafeRawPointer(ptr).assumingMemoryBound(to: UInt8.self), count: size * n)
        return size * n
    }

    static let headerCallback: @convention(c) (UnsafeMutablePointer<CChar>?, Int, Int, UnsafeMutableRawPointer?) -> Int = { ptr, size, n, ud in
        guard let ptr, let ud else { return 0 }
        let c = Unmanaged<Collector>.fromOpaque(ud).takeUnretainedValue()
        let data = Data(bytes: ptr, count: size * n)
        let s = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        c.headerLines.append(s.trimmingCharacters(in: CharacterSet(charactersIn: "\r\n")))
        return size * n
    }
}

// MARK: - Transfer stream

/// A bounded byte pipe between a curl thread and async Swift code.
final class BytePipe: @unchecked Sendable {
    private let cond = NSCondition()
    private var chunks: [Data] = []
    private var buffered = 0
    private let capacity: Int
    private var closed = false        // producer finished
    private(set) var aborted = false  // consumer gave up

    init(capacity: Int = 1 << 20) { self.capacity = capacity }

    /// Blocks while full. Returns false if aborted.
    func push(_ d: Data) -> Bool {
        cond.lock(); defer { cond.unlock() }
        while buffered >= capacity && !aborted { cond.wait() }
        if aborted { return false }
        chunks.append(d); buffered += d.count
        cond.broadcast()
        return true
    }

    /// Blocks until data, EOF (empty) or abort (nil).
    func pop(max: Int) -> Data? {
        cond.lock(); defer { cond.unlock() }
        while chunks.isEmpty && !closed && !aborted { cond.wait() }
        if aborted { return nil }
        if chunks.isEmpty { return Data() }
        var out = Data()
        while !chunks.isEmpty && out.count < max {
            let c = chunks.removeFirst()
            let room = max - out.count
            if c.count <= room { out.append(c) } else {
                out.append(c.prefix(room))
                chunks.insert(c.dropFirst(room), at: 0)
            }
        }
        buffered -= out.count
        cond.broadcast()
        return out
    }

    func close() { cond.lock(); closed = true; cond.broadcast(); cond.unlock() }
    func abort() { cond.lock(); aborted = true; cond.broadcast(); cond.unlock() }
}

final class FTPStream: ReadStream, WriteStream, @unchecked Sendable {
    let fs: FTPFileSystem
    let url: String
    let upload: Bool
    let offset: UInt64
    let path: String
    let pipe = BytePipe()
    private var thread: Thread?
    private let done = DispatchSemaphore(value: 0)
    private var result: CURLcode = CURLE_OK
    private var replies: [String] = []
    private let collector = Collector()

    init(fs: FTPFileSystem, url: String, upload: Bool, offset: UInt64, path: String) {
        self.fs = fs; self.url = url; self.upload = upload; self.offset = offset; self.path = path
    }

    static let readCallback: @convention(c) (UnsafeMutablePointer<CChar>?, Int, Int, UnsafeMutableRawPointer?) -> Int = { ptr, size, n, ud in
        guard let ptr, let ud else { return Int(CURL_READFUNC_ABORT) }
        let s = Unmanaged<FTPStream>.fromOpaque(ud).takeUnretainedValue()
        guard let d = s.pipe.pop(max: size * n) else { return Int(CURL_READFUNC_ABORT) }
        d.withUnsafeBytes { raw in if let b = raw.baseAddress { memcpy(ptr, b, d.count) } }
        return d.count
    }

    static let writeCallback: @convention(c) (UnsafeMutablePointer<CChar>?, Int, Int, UnsafeMutableRawPointer?) -> Int = { ptr, size, n, ud in
        guard let ptr, let ud else { return 0 }
        let s = Unmanaged<FTPStream>.fromOpaque(ud).takeUnretainedValue()
        let d = Data(bytes: ptr, count: size * n)
        return s.pipe.push(d) ? size * n : 0
    }

    func start() throws {
        let me = Unmanaged.passRetained(self)   // released when the thread ends
        let t = Thread { [self] in
            let h = curl_easy_init()!
            fs.configure(h, url: url)
            var quote: UnsafeMutablePointer<curl_slist>?
            if fs.features.contains("UTF8") { quote = curl_slist_append(quote, "*OPTS UTF8 ON") }
            nesta_curl_setopt_ptr(h, CURLOPT_QUOTE, quote)
            nesta_curl_setopt_long(h, CURLOPT_TRANSFERTEXT, 0)
            if upload {
                nesta_curl_setopt_long(h, CURLOPT_UPLOAD, 1)
                nesta_curl_setopt_read(h, FTPStream.readCallback)
                nesta_curl_setopt_ptr(h, CURLOPT_READDATA, me.toOpaque())
                if offset > 0 { nesta_curl_setopt_long(h, CURLOPT_APPEND, 1) }
            } else {
                nesta_curl_setopt_write(h, FTPStream.writeCallback)
                nesta_curl_setopt_ptr(h, CURLOPT_WRITEDATA, me.toOpaque())
                if offset > 0 { nesta_curl_setopt_off(h, CURLOPT_RESUME_FROM_LARGE, curl_off_t(offset)) }
            }
            let cbox = Unmanaged.passUnretained(collector)
            nesta_curl_setopt_header(h, Collector.headerCallback)
            nesta_curl_setopt_ptr(h, CURLOPT_HEADERDATA, cbox.toOpaque())
            result = curl_easy_perform(h)
            curl_easy_cleanup(h)
            curl_slist_free_all(quote)
            replies = collector.headerLines
            if !upload { pipe.close() }
            done.signal()
            me.release()
        }
        t.name = "nesta.ftp.transfer"
        t.stackSize = 1 << 20
        thread = t
        t.start()
    }

    private var failure: NestaError? {
        if result == CURLE_OK { return nil }
        if pipe.aborted { return .cancelled }
        return CurlFailure(code: result, replies: replies, path: path).nesta
    }

    func read(max: Int) async throws -> Data {
        let d: Data? = await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: self.pipe.pop(max: max)) }
        }
        guard let d else { throw NestaError.cancelled }
        if d.isEmpty {
            await waitDone()
            if let f = failure { throw f }
        }
        return d
    }

    func write(_ data: Data) async throws {
        let ok: Bool = await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: self.pipe.push(data)) }
        }
        if !ok {
            await waitDone()
            throw failure ?? NestaError.cancelled
        }
    }

    func finish() async throws {
        pipe.close()
        await waitDone()
        if let f = failure { throw f }
    }

    func close() async {
        if !upload { pipe.abort() }
        await waitDone()
    }

    func abort() async {
        pipe.abort()
        await waitDone()
    }

    private var waited = false
    private func waitDone() async {
        if waited { return }
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            DispatchQueue.global().async { self.done.wait(); self.done.signal(); c.resume() }
        }
        waited = true
    }
}
