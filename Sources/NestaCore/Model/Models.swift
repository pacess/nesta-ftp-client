import Foundation

public enum ProtocolKind: String, Codable, CaseIterable, Sendable {
    case sftp, ftp, ftps

    public var defaultPort: Int { self == .sftp ? 22 : 21 }
    public var displayName: String { rawValue.uppercased() }
    public var isEncrypted: Bool { self != .ftp }
}

/// §3.2: A1 password, A2 password + 2FA, A3 key, A4 key + 2FA.
public enum AuthMethod: String, Codable, CaseIterable, Sendable {
    case password, passwordTwoFactor, key, keyTwoFactor

    public var usesKey: Bool { self == .key || self == .keyTwoFactor }
    public var usesTwoFactor: Bool { self == .passwordTwoFactor || self == .keyTwoFactor }
}

public enum TwoFactorType: String, Codable, CaseIterable, Sendable {
    case none, totp, interactiveMenu
}

public struct ProfileColor: Codable, Hashable, Sendable {
    /// A preset name (red, orange, …) or nil for a custom colour.
    public var preset: String?
    public var red: Double, green: Double, blue: Double

    public init(preset: String? = nil, red: Double, green: Double, blue: Double) {
        self.preset = preset; self.red = red; self.green = green; self.blue = blue
    }
}

/// Non-sensitive profile data, stored as JSON. Secrets live in the Keychain only (§4.2).
public struct Profile: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var protocolKind: ProtocolKind
    public var port: Int
    public var username: String
    public var anonymous: Bool
    public var authMethod: AuthMethod
    public var keyPath: String
    public var twoFactor: TwoFactorType
    public var duoAutoAnswer: String?
    public var defaultRemotePath: String
    public var defaultLocalPath: String
    public var color: ProfileColor
    public var compatibilityMode: Bool
    public var ftpsVerifyCertificate: Bool
    /// SHA-256 of a self-signed certificate's public key the user chose to trust (FTPS).
    public var ftpsPinnedKey: String?
    public var connectTimeout: Int

    public init(id: UUID = UUID(), name: String = "", host: String = "", protocolKind: ProtocolKind = .sftp,
                port: Int = 22, username: String = "", anonymous: Bool = false,
                authMethod: AuthMethod = .password, keyPath: String = "", twoFactor: TwoFactorType = .none,
                duoAutoAnswer: String? = nil, defaultRemotePath: String = "", defaultLocalPath: String = "",
                color: ProfileColor = ProfileColor(preset: "blue", red: 0.16, green: 0.45, blue: 0.90),
                compatibilityMode: Bool = false, ftpsVerifyCertificate: Bool = true,
                ftpsPinnedKey: String? = nil, connectTimeout: Int = 20) {
        self.id = id; self.name = name; self.host = host; self.protocolKind = protocolKind; self.port = port
        self.username = username; self.anonymous = anonymous; self.authMethod = authMethod; self.keyPath = keyPath
        self.twoFactor = twoFactor; self.duoAutoAnswer = duoAutoAnswer; self.defaultRemotePath = defaultRemotePath
        self.defaultLocalPath = defaultLocalPath; self.color = color; self.compatibilityMode = compatibilityMode
        self.ftpsVerifyCertificate = ftpsVerifyCertificate; self.ftpsPinnedKey = ftpsPinnedKey
        self.connectTimeout = connectTimeout
    }

    public init(from decoder: Decoder) throws {
        // Tolerant decoding so future fields never break older files.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Profile()
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? d.name
        host = try c.decodeIfPresent(String.self, forKey: .host) ?? d.host
        protocolKind = try c.decodeIfPresent(ProtocolKind.self, forKey: .protocolKind) ?? d.protocolKind
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? protocolKind.defaultPort
        username = try c.decodeIfPresent(String.self, forKey: .username) ?? d.username
        anonymous = try c.decodeIfPresent(Bool.self, forKey: .anonymous) ?? false
        authMethod = try c.decodeIfPresent(AuthMethod.self, forKey: .authMethod) ?? d.authMethod
        keyPath = try c.decodeIfPresent(String.self, forKey: .keyPath) ?? ""
        twoFactor = try c.decodeIfPresent(TwoFactorType.self, forKey: .twoFactor) ?? .none
        duoAutoAnswer = try c.decodeIfPresent(String.self, forKey: .duoAutoAnswer)
        defaultRemotePath = try c.decodeIfPresent(String.self, forKey: .defaultRemotePath) ?? ""
        defaultLocalPath = try c.decodeIfPresent(String.self, forKey: .defaultLocalPath) ?? ""
        color = try c.decodeIfPresent(ProfileColor.self, forKey: .color) ?? d.color
        compatibilityMode = try c.decodeIfPresent(Bool.self, forKey: .compatibilityMode) ?? false
        ftpsVerifyCertificate = try c.decodeIfPresent(Bool.self, forKey: .ftpsVerifyCertificate) ?? true
        ftpsPinnedKey = try c.decodeIfPresent(String.self, forKey: .ftpsPinnedKey)
        connectTimeout = try c.decodeIfPresent(Int.self, forKey: .connectTimeout) ?? 20
    }
}

/// §6. Server path is bound to a profile; local-only bookmarks may be global (profileID == nil).
public struct Bookmark: Codable, Identifiable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var localPath: String?
    public var remotePath: String?
    public var profileID: UUID?

    public init(id: UUID = UUID(), name: String, localPath: String?, remotePath: String?, profileID: UUID?) {
        self.id = id; self.name = name; self.localPath = localPath; self.remotePath = remotePath; self.profileID = profileID
    }
}

/// One directory entry on any file system.
public struct RemoteItem: Identifiable, Hashable, Sendable {
    public let path: String
    public let name: String
    public let isDirectory: Bool
    public let isSymlink: Bool
    public let size: UInt64?
    public let modified: Date?
    public let permissions: UInt32?
    /// Creation (birth) date when the file system reports it: local disk, FTP MLSD "create". SFTP v3 has none.
    public let created: Date?

    public var id: String { path }
    public var isHidden: Bool { name.hasPrefix(".") }

    public init(path: String, name: String, isDirectory: Bool, isSymlink: Bool = false,
                size: UInt64?, modified: Date?, permissions: UInt32? = nil, created: Date? = nil) {
        self.path = path; self.name = name; self.isDirectory = isDirectory; self.isSymlink = isSymlink
        self.size = size; self.modified = modified; self.permissions = permissions; self.created = created
    }

    /// The same item under another path/name (keeps all metadata).
    public func renamed(path: String, name: String) -> RemoteItem {
        RemoteItem(path: path, name: name, isDirectory: isDirectory, isSymlink: isSymlink, size: size,
                   modified: modified, permissions: permissions, created: created)
    }
}

public enum RemotePath {
    /// Joins a directory and a name. Names are normalised to NFC so files from macOS (often NFD)
    /// do not end up with different byte sequences on the server (§10).
    public static func join(_ dir: String, _ name: String) -> String {
        let n = name.precomposedStringWithCanonicalMapping
        if dir.isEmpty || dir == "/" { return "/" + n }
        return dir.hasSuffix("/") ? dir + n : dir + "/" + n
    }

    public static func parent(_ path: String) -> String {
        let p = (path as NSString).deletingLastPathComponent
        return p.isEmpty ? "/" : p
    }

    public static func name(_ path: String) -> String { (path as NSString).lastPathComponent }

    public static func normalize(_ raw: String, relativeTo base: String) -> String {
        var p = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if p.isEmpty { return base }
        if p.hasPrefix("~") { return p }   // server resolves
        if !p.hasPrefix("/") { p = join(base, p) }
        p = (p as NSString).standardizingPath
        return p.isEmpty ? "/" : p
    }
}
