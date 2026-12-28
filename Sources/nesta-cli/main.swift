import Foundation
import NestaCore

// nesta-cli — command-line test tool for NestaCore (Prototype A: SFTP + keyboard-interactive 2FA).
//
//   nesta-cli --host example.com --user me [--port 22] [--method password|password2fa|key|key2fa]
//             [--key ~/.ssh/id_ed25519] [--2fa none|totp|menu] [--duo-auto 1] [--compat]
//             [--ls /path] [--get /remote/file /local/dir] [--put /local/file /remote/dir]
//             [--known-hosts /path/to/file]
//
// Secrets are never passed as arguments. Set them in the environment, or the tool prompts:
//   NESTA_PASSWORD, NESTA_PASSPHRASE, NESTA_TOTP_SEED (Base32 or otpauth:// URI)

setvbuf(stdout, nil, _IONBF, 0)

var args = Array(CommandLine.arguments.dropFirst())
func opt(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    return args[i + 1]
}
func opt2(_ name: String) -> (String, String)? {
    guard let i = args.firstIndex(of: name), i + 2 < args.count else { return nil }
    return (args[i + 1], args[i + 2])
}
func flag(_ name: String) -> Bool { args.contains(name) }

guard let host = opt("--host"), let user = opt("--user") else {
    print("usage: nesta-cli --host HOST --user USER [--port N] [--method password|password2fa|key|key2fa] [--key PATH] [--2fa none|totp|menu] [--ls PATH]")
    exit(2)
}

let port = Int(opt("--port") ?? "22") ?? 22
let method: AuthMethod = {
    switch opt("--method") ?? "password" {
    case "password2fa": return .passwordTwoFactor
    case "key": return .key
    case "key2fa": return .keyTwoFactor
    default: return .password
    }
}()
let twoFA: TwoFactorType = {
    switch opt("--2fa") ?? "none" {
    case "totp": return .totp
    case "menu": return .interactiveMenu
    default: return .none
    }
}()

func secretPrompt(_ text: String) -> String {
    guard let p = getpass(text) else { return "" }
    return String(cString: p)
}

let env = ProcessInfo.processInfo.environment
var password: Secret? = env["NESTA_PASSWORD"].map(Secret.init)
if password == nil, !method.usesKey { password = Secret(secretPrompt("Password (saved-password simulation): ")) }
let passphrase: Secret? = env["NESTA_PASSPHRASE"].map(Secret.init)
let totp: TOTPGenerator? = env["NESTA_TOTP_SEED"].flatMap { TOTPGenerator(seed: $0) }
if twoFA == .totp { print(totp == nil ? "• TOTP: no seed; will ask for the code" : "• TOTP: seed loaded, codes are auto-filled") }

/// Terminal implementation of the auth UI. Prints server text verbatim.
final class TerminalInteraction: AuthInteraction, @unchecked Sendable {
    func requestInput(_ request: AuthUIRequest) async -> [String]? {
        let r = request.round
        print("── keyboard-interactive round \(r.index + 1) [kind: \(request.kind)] ──")
        if !r.name.isEmpty { print("name: \(r.name)") }
        if !r.instruction.isEmpty { print("instruction:\n\(r.instruction)") }
        if let hint = request.hint { print("hint: \(hint)") }
        var out: [String] = []
        for i in request.promptIndices {
            let p = r.prompts[i]
            if p.echo {
                print(p.text, terminator: "")
                guard let line = readLine() else { return nil }
                out.append(line)
            } else {
                out.append(secretPrompt(p.text))
            }
        }
        return out
    }

    func authEvent(_ event: AuthEvent) async {
        switch event {
        case .waiting(let t): print("• Waiting for verification… (timeout \(t)s)")
        case .answered: break
        }
    }
}

let log: @Sendable (String) -> Void = { print("  log: \($0)") }

func runFTP(tls: Bool) async -> Int32 {
    let ftp = FTPFileSystem(host: host, port: port, username: user, password: password, tls: tls,
                            verifyCertificate: !flag("--insecure"), pinnedKey: opt("--pin"), timeout: 20, displayName: host)
    ftp.log = { print("  log: \($0)") }
    do {
        print("• Connecting \(tls ? "FTPS" : "FTP") \(host):\(port)…")
        do { try await ftp.connect() }
        catch FTPFileSystem.CertificateError.untrusted(let pin, let subject) {
            print("⚠️  Untrusted certificate: \(subject)\n  pin \(pin)\n  Trust? [y/N] ", terminator: "")
            guard readLine()?.lowercased() == "y" else { return 1 }
            ftp.pinnedKey = pin
            try await ftp.connect()
        }
        print("✔ Logged in, home \(ftp.home)")
        if let path = opt("--ls") {
            for i in try await ftp.list(path).sorted(by: { $0.name < $1.name }) {
                print("  \(i.isDirectory ? "d" : "-") \(String(i.size ?? 0).padding(toLength: 12, withPad: " ", startingAt: 0)) \(i.modified.map { ISO8601DateFormatter().string(from: $0) } ?? "-")  \(i.name)")
            }
        }
        if let p = opt("--stat") { let i = try await ftp.stat(p); print("• stat \(p): dir=\(i.isDirectory) size=\(i.size ?? 0) mtime=\(i.modified.map { ISO8601DateFormatter().string(from: $0) } ?? "-")") }
        if let (remote, localDir) = opt2("--get") {
            try await copy(from: ftp, remote, to: LocalFileSystem.shared, RemotePath.join(localDir, RemotePath.name(remote)))
        }
        if let (local, remoteDir) = opt2("--put") {
            try await copy(from: LocalFileSystem.shared, local, to: ftp, RemotePath.join(remoteDir, RemotePath.name(local)))
        }
        if let d = opt("--mkdir") { try await ftp.mkdir(d); print("• mkdir \(d)") }
        if let (a, b) = opt2("--rename") { try await ftp.rename(a, to: b); print("• renamed") }
        if let d = opt("--rm") { try await ftp.remove(d, isDirectory: false); print("• removed \(d)") }
        await ftp.close()
        print("✔ Done")
        return 0
    } catch {
        print("✖ \(error.nesta.logDescription)")
        return 1
    }
}

func run() async -> Int32 {
    if let proto = opt("--proto"), proto != "sftp" { return await runFTP(tls: proto == "ftps") }
    let session = SSHSession(host: host, port: port)
    let known = KnownHosts(url: URL(fileURLWithPath: opt("--known-hosts") ?? AppPaths.supportDirectory.appendingPathComponent("known_hosts").path))
    do {
        print("• Connecting \(host):\(port)…")
        let status = try await session.connect(timeout: 20, compatibilityMode: flag("--compat"), knownHosts: known)
        switch status {
        case .known: print("• Host key: known")
        case .new(let info), .changed(let info, _):
            if case .changed(_, let prev) = status {
                print("⚠️  HOST KEY CHANGED! previous \(prev)")
            }
            print("• Host key \(info.keyType) \(info.fingerprint)")
            print("  Trust this host? [y/N] ", terminator: "")
            guard readLine()?.lowercased() == "y" else { print("✖ rejected"); return 1 }
            try known.trust(info)
        }
        let responder = KeyboardInteractiveResponder(
            password: password, twoFactor: twoFA, totp: totp, duoAutoAnswer: opt("--duo-auto"),
            interaction: TerminalInteraction())
        responder.waitTimeout = Int(opt("--wait") ?? "60") ?? 60
        try await session.authenticate(.init(username: user, method: method, password: password,
                                             keyPath: opt("--key"), passphrase: passphrase),
                                       responder: responder, log: log)
        print("✔ Authenticated")
        try await session.startSFTP { print("  log: \($0)") }
        let home = try await session.realpath(".")
        print("• Home: \(home)")
        let fs = SFTPFileSystem(session: session, displayName: host)
        if let free = await fs.freeSpace(home) { print("• Free space: \(ByteCountFormatter.string(fromByteCount: Int64(free), countStyle: .file))") }
        else { print("• Free space: — (statvfs unsupported)") }

        if let path = opt("--ls") {
            let items = try await fs.list(path).sorted { $0.name < $1.name }
            for i in items {
                let kind = i.isDirectory ? "d" : (i.isSymlink ? "l" : "-")
                print("  \(kind) \(String(i.size ?? 0).padding(toLength: 12, withPad: " ", startingAt: 0)) \(i.modified.map { ISO8601DateFormatter().string(from: $0) } ?? "-")  \(i.name)")
            }
        }
        if let (remote, localDir) = opt2("--get") {
            try await copy(from: fs, remote, to: LocalFileSystem.shared, RemotePath.join(localDir, RemotePath.name(remote)))
        }
        if let (local, remoteDir) = opt2("--put") {
            try await copy(from: LocalFileSystem.shared, local, to: fs, RemotePath.join(remoteDir, RemotePath.name(local)))
        }
        await session.disconnect()
        print("✔ Done")
        return 0
    } catch let e as NestaError {
        print("✖ \(e.logDescription)")
        await session.disconnect()
        return 1
    } catch {
        print("✖ \(error)")
        return 1
    }
}

func copy(from src: FileSystem, _ srcPath: String, to dst: FileSystem, _ dstPath: String) async throws {
    let info = try await src.stat(srcPath)
    let start = Date()
    let r = try await src.openRead(srcPath, offset: 0)
    let w = try await dst.openWrite(dstPath, offset: 0)
    var total: UInt64 = 0
    while true {
        let chunk = try await r.read(max: 256 * 1024)
        if chunk.isEmpty { break }
        try await w.write(chunk)
        total += UInt64(chunk.count)
    }
    await r.close()
    try await w.finish()
    if let m = info.modified {
        do { try await dst.setModificationDate(m, path: dstPath) } catch { print("  warning: mtime not set: \(error.nesta.logDescription)") }
    }
    let secs = max(0.001, Date().timeIntervalSince(start))
    print("• Copied \(srcPath) → \(dstPath): \(total) bytes in \(String(format: "%.2f", secs))s")
}

let sem = DispatchSemaphore(value: 0)
var code: Int32 = 0
Task { code = await run(); sem.signal() }
sem.wait()
exit(code)
