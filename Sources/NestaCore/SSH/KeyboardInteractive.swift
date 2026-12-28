import Foundation

/// One prompt in a keyboard-interactive round. Text is shown verbatim, never translated (§3.3).
public struct KbdPrompt: Sendable, Equatable {
    public let text: String
    public let echo: Bool
}

/// One keyboard-interactive round as sent by the server.
public struct KbdRound: Sendable, Equatable {
    public let name: String
    public let instruction: String
    public let prompts: [KbdPrompt]
    public let index: Int
}

/// What kind of input the UI should offer for a manual prompt.
public enum AuthPromptKind: Sendable, Equatable {
    case password          // secure text
    case totp              // digits only, whitespace stripped
    case interactiveMenu   // Duo-style menu: verbatim text + 1/2/3 shortcuts + passcode
    case generic
}

/// A request for the user to answer prompts the app could not fill automatically.
public struct AuthUIRequest: Sendable {
    public let round: KbdRound
    /// Indices into `round.prompts` that need user input.
    public let promptIndices: [Int]
    public let kind: AuthPromptKind
    /// Shown under the prompt, e.g. "the TOTP seed may be wrong or the clock out of sync".
    public let hint: String?
}

/// Events the auth UI cares about besides prompts.
public enum AuthEvent: Sendable {
    /// Responses were sent; the server may now wait (e.g. Duo push). Show "Waiting for verification…".
    case waiting(timeout: Int)
    /// The server answered (next round or finished). Hide the waiting indicator.
    case answered
}

/// Bridges the UI (or a terminal) to the auth flow.
public protocol AuthInteraction: AnyObject, Sendable {
    /// Ask the user. Return nil to cancel authentication.
    func requestInput(_ request: AuthUIRequest) async -> [String]?
    func authEvent(_ event: AuthEvent) async
}

/// Answers keyboard-interactive rounds (§3.3, §3.4): saved password, TOTP auto-fill, Duo auto-answer,
/// otherwise asks the user. Never logs or stores responses.
public final class KeyboardInteractiveResponder: @unchecked Sendable {
    let password: Secret?
    let twoFactor: TwoFactorType
    let totp: TOTPGenerator?
    let duoAutoAnswer: String?
    let interaction: AuthInteraction
    let clock: () -> Date

    private(set) var passwordUses = 0
    private(set) var totpAutoAttempts = 0
    private var lastTOTPCounter: UInt64?
    private var duoAutoUsed = false
    public private(set) var cancelled = false
    /// Seconds to wait for the server after responding (Duo push approval; §3.3 default 60).
    public var waitTimeout = 60

    public init(password: Secret?, twoFactor: TwoFactorType, totp: TOTPGenerator?, duoAutoAnswer: String?,
                interaction: AuthInteraction, clock: @escaping () -> Date = Date.init) {
        self.password = password
        self.twoFactor = twoFactor
        self.totp = twoFactor == .totp ? totp : nil   // Duo never uses a seed (§3.4)
        self.duoAutoAnswer = (duoAutoAnswer?.isEmpty ?? true) ? nil : duoAutoAnswer
        self.interaction = interaction
        self.clock = clock
    }

    private var manualTOTPUsed = false

    /// True when another keyboard-interactive attempt is worthwhile: first with the next TOTP period,
    /// then once more with a manually entered code (§3.4).
    public var canRetryTOTP: Bool { totp != nil && !cancelled && !manualTOTPUsed }

    public static func isPasswordPrompt(_ text: String) -> Bool {
        let t = text.lowercased()
        if t.contains("passcode") || t.contains("one-time") || t.contains("verification") { return false }
        return t.contains("password") || t.contains("passphrase") || t.contains("密碼") || t.contains("密码")
            || t.contains("パスワード")
    }

    /// Called on the SSH thread; blocks it until answers are available.
    func respondBlocking(_ round: KbdRound) -> [String]? {
        let sem = DispatchSemaphore(value: 0)
        var result: [String]?
        Task.detached { [self] in
            await interaction.authEvent(.answered)
            result = await respond(round)
            sem.signal()
        }
        sem.wait()
        return result
    }

    func respond(_ round: KbdRound) async -> [String]? {
        if round.prompts.isEmpty { return [] }   // info-only round
        var answers = [String?](repeating: nil, count: round.prompts.count)
        var manual: [Int] = []
        var kind: AuthPromptKind = .generic
        var hint: String?

        for (i, p) in round.prompts.enumerated() {
            if Self.isPasswordPrompt(p.text) {
                if let password, passwordUses == 0 {
                    passwordUses += 1
                    answers[i] = password.value
                } else {
                    manual.append(i); kind = .password
                }
                continue
            }
            switch twoFactor {
            case .totp:
                if let totp, totpAutoAttempts < 2 {
                    answers[i] = await nextTOTP(totp)
                } else {
                    manual.append(i); kind = .totp
                    if totp != nil {
                        manualTOTPUsed = true
                        hint = String(localized: "auth.totp.hint.seedOrClock")
                    }
                }
            case .interactiveMenu:
                if let auto = duoAutoAnswer, !duoAutoUsed {
                    duoAutoUsed = true
                    answers[i] = auto
                } else {
                    manual.append(i); kind = .interactiveMenu
                }
            case .none:
                manual.append(i)
                if kind != .password { kind = p.echo ? .generic : .password }
            }
        }

        if !manual.isEmpty {
            let req = AuthUIRequest(round: round, promptIndices: manual, kind: kind, hint: hint)
            guard let input = await interaction.requestInput(req), input.count == manual.count else {
                cancelled = true
                return nil
            }
            for (k, idx) in manual.enumerated() {
                var v = input[k]
                if kind == .totp { v = v.filter { !$0.isWhitespace } }
                answers[idx] = v
            }
        }
        await interaction.authEvent(.waiting(timeout: waitTimeout))
        return answers.map { $0 ?? "" }
    }

    /// RFC 6238 code; if < 3 s remain, waits for the next period. A retry always uses a newer period.
    private func nextTOTP(_ totp: TOTPGenerator) async -> String {
        totpAutoAttempts += 1
        var now = clock()
        if totp.secondsRemaining(at: now) < 3 || (lastTOTPCounter.map { totp.counter(at: now) <= $0 } ?? false) {
            let wait = Double(totp.secondsRemaining(at: now)) + 0.2
            try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            now = clock()
        }
        lastTOTPCounter = totp.counter(at: now)
        return totp.code(at: now)
    }
}
