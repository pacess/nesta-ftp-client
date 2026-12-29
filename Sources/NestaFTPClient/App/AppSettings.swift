import Foundation
import NestaCore

/// UserDefaults keys and defaults (non-sensitive preferences only).
enum Pref {
    static let maxConcurrent = "maxConcurrentTransfers"
    static let preserveMtime = "preserveModificationTime"
    static let followLinks = "followSymlinks"
    static let skipDSStore = "skipDSStore"
    static let downloadFolder = "defaultDownloadFolder"
    static let restoreWindows = "restoreWindows"
    static let connectTimeout = "connectTimeout"
    static let duoTimeout = "duoTimeout"
    static let logRetention = "logRetentionDays"
    static let showHidden = "showHiddenFiles"
    static let recursiveSearch = "recursiveSearch"
    static let showLocalPane = "showLocalPane"
    static let showSidebar = "showSidebar"
    static let ftpWarningShown = "ftpPlainWarningShown"
    static let bookmarkAutoConnectConfirmed = "bookmarkAutoConnectConfirmed"
    static let showLastLog = "status.showLastLog"

    static func register() {
        UserDefaults.standard.register(defaults: [
            maxConcurrent: 3,
            preserveMtime: true,
            followLinks: true,
            skipDSStore: true,
            downloadFolder: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0].path,
            restoreWindows: true,
            connectTimeout: 20,
            duoTimeout: 60,
            logRetention: 30,
            showHidden: false,
            recursiveSearch: false,
            showLocalPane: false,
            showSidebar: false,
            showLastLog: false,
        ])
    }

    static var defaults: UserDefaults { .standard }
    static func int(_ k: String) -> Int { defaults.integer(forKey: k) }
    static func bool(_ k: String) -> Bool { defaults.bool(forKey: k) }
    static func string(_ k: String) -> String { defaults.string(forKey: k) ?? "" }
}

/// Profiles stored as JSON in Application Support (no secrets; §4.2).
@MainActor
final class ProfileStore: ObservableObject {
    static let shared = ProfileStore()
    @Published private(set) var profiles: [Profile] = []
    private let url = AppPaths.supportDirectory.appendingPathComponent("profiles.json")

    init() { load() }

    func profile(_ id: UUID?) -> Profile? { id.flatMap { id in profiles.first { $0.id == id } } }

    func upsert(_ p: Profile) {
        if let i = profiles.firstIndex(where: { $0.id == p.id }) { profiles[i] = p } else { profiles.append(p) }
        save()
    }

    func delete(_ p: Profile) {
        profiles.removeAll { $0.id == p.id }
        Keychain.deleteAll(for: p.id)
        BookmarkStore.shared.removeAll(for: p.id)
        save()
    }

    /// Copies a profile including its Keychain secrets.
    func duplicate(_ p: Profile) -> Profile {
        var copy = p
        copy.id = UUID()
        copy.name = String(localized: "profiles.copyName \(p.name)")
        for k in SecretKind.allCases { _ = Keychain.set(Keychain.get(k, for: p.id), k, for: copy.id) }
        upsert(copy)
        return copy
    }

    func move(from: IndexSet, to: Int) {
        profiles.move(fromOffsets: from, toOffset: to)
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: url) else { return }
        profiles = (try? JSONDecoder().decode([Profile].self, from: data)) ?? []
    }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(profiles) { try? data.write(to: url, options: .atomic) }
    }
}

/// Bookmarks as JSON (§6).
@MainActor
final class BookmarkStore: ObservableObject {
    static let shared = BookmarkStore()
    @Published private(set) var bookmarks: [Bookmark] = []
    private let url = AppPaths.supportDirectory.appendingPathComponent("bookmarks.json")

    init() {
        if let data = try? Data(contentsOf: url) {
            bookmarks = (try? JSONDecoder().decode([Bookmark].self, from: data)) ?? []
        }
    }

    /// Bookmarks visible for a profile: its own plus global local-only ones.
    func visible(for profileID: UUID?) -> [Bookmark] {
        bookmarks.filter { $0.profileID == nil || $0.profileID == profileID }
    }

    func upsert(_ b: Bookmark) {
        var b = b
        if b.remotePath?.isEmpty == true { b.remotePath = nil }
        if b.localPath?.isEmpty == true { b.localPath = nil }
        if let i = bookmarks.firstIndex(where: { $0.id == b.id }) { bookmarks[i] = b } else { bookmarks.append(b) }
        save()
    }

    func delete(_ b: Bookmark) {
        bookmarks.removeAll { $0.id == b.id }
        save()
    }

    func removeAll(for profileID: UUID) {
        bookmarks.removeAll { $0.profileID == profileID }
        save()
    }

    /// Reorders within the visible subset, keeping the others in place.
    func move(visibleFor profileID: UUID?, from: IndexSet, to: Int) {
        var visible = self.visible(for: profileID)
        visible.move(fromOffsets: from, toOffset: to)
        var it = visible.makeIterator()
        bookmarks = bookmarks.map { b in (b.profileID == nil || b.profileID == profileID) ? it.next()! : b }
        save()
    }

    func replaceAll(_ list: [Bookmark]) { bookmarks = list; save() }

    private func save() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(bookmarks) { try? data.write(to: url, options: .atomic) }
    }
}

/// Lets windows find each other's connections (window-to-window drag, §8).
@MainActor
final class WindowRegistry {
    static let shared = WindowRegistry()
    private var models: [UUID: WeakModel] = [:]
    struct WeakModel { weak var model: WindowModel? }

    func register(_ m: WindowModel) { models[m.windowID] = WeakModel(model: m) }
    func unregister(_ m: WindowModel) { models[m.windowID] = nil }
    func model(_ id: UUID) -> WindowModel? { models[id]?.model }
    var all: [WindowModel] { models.values.compactMap(\.model) }
    func applySettingsToAll() { all.forEach { $0.applySettings() } }
}
