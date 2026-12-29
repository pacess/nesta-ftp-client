import CryptoKit
import Foundation

/// RFC 6238 TOTP (§3.4). Defaults: SHA-1, 6 digits, 30 seconds.
public struct TOTPGenerator: Sendable, Equatable {
    public enum Algorithm: String, Sendable, Equatable { case sha1 = "SHA1", sha256 = "SHA256", sha512 = "SHA512" }

    public let secret: Data
    public let digits: Int
    public let period: Int
    public let algorithm: Algorithm

    public init(secret: Data, digits: Int = 6, period: Int = 30, algorithm: Algorithm = .sha1) {
        self.secret = secret
        self.digits = (6...10).contains(digits) ? digits : 6
        self.period = period > 0 ? period : 30
        self.algorithm = algorithm
    }

    /// Accepts a Base32 secret or an `otpauth://totp/...` URI. Returns nil when invalid.
    public init?(seed: String) {
        let s = seed.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("otpauth://") {
            guard let comps = URLComponents(string: s), comps.host?.lowercased() == "totp" else { return nil }
            var q: [String: String] = [:]
            for item in comps.queryItems ?? [] { q[item.name.lowercased()] = item.value ?? "" }
            guard let raw = q["secret"], let data = Base32.decode(raw), !data.isEmpty else { return nil }
            self.init(secret: data,
                      digits: Int(q["digits"] ?? "") ?? 6,
                      period: Int(q["period"] ?? "") ?? 30,
                      algorithm: Algorithm(rawValue: (q["algorithm"] ?? "SHA1").uppercased()) ?? .sha1)
        } else {
            guard let data = Base32.decode(s), !data.isEmpty else { return nil }
            self.init(secret: data)
        }
    }

    public func counter(at date: Date) -> UInt64 { UInt64(max(0, date.timeIntervalSince1970)) / UInt64(period) }

    public func code(at date: Date = Date()) -> String { code(counter: counter(at: date)) }

    public func code(counter: UInt64) -> String {
        var c = counter.bigEndian
        let msg = Data(bytes: &c, count: 8)
        let key = SymmetricKey(data: secret)
        let mac: Data
        switch algorithm {
        case .sha1: mac = Data(HMAC<Insecure.SHA1>.authenticationCode(for: msg, using: key))
        case .sha256: mac = Data(HMAC<SHA256>.authenticationCode(for: msg, using: key))
        case .sha512: mac = Data(HMAC<SHA512>.authenticationCode(for: msg, using: key))
        }
        let offset = Int(mac[mac.count - 1] & 0x0f)
        let bin = (UInt32(mac[offset] & 0x7f) << 24) | (UInt32(mac[offset + 1]) << 16)
            | (UInt32(mac[offset + 2]) << 8) | UInt32(mac[offset + 3])
        var mod: UInt64 = 1
        for _ in 0..<digits { mod *= 10 }
        let value = UInt64(bin) % mod
        let s = String(value)
        return String(repeating: "0", count: max(0, digits - s.count)) + s
    }

    public func secondsRemaining(at date: Date = Date()) -> Int {
        let t = Int(max(0, date.timeIntervalSince1970))
        return period - (t % period)
    }
}

public enum Base32 {
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")

    public static func decode(_ input: String) -> Data? {
        let cleaned = input.uppercased().filter { !$0.isWhitespace && $0 != "-" && $0 != "=" }
        guard !cleaned.isEmpty else { return nil }
        var buffer: UInt32 = 0, bits = 0
        var out = Data()
        for ch in cleaned {
            guard let idx = alphabet.firstIndex(of: ch) else { return nil }
            buffer = (buffer << 5) | UInt32(idx)
            bits += 5
            if bits >= 8 {
                bits -= 8
                out.append(UInt8((buffer >> UInt32(bits)) & 0xff))
            }
        }
        return out
    }

    public static func encode(_ data: Data) -> String {
        var out = "", buffer: UInt32 = 0, bits = 0
        for byte in data {
            buffer = (buffer << 8) | UInt32(byte); bits += 8
            while bits >= 5 { bits -= 5; out.append(alphabet[Int((buffer >> UInt32(bits)) & 31)]) }
        }
        if bits > 0 { out.append(alphabet[Int((buffer << UInt32(5 - bits)) & 31)]) }
        return out
    }
}
