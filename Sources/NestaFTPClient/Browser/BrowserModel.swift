import AppKit
import NestaCore
import SwiftUI

/// Browsing state for one file list: the server list, or the optional local pane (§5.2).
/// Each window has its own instances, so history is per window.
@MainActor
final class BrowserModel: ObservableObject {
    let isLocal: Bool
    private(set) var fs: FileSystem?

    @Published private(set) var currentPath = "/"
    @Published var pathFieldText = "/"
    @Published private(set) var recentPaths: [String] = []
    @Published private(set) var items: [RemoteItem] = []
    @Published private(set) var loading = false
    @Published var selection: [RemoteItem] = []
    @Published var searchText = "" { didSet { if searchText != oldValue { searchChanged() } } }
    @Published var recursiveSearch = false { didSet { searchChanged() } }
    @Published private(set) var searchResults: [RemoteItem]?
    @Published private(set) var searching = false
    @Published var showHidden = false
    @Published private(set) var freeSpace: UInt64?
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false

    private var backStack: [String] = [] { didSet { canGoBack = !backStack.isEmpty } }
    private var forwardStack: [String] = [] { didSet { canGoForward = !forwardStack.isEmpty } }
    private var searchTask: Task<Void, Never>?
    private var loadGeneration = 0

    var log: (LogEntry) -> Void = { _ in }
    var onError: (NestaError) -> Void = { _ in }

    init(isLocal: Bool) { self.isLocal = isLocal }

    var isReady: Bool { fs != nil }
    var canGoUp: Bool { isReady && currentPath != "/" }

    var visibleItems: [RemoteItem] {
        let base = searchResults ?? items
        let q = searchText.trimmingCharacters(in: .whitespaces)
        return base.filter { item in
            (showHidden || !item.isHidden)
                && (searchResults != nil || q.isEmpty || item.name.localizedCaseInsensitiveContains(q))
        }
    }

    // MARK: - Lifecycle

    func attach(_ fs: FileSystem, startPath: String) async {
        self.fs = fs
        backStack = []; forwardStack = []
        let resolved = (try? await fs.realpath(startPath.isEmpty ? "." : startPath)) ?? "/"
        let startGen = loadGeneration
        if !(await load(resolved, logFailure: false)), loadGeneration == startGen + 1 {
            // The default path does not exist: fall back to the home / root directory.
            let home = (try? await fs.realpath(".")) ?? "/"
            _ = await load(home)
        }
    }

    func detach() {
        fs = nil
        items = []
        selection = []
        searchResults = nil
        freeSpace = nil
        currentPath = "/"
        pathFieldText = "/"
        backStack = []; forwardStack = []
    }

    // MARK: - Navigation

    /// Path field Enter (§5.1): invalid path → error and restore the last valid path.
    func submitPathField() {
        let target = isLocal ? (NSString(string: pathFieldText).expandingTildeInPath as String)
            : RemotePath.normalize(pathFieldText, relativeTo: currentPath)
        Task {
            if !(await navigate(to: target)) {
                pathFieldText = currentPath
            }
        }
    }

    @discardableResult
    func navigate(to path: String) async -> Bool {
        guard fs != nil else { return false }
        let previous = currentPath
        var target = path
        if !isLocal, path.hasPrefix("~") || path == "." { target = (try? await fs!.realpath(path)) ?? path }
        guard await load(target) else { return false }
        if target != previous {
            backStack.append(previous)
            forwardStack.removeAll()
        }
        return true
    }

    func open(_ item: RemoteItem) {
        guard item.isDirectory else { return }
        Task { await navigate(to: item.path) }
    }

    func goBack() {
        guard let prev = backStack.last else { return }
        Task {
            if await load(prev) {
                backStack.removeLast()
                forwardStack.append(lastLoadedFrom)
            }
        }
    }

    func goForward() {
        guard let next = forwardStack.last else { return }
        Task {
            if await load(next) {
                forwardStack.removeLast()
                backStack.append(lastLoadedFrom)
            }
        }
    }

    func goUp() {
        guard canGoUp else { return }
        let parent = isLocal ? (currentPath as NSString).deletingLastPathComponent : RemotePath.parent(currentPath)
        Task { await navigate(to: parent.isEmpty ? "/" : parent) }
    }

    func refresh() {
        guard fs != nil else { return }
        Task { _ = await load(currentPath, pushRecent: false) }
    }

    private var lastLoadedFrom = "/"

    /// Loads a directory listing. Returns false (and reports) if it fails.
    @discardableResult
    private func load(_ path: String, pushRecent: Bool = true, logFailure: Bool = true) async -> Bool {
        guard let fs else { return false }
        loadGeneration += 1
        let gen = loadGeneration
        loading = true
        defer { if gen == loadGeneration { loading = false } }
        do {
            let list = try await fs.list(path)
            guard gen == loadGeneration else { return false }
            lastLoadedFrom = currentPath
            currentPath = path
            pathFieldText = path
            items = list
            selection = []
            if !searchText.isEmpty { searchChanged() }
            if pushRecent {
                recentPaths.removeAll { $0 == path }
                recentPaths.insert(path, at: 0)
                if recentPaths.count > 20 { recentPaths.removeLast() }
            }
            if !isLocal { log(LogEntry(action: .list(path), result: .success, detail: "\(list.count) items")) }
            Task { freeSpace = await fs.freeSpace(path) }
            return true
        } catch {
            let e = error.nesta
            if logFailure {
                log(LogEntry(action: .list(path), result: .failure, detail: e.logDescription))
                onError(e)
            }
            return false
        }
    }

    func children(of path: String) async -> [RemoteItem] {
        guard let fs else { return [] }
        do { return try await fs.list(path) }
        catch {
            log(LogEntry(action: .list(path), result: .failure, detail: error.nesta.logDescription))
            return []
        }
    }

    // MARK: - Search (§5.2): non-recursive filters the loaded list; recursive walks subfolders.

    private func searchChanged() {
        searchTask?.cancel()
        let q = searchText.trimmingCharacters(in: .whitespaces)
        guard recursiveSearch, !q.isEmpty, let fs else {
            searchResults = nil
            searching = false
            return
        }
        let root = currentPath
        searching = true
        searchTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            var results: [RemoteItem] = []
            var queue: [(String, Int)] = [(root, 0)]
            var scanned = 0
            while !queue.isEmpty, !Task.isCancelled, scanned < 50_000, results.count < 5_000 {
                let (dir, depth) = queue.removeFirst()
                guard let list = try? await fs.list(dir) else { continue }
                scanned += list.count
                for item in list {
                    if item.name.localizedCaseInsensitiveContains(q) {
                        let rel = String(item.path.dropFirst(root == "/" ? 1 : root.count + 1))
                        results.append(RemoteItem(path: item.path, name: rel, isDirectory: item.isDirectory,
                                                  isSymlink: item.isSymlink, size: item.size, modified: item.modified))
                    }
                    if item.isDirectory, !item.isSymlink, depth < 12, self?.showHidden == true || !item.isHidden {
                        queue.append((item.path, depth + 1))
                    }
                }
                if let self, !Task.isCancelled { self.searchResults = results }
            }
            if let self, !Task.isCancelled {
                self.searchResults = results
                self.searching = false
            }
        }
    }

    // MARK: - File operations

    func makeFolder(named name: String) async -> Bool {
        guard let fs else { return false }
        let path = isLocal ? (currentPath as NSString).appendingPathComponent(name) : RemotePath.join(currentPath, name)
        do {
            try await fs.mkdir(path)
            log(LogEntry(action: .mkdir(path), result: .success))
            refresh()
            return true
        } catch {
            log(LogEntry(action: .mkdir(path), result: .failure, detail: error.nesta.logDescription))
            onError(error.nesta)
            return false
        }
    }

    func rename(_ item: RemoteItem, to newName: String) async {
        guard let fs, !newName.isEmpty, newName != item.name else { return }
        let dir = isLocal ? (item.path as NSString).deletingLastPathComponent : RemotePath.parent(item.path)
        let dest = isLocal ? (dir as NSString).appendingPathComponent(newName) : RemotePath.join(dir, newName)
        do {
            if await fs.exists(dest) != nil { throw NestaError.fileExists(dest) }
            try await fs.rename(item.path, to: dest)
            log(LogEntry(action: .rename(item.path, dest), result: .success))
        } catch {
            log(LogEntry(action: .rename(item.path, dest), result: .failure, detail: error.nesta.logDescription))
            onError(error.nesta)
        }
        refresh()
    }

    /// Deletes files and folders (folders recursively).
    func delete(_ items: [RemoteItem]) async {
        guard let fs else { return }
        for item in items {
            do {
                try await deleteRecursive(item, fs: fs)
                log(LogEntry(action: .delete(item.path), result: .success))
            } catch {
                log(LogEntry(action: .delete(item.path), result: .failure, detail: error.nesta.logDescription))
                onError(error.nesta)
                break
            }
        }
        refresh()
    }

    private func deleteRecursive(_ item: RemoteItem, fs: FileSystem) async throws {
        if item.isDirectory && !item.isSymlink && !fs.isLocal {
            for child in try await fs.list(item.path) { try await deleteRecursive(child, fs: fs) }
        }
        try await fs.remove(item.path, isDirectory: item.isDirectory && !item.isSymlink)
    }
}

/// Per-window log (§9). Also written to ~/Library/Logs/NestaFTPClient in English.
@MainActor
final class LogStore: ObservableObject {
    @Published private(set) var entries: [LogEntry] = []
    var context = "-"
    private let maxEntries = 5_000

    func add(_ e: LogEntry) {
        entries.append(e)
        if entries.count > maxEntries { entries.removeFirst(entries.count - maxEntries) }
        LogFileWriter.shared.write(e, context: context)
    }

    func clear() { entries.removeAll() }

    var last: LogEntry? { entries.last }

    func text(_ list: [LogEntry]) -> String {
        list.map { e in
            let d = e.detail.isEmpty ? "" : " — \(LogRedactor.redact(e.detail))"
            return "\(e.timestamp)  [\(e.result.rawValue.uppercased())]  \(LogRedactor.redact(e.action.english))\(d)"
        }.joined(separator: "\n")
    }
}
