import Foundation

/// FileSystem adapter over an authenticated SSHSession.
public final class SFTPFileSystem: FileSystem, @unchecked Sendable {
    public let session: SSHSession
    public let displayName: String
    public let isLocal = false
    public let supportsModificationTime = true

    public init(session: SSHSession, displayName: String) {
        self.session = session
        self.displayName = displayName
    }

    public func list(_ path: String) async throws -> [RemoteItem] { try await session.list(path) }
    public func stat(_ path: String) async throws -> RemoteItem { try await session.stat(path) }
    public func realpath(_ path: String) async throws -> String { try await session.realpath(path) }
    public func mkdir(_ path: String) async throws { try await session.mkdir(path) }
    public func remove(_ path: String, isDirectory: Bool) async throws { try await session.remove(path, isDirectory: isDirectory) }

    public func rename(_ from: String, to: String) async throws {
        do { try await session.rename(from, to: to) }
        catch NestaError.fileExists, NestaError.protocolError {
            // SFTP v3 servers may refuse to overwrite on rename: remove the target and retry.
            if let existing = try? await session.stat(to), !existing.isDirectory {
                try await session.remove(to, isDirectory: false)
            }
            try await session.rename(from, to: to)
        }
    }

    public func setModificationDate(_ date: Date, path: String) async throws {
        try await session.setModificationDate(date, path: path)
    }

    public func freeSpace(_ path: String) async -> UInt64? { await session.freeSpace(path) }

    public func openRead(_ path: String, offset: UInt64) async throws -> ReadStream {
        try await session.openRead(path, offset: offset)
    }

    public func openWrite(_ path: String, offset: UInt64) async throws -> WriteStream {
        try await session.openWrite(path, offset: offset)
    }
}
