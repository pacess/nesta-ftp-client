import AppKit
import NestaCore
import SwiftUI

/// The connection state of one window (§8: each window has its own connection and auth state).
@MainActor
final class ConnectionSession: ObservableObject, AuthInteraction {
    enum State: Equatable {
        case disconnected
        case connecting
        case authenticating
        case connected(since: Date)
    }

    @Published private(set) var state: State = .disconnected
    @Published private(set) var profile: Profile?
    @Published private(set) var fs: FileSystem?
    /// Keyboard-interactive prompt waiting for the user.
    @Published var authRequest: AuthUIRequest?
    /// Server is verifying (e.g. Duo push); `Date` = when waiting started.
    @Published private(set) var waiting: (timeout: Int, since: Date)?
    /// Host key that needs a decision.
    @Published var hostKeyQuestion: HostKeyStatus?
    /// Shown after an unexpected disconnect (§4.3, §3.3).
    @Published var disconnectNotice: String?
    @Published var lastError: String?

    private var authContinuation: CheckedContinuation<[String]?, Never>?
    private var hostKeyContinuation: CheckedContinuation<Bool, Never>?
    private var sshSession: SSHSession?
    private var connectTask: Task<Void, Never>?
    private var waitTimer: Task<Void, Never>?
    private var userDisconnect = false

    var log: (LogEntry) -> Void = { _ in }
    var onConnected: (Profile) -> Void = { _ in }
    var onDisconnected: () -> Void = {}

    var isConnected: Bool { if case .connected = state { return true }; return false }
    var isBusy: Bool { state == .connecting || state == .authenticating }
    var connectedSince: Date? { if case .connected(let d) = state { return d }; return nil }

    // MARK: - Connect

    func connect(_ p: Profile) {
        guard !isBusy else { return }
        if isConnected { disconnect(silently: true) }
        profile = p
        disconnectNotice = nil
        lastError = nil
        userDisconnect = false
        state = .connecting
        connectTask = Task { await runConnect(p) }
    }

    private func runConnect(_ p: Profile) async {
        let target = "\(p.host):\(p.port)"
        log(LogEntry(action: .connect(target), result: .info, detail: "\(p.protocolKind.displayName), user \(p.username.isEmpty ? "(anonymous)" : p.username)"))
        do {
            switch p.protocolKind {
            case .sftp: try await connectSFTP(p)
            case .ftp, .ftps: try await connectFTP(p)
            }
            state = .connected(since: Date())
            log(LogEntry(action: .connect(target), result: .success))
            onConnected(p)
        } catch {
            let e = error.nesta
            await sshSession?.disconnect()
            sshSession = nil
            fs = nil
            state = .disconnected
            clearAuthUI()
            if e != .authenticationCancelled && e != .hostKeyRejected { lastError = e.localizedDescription }
            log(LogEntry(action: .connect(target), result: .failure, detail: e.logDescription))
        }
    }

    private func connectSFTP(_ p: Profile) async throws {
        let s = SSHSession(host: p.host, port: p.port)
        sshSession = s
        let known = KnownHosts()
        let timeout = p.connectTimeout > 0 ? p.connectTimeout : Pref.int(Pref.connectTimeout)
        let status = try await s.connect(timeout: timeout, compatibilityMode: p.compatibilityMode, knownHosts: known)
        switch status {
        case .known: break
        case .new(let info), .changed(let info, _):
            let accepted = await askHostKey(status)
            guard accepted else {
                log(LogEntry(action: .hostKey("\(p.host) \(info.fingerprint)"), result: .failure, detail: "Rejected by user"))
                throw NestaError.hostKeyRejected
            }
            try known.trust(info)
            log(LogEntry(action: .hostKey("\(p.host) \(info.fingerprint)"), result: .success, detail: "Trusted"))
        }
        state = .authenticating
        let responder = KeyboardInteractiveResponder(
            password: Keychain.get(.password, for: p.id),
            twoFactor: p.authMethod.usesTwoFactor ? p.twoFactor : .none,
            totp: Keychain.get(.totpSeed, for: p.id).flatMap { TOTPGenerator(seed: $0.value) },
            duoAutoAnswer: p.duoAutoAnswer,
            interaction: self)
        responder.waitTimeout = max(10, Pref.int(Pref.duoTimeout))
        let creds = SSHSession.Credentials(
            username: p.username, method: p.authMethod,
            password: Keychain.get(.password, for: p.id),
            keyPath: p.keyPath, passphrase: Keychain.get(.passphrase, for: p.id))
        let logger = self.log
        try await s.authenticate(creds, responder: responder) { msg in
            Task { @MainActor in logger(LogEntry(action: .authenticate(msg), result: .info)) }
        }
        clearAuthUI()
        log(LogEntry(action: .authenticate(p.authMethod.rawValue), result: .success))
        try await s.startSFTP { msg in
            Task { @MainActor in logger(LogEntry(action: .info(msg), result: .warning)) }
        }
        s.onDisconnect = { [weak self] err in
            Task { @MainActor in self?.handleUnexpectedDisconnect(err) }
        }
        fs = SFTPFileSystem(session: s, displayName: p.name)
    }

    private func connectFTP(_ p: Profile) async throws {
        let password = p.anonymous ? Secret("nesta@") : Keychain.get(.password, for: p.id)
        let user = p.anonymous ? "anonymous" : p.username
        let ftp = FTPFileSystem(host: p.host, port: p.port, username: user, password: password,
                                tls: p.protocolKind == .ftps, verifyCertificate: p.ftpsVerifyCertificate,
                                pinnedKey: p.ftpsPinnedKey, timeout: p.connectTimeout, displayName: p.name)
        let logger = self.log
        ftp.log = { msg in Task { @MainActor in logger(LogEntry(action: .info(msg), result: .info)) } }
        do {
            try await ftp.connect()
        } catch FTPFileSystem.CertificateError.untrusted(let pin, let subject) {
            // §3.5: self-signed certificate: let the user trust and remember it.
            guard await askTrustCertificate(subject: subject, pin: pin) else { throw NestaError.hostKeyRejected }
            var updated = p
            updated.ftpsPinnedKey = pin
            ProfileStore.shared.upsert(updated)
            profile = updated
            ftp.pinnedKey = pin
            try await ftp.connect()
        }
        fs = ftp
    }

    // MARK: - Disconnect

    func disconnect(silently: Bool = false) {
        userDisconnect = true
        connectTask?.cancel()
        sshSession?.abortSocket()
        let s = sshSession
        let ftp = fs as? FTPFileSystem
        sshSession = nil
        fs = nil
        clearAuthUI()
        if let p = profile, state != .disconnected {
            log(LogEntry(action: .disconnect("\(p.host):\(p.port)"), result: .info))
        }
        state = .disconnected
        Task { await s?.disconnect(); await ftp?.close() }
        onDisconnected()
        if !silently { disconnectNotice = nil }
    }

    func cancelConnect() {
        guard isBusy else { return }
        authContinuation?.resume(returning: nil)
        authContinuation = nil
        hostKeyContinuation?.resume(returning: false)
        hostKeyContinuation = nil
        sshSession?.abortSocket()
        connectTask?.cancel()
    }

    func reconnect() {
        guard let p = profile.flatMap({ ProfileStore.shared.profile($0.id) }) ?? profile else { return }
        connect(p)
    }

    private func handleUnexpectedDisconnect(_ err: NestaError) {
        guard isConnected, !userDisconnect, let p = profile else { return }
        log(LogEntry(action: .disconnect("\(p.host):\(p.port)"), result: .failure, detail: err.logDescription))
        sshSession = nil
        fs = nil
        state = .disconnected
        disconnectNotice = String(localized: "notice.connectionLost \(p.name)")
        onDisconnected()
    }

    /// Called by the browser when an operation reports a lost connection.
    func reportConnectionLoss(_ err: NestaError) { handleUnexpectedDisconnect(err) }

    // MARK: - AuthInteraction (called from the SSH thread)

    nonisolated func requestInput(_ request: AuthUIRequest) async -> [String]? {
        await MainActor.run { self.stopWaiting() }
        return await withCheckedContinuation { cont in
            Task { @MainActor in
                self.authContinuation = cont
                self.authRequest = request
                NSApp.requestUserAttention(.informationalRequest)
            }
        }
    }

    nonisolated func authEvent(_ event: AuthEvent) async {
        await MainActor.run {
            switch event {
            case .waiting(let t): self.startWaiting(timeout: t)
            case .answered: self.stopWaiting()
            }
        }
    }

    func submitAuth(_ answers: [String]?) {
        authRequest = nil
        authContinuation?.resume(returning: answers)
        authContinuation = nil
        if answers == nil { cancelConnect() }
    }

    private func startWaiting(timeout: Int) {
        waiting = (timeout, Date())
        waitTimer?.cancel()
        waitTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout) * 1_000_000_000)
            guard !Task.isCancelled, let self, self.waiting != nil else { return }
            self.lastError = String(localized: "auth.waiting.timedOut")
            self.log(LogEntry(action: .authenticate("verification"), result: .failure, detail: "Timed out after \(timeout)s"))
            self.cancelConnect()
        }
    }

    private func stopWaiting() {
        waiting = nil
        waitTimer?.cancel()
        waitTimer = nil
    }

    private func clearAuthUI() {
        stopWaiting()
        authRequest = nil
        authContinuation?.resume(returning: nil)
        authContinuation = nil
        hostKeyQuestion = nil
    }

    // MARK: - Host key / certificate

    private func askHostKey(_ status: HostKeyStatus) async -> Bool {
        await withCheckedContinuation { cont in
            hostKeyContinuation = cont
            hostKeyQuestion = status
        }
    }

    func answerHostKey(_ accept: Bool) {
        hostKeyQuestion = nil
        hostKeyContinuation?.resume(returning: accept)
        hostKeyContinuation = nil
    }

    private func askTrustCertificate(subject: String, pin: String) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = String(localized: "ftps.untrusted.title")
        alert.informativeText = String(localized: "ftps.untrusted.message \(subject) \(pin)")
        alert.addButton(withTitle: String(localized: "ftps.untrusted.trust"))
        alert.addButton(withTitle: String(localized: "common.cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }
}
