import CLibSSH2
import Darwin
import Foundation

/// Result of comparing the server's host key with known_hosts (§3.6).
public enum HostKeyStatus: Sendable, Equatable {
    case known
    case new(HostKeyInfo)
    case changed(HostKeyInfo, previousFingerprint: String)
}

public struct HostKeyInfo: Sendable, Equatable {
    public let host: String
    public let port: Int
    public let keyType: String       // e.g. ssh-ed25519
    public let keyBase64: String
    public let fingerprint: String   // SHA256:…
}

/// One authenticated SSH connection with one SFTP channel.
///
/// A libssh2 session is not thread-safe, so every call runs on a private serial queue. All transfers
/// share this already-authenticated connection, interleaved chunk by chunk, so batch transfers never
/// trigger 2FA again (§3.3). Each file gets its own SFTP handle.
public final class SSHSession: @unchecked Sendable {
    public let host: String
    public let port: Int
    private let queue: DispatchQueue
    private var session: OpaquePointer?
    private var sftp: OpaquePointer?
    private var sock: Int32 = -1
    private var keepAliveTimer: DispatchSourceTimer?
    private var responder: KeyboardInteractiveResponder?
    private var kbdRoundIndex = 0
    private let stateLock = NSLock()
    private var _alive = false
    private var aborted = false

    /// Called (on an arbitrary thread) when the connection drops unexpectedly.
    public var onDisconnect: (@Sendable (NestaError) -> Void)?

    public var isAlive: Bool { stateLock.lock(); defer { stateLock.unlock() }; return _alive }

    private static let libInit: Void = { libssh2_init(0) }()

    public init(host: String, port: Int) {
        _ = Self.libInit
        self.host = host
        self.port = port
        self.queue = DispatchQueue(label: "nesta.ssh.\(host):\(port)", qos: .userInitiated)
    }

    deinit {
        if let sftp { libssh2_sftp_shutdown(sftp) }
        if let session { libssh2_session_free(session) }
        if sock >= 0 { Darwin.close(sock) }
    }

    // MARK: - Queue

    private func run<T>(_ body: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async { cont.resume(with: Result { try body() }) }
        }
    }

    // MARK: - Connect & handshake

    /// Opens the TCP connection and performs the SSH handshake. Returns the host key check result;
    /// the caller must confirm `.new` / `.changed` with the user and then call `trustHostKey`.
    public func connect(timeout: Int, compatibilityMode: Bool, knownHosts: KnownHosts) async throws -> HostKeyStatus {
        try await run { [self] in
            sock = try Self.openSocket(host: host, port: port, timeout: timeout)
            let abstract = Unmanaged.passUnretained(self).toOpaque()
            guard let s = libssh2_session_init_ex(nil, nil, nil, abstract) else {
                throw NestaError.connectionFailed("libssh2_session_init failed")
            }
            session = s
            libssh2_session_set_blocking(s, 1)
            libssh2_session_set_timeout(s, timeout * 1000)
            if !compatibilityMode { applyModernAlgorithms(s) }
            if libssh2_session_handshake(s, sock) != 0 {
                throw NestaError.handshakeFailed(lastError())
            }
            stateLock.lock(); _alive = true; stateLock.unlock()
            let info = try hostKeyInfo(s)
            return knownHosts.check(info)
        }
    }

    /// §3.6: modern algorithms by default; compatibility mode leaves libssh2's full list (incl. legacy).
    private func applyModernAlgorithms(_ s: OpaquePointer) {
        let prefs: [(Int32, String)] = [
            (LIBSSH2_METHOD_KEX, "curve25519-sha256,curve25519-sha256@libssh.org,ecdh-sha2-nistp256,ecdh-sha2-nistp384,ecdh-sha2-nistp521,diffie-hellman-group-exchange-sha256,diffie-hellman-group16-sha512,diffie-hellman-group18-sha512,diffie-hellman-group14-sha256"),
            (LIBSSH2_METHOD_HOSTKEY, "ssh-ed25519,ecdsa-sha2-nistp256,ecdsa-sha2-nistp384,ecdsa-sha2-nistp521,rsa-sha2-512,rsa-sha2-256"),
            (LIBSSH2_METHOD_CRYPT_CS, "chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes192-ctr,aes128-ctr"),
            (LIBSSH2_METHOD_CRYPT_SC, "chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes192-ctr,aes128-ctr"),
            (LIBSSH2_METHOD_MAC_CS, "hmac-sha2-256-etm@openssh.com,hmac-sha2-512-etm@openssh.com,hmac-sha2-256,hmac-sha2-512"),
            (LIBSSH2_METHOD_MAC_SC, "hmac-sha2-256-etm@openssh.com,hmac-sha2-512-etm@openssh.com,hmac-sha2-256,hmac-sha2-512"),
        ]
        for (method, wanted) in prefs {
            let supported = Self.supportedAlgorithms(s, method)
            let list = wanted.split(separator: ",").map(String.init).filter { supported.isEmpty || supported.contains($0) }
            if !list.isEmpty { _ = libssh2_session_method_pref(s, method, list.joined(separator: ",")) }
        }
    }

    private static func supportedAlgorithms(_ s: OpaquePointer, _ method: Int32) -> Set<String> {
        var algs: UnsafeMutablePointer<UnsafePointer<CChar>?>?
        let n = libssh2_session_supported_algs(s, method, &algs)
        guard n > 0, let algs else { return [] }
        defer { libssh2_free(s, UnsafeMutableRawPointer(algs)) }
        return Set((0..<Int(n)).compactMap { algs[$0].map { String(cString: $0) } })
    }

    private func hostKeyInfo(_ s: OpaquePointer) throws -> HostKeyInfo {
        var len = 0
        var type: Int32 = 0
        guard let key = libssh2_session_hostkey(s, &len, &type), len > 0 else {
            throw NestaError.handshakeFailed("no host key")
        }
        let keyData = Data(bytes: key, count: len)
        var fp = "SHA256:?"
        if let hash = libssh2_hostkey_hash(s, LIBSSH2_HOSTKEY_HASH_SHA256) {
            let d = Data(bytes: hash, count: 32)
            fp = "SHA256:" + d.base64EncodedString().replacingOccurrences(of: "=", with: "")
        }
        let typeName: String
        switch type {
        case LIBSSH2_HOSTKEY_TYPE_RSA: typeName = "ssh-rsa"
        case LIBSSH2_HOSTKEY_TYPE_DSS: typeName = "ssh-dss"
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_256: typeName = "ecdsa-sha2-nistp256"
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_384: typeName = "ecdsa-sha2-nistp384"
        case LIBSSH2_HOSTKEY_TYPE_ECDSA_521: typeName = "ecdsa-sha2-nistp521"
        case LIBSSH2_HOSTKEY_TYPE_ED25519: typeName = "ssh-ed25519"
        default: typeName = "unknown"
        }
        return HostKeyInfo(host: host, port: port, keyType: typeName,
                           keyBase64: keyData.base64EncodedString(), fingerprint: fp)
    }

    // MARK: - Authentication

    public struct Credentials: Sendable {
        public var username: String
        public var method: AuthMethod
        public var password: Secret?
        public var keyPath: String?
        public var passphrase: Secret?
        public init(username: String, method: AuthMethod, password: Secret?, keyPath: String?, passphrase: Secret?) {
            self.username = username; self.method = method; self.password = password
            self.keyPath = keyPath; self.passphrase = passphrase
        }
    }

    /// Runs A1–A4 (§3.2). keyboard-interactive is handled for any number of rounds and prompts;
    /// it is also used when the server asks for the password through keyboard-interactive.
    public func authenticate(_ c: Credentials, responder: KeyboardInteractiveResponder, log: @escaping @Sendable (String) -> Void) async throws {
        var methods = try await authMethods(c.username)
        if methods.isEmpty { return }   // "none" auth accepted
        log("Server offers: \(methods.joined(separator: ","))")

        var primaryDone = false
        if c.method.usesKey {
            guard let path = c.keyPath, !path.isEmpty else { throw NestaError.keyFileUnreadable("") }
            let expanded = (path as NSString).expandingTildeInPath
            guard FileManager.default.isReadableFile(atPath: expanded) else { throw NestaError.keyFileUnreadable(path) }
            guard methods.contains("publickey") else { throw NestaError.noSupportedAuthMethod(methods.joined(separator: ",")) }
            log("Trying publickey")
            let ok = try await run { [self] in
                libssh2_userauth_publickey_fromfile_ex(session, c.username, UInt32(c.username.utf8.count),
                                                       nil, expanded, c.passphrase?.value) == 0
            }
            if try await isAuthenticated() { return }
            methods = try await authMethods(c.username)
            primaryDone = ok || !methods.contains("publickey")
            if !primaryDone { throw NestaError.authenticationFailed("publickey rejected") }
            log("Public key accepted; server requires more: \(methods.joined(separator: ","))")
        } else if methods.contains("password"), !methods.contains("keyboard-interactive"), let pw = c.password, !pw.isEmpty {
            // Like OpenSSH, prefer keyboard-interactive when offered (the responder fills in the saved password).
            // A rejected "password" attempt first can make PAM-based 2FA servers drop the connection after login.
            log("Trying password")
            _ = try await run { [self] in
                libssh2_userauth_password_ex(session, c.username, UInt32(c.username.utf8.count),
                                             pw.value, UInt32(pw.value.utf8.count), nil)
            }
            if try await isAuthenticated() { return }
            methods = try await authMethods(c.username)
            if methods.contains("password") && !methods.contains("keyboard-interactive") {
                throw NestaError.authenticationFailed("password rejected")
            }
            primaryDone = !methods.contains("password")
            if primaryDone { log("Password accepted; server requires more: \(methods.joined(separator: ","))") }
        }

        guard methods.contains("keyboard-interactive") else {
            throw primaryDone ? NestaError.noSupportedAuthMethod(methods.joined(separator: ","))
                : NestaError.authenticationFailed("no usable method")
        }

        // keyboard-interactive (2FA, or the password itself). One automatic retry with the next TOTP code.
        for attempt in 1...3 {
            log("Trying keyboard-interactive" + (attempt > 1 ? " (retry \(attempt - 1))" : ""))
            try await keyboardInteractive(c.username, responder: responder)
            if try await isAuthenticated() { return }
            if responder.cancelled { throw NestaError.authenticationCancelled }
            if !responder.canRetryTOTP { break }
        }
        if responder.cancelled { throw NestaError.authenticationCancelled }
        throw NestaError.authenticationFailed("keyboard-interactive rejected")
    }

    private func authMethods(_ user: String) async throws -> [String] {
        try await run { [self] in
            guard let list = libssh2_userauth_list(session, user, UInt32(user.utf8.count)) else {
                if libssh2_userauth_authenticated(session) != 0 { return [] }
                throw mapSessionError()
            }
            return String(cString: list).split(separator: ",").map(String.init)
        }
    }

    private func isAuthenticated() async throws -> Bool {
        try await run { [self] in libssh2_userauth_authenticated(session) != 0 }
    }

    private func keyboardInteractive(_ user: String, responder: KeyboardInteractiveResponder) async throws {
        try await run { [self] in
            self.responder = responder
            kbdRoundIndex = 0
            // Allow time for Duo push approval while waiting for the server.
            libssh2_session_set_timeout(session, max(responder.waitTimeout, 10) * 1000)
            defer {
                self.responder = nil
                libssh2_session_set_timeout(session, 30_000)
            }
            let rc = libssh2_userauth_keyboard_interactive_ex(session, user, UInt32(user.utf8.count)) {
                name, nameLen, instruction, instrLen, numPrompts, prompts, responses, abstract in
                guard let abstract, let ptr = abstract.pointee else { return }
                let me = Unmanaged<SSHSession>.fromOpaque(ptr).takeUnretainedValue()
                func str(_ p: UnsafePointer<CChar>?, _ n: Int32) -> String {
                    guard let p, n > 0 else { return "" }
                    return String(decoding: UnsafeRawBufferPointer(start: p, count: Int(n)), as: UTF8.self)
                }
                var list: [KbdPrompt] = []
                for i in 0..<Int(numPrompts) {
                    guard let pr = prompts?[i] else { continue }
                    let text = pr.text.map { String(decoding: UnsafeBufferPointer(start: $0, count: pr.length), as: UTF8.self) } ?? ""
                    list.append(KbdPrompt(text: text, echo: pr.echo != 0))
                }
                let round = KbdRound(name: str(name, nameLen), instruction: str(instruction, instrLen),
                                     prompts: list, index: me.kbdRoundIndex)
                me.kbdRoundIndex += 1
                let answers = me.responder?.respondBlocking(round)
                for i in 0..<Int(numPrompts) {
                    let a = (answers != nil && i < answers!.count) ? answers![i] : ""
                    let bytes = Array(a.utf8)
                    let buf = malloc(bytes.count + 1)!.assumingMemoryBound(to: CChar.self)
                    bytes.withUnsafeBufferPointer { b in
                        b.baseAddress.map { memcpy(buf, $0, bytes.count) }
                    }
                    buf[bytes.count] = 0
                    responses?[i].text = buf
                    responses?[i].length = UInt32(bytes.count)
                }
                if answers == nil { me.abortSocket() }   // user cancelled: abort the blocking call
            }
            if rc != 0 && aborted { throw NestaError.authenticationCancelled }
            if rc == LIBSSH2_ERROR_TIMEOUT { throw NestaError.timeout }
            if rc == LIBSSH2_ERROR_SOCKET_DISCONNECT || rc == LIBSSH2_ERROR_SOCKET_RECV || rc == LIBSSH2_ERROR_SOCKET_SEND {
                throw NestaError.disconnected(lastError())
            }
        }
    }

    // MARK: - SFTP

    /// Starts the SFTP subsystem. libssh2 replaces the server's reason for refusing the channel with a
    /// generic "Unable to startup channel", so on failure we open a plain session channel to learn the real
    /// reason (and retry once if that works, for servers that refuse the first channel right after auth).
    public func startSFTP(log: @escaping @Sendable (String) -> Void = { _ in }) async throws {
        try await run { [self] in
            var s = libssh2_sftp_init(session)
            if s == nil {
                let first = "\(lastError()) [libssh2 \(libssh2_session_last_errno(session))]"
                log("SFTP subsystem failed: \(first)")
                let type = "session"
                if let ch = libssh2_channel_open_ex(session, type, UInt32(type.utf8.count),
                                                    2 * 1024 * 1024, 32768, nil, 0) {
                    let sub = "sftp"
                    let rc = libssh2_channel_process_startup(ch, "subsystem", 9, sub, UInt32(sub.utf8.count))
                    let subError = rc == 0 ? "" : "\(lastError()) [libssh2 \(rc)]"
                    libssh2_channel_close(ch)
                    libssh2_channel_free(ch)
                    if rc != 0 {
                        log("Session channel opens, but the server refuses the sftp subsystem: \(subError)")
                        throw NestaError.protocolError("The server does not allow SFTP for this account (sftp subsystem refused: \(subError))")
                    }
                    log("Session channel and sftp subsystem accepted on probe; retrying SFTP")
                    usleep(300_000)
                    s = libssh2_sftp_init(session)
                    if s == nil { log("SFTP retry failed: \(lastError()) [libssh2 \(libssh2_session_last_errno(session))]") }
                } else {
                    let errno = libssh2_session_last_errno(session)
                    let reason = errno == LIBSSH2_ERROR_SOCKET_RECV || errno == LIBSSH2_ERROR_SOCKET_DISCONNECT
                        ? "the server closed the connection [libssh2 \(errno)]" : "\(lastError()) [libssh2 \(errno)]"
                    log("Server refused to open a session channel: \(reason)")
                    throw NestaError.protocolError("The server refused to open a session after sign-in: \(reason)")
                }
            }
            guard let s else { throw mapSessionError() }
            sftp = s
            libssh2_keepalive_config(session, 1, 15)
            startKeepAlive()
        }
    }

    private func startKeepAlive() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 15, repeating: 15)
        t.setEventHandler { [weak self] in
            guard let self, let s = self.session, self.isAlive else { return }
            var next: Int32 = 0
            if libssh2_keepalive_send(s, &next) != 0 { self.markDead(.disconnected(self.lastError())) }
        }
        t.resume()
        keepAliveTimer = t
    }

    public func list(_ path: String) async throws -> [RemoteItem] {
        try await run { [self] in
            let sftp = try requireSFTP()
            guard let h = libssh2_sftp_open_ex(sftp, path, UInt32(path.utf8.count), 0, 0, LIBSSH2_SFTP_OPENDIR) else {
                throw mapSFTPError(path)
            }
            defer { libssh2_sftp_close_handle(h) }
            var items: [RemoteItem] = []
            let bufSize = 4096
            let name = UnsafeMutablePointer<CChar>.allocate(capacity: bufSize)
            let longEntry = UnsafeMutablePointer<CChar>.allocate(capacity: bufSize)
            defer { name.deallocate(); longEntry.deallocate() }
            while true {
                var attrs = LIBSSH2_SFTP_ATTRIBUTES()
                let n = libssh2_sftp_readdir_ex(h, name, bufSize, longEntry, bufSize, &attrs)
                if n == 0 { break }
                if n < 0 { throw mapSFTPError(path) }
                let entry = Self.decodeName(name, Int(n))
                if entry == "." || entry == ".." { continue }
                let full = path.hasSuffix("/") ? path + entry : path + "/" + entry
                var item = Self.item(full, entry, attrs)
                if item.isSymlink {   // resolve the target type so linked folders can be opened
                    var t = LIBSSH2_SFTP_ATTRIBUTES()
                    if libssh2_sftp_stat_ex(sftp, full, UInt32(full.utf8.count), LIBSSH2_SFTP_STAT, &t) == 0 {
                        let resolved = Self.item(full, entry, t)
                        item = RemoteItem(path: full, name: entry, isDirectory: resolved.isDirectory, isSymlink: true,
                                          size: resolved.size, modified: resolved.modified, permissions: resolved.permissions)
                    }
                }
                items.append(item)
            }
            return items
        }
    }

    public func stat(_ path: String) async throws -> RemoteItem {
        try await run { [self] in
            let sftp = try requireSFTP()
            var a = LIBSSH2_SFTP_ATTRIBUTES()
            guard libssh2_sftp_stat_ex(sftp, path, UInt32(path.utf8.count), LIBSSH2_SFTP_STAT, &a) == 0 else {
                throw mapSFTPError(path)
            }
            return Self.item(path, RemotePath.name(path), a)
        }
    }

    public func realpath(_ path: String) async throws -> String {
        try await run { [self] in
            let sftp = try requireSFTP()
            let cap = 4096
            let buf = UnsafeMutablePointer<CChar>.allocate(capacity: cap)
            defer { buf.deallocate() }
            let n = libssh2_sftp_symlink_ex(sftp, path, UInt32(path.utf8.count), buf, UInt32(cap), LIBSSH2_SFTP_REALPATH)
            guard n > 0 else { throw mapSFTPError(path) }
            return Self.decodeName(buf, Int(n))
        }
    }

    public func mkdir(_ path: String) async throws {
        try await run { [self] in
            let sftp = try requireSFTP()
            if libssh2_sftp_mkdir_ex(sftp, path, UInt32(path.utf8.count), 0o755) != 0 { throw mapSFTPError(path) }
        }
    }

    public func remove(_ path: String, isDirectory: Bool) async throws {
        try await run { [self] in
            let sftp = try requireSFTP()
            let rc = isDirectory ? libssh2_sftp_rmdir_ex(sftp, path, UInt32(path.utf8.count))
                : libssh2_sftp_unlink_ex(sftp, path, UInt32(path.utf8.count))
            if rc != 0 { throw mapSFTPError(path) }
        }
    }

    public func rename(_ from: String, to: String) async throws {
        try await run { [self] in
            let sftp = try requireSFTP()
            let flags = Int(LIBSSH2_SFTP_RENAME_OVERWRITE | LIBSSH2_SFTP_RENAME_ATOMIC | LIBSSH2_SFTP_RENAME_NATIVE)
            if libssh2_sftp_rename_ex(sftp, from, UInt32(from.utf8.count), to, UInt32(to.utf8.count), flags) != 0 {
                throw mapSFTPError(from)
            }
        }
    }

    /// §7.3: setstat atime + mtime after the file is closed.
    public func setModificationDate(_ date: Date, path: String) async throws {
        try await run { [self] in
            let sftp = try requireSFTP()
            var a = LIBSSH2_SFTP_ATTRIBUTES()
            a.flags = UInt(LIBSSH2_SFTP_ATTR_ACMODTIME)
            let t = UInt(max(0, date.timeIntervalSince1970.rounded(.down)))
            a.atime = t
            a.mtime = t
            if libssh2_sftp_stat_ex(sftp, path, UInt32(path.utf8.count), LIBSSH2_SFTP_SETSTAT, &a) != 0 {
                throw mapSFTPError(path)
            }
        }
    }

    /// statvfs@openssh.com; nil if unsupported (§5.3).
    public func freeSpace(_ path: String) async -> UInt64? {
        try? await run { [self] () -> UInt64? in
            guard let sftp else { return nil }
            var st = LIBSSH2_SFTP_STATVFS()
            guard libssh2_sftp_statvfs(sftp, path, path.utf8.count, &st) == 0 else { return nil }
            return st.f_bavail * (st.f_frsize > 0 ? st.f_frsize : st.f_bsize)
        }
    }

    public func openRead(_ path: String, offset: UInt64) async throws -> SFTPStream {
        try await run { [self] in
            let sftp = try requireSFTP()
            guard let h = libssh2_sftp_open_ex(sftp, path, UInt32(path.utf8.count), UInt(LIBSSH2_FXF_READ), 0, LIBSSH2_SFTP_OPENFILE) else {
                throw mapSFTPError(path)
            }
            if offset > 0 { libssh2_sftp_seek64(h, offset) }
            return SFTPStream(session: self, handle: h, path: path)
        }
    }

    public func openWrite(_ path: String, offset: UInt64) async throws -> SFTPStream {
        try await run { [self] in
            let sftp = try requireSFTP()
            var flags = LIBSSH2_FXF_WRITE | LIBSSH2_FXF_CREAT
            if offset == 0 { flags |= LIBSSH2_FXF_TRUNC }
            guard let h = libssh2_sftp_open_ex(sftp, path, UInt32(path.utf8.count), UInt(flags), 0o644, LIBSSH2_SFTP_OPENFILE) else {
                throw mapSFTPError(path)
            }
            if offset > 0 { libssh2_sftp_seek64(h, offset) }
            return SFTPStream(session: self, handle: h, path: path)
        }
    }

    func read(_ h: OpaquePointer, max: Int, path: String) async throws -> Data {
        try await run { [self] in
            _ = try requireSFTP()
            var data = Data(count: max)
            let n = data.withUnsafeMutableBytes { libssh2_sftp_read(h, $0.baseAddress!.assumingMemoryBound(to: CChar.self), max) }
            if n < 0 { throw mapSFTPError(path) }
            data.count = n
            return data
        }
    }

    func write(_ h: OpaquePointer, _ data: Data, path: String) async throws {
        try await run { [self] in
            _ = try requireSFTP()
            try data.withUnsafeBytes { raw in
                var off = 0
                while off < raw.count {
                    let n = libssh2_sftp_write(h, raw.baseAddress!.assumingMemoryBound(to: CChar.self) + off, raw.count - off)
                    if n < 0 { throw mapSFTPError(path) }
                    off += n
                }
            }
        }
    }

    func closeHandle(_ h: OpaquePointer) async throws {
        try await run { [self] in
            if libssh2_sftp_close_handle(h) != 0, isAlive { throw mapSFTPError("") }
        }
    }

    // MARK: - Disconnect

    /// Aborts any blocking call immediately (cancel during Duo wait, user disconnect).
    public func abortSocket() {
        stateLock.lock(); aborted = true; stateLock.unlock()
        if sock >= 0 { shutdown(sock, SHUT_RDWR) }
    }

    public func disconnect() async {
        keepAliveTimer?.cancel()
        let wasAlive = isAlive
        stateLock.lock(); _alive = false; stateLock.unlock()
        try? await run { [self] in
            if let sftp { libssh2_sftp_shutdown(sftp); self.sftp = nil }
            if let session {
                if wasAlive { libssh2_session_disconnect_ex(session, SSH_DISCONNECT_BY_APPLICATION, "bye", "") }
                libssh2_session_free(session); self.session = nil
            }
            if sock >= 0 { Darwin.close(sock); sock = -1 }
        }
    }

    private func markDead(_ error: NestaError) {
        stateLock.lock()
        let was = _alive
        _alive = false
        stateLock.unlock()
        keepAliveTimer?.cancel()
        if was { onDisconnect?(error) }
    }

    // MARK: - Helpers

    private func requireSFTP() throws -> OpaquePointer {
        guard isAlive, let sftp else { throw NestaError.notConnected }
        return sftp
    }

    private func lastError() -> String {
        guard let session else { return "no session" }
        var msg: UnsafeMutablePointer<CChar>?
        var len: Int32 = 0
        libssh2_session_last_error(session, &msg, &len, 0)
        return msg.map { String(cString: $0) } ?? "unknown"
    }

    private func mapSessionError() -> NestaError {
        guard let session else { return .notConnected }
        let code = libssh2_session_last_errno(session)
        switch code {
        case LIBSSH2_ERROR_TIMEOUT:
            markDead(.timeout); return .timeout
        case LIBSSH2_ERROR_SOCKET_DISCONNECT, LIBSSH2_ERROR_SOCKET_RECV, LIBSSH2_ERROR_SOCKET_SEND, LIBSSH2_ERROR_SOCKET_TIMEOUT:
            let e = NestaError.disconnected(lastError()); markDead(e); return e
        default:
            return .protocolError(lastError())
        }
    }

    private func mapSFTPError(_ path: String) -> NestaError {
        guard let session else { return .notConnected }
        let code = libssh2_session_last_errno(session)
        guard code == LIBSSH2_ERROR_SFTP_PROTOCOL, let sftp else { return mapSessionError() }
        switch libssh2_sftp_last_error(sftp) {
        case LIBSSH2_FX_NO_SUCH_FILE, LIBSSH2_FX_NO_SUCH_PATH, LIBSSH2_FX_NOT_A_DIRECTORY: return .noSuchFile(path)
        case LIBSSH2_FX_PERMISSION_DENIED, LIBSSH2_FX_WRITE_PROTECT: return .permissionDenied(path)
        case LIBSSH2_FX_FILE_ALREADY_EXISTS, LIBSSH2_FX_DIR_NOT_EMPTY: return .fileExists(path)
        case LIBSSH2_FX_NO_SPACE_ON_FILESYSTEM, LIBSSH2_FX_QUOTA_EXCEEDED: return .diskFull
        case LIBSSH2_FX_OP_UNSUPPORTED: return .unsupported(path)
        case LIBSSH2_FX_CONNECTION_LOST, LIBSSH2_FX_NO_CONNECTION:
            let e = NestaError.disconnected("SFTP connection lost"); markDead(e); return e
        default: return .protocolError("SFTP error \(libssh2_sftp_last_error(sftp)) (\(path))")
        }
    }

    /// Server file names are bytes; decode as UTF-8, falling back to Latin-1 so nothing is lost.
    static func decodeName(_ p: UnsafePointer<CChar>, _ n: Int) -> String {
        let data = Data(bytes: p, count: n)
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? "?"
    }

    static func item(_ path: String, _ name: String, _ a: LIBSSH2_SFTP_ATTRIBUTES) -> RemoteItem {
        let hasPerm = a.flags & UInt(LIBSSH2_SFTP_ATTR_PERMISSIONS) != 0
        let type = hasPerm ? (a.permissions & UInt(LIBSSH2_SFTP_S_IFMT)) : 0
        let isDir = type == UInt(LIBSSH2_SFTP_S_IFDIR)
        let isLink = type == UInt(LIBSSH2_SFTP_S_IFLNK)
        let size: UInt64? = (a.flags & UInt(LIBSSH2_SFTP_ATTR_SIZE) != 0 && !isDir) ? a.filesize : nil
        let mtime: Date? = a.flags & UInt(LIBSSH2_SFTP_ATTR_ACMODTIME) != 0 ? Date(timeIntervalSince1970: TimeInterval(a.mtime)) : nil
        return RemoteItem(path: path, name: name, isDirectory: isDir, isSymlink: isLink, size: size,
                          modified: mtime, permissions: hasPerm ? UInt32(a.permissions & 0o7777) : nil)
    }

    static func openSocket(host: String, port: Int, timeout: Int) throws -> Int32 {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, String(port), &hints, &res) == 0, let first = res else {
            throw NestaError.hostNotFound(host)
        }
        defer { freeaddrinfo(res) }
        var lastError = "unreachable"
        var p: UnsafeMutablePointer<addrinfo>? = first
        while let ai = p {
            p = ai.pointee.ai_next
            let fd = socket(ai.pointee.ai_family, ai.pointee.ai_socktype, ai.pointee.ai_protocol)
            if fd < 0 { continue }
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &one, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))
            let flags = fcntl(fd, F_GETFL, 0)
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
            var rc = Darwin.connect(fd, ai.pointee.ai_addr, ai.pointee.ai_addrlen)
            if rc != 0 && errno == EINPROGRESS {
                var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                rc = poll(&pfd, 1, Int32(timeout * 1000))
                if rc == 0 { Darwin.close(fd); lastError = "timeout"; continue }
                var err: Int32 = 0
                var len = socklen_t(MemoryLayout<Int32>.size)
                getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
                rc = err == 0 ? 0 : -1
                if err != 0 { lastError = String(cString: strerror(err)) }
            } else if rc != 0 {
                lastError = String(cString: strerror(errno))
            }
            if rc == 0 {
                _ = fcntl(fd, F_SETFL, flags)   // back to blocking for libssh2
                return fd
            }
            Darwin.close(fd)
        }
        if lastError == "timeout" { throw NestaError.timeout }
        throw NestaError.connectionFailed(lastError)
    }
}

/// An open SFTP file handle; reads/writes are serialised on the session queue.
public final class SFTPStream: ReadStream, WriteStream, @unchecked Sendable {
    private let session: SSHSession
    private var handle: OpaquePointer?
    private let path: String

    init(session: SSHSession, handle: OpaquePointer, path: String) {
        self.session = session; self.handle = handle; self.path = path
    }

    public func read(max: Int) async throws -> Data {
        guard let handle else { return Data() }
        return try await session.read(handle, max: max, path: path)
    }

    public func write(_ data: Data) async throws {
        guard let handle else { throw NestaError.notConnected }
        try await session.write(handle, data, path: path)
    }

    public func close() async {
        guard let h = handle else { return }
        handle = nil
        try? await session.closeHandle(h)
    }

    public func finish() async throws {
        guard let h = handle else { return }
        handle = nil
        try await session.closeHandle(h)
    }

    public func abort() async { await close() }
}
