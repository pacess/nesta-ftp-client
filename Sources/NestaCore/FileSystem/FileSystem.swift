import Darwin
import Foundation

/// Common interface for SFTP, FTP/FTPS and the local disk, so one transfer engine
/// handles local→remote, remote→local, remote→remote and local→local (§8).
public protocol FileSystem: AnyObject, Sendable {
    var isLocal: Bool { get }
    var displayName: String { get }
    var supportsModificationTime: Bool { get }

    func list(_ path: String) async throws -> [RemoteItem]
    func stat(_ path: String) async throws -> RemoteItem
    /// Resolves a path (".", "~", relative) to an absolute path.
    func realpath(_ path: String) async throws -> String
    func mkdir(_ path: String) async throws
    func remove(_ path: String, isDirectory: Bool) async throws
    func rename(_ from: String, to: String) async throws
    func setModificationDate(_ date: Date, path: String) async throws
    /// Whether `setCreationDate` can work (local disk; FTP servers with MFCT). SFTP v3 cannot.
    var supportsCreationTime: Bool { get }
    func setCreationDate(_ date: Date, path: String) async throws
    /// nil when the server cannot report it (status bar shows "—").
    func freeSpace(_ path: String) async -> UInt64?
    func openRead(_ path: String, offset: UInt64) async throws -> ReadStream
    func openWrite(_ path: String, offset: UInt64) async throws -> WriteStream
}

public extension FileSystem {
    var supportsCreationTime: Bool { false }
    func setCreationDate(_ date: Date, path: String) async throws { throw NestaError.unsupported("creation time") }
}

public protocol ReadStream: AnyObject, Sendable {
    /// Returns up to `max` bytes; an empty Data means end of file.
    func read(max: Int) async throws -> Data
    func close() async
}

public protocol WriteStream: AnyObject, Sendable {
    func write(_ data: Data) async throws
    /// Flushes and closes. Errors here mean the file is incomplete.
    func finish() async throws
    /// Closes without guaranteeing data (used after a failure or cancellation).
    func abort() async
}

extension FileSystem {
    public func exists(_ path: String) async -> RemoteItem? { try? await stat(path) }
}

// MARK: - Local disk

public final class LocalFileSystem: FileSystem, @unchecked Sendable {
    public static let shared = LocalFileSystem()
    public init() {}

    public let isLocal = true
    public var displayName: String { Host.current().localizedName ?? "Mac" }
    public let supportsModificationTime = true
    /// Follow symlinks / aliases when uploading (§7.4 default: transfer the target).
    public var followLinks = true

    private let fm = FileManager.default

    public func list(_ path: String) async throws -> [RemoteItem] {
        try await Task.detached(priority: .userInitiated) { [fm] in
            do {
                let names = try fm.contentsOfDirectory(atPath: path)
                return names.compactMap { name in
                    try? self.item(at: (path as NSString).appendingPathComponent(name))
                }
            } catch {
                throw Self.map(error, path)
            }
        }.value
    }

    public func stat(_ path: String) async throws -> RemoteItem { try item(at: path) }

    func item(at path: String) throws -> RemoteItem {
        var st = Darwin.stat()
        guard lstat(path, &st) == 0 else { throw Self.posix(errno, path) }
        var isLink = (st.st_mode & S_IFMT) == S_IFLNK
        if isLink, followLinks {
            var t = Darwin.stat()
            if fstatat(AT_FDCWD, path, &t, 0) == 0 { st = t }
        }
        if (st.st_mode & S_IFMT) == S_IFLNK { isLink = true }
        let isDir = (st.st_mode & S_IFMT) == S_IFDIR
        let mtime = Date(timeIntervalSince1970: TimeInterval(st.st_mtimespec.tv_sec) + TimeInterval(st.st_mtimespec.tv_nsec) / 1e9)
        let btime = Date(timeIntervalSince1970: TimeInterval(st.st_birthtimespec.tv_sec) + TimeInterval(st.st_birthtimespec.tv_nsec) / 1e9)
        return RemoteItem(path: path, name: (path as NSString).lastPathComponent, isDirectory: isDir,
                          isSymlink: isLink, size: isDir ? nil : UInt64(st.st_size), modified: mtime,
                          permissions: UInt32(st.st_mode) & 0o7777, created: btime)
    }

    public func realpath(_ path: String) async throws -> String {
        let p = path.isEmpty || path == "." || path == "~" ? NSHomeDirectory() : NSString(string: path).expandingTildeInPath
        return (p as NSString).standardizingPath
    }

    public func mkdir(_ path: String) async throws {
        do { try fm.createDirectory(atPath: path, withIntermediateDirectories: false) }
        catch { throw Self.map(error, path) }
    }

    public func remove(_ path: String, isDirectory: Bool) async throws {
        do { try fm.removeItem(atPath: path) } catch { throw Self.map(error, path) }
    }

    public func rename(_ from: String, to: String) async throws {
        if Darwin.rename(from, to) != 0 { throw Self.posix(errno, from) }
    }

    public func setModificationDate(_ date: Date, path: String) async throws {
        let t = date.timeIntervalSince1970
        var times = [timespec(tv_sec: Int(t), tv_nsec: 0), timespec(tv_sec: Int(t), tv_nsec: 0)]
        if utimensat(AT_FDCWD, path, &times, 0) != 0 { throw Self.posix(errno, path) }
    }

    public var supportsCreationTime: Bool { true }

    /// Sets the birth time (Finder "Created") with setattrlist(ATTR_CMN_CRTIME).
    public func setCreationDate(_ date: Date, path: String) async throws {
        var list = attrlist()
        list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        list.commonattr = attrgroup_t(ATTR_CMN_CRTIME)
        let t = date.timeIntervalSince1970
        var ts = timespec(tv_sec: Int(t.rounded(.down)), tv_nsec: Int((t - t.rounded(.down)) * 1e9))
        if setattrlist(path, &list, &ts, MemoryLayout<timespec>.size, 0) != 0 { throw Self.posix(errno, path) }
    }

    public func freeSpace(_ path: String) async -> UInt64? {
        let url = URL(fileURLWithPath: path)
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage.map { UInt64(max(0, $0)) }
    }

    public func openRead(_ path: String, offset: UInt64) async throws -> ReadStream {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw Self.posix(errno, path) }
        if offset > 0 { lseek(fd, off_t(offset), SEEK_SET) }
        return LocalStream(fd: fd, path: path)
    }

    public func openWrite(_ path: String, offset: UInt64) async throws -> WriteStream {
        let flags = O_WRONLY | O_CREAT | (offset == 0 ? O_TRUNC : 0)
        let fd = open(path, flags, 0o644)
        guard fd >= 0 else {
            let e = errno
            throw (e == EPERM || e == EACCES) ? NestaError.localWriteDenied(path) : Self.posix(e, path)
        }
        if offset > 0 { lseek(fd, off_t(offset), SEEK_SET) }
        return LocalStream(fd: fd, path: path)
    }

    static func posix(_ code: Int32, _ path: String) -> NestaError {
        switch code {
        case ENOENT, ENOTDIR: return .noSuchFile(path)
        case EACCES, EPERM: return .permissionDenied(path)
        case EEXIST, ENOTEMPTY: return .fileExists(path)
        case ENOSPC, EDQUOT: return .diskFull
        default: return .protocolError(String(cString: strerror(code)))
        }
    }

    static func map(_ error: Error, _ path: String) -> NestaError {
        let ns = error as NSError
        if let posix = (ns.userInfo[NSUnderlyingErrorKey] as? NSError), posix.domain == NSPOSIXErrorDomain {
            return Self.posix(Int32(posix.code), path)
        }
        switch ns.code {
        case NSFileNoSuchFileError, NSFileReadNoSuchFileError: return .noSuchFile(path)
        case NSFileReadNoPermissionError, NSFileWriteNoPermissionError: return .permissionDenied(path)
        case NSFileWriteOutOfSpaceError: return .diskFull
        case NSFileWriteFileExistsError: return .fileExists(path)
        default: return .protocolError(ns.localizedDescription)
        }
    }
}

final class LocalStream: ReadStream, WriteStream, @unchecked Sendable {
    private var fd: Int32
    private let path: String
    init(fd: Int32, path: String) { self.fd = fd; self.path = path }
    deinit { if fd >= 0 { Darwin.close(fd) } }

    func read(max: Int) async throws -> Data {
        var buf = Data(count: max)
        let n = buf.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, max) }
        if n < 0 { throw LocalFileSystem.posix(errno, path) }
        buf.count = n
        return buf
    }

    func write(_ data: Data) async throws {
        try data.withUnsafeBytes { raw in
            var off = 0
            while off < raw.count {
                let n = Darwin.write(fd, raw.baseAddress! + off, raw.count - off)
                if n < 0 { throw LocalFileSystem.posix(errno, path) }
                off += n
            }
        }
    }

    func close() async {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
    }

    func abort() async { await close() }

    func finish() async throws {
        guard fd >= 0 else { return }
        let r = fsync(fd)
        let c = Darwin.close(fd); fd = -1
        if r != 0 || c != 0 { throw LocalFileSystem.posix(errno, path) }
    }
}
