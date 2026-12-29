import Foundation
import Security

/// A secret value that never prints itself (keeps secrets out of logs and error messages).
public struct Secret: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
    public let value: String
    public init(_ value: String) { self.value = value }
    public var isEmpty: Bool { value.isEmpty }
    public var description: String { "<redacted>" }
    public var debugDescription: String { "<redacted>" }
}

public enum SecretKind: String, CaseIterable, Sendable {
    case password, passphrase, totpSeed
}

/// Passwords, passphrases and TOTP seeds are stored only here (§4.2, §11).
/// Service: com.nesta.ftpclient, account: "<profileID>.<kind>".
public enum Keychain {
    public static let service = "com.nesta.ftpclient"

    private static func account(_ id: UUID, _ kind: SecretKind) -> String { "\(id.uuidString).\(kind.rawValue)" }

    public static func get(_ kind: SecretKind, for id: UUID) -> Secret? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(id, kind),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data, let s = String(data: data, encoding: .utf8) else { return nil }
        return Secret(s)
    }

    @discardableResult
    public static func set(_ secret: Secret?, _ kind: SecretKind, for id: UUID) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(id, kind),
        ]
        guard let secret, !secret.isEmpty else {
            let s = SecItemDelete(base as CFDictionary)
            return s == errSecSuccess || s == errSecItemNotFound
        }
        let data = Data(secret.value.utf8)
        let status = SecItemUpdate(base as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrLabel as String] = "Nesta FTP Client (\(kind.rawValue))"
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
            return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        }
        return status == errSecSuccess
    }

    public static func deleteAll(for id: UUID) {
        for k in SecretKind.allCases { set(nil, k, for: id) }
    }
}
