import Foundation
@testable import NestaCore

/// A LocalFileSystem that slows reads so concurrency can be observed.
final class SlowLocalFS: FileSystem, @unchecked Sendable {
    let base = LocalFileSystem()
    let lock = NSLock()
    var openReads = 0
    var maxOpenReads = 0
    var isLocal: Bool { true }
    var displayName: String { "slow" }
    var supportsModificationTime: Bool { true }

    func list(_ path: String) async throws -> [RemoteItem] { try await base.list(path) }
    func stat(_ path: String) async throws -> RemoteItem { try await base.stat(path) }
    func realpath(_ path: String) async throws -> String { path }
    func mkdir(_ path: String) async throws { try await base.mkdir(path) }
    func remove(_ path: String, isDirectory: Bool) async throws { try await base.remove(path, isDirectory: isDirectory) }
    func rename(_ from: String, to: String) async throws { try await base.rename(from, to: to) }
    func setModificationDate(_ date: Date, path: String) async throws { try await base.setModificationDate(date, path: path) }
    func freeSpace(_ path: String) async -> UInt64? { nil }
    func openWrite(_ path: String, offset: UInt64) async throws -> WriteStream { try await base.openWrite(path, offset: offset) }
    func openRead(_ path: String, offset: UInt64) async throws -> ReadStream {
        lock.lock(); openReads += 1; maxOpenReads = max(maxOpenReads, openReads); lock.unlock()
        return SlowReader(inner: try await base.openRead(path, offset: offset), owner: self)
    }
    func closed() { lock.lock(); openReads -= 1; lock.unlock() }
}

final class SlowReader: ReadStream, @unchecked Sendable {
    let inner: ReadStream; let owner: SlowLocalFS; var done = false
    init(inner: ReadStream, owner: SlowLocalFS) { self.inner = inner; self.owner = owner }
    func read(max: Int) async throws -> Data {
        try await Task.sleep(nanoseconds: 30_000_000)
        return try await inner.read(max: max)
    }
    func close() async { if !done { done = true; owner.closed() }; await inner.close() }
}

@MainActor struct TransferTests {
    func tempDir() throws -> String {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("nesta-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }

    func waitIdle(_ q: TransferQueue) async throws {
        for _ in 0..<500 {
            if !q.tasks.isEmpty && q.tasks.allSatisfy({ $0.status.isFinished }) { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        record("queue did not finish")
    }

    func tenFilesRunThreeAtATimeAndKeepMtime() async throws {
        let src = try tempDir(), dst = try tempDir()
        let old = Date(timeIntervalSince1970: 1_577_836_799)   // 2019-12-31 23:59:59 UTC
        var items: [RemoteItem] = []
        for i in 0..<10 {
            let p = (src as NSString).appendingPathComponent("f\(i).bin")
            try Data(repeating: UInt8(i), count: 300_000).write(to: URL(fileURLWithPath: p))
            try await LocalFileSystem.shared.setModificationDate(old, path: p)
            items.append(try await LocalFileSystem.shared.stat(p))
        }
        let slow = SlowLocalFS()
        let q = TransferQueue()
        q.chunkSize = 64 * 1024
        await q.enqueue(items, from: Endpoint(fs: slow, label: "A"), to: Endpoint(fs: LocalFileSystem.shared, label: "B"), destinationDirectory: dst)
        expect(q.activeCount == 3)
        expect(q.queuedCount == 7)
        try await waitIdle(q)
        expect(slow.maxOpenReads == 3)
        for i in 0..<10 {
            let p = (dst as NSString).appendingPathComponent("f\(i).bin")
            let item = try await LocalFileSystem.shared.stat(p)
            expect(item.size == 300_000)
            expect(item.modified.map { Int($0.timeIntervalSince1970) } == Int(old.timeIntervalSince1970))
        }
        expect(!FileManager.default.fileExists(atPath: (dst as NSString).appendingPathComponent("f0.bin.nesta-part")))
    }

    func folderRecursionSkipsDSStoreAndStampsFolders() async throws {
        let src = try tempDir(), dst = try tempDir()
        let fm = FileManager.default
        let root = (src as NSString).appendingPathComponent("写真 アルバム")
        try fm.createDirectory(atPath: (root as NSString).appendingPathComponent("sub/empty"), withIntermediateDirectories: true)
        try Data("a".utf8).write(to: URL(fileURLWithPath: (root as NSString).appendingPathComponent("東京.txt")))
        try Data("b".utf8).write(to: URL(fileURLWithPath: (root as NSString).appendingPathComponent("sub/🎉.md")))
        try Data().write(to: URL(fileURLWithPath: (root as NSString).appendingPathComponent(".DS_Store")))
        let t1 = Date(timeIntervalSince1970: 1_600_000_000), t2 = Date(timeIntervalSince1970: 1_500_000_000)
        try await LocalFileSystem.shared.setModificationDate(t2, path: (root as NSString).appendingPathComponent("sub"))
        try await LocalFileSystem.shared.setModificationDate(t1, path: root)

        let q = TransferQueue()
        let ep = Endpoint(fs: LocalFileSystem.shared, label: "Mac")
        await q.enqueue([try await LocalFileSystem.shared.stat(root)], from: ep, to: ep, destinationDirectory: dst)
        try await waitIdle(q)
        expect(q.tasks.count == 2)
        let out = (dst as NSString).appendingPathComponent("写真 アルバム")
        expect(fm.fileExists(atPath: (out as NSString).appendingPathComponent("sub/🎉.md")))
        expect(fm.fileExists(atPath: (out as NSString).appendingPathComponent("sub/empty")))
        expect(!fm.fileExists(atPath: (out as NSString).appendingPathComponent(".DS_Store")))
        let outRoot = try await LocalFileSystem.shared.stat(out)
        let outSub = try await LocalFileSystem.shared.stat((out as NSString).appendingPathComponent("sub"))
        expect(outRoot.modified.map { Int($0.timeIntervalSince1970) } == 1_600_000_000)
        expect(outSub.modified.map { Int($0.timeIntervalSince1970) } == 1_500_000_000)
    }

    func conflictRenameSkipAndApplyToAll() async throws {
        let src = try tempDir(), dst = try tempDir()
        var items: [RemoteItem] = []
        for n in ["a.txt", "b.txt", "c.txt"] {
            try Data("new".utf8).write(to: URL(fileURLWithPath: (src as NSString).appendingPathComponent(n)))
            try Data("old".utf8).write(to: URL(fileURLWithPath: (dst as NSString).appendingPathComponent(n)))
            items.append(try await LocalFileSystem.shared.stat((src as NSString).appendingPathComponent(n)))
        }
        let q = TransferQueue()
        var asked = 0
        q.resolveConflict = { _ in asked += 1; return ConflictAnswer(choice: .rename, applyToAll: true) }
        let ep = Endpoint(fs: LocalFileSystem.shared, label: "Mac")
        await q.enqueue(items, from: ep, to: ep, destinationDirectory: dst)
        try await waitIdle(q)
        expect(asked == 1)
        for n in ["a 2.txt", "b 2.txt", "c 2.txt"] {
            try expect(String(contentsOfFile: (dst as NSString).appendingPathComponent(n), encoding: .utf8) == "new")
        }
        try expect(String(contentsOfFile: (dst as NSString).appendingPathComponent("a.txt"), encoding: .utf8) == "old")

        let q2 = TransferQueue()
        q2.resolveConflict = { _ in ConflictAnswer(choice: .skip, applyToAll: false) }
        await q2.enqueue([items[0]], from: ep, to: ep, destinationDirectory: dst)
        try await waitIdle(q2)
        expect(q2.tasks.first?.status == .skipped)
    }

    func cancelRemovesPartialFile() async throws {
        let src = try tempDir(), dst = try tempDir()
        let p = (src as NSString).appendingPathComponent("big.bin")
        try Data(count: 4_000_000).write(to: URL(fileURLWithPath: p))
        let q = TransferQueue()
        q.chunkSize = 16 * 1024
        await q.enqueue([try await LocalFileSystem.shared.stat(p)], from: Endpoint(fs: SlowLocalFS(), label: "A"),
                        to: Endpoint(fs: LocalFileSystem.shared, label: "B"), destinationDirectory: dst)
        try await Task.sleep(nanoseconds: 150_000_000)
        let t = try require(q.tasks.first)
        q.cancel(t)
        try await waitIdle(q)
        expect(t.status == .cancelled)
        try expect(FileManager.default.contentsOfDirectory(atPath: dst).isEmpty)
    }

    func pauseThenResumeCompletesIdentically() async throws {
        let src = try tempDir(), dst = try tempDir()
        let p = (src as NSString).appendingPathComponent("r.bin")
        let payload = Data((0..<2_000_000).map { UInt8($0 % 251) })
        try payload.write(to: URL(fileURLWithPath: p))
        let q = TransferQueue()
        q.chunkSize = 32 * 1024
        await q.enqueue([try await LocalFileSystem.shared.stat(p)], from: Endpoint(fs: SlowLocalFS(), label: "A"),
                        to: Endpoint(fs: LocalFileSystem.shared, label: "B"), destinationDirectory: dst)
        try await Task.sleep(nanoseconds: 200_000_000)
        let t = try require(q.tasks.first)
        q.pause(t)
        for _ in 0..<100 where t.status != .paused { try await Task.sleep(nanoseconds: 20_000_000) }
        expect(t.status == .paused)
        expect(t.transferred > 0 && t.transferred < 2_000_000)
        q.resume(t)
        try await waitIdle(q)
        expect(t.status == .completed)
        try expect(Data(contentsOf: URL(fileURLWithPath: (dst as NSString).appendingPathComponent("r.bin"))) == payload)
    }
}
