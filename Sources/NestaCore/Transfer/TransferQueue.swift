import Combine
import Foundation

/// A file system plus a label for display ("Production", "This Mac").
public struct Endpoint: @unchecked Sendable {
    public let fs: FileSystem
    public let label: String
    public init(fs: FileSystem, label: String) { self.fs = fs; self.label = label }
}

public enum TransferKind: Sendable { case upload, download, remoteToRemote, local }

/// Internal state; display names are applied by the UI (§7.2).
public enum TransferStatus: Equatable, Sendable {
    case queued, running, completed, skipped, failed(String), cancelled, paused, retrying

    public var isActive: Bool { self == .running || self == .retrying }
    public var isFinished: Bool {
        switch self {
        case .completed, .skipped, .failed, .cancelled: return true
        default: return false
        }
    }
}

public enum ConflictChoice: Sendable, Equatable { case overwrite, skip, rename, overwriteIfNewer }

public struct ConflictQuestion: Sendable {
    public let name: String
    public let sourceSize: UInt64?
    public let sourceDate: Date?
    public let destinationSize: UInt64?
    public let destinationDate: Date?
    public let destinationLabel: String
}

public struct ConflictAnswer: Sendable {
    public let choice: ConflictChoice
    public let applyToAll: Bool
    public init(choice: ConflictChoice, applyToAll: Bool) { self.choice = choice; self.applyToAll = applyToAll }
}

/// One file transfer shown in the queue (§7.1).
@MainActor
public final class TransferTask: ObservableObject, Identifiable {
    public let id = UUID()
    public let name: String
    public let sourcePath: String
    public internal(set) var destinationPath: String
    public let source: Endpoint
    public let destination: Endpoint
    public let size: UInt64
    public let sourceModified: Date?
    public let sourceCreated: Date?
    public let kind: TransferKind

    @Published public internal(set) var status: TransferStatus = .queued
    @Published public internal(set) var transferred: UInt64 = 0
    @Published public internal(set) var bytesPerSecond: Double = 0
    /// e.g. modification time could not be set (still completed, §7.3).
    @Published public internal(set) var warning: String?

    let batch: TransferBatch
    let parentStamps: [DirectoryStamp]
    var worker: Task<Void, Never>?
    var pauseRequested = false
    var resumeOffset: UInt64 = 0
    var stampsReleased = false

    init(name: String, sourcePath: String, destinationPath: String, source: Endpoint, destination: Endpoint,
         size: UInt64, sourceModified: Date?, sourceCreated: Date? = nil, batch: TransferBatch, parentStamps: [DirectoryStamp]) {
        self.name = name; self.sourcePath = sourcePath; self.destinationPath = destinationPath
        self.source = source; self.destination = destination; self.size = size
        self.sourceModified = sourceModified; self.sourceCreated = sourceCreated
        self.batch = batch; self.parentStamps = parentStamps
        switch (source.fs.isLocal, destination.fs.isLocal) {
        case (true, false): kind = .upload
        case (false, true): kind = .download
        case (false, false): kind = .remoteToRemote
        case (true, true): kind = .local
        }
    }

    public var progress: Double { size == 0 ? (status == .completed ? 1 : 0) : min(1, Double(transferred) / Double(size)) }

    public var secondsRemaining: Double? {
        guard status.isActive, bytesPerSecond > 1, size > transferred else { return nil }
        return Double(size - transferred) / bytesPerSecond
    }
}

/// Groups tasks from one user action: shares the "apply to all" conflict answer.
@MainActor
final class TransferBatch {
    var applyToAll: ConflictChoice?
}

/// A destination folder whose modification time is set after all of its files finish (§7.3).
@MainActor
final class DirectoryStamp {
    let path: String
    let date: Date?
    let created: Date?
    let fs: FileSystem
    var remaining = 0
    init(path: String, date: Date?, created: Date? = nil, fs: FileSystem) {
        self.path = path; self.date = date; self.created = created; self.fs = fs
    }
}

/// Per-window transfer queue (§7.2): FIFO, at most `maxConcurrent` at a time, counted per destination window.
@MainActor
public final class TransferQueue: ObservableObject {
    @Published public private(set) var tasks: [TransferTask] = []

    public var maxConcurrent = 3 { didSet { pump() } }
    public var preserveModificationTime = true
    public var skipDSStore = true
    public var chunkSize = 256 * 1024

    /// Asks the user about an existing destination file. Calls are serialised.
    public var resolveConflict: (ConflictQuestion) async -> ConflictAnswer = { _ in ConflictAnswer(choice: .rename, applyToAll: false) }
    public var log: (LogEntry) -> Void = { _ in }
    /// Called after each file finishes successfully, e.g. to refresh the destination listing.
    public var onTaskCompleted: (TransferTask) -> Void = { _ in }

    private var conflictBusy = false
    private var conflictWaiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public var activeCount: Int { tasks.filter { $0.status.isActive }.count }
    public var queuedCount: Int { tasks.filter { $0.status == .queued }.count }
    public var totalSpeed: Double { tasks.filter { $0.status.isActive }.reduce(0) { $0 + $1.bytesPerSecond } }
    public var hasUnfinished: Bool { tasks.contains { !$0.status.isFinished && $0.status != .paused } }

    // MARK: - Enqueue

    /// Adds files/folders (folders recursively) from `source` into `destinationDirectory` on `destination`.
    @discardableResult
    public func enqueue(_ items: [RemoteItem], from source: Endpoint, to destination: Endpoint, destinationDirectory: String) async -> [TransferTask] {
        let batch = TransferBatch()
        let before = Set(tasks.map(\.id))
        for item in items {
            if item.isDirectory {
                await expandDirectory(item, into: destinationDirectory, source: source, destination: destination, batch: batch, parents: [])
            } else if !(skipDSStore && item.name == ".DS_Store") {
                addTask(item, destinationDirectory: destinationDirectory, source: source, destination: destination, batch: batch, parents: [])
            }
        }
        pump()
        return tasks.filter { !before.contains($0.id) }
    }

    private func expandDirectory(_ dir: RemoteItem, into destParent: String, source: Endpoint, destination: Endpoint,
                                 batch: TransferBatch, parents: [DirectoryStamp]) async {
        let destDir = RemotePath.join(destParent, dir.name)
        do {
            if await destination.fs.exists(destDir) == nil { try await destination.fs.mkdir(destDir) }
        } catch {
            log(LogEntry(action: .mkdir(destDir), result: .failure, detail: error.nesta.logDescription))
            return
        }
        let stamp = DirectoryStamp(path: destDir, date: dir.modified, created: dir.created, fs: destination.fs)
        let chain = parents + [stamp]
        do {
            let children = try await source.fs.list(dir.path)
            for child in children {
                if child.isDirectory {
                    await expandDirectory(child, into: destDir, source: source, destination: destination, batch: batch, parents: chain)
                } else if !(skipDSStore && child.name == ".DS_Store") {
                    addTask(child, destinationDirectory: destDir, source: source, destination: destination, batch: batch, parents: chain)
                }
            }
        } catch {
            log(LogEntry(action: .list(dir.path), result: .failure, detail: error.nesta.logDescription))
        }
        if stamp.remaining == 0 { await applyStamp(stamp) }   // empty folder
        pump()
    }

    private func addTask(_ item: RemoteItem, destinationDirectory: String, source: Endpoint, destination: Endpoint,
                         batch: TransferBatch, parents: [DirectoryStamp]) {
        let dest = destination.fs.isLocal ? (destinationDirectory as NSString).appendingPathComponent(item.name)
            : RemotePath.join(destinationDirectory, item.name)
        let t = TransferTask(name: item.name, sourcePath: item.path, destinationPath: dest, source: source,
                             destination: destination, size: item.size ?? 0, sourceModified: item.modified,
                             sourceCreated: item.created,
                             batch: batch, parentStamps: parents)
        for p in parents { p.remaining += 1 }
        tasks.append(t)
    }

    // MARK: - Controls

    public func cancel(_ t: TransferTask) {
        if t.status == .queued || t.status == .paused {
            t.status = .cancelled
            Task { await cleanupPartial(t); await release(t) }
        } else if t.status.isActive {
            t.pauseRequested = false
            t.worker?.cancel()
        }
    }

    public func pause(_ t: TransferTask) {
        if t.status == .queued { t.status = .paused; return }
        guard t.status.isActive else { return }
        t.pauseRequested = true
        t.worker?.cancel()
    }

    public func resume(_ t: TransferTask) {
        guard t.status == .paused else { return }
        t.status = .queued
        pump()
    }

    public func retry(_ t: TransferTask) {
        guard case .failed = t.status else { if t.status == .cancelled { requeue(t) }; return }
        requeue(t)
    }

    private func requeue(_ t: TransferTask) {
        t.resumeOffset = 0
        t.transferred = 0
        t.warning = nil
        t.stampsReleased = false
        for p in t.parentStamps { p.remaining += 1 }
        t.status = .queued
        pump()
    }

    public func clearFinished() {
        tasks.removeAll { $0.status == .completed || $0.status == .skipped || $0.status == .cancelled }
    }

    public func cancelAll() { for t in tasks where !t.status.isFinished { cancel(t) } }

    // MARK: - Scheduling

    private func pump() {
        while activeCount < maxConcurrent, let next = tasks.first(where: { $0.status == .queued }) {
            next.status = .running
            next.worker = Task { [weak self] in await self?.run(next) }
        }
    }

    private func run(_ t: TransferTask) async {
        let srcFS = t.source.fs, dstFS = t.destination.fs
        var finalPath = t.destinationPath
        let resuming = t.resumeOffset > 0
        do {
            if !resuming, let existing = await dstFS.exists(finalPath) {
                let choice = try await conflictChoice(for: t, existing: existing)
                switch choice {
                case .skip:
                    t.status = .skipped
                    log(LogEntry(action: action(t), result: .info, detail: "Skipped (exists)"))
                    await release(t); pump(); return
                case .rename:
                    finalPath = await uniqueName(finalPath, fs: dstFS)
                    t.destinationPath = finalPath
                case .overwriteIfNewer:
                    if let s = t.sourceModified, let d = existing.modified, s.timeIntervalSince(d) < 1 {
                        t.status = .skipped
                        log(LogEntry(action: action(t), result: .info, detail: "Skipped (destination is newer)"))
                        await release(t); pump(); return
                    }
                case .overwrite: break
                }
            }

            let partPath = dstFS.isLocal ? finalPath + ".nesta-part" : finalPath
            let offset = t.resumeOffset
            try await Self.copy(t, from: srcFS, to: dstFS, partPath: partPath, offset: offset, chunk: chunkSize)

            if dstFS.isLocal {
                if FileManager.default.fileExists(atPath: finalPath) { try? FileManager.default.removeItem(atPath: finalPath) }
                try await dstFS.rename(partPath, to: finalPath)
            }
            if preserveModificationTime, let m = t.sourceModified {
                do { try await dstFS.setModificationDate(m, path: finalPath) }
                catch {
                    t.warning = String(localized: "transfer.warning.mtime")
                    log(LogEntry(action: .setTime(finalPath), result: .warning, detail: error.nesta.logDescription))
                }
            }
            // After the modification date: setting mtime can move the birth time on APFS.
            if preserveModificationTime {
                await applyCreationDate(t.sourceCreated ?? t.sourceModified, path: finalPath, fs: dstFS) {
                    if t.warning == nil { t.warning = String(localized: "transfer.warning.created") }
                }
            }
            t.transferred = t.size
            t.bytesPerSecond = 0
            t.status = .completed
            log(LogEntry(action: action(t), result: t.warning == nil ? .success : .warning,
                         detail: "\(t.sourcePath) → \(finalPath)"))
            onTaskCompleted(t)
            await release(t)
        } catch {
            t.bytesPerSecond = 0
            let err = (error as? CopyError)
            let nerr = err?.error ?? error.nesta
            if Task.isCancelled || nerr == .cancelled {
                if t.pauseRequested {
                    t.pauseRequested = false
                    t.resumeOffset = t.transferred
                    t.status = .paused
                    log(LogEntry(action: action(t), result: .info, detail: "Paused at \(t.transferred) bytes"))
                } else {
                    t.status = .cancelled
                    log(LogEntry(action: action(t), result: .info, detail: "Cancelled"))
                    await cleanupPartial(t)
                    await release(t)
                }
            } else {
                var reason = nerr.shortReason
                if nerr.isConnectionLoss, let side = err?.side {
                    reason = side == .source ? String(localized: "transfer.reason.sourceLost \(t.source.label)")
                        : String(localized: "transfer.reason.destinationLost \(t.destination.label)")
                }
                t.status = .failed(reason)
                log(LogEntry(action: action(t), result: .failure, detail: nerr.logDescription))
                await cleanupPartial(t)
                await release(t)
            }
        }
        t.worker = nil
        pump()
    }

    private func action(_ t: TransferTask) -> LogAction {
        switch t.kind {
        case .upload: return .upload(t.name)
        case .download: return .download(t.name)
        default: return .transfer("\(t.name) (\(t.source.label) → \(t.destination.label))")
        }
    }

    private func conflictChoice(for t: TransferTask, existing: RemoteItem) async throws -> ConflictChoice {
        if let all = t.batch.applyToAll { return all }
        while conflictBusy { await withCheckedContinuation { conflictWaiters.append($0) } }
        if let all = t.batch.applyToAll { return all }
        conflictBusy = true
        defer {
            conflictBusy = false
            if !conflictWaiters.isEmpty { conflictWaiters.removeFirst().resume() }
        }
        let answer = await resolveConflict(ConflictQuestion(
            name: t.name, sourceSize: t.size, sourceDate: t.sourceModified,
            destinationSize: existing.size, destinationDate: existing.modified, destinationLabel: t.destination.label))
        if answer.applyToAll { t.batch.applyToAll = answer.choice }
        try Task.checkCancellation()
        return answer.choice
    }

    private func uniqueName(_ path: String, fs: FileSystem) async -> String {
        let dir = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        for i in 2...999 {
            let candidate = ext.isEmpty ? "\(stem) \(i)" : "\(stem) \(i).\(ext)"
            let p = fs.isLocal ? (dir as NSString).appendingPathComponent(candidate) : RemotePath.join(dir, candidate)
            if await fs.exists(p) == nil { return p }
        }
        return path + "-" + UUID().uuidString.prefix(6)
    }

    /// Removes incomplete output so it is never mistaken for a complete file (acceptance #18).
    private func cleanupPartial(_ t: TransferTask) async {
        let fs = t.destination.fs
        if fs.isLocal {
            try? FileManager.default.removeItem(atPath: t.destinationPath + ".nesta-part")
        } else if t.transferred > 0 || t.resumeOffset > 0 {
            try? await fs.remove(t.destinationPath, isDirectory: false)
        }
        t.resumeOffset = 0
    }

    private func release(_ t: TransferTask) async {
        guard !t.stampsReleased else { return }
        t.stampsReleased = true
        for p in t.parentStamps.reversed() {   // deepest first
            p.remaining -= 1
            if p.remaining == 0 { await applyStamp(p) }
        }
    }

    private func applyStamp(_ s: DirectoryStamp) async {
        guard preserveModificationTime, let d = s.date else { return }
        do { try await s.fs.setModificationDate(d, path: s.path) }
        catch { log(LogEntry(action: .setTime(s.path), result: .warning, detail: error.nesta.logDescription)) }
        await applyCreationDate(s.created ?? d, path: s.path, fs: s.fs) {}
    }

    /// File systems that cannot store a creation date (SFTP v3, FTP without MFCT) are logged once, not per file.
    private var creationUnsupportedLogged: Set<ObjectIdentifier> = []

    /// Sets the destination's creation date: the source's when known, else its modification date,
    /// so a copy never looks created after it was last modified.
    private func applyCreationDate(_ date: Date?, path: String, fs: FileSystem, onFailure: () -> Void) async {
        guard let date else { return }
        guard fs.supportsCreationTime else {
            if creationUnsupportedLogged.insert(ObjectIdentifier(fs)).inserted {
                log(LogEntry(action: .info("\(fs.displayName): the server cannot store creation dates; only modification dates are kept"),
                             result: .info))
            }
            return
        }
        do { try await fs.setCreationDate(date, path: path) }
        catch {
            onFailure()
            log(LogEntry(action: .setTime(path), result: .warning, detail: "creation date: " + error.nesta.logDescription))
        }
    }

    // MARK: - Copy loop (off the main actor; bounded memory: one chunk at a time)

    enum Side { case source, destination }
    struct CopyError: Error { let error: NestaError; let side: Side }

    private nonisolated static func copy(_ t: TransferTask, from src: FileSystem, to dst: FileSystem, partPath: String,
                                         offset: UInt64, chunk: Int) async throws {
        let srcPath = await t.sourcePath
        let progress = ProgressReporter(task: t, start: offset)
        let reader: ReadStream
        do { reader = try await src.openRead(srcPath, offset: offset) }
        catch { throw CopyError(error: error.nesta, side: .source) }
        let writer: WriteStream
        do { writer = try await dst.openWrite(partPath, offset: offset) }
        catch { await reader.close(); throw CopyError(error: error.nesta, side: .destination) }

        do {
            while true {
                try Task.checkCancellation()
                let data: Data
                do { data = try await reader.read(max: chunk) }
                catch { throw CopyError(error: error.nesta, side: .source) }
                if data.isEmpty { break }
                do { try await writer.write(data) }
                catch { throw CopyError(error: error.nesta, side: .destination) }
                await progress.add(data.count)
            }
            await reader.close()
            do { try await writer.finish() }
            catch { throw CopyError(error: error.nesta, side: .destination) }
        } catch {
            await reader.close()
            await writer.abort()
            if error is CancellationError { throw NestaError.cancelled }
            throw error
        }
        await progress.flush()
    }
}

/// Throttles progress updates to the main actor (~10 per second).
actor ProgressReporter {
    let task: TransferTask
    var total: UInt64
    var lastFlush = Date()
    var windowStart = Date()
    var windowBytes: UInt64 = 0

    init(task: TransferTask, start: UInt64) { self.task = task; self.total = start }

    func add(_ n: Int) async {
        total += UInt64(n)
        windowBytes += UInt64(n)
        let now = Date()
        if now.timeIntervalSince(lastFlush) >= 0.1 { await flush(now: now) }
    }

    func flush(now: Date = Date()) async {
        lastFlush = now
        let elapsed = now.timeIntervalSince(windowStart)
        let speed = elapsed > 0.2 ? Double(windowBytes) / elapsed : nil
        if elapsed > 2 { windowStart = now; windowBytes = 0 }
        let t = total
        await MainActor.run {
            task.transferred = t
            if let speed { task.bytesPerSecond = speed }
        }
    }
}
