import Foundation

public enum LogResult: String, Sendable, Codable, CaseIterable {
    case success, failure, warning, info
}

/// What was done. Rendered in English for log files and localized for the UI (§9).
public enum LogAction: Sendable, Equatable {
    case connect(String)
    case authenticate(String)
    case hostKey(String)
    case disconnect(String)
    case list(String)
    case upload(String)
    case download(String)
    case transfer(String)
    case mkdir(String)
    case rename(String, String)
    case delete(String)
    case setTime(String)
    case bookmark(String)
    case info(String)

    public var english: String {
        switch self {
        case .connect(let h): return "Connect \(h)"
        case .authenticate(let m): return "Authenticate: \(m)"
        case .hostKey(let m): return "Host key: \(m)"
        case .disconnect(let h): return "Disconnect \(h)"
        case .list(let p): return "List \(p)"
        case .upload(let n): return "Upload \(n)"
        case .download(let n): return "Download \(n)"
        case .transfer(let n): return "Transfer \(n)"
        case .mkdir(let p): return "Create folder \(p)"
        case .rename(let a, let b): return "Rename \(a) → \(b)"
        case .delete(let p): return "Delete \(p)"
        case .setTime(let p): return "Set modification time \(p)"
        case .bookmark(let p): return "Bookmark \(p)"
        case .info(let m): return m
        }
    }

    public var localized: String {
        switch self {
        case .connect(let h): return String(localized: "log.connect \(h)")
        case .authenticate(let m): return String(localized: "log.authenticate \(m)")
        case .hostKey(let m): return String(localized: "log.hostKey \(m)")
        case .disconnect(let h): return String(localized: "log.disconnect \(h)")
        case .list(let p): return String(localized: "log.list \(p)")
        case .upload(let n): return String(localized: "log.upload \(n)")
        case .download(let n): return String(localized: "log.download \(n)")
        case .transfer(let n): return String(localized: "log.transfer \(n)")
        case .mkdir(let p): return String(localized: "log.mkdir \(p)")
        case .rename(let a, let b): return String(localized: "log.rename \(a) \(b)")
        case .delete(let p): return String(localized: "log.delete \(p)")
        case .setTime(let p): return String(localized: "log.setTime \(p)")
        case .bookmark(let p): return String(localized: "log.bookmark \(p)")
        case .info(let m): return m
        }
    }
}

public struct LogEntry: Identifiable, Sendable {
    public let id = UUID()
    public let date: Date
    public let action: LogAction
    public let result: LogResult
    /// English detail (error text, warning). Never contains secrets.
    public let detail: String

    public init(date: Date = Date(), action: LogAction, result: LogResult, detail: String = "") {
        self.date = date; self.action = action; self.result = result; self.detail = detail
    }

    /// Fixed format, independent of the UI language (§9).
    public static let timestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    public var timestamp: String { Self.timestampFormatter.string(from: date) }

    public var fileLine: String {
        let r = result.rawValue.uppercased()
        let d = detail.isEmpty ? "" : " — \(LogRedactor.redact(detail))"
        return "\(timestamp)  [\(r)]  \(LogRedactor.redact(action.english))\(d)"
    }
}

/// Last line of defence: strips anything that looks like a secret assignment from log text.
public enum LogRedactor {
    private static let patterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"(?i)(password|passwd|passphrase|secret|seed|token|code)\s*[=:]\s*\S+"#),
        try! NSRegularExpression(pattern: #"(?i)otpauth://\S+"#),
    ]

    public static func redact(_ s: String) -> String {
        var out = s
        for p in patterns {
            out = p.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: "<redacted>")
        }
        return out
    }
}

/// Appends log lines to ~/Library/Logs/NestaFTPClient/NestaFTPClient-yyyy-MM-dd.log and prunes old files.
public final class LogFileWriter: @unchecked Sendable {
    public static let shared = LogFileWriter()

    private let queue = DispatchQueue(label: "nesta.logfile", qos: .utility)
    private let dir: URL
    public var retentionDays: Int = 30

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    public init(directory: URL = AppPaths.logsDirectory) {
        dir = directory
        queue.async { [dir] in try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        prune()
    }

    public func write(_ entry: LogEntry, context: String) {
        let line = "\(entry.fileLine)  {\(context)}\n"
        let name = "NestaFTPClient-\(Self.dayFormatter.string(from: entry.date)).log"
        queue.async { [dir] in
            let url = dir.appendingPathComponent(name)
            guard let data = line.data(using: .utf8) else { return }
            if let h = try? FileHandle(forWritingTo: url) {
                h.seekToEndOfFile(); h.write(data); try? h.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    public func prune() {
        queue.async { [dir, retentionDays] in
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
            let cutoff = Date().addingTimeInterval(-Double(max(1, retentionDays)) * 86_400)
            for f in files where f.pathExtension == "log" {
                let m = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
                if m < cutoff { try? fm.removeItem(at: f) }
            }
        }
    }
}
