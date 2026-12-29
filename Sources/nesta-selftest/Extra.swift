import Foundation
@testable import NestaCore

// Further test suites register here.
let extraTests: [TestCase] = [
    .init(name: "Transfer.keepsCreationAndModificationDates") { try await DateTests().fileAndFolderKeepBothDates() },
    .init(name: "Transfer.creationFallsBackToModified") { try await DateTests().unknownCreationUsesModified() },
    .init(name: "FTP.mlsdCreateFact") {
        let i = FTPFileSystem.parseMLSD("type=file;size=10;modify=20200102120045;create=20180506094640; a.txt", dir: "/d")
        try expect(i?.created == Date(timeIntervalSince1970: 1_525_600_000), "create parsed: \(String(describing: i?.created))")
        try expect(i?.modified == Date(timeIntervalSince1970: 1_577_966_445), "modify parsed")
    },
]

@MainActor struct DateTests {
    let created = Date(timeIntervalSince1970: 1_525_600_000)    // 2018-05-06
    let modified = Date(timeIntervalSince1970: 1_577_966_445)   // 2020-01-02 12:00:45

    func birth(_ path: String) throws -> Date {
        try FileManager.default.attributesOfItem(atPath: path)[.creationDate] as! Date
    }
    func mtime(_ path: String) throws -> Date {
        try FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as! Date
    }

    func fileAndFolderKeepBothDates() async throws {
        let t = TransferTests()
        let src = try t.tempDir(), dst = try t.tempDir()
        let fs = LocalFileSystem()
        let folder = (src as NSString).appendingPathComponent("Album")
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let file = (folder as NSString).appendingPathComponent("photo.jpg")
        try Data(repeating: 7, count: 50_000).write(to: URL(fileURLWithPath: file))
        for p in [file, folder] {
            try await fs.setModificationDate(modified, path: p)
            try await fs.setCreationDate(created, path: p)
        }
        try expect(abs(try birth(file).timeIntervalSince(created)) < 1, "source birth time set")

        let q = TransferQueue()
        let ep = Endpoint(fs: fs, label: "local")
        await q.enqueue([try await fs.stat(folder)], from: ep, to: ep, destinationDirectory: dst)
        try await t.waitIdle(q)
        let outFile = (dst as NSString).appendingPathComponent("Album/photo.jpg")
        let outDir = (dst as NSString).appendingPathComponent("Album")
        try? await Task.sleep(nanoseconds: 200_000_000)
        for p in [outFile, outDir] {
            let b = try birth(p), m = try mtime(p)
            try expect(abs(b.timeIntervalSince(created)) < 1, "created kept for \(p): \(b)")
            try expect(abs(m.timeIntervalSince(modified)) < 1, "modified kept for \(p): \(m)")
        }
    }

    func unknownCreationUsesModified() async throws {
        let t = TransferTests()
        let src = try t.tempDir(), dst = try t.tempDir()
        let fs = LocalFileSystem()
        let file = (src as NSString).appendingPathComponent("a.txt")
        try Data("hi".utf8).write(to: URL(fileURLWithPath: file))
        try await fs.setModificationDate(modified, path: file)
        // Simulate an SFTP source: no creation date known.
        let item = RemoteItem(path: file, name: "a.txt", isDirectory: false, size: 2, modified: modified)
        let q = TransferQueue()
        let ep = Endpoint(fs: fs, label: "local")
        await q.enqueue([item], from: ep, to: ep, destinationDirectory: dst)
        try await t.waitIdle(q)
        let out = (dst as NSString).appendingPathComponent("a.txt")
        let b = try birth(out)
        try expect(abs(b.timeIntervalSince(modified)) < 1, "created = modified when unknown: \(b)")
        try expect(abs(try mtime(out).timeIntervalSince(modified)) < 1, "modified kept")
    }
}
