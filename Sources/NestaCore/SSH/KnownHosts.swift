import Foundation

/// OpenSSH-format known_hosts in ~/Library/Application Support/NestaFTPClient/known_hosts (§3.6).
/// Lines: `host keytype base64key` or `[host]:port keytype base64key`.
public final class KnownHosts: @unchecked Sendable {
    public let url: URL
    private let lock = NSLock()

    public init(url: URL = AppPaths.supportDirectory.appendingPathComponent("known_hosts")) {
        self.url = url
    }

    static func hostField(_ host: String, _ port: Int) -> String {
        port == 22 ? host.lowercased() : "[\(host.lowercased())]:\(port)"
    }

    private func readLines() -> [String] {
        (try? String(contentsOf: url, encoding: .utf8))?.components(separatedBy: .newlines) ?? []
    }

    public func check(_ info: HostKeyInfo) -> HostKeyStatus {
        lock.lock(); defer { lock.unlock() }
        let field = Self.hostField(info.host, info.port)
        var previous: String?
        for line in readLines() {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 3, !line.hasPrefix("#") else { continue }
            let hosts = parts[0].split(separator: ",").map(String.init)
            guard hosts.contains(field) else { continue }
            if parts[1] == info.keyType {
                if parts[2] == info.keyBase64 { return .known }
                previous = Self.fingerprint(ofBase64: String(parts[2]))
            }
        }
        if let previous { return .changed(info, previousFingerprint: previous) }
        return .new(info)
    }

    /// Adds the key, replacing any previous key of the same type for this host.
    public func trust(_ info: HostKeyInfo) throws {
        lock.lock(); defer { lock.unlock() }
        let field = Self.hostField(info.host, info.port)
        var lines = readLines().filter { line in
            let parts = line.split(separator: " ")
            guard parts.count >= 3 else { return !line.isEmpty }
            return !(parts[0].split(separator: ",").map(String.init).contains(field) && parts[1] == info.keyType)
        }
        lines.append("\(field) \(info.keyType) \(info.keyBase64)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    static func fingerprint(ofBase64 b64: String) -> String {
        guard let data = Data(base64Encoded: b64) else { return "?" }
        return "SHA256:" + Data(SHA256Digest.hash(data)).base64EncodedString().replacingOccurrences(of: "=", with: "")
    }
}

import CryptoKit
enum SHA256Digest {
    static func hash(_ d: Data) -> [UInt8] { Array(SHA256.hash(data: d)) }
}

public enum AppPaths {
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("NestaFTPClient", isDirectory: true)
    }

    public static var logsDirectory: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Logs/NestaFTPClient", isDirectory: true)
    }
}
