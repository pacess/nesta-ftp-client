import Foundation

/// Errors shown to the user. `localizedDescription` uses the app's String Catalog;
/// `logDescription` is plain English for log files (§9). Neither ever contains secrets.
public enum NestaError: Error, Equatable, Sendable {
    case hostNotFound(String)
    case connectionFailed(String)
    case timeout
    case handshakeFailed(String)
    case hostKeyRejected
    case authenticationFailed(String)
    case authenticationCancelled
    case noSupportedAuthMethod(String)
    case keyFileUnreadable(String)
    case notConnected
    case disconnected(String)
    case noSuchFile(String)
    case permissionDenied(String)
    case fileExists(String)
    case diskFull
    case cancelled
    case unsupported(String)
    case localWriteDenied(String)
    case protocolError(String)

    public var logDescription: String {
        switch self {
        case .hostNotFound(let h): return "Host not found: \(h)"
        case .connectionFailed(let m): return "Connection failed: \(m)"
        case .timeout: return "Timed out"
        case .handshakeFailed(let m): return "Secure connection setup failed: \(m)"
        case .hostKeyRejected: return "Host key rejected by user"
        case .authenticationFailed(let m): return "Authentication failed: \(m)"
        case .authenticationCancelled: return "Authentication cancelled"
        case .noSupportedAuthMethod(let m): return "No supported authentication method (server offers: \(m))"
        case .keyFileUnreadable(let p): return "Cannot read private key: \(p)"
        case .notConnected: return "Not connected"
        case .disconnected(let m): return "Connection lost: \(m)"
        case .noSuchFile(let p): return "No such file or folder: \(p)"
        case .permissionDenied(let p): return "Permission denied: \(p)"
        case .fileExists(let p): return "Already exists: \(p)"
        case .diskFull: return "Disk full"
        case .cancelled: return "Cancelled"
        case .unsupported(let m): return "Not supported: \(m)"
        case .localWriteDenied(let p): return "macOS denied writing to: \(p)"
        case .protocolError(let m): return "Protocol error: \(m)"
        }
    }

    public var localizedDescription: String {
        switch self {
        case .hostNotFound(let h): return String(localized: "error.hostNotFound \(h)")
        case .connectionFailed(let m): return String(localized: "error.connectionFailed \(m)")
        case .timeout: return String(localized: "error.timeout")
        case .handshakeFailed(let m): return String(localized: "error.handshakeFailed \(m)")
        case .hostKeyRejected: return String(localized: "error.hostKeyRejected")
        case .authenticationFailed: return String(localized: "error.authenticationFailed")
        case .authenticationCancelled: return String(localized: "error.authenticationCancelled")
        case .noSupportedAuthMethod(let m): return String(localized: "error.noSupportedAuthMethod \(m)")
        case .keyFileUnreadable(let p): return String(localized: "error.keyFileUnreadable \(p)")
        case .notConnected: return String(localized: "error.notConnected")
        case .disconnected: return String(localized: "error.disconnected")
        case .noSuchFile(let p): return String(localized: "error.noSuchFile \(p)")
        case .permissionDenied(let p): return String(localized: "error.permissionDenied \(p)")
        case .fileExists(let p): return String(localized: "error.fileExists \(p)")
        case .diskFull: return String(localized: "error.diskFull")
        case .cancelled: return String(localized: "error.cancelled")
        case .unsupported(let m): return String(localized: "error.unsupported \(m)")
        case .localWriteDenied(let p): return String(localized: "error.localWriteDenied \(p)")
        case .protocolError(let m): return String(localized: "error.protocolError \(m)")
        }
    }

    /// Short reason for the transfer queue (§7.2).
    public var shortReason: String {
        switch self {
        case .permissionDenied, .localWriteDenied: return String(localized: "reason.permission")
        case .diskFull: return String(localized: "reason.diskFull")
        case .disconnected, .notConnected, .timeout, .connectionFailed: return String(localized: "reason.connection")
        case .noSuchFile: return String(localized: "reason.notFound")
        case .cancelled: return String(localized: "reason.cancelled")
        default: return localizedDescription
        }
    }

    public var isConnectionLoss: Bool {
        switch self {
        case .disconnected, .timeout, .notConnected: return true
        default: return false
        }
    }
}

extension Error {
    public var nesta: NestaError {
        if let e = self as? NestaError { return e }
        if let c = self as? CurlFailure { return c.nesta }
        if self is CancellationError { return .cancelled }
        return .protocolError(String(describing: self))
    }
}
