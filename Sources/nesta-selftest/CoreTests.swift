import Foundation
@testable import NestaCore

// MARK: - TOTP (RFC 6238 Appendix B test vectors)

struct TOTPTests {
    let sha1 = TOTPGenerator(secret: Data("12345678901234567890".utf8), digits: 8, period: 30, algorithm: .sha1)
    let sha256 = TOTPGenerator(secret: Data("12345678901234567890123456789012".utf8), digits: 8, period: 30, algorithm: .sha256)
    let sha512 = TOTPGenerator(secret: Data("1234567890123456789012345678901234567890123456789012345678901234".utf8),
                               digits: 8, period: 30, algorithm: .sha512)

    func rfc6238Vectors() {
        let vectors: [(Double, String, String, String)] = [
            (59.0, "94287082", "46119246", "90693936"),
            (1111111109, "07081804", "68084774", "25091201"),
            (1111111111, "14050471", "67062674", "99943326"),
            (1234567890, "89005924", "91819424", "93441116"),
            (2000000000, "69279037", "90698825", "38618901"),
            (20000000000, "65353130", "77737706", "47863826"),
        ]
        for (time, s1, s256, s512) in vectors {
            let d = Date(timeIntervalSince1970: time)
            expect(sha1.code(at: d) == s1, "SHA1 @\(time)")
            expect(sha256.code(at: d) == s256, "SHA256 @\(time)")
            expect(sha512.code(at: d) == s512, "SHA512 @\(time)")
        }
    }

    func base32SeedDefaults() throws {
        let g = try require(TOTPGenerator(seed: "jbsw y3dp ehpk 3pxp"))
        expect(g.digits == 6 && g.period == 30 && g.algorithm == .sha1)
        expect(g.secret == Data([0x48, 0x65, 0x6c, 0x6c, 0x6f, 0x21, 0xde, 0xad, 0xbe, 0xef]))
        expect(g.code(at: Date(timeIntervalSince1970: 0)).count == 6)
    }

    func otpauthURI() throws {
        let g = try require(TOTPGenerator(seed: "otpauth://totp/ACME:me?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&algorithm=SHA256&digits=8&period=60&issuer=ACME"))
        expect(g.digits == 8 && g.period == 60 && g.algorithm == .sha256)
        expect(String(decoding: g.secret, as: UTF8.self) == "12345678901234567890")
    }

    func invalidSeeds() {
        expect(TOTPGenerator(seed: "not base32 !!") == nil)
        expect(TOTPGenerator(seed: "otpauth://hotp/x?secret=JBSWY3DPEHPK3PXP") == nil)
        expect(TOTPGenerator(seed: "") == nil)
    }

    func secondsRemaining() {
        let g = TOTPGenerator(secret: Data([1]))
        expect(g.secondsRemaining(at: Date(timeIntervalSince1970: 0)) == 30)
        expect(g.secondsRemaining(at: Date(timeIntervalSince1970: 29)) == 1)
    }

    func base32RoundTrip() {
        let d = Data((0..<37).map { UInt8($0 * 7 & 0xff) })
        expect(Base32.decode(Base32.encode(d)) == d)
    }
}

// MARK: - Keyboard-interactive responder

final class ScriptedInteraction: AuthInteraction, @unchecked Sendable {
    var requests: [AuthUIRequest] = []
    var answers: [[String]?]
    init(_ answers: [[String]?]) { self.answers = answers }
    func requestInput(_ request: AuthUIRequest) async -> [String]? {
        requests.append(request)
        return answers.isEmpty ? nil : answers.removeFirst()
    }
    func authEvent(_ event: AuthEvent) async {}
}

struct ResponderTests {
    func round(_ prompts: [(String, Bool)], _ i: Int = 0) -> KbdRound {
        KbdRound(name: "", instruction: "", prompts: prompts.map { KbdPrompt(text: $0.0, echo: $0.1) }, index: i)
    }

    func passwordPromptDetection() {
        expect(KeyboardInteractiveResponder.isPasswordPrompt("Password: "))
        expect(KeyboardInteractiveResponder.isPasswordPrompt("user@host's password:"))
        expect(!KeyboardInteractiveResponder.isPasswordPrompt("Passcode or option (1-3): "))
        expect(!KeyboardInteractiveResponder.isPasswordPrompt("Verification code: "))
        expect(!KeyboardInteractiveResponder.isPasswordPrompt("One-time password (OATH) for `me':"))
    }

    func savedPasswordThenTOTP() async {
        let ui = ScriptedInteraction([])
        let r = KeyboardInteractiveResponder(password: Secret("pw"), twoFactor: .totp,
                                             totp: TOTPGenerator(seed: "JBSWY3DPEHPK3PXP"), duoAutoAnswer: nil,
                                             interaction: ui, clock: { Date(timeIntervalSince1970: 1_000_000_005) })
        let v1 = await r.respond(round([("Password: ", false)]))
        expect(v1 == ["pw"])
        let code = await r.respond(round([("Verification code: ", true)], 1))
        expect(code?.first?.count == 6)
        expect(ui.requests.isEmpty)
    }

    func passwordAskedAgainGoesToUser() async {
        let ui = ScriptedInteraction([["typed"]])
        let r = KeyboardInteractiveResponder(password: Secret("pw"), twoFactor: .none, totp: nil, duoAutoAnswer: nil, interaction: ui)
        let v2 = await r.respond(round([("Password: ", false)]))
        expect(v2 == ["pw"])
        let v3 = await r.respond(round([("Password: ", false)]))
        expect(v3 == ["typed"])
        expect(ui.requests.first?.kind == .password)
    }

    func duoMenuShownVerbatimAndStripsNothing() async {
        let menu = "Duo two-factor login\n 1. Duo Push\n 2. Phone call\nPasscode or option (1-3): "
        let ui = ScriptedInteraction([[" 1 "]])
        let r = KeyboardInteractiveResponder(password: nil, twoFactor: .interactiveMenu, totp: TOTPGenerator(seed: "JBSWY3DPEHPK3PXP"),
                                             duoAutoAnswer: nil, interaction: ui)
        expect(r.totp == nil)   // Duo never uses a seed
        let v4 = await r.respond(round([(menu, true)]))
        expect(v4 == [" 1 "])
        expect(ui.requests.first?.round.prompts.first?.text == menu)
        expect(ui.requests.first?.kind == .interactiveMenu)
    }

    func duoAutoAnswerOnlyOnce() async {
        let ui = ScriptedInteraction([["2"]])
        let r = KeyboardInteractiveResponder(password: nil, twoFactor: .interactiveMenu, totp: nil, duoAutoAnswer: "1", interaction: ui)
        let v5 = await r.respond(round([("Passcode or option (1-3): ", true)]))
        expect(v5 == ["1"])
        let v6 = await r.respond(round([("Passcode or option (1-3): ", true)]))
        expect(v6 == ["2"])
    }

    func manualTOTPStripsWhitespaceAndCancel() async {
        let ui = ScriptedInteraction([["12 34 56"], nil])
        let r = KeyboardInteractiveResponder(password: nil, twoFactor: .totp, totp: nil, duoAutoAnswer: nil, interaction: ui)
        let v7 = await r.respond(round([("Verification code: ", true)]))
        expect(v7 == ["123456"])
        let v8 = await r.respond(round([("Verification code: ", true)]))
        expect(v8 == nil)
        expect(r.cancelled)
    }

    func infoOnlyRound() async {
        let r = KeyboardInteractiveResponder(password: nil, twoFactor: .none, totp: nil, duoAutoAnswer: nil, interaction: ScriptedInteraction([]))
        let v9 = await r.respond(round([]))
        expect(v9 == [])
    }
}

// MARK: - Colour contrast (§4.3 WCAG AA)

struct ContrastTests {
    func bestTextAlwaysMeetsAA() {
        var v: CGFloat = 0
        while v <= 1.0001 {
            for bg in [RGB(v, v, v), RGB(v, 0, 0), RGB(0, v, 0), RGB(0, 0, v), RGB(v, v, 0), RGB(1, v, 0.2)] {
                expect(bg.bestTextColor.contrast(with: bg) >= 4.5)
                expect(bg.bestTextColor.secondary(on: bg).contrast(with: bg) >= 4.5)
            }
            v += 0.05
        }
    }
}

// MARK: - Paths, known hosts, models

struct MiscTests {
    func pathJoinNormalisesToNFC() {
        let nfd = "が".decomposedStringWithCanonicalMapping
        expect(nfd.unicodeScalars.count == 2)
        let joined = RemotePath.join("/dir", nfd)
        expect(joined == "/dir/が" && joined.unicodeScalars.count == "/dir/".unicodeScalars.count + 1)
        expect(RemotePath.join("/", "a") == "/a")
        expect(RemotePath.parent("/a/b") == "/a")
        expect(RemotePath.parent("/a") == "/")
        expect(RemotePath.normalize("../x", relativeTo: "/a/b") == "/a/x")
    }

    func knownHostsLifecycle() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        let kh = KnownHosts(url: url)
        let a = HostKeyInfo(host: "Example.com", port: 2222, keyType: "ssh-ed25519", keyBase64: Data([1, 2, 3]).base64EncodedString(), fingerprint: "x")
        expect(kh.check(a) == .new(a))
        try kh.trust(a)
        expect(kh.check(a) == .known)
        let b = HostKeyInfo(host: "example.com", port: 2222, keyType: "ssh-ed25519", keyBase64: Data([9]).base64EncodedString(), fingerprint: "y")
        if case .changed = kh.check(b) {} else { record("expected changed") }
        try kh.trust(b)
        expect(kh.check(b) == .known)
        try expect(String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n").filter { !$0.isEmpty }.count == 1)
    }

    func profileJSONHasNoSecretsAndDecodesTolerantly() throws {
        let p = Profile(name: "x", host: "h", username: "u")
        let obj = try JSONSerialization.jsonObject(with: try JSONEncoder().encode(p)) as! [String: Any]
        let keys = obj.keys.map { $0.lowercased() }
        expect(!keys.contains { $0.contains("password") || $0.contains("passphrase") || $0.contains("seed") || $0.contains("secret") })
        let partial = #"{"name":"old","host":"h"}"#
        let decoded = try JSONDecoder().decode(Profile.self, from: Data(partial.utf8))
        expect(decoded.name == "old" && decoded.port == 22 && decoded.protocolKind == .sftp)
    }

    func secretNeverPrints() {
        let s = Secret("hunter2")
        expect("\(s)" == "<redacted>")
        expect(String(describing: [s]).contains("hunter2") == false)
    }
}
