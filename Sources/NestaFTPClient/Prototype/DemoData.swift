import AppKit

// PROTOTYPE C ONLY — fake profiles and a fake remote tree so the window can be reviewed
// without a server. Replaced by real Profile storage and SFTP listing in Phase 2.

struct DemoProfile: Identifiable, Hashable {
    let id: String
    let name: String
    let host: String
    let port: Int
    let proto: String
    let color: PaletteColor
    let defaultRemotePath: String
}

enum DemoData {
    static let profiles: [DemoProfile] = [
        DemoProfile(id: "1", name: "Production", host: "prod.example.com", port: 22, proto: "SFTP", color: .red, defaultRemotePath: "/var/www"),
        DemoProfile(id: "2", name: "Staging", host: "staging.example.com", port: 22, proto: "SFTP", color: .orange, defaultRemotePath: "/var/www"),
        DemoProfile(id: "3", name: "NAS", host: "nas.local", port: 22, proto: "SFTP", color: .green, defaultRemotePath: "/home/demo"),
        DemoProfile(id: "4", name: "Media Server", host: "media.example.net", port: 21, proto: "FTP", color: .blue, defaultRemotePath: "/"),
        DemoProfile(id: "5", name: "Lab Yellow", host: "lab.example.org", port: 22, proto: "SFTP", color: .yellow, defaultRemotePath: "/"),
        DemoProfile(id: "6", name: "Archive", host: "archive.example.org", port: 22, proto: "SFTP", color: .purple, defaultRemotePath: "/"),
        DemoProfile(id: "7", name: "Legacy", host: "legacy.example.org", port: 22, proto: "SFTP", color: .gray, defaultRemotePath: "/"),
    ]

    private static let now = Date()
    private static func d(_ daysAgo: Double) -> Date { now.addingTimeInterval(-daysAgo * 86_400) }

    private static let tree: [String: [(String, Bool, UInt64?, Double)]] = [
        "/": [("var", true, nil, 30), ("home", true, nil, 90), ("etc", true, nil, 200), ("readme.txt", false, 1_204, 3)],
        "/var": [("www", true, nil, 2), ("log", true, nil, 0.1)],
        "/var/www": [
            ("index.html", false, 18_432, 1), ("style.css", false, 7_210, 1), ("app.js", false, 254_880, 0.5),
            ("images", true, nil, 4), ("downloads", true, nil, 12), (".htaccess", false, 312, 40),
            ("報告書_2026.pdf", false, 2_483_200, 6), ("项目计划.xlsx", false, 88_120, 9),
            ("写真アルバム", true, nil, 15), ("🎉 launch notes.md", false, 4_096, 0.2),
            ("backup.tar.gz", false, 5_368_709_120, 20),
        ],
        "/var/www/images": [("logo.png", false, 45_120, 4), ("hero.jpg", false, 1_320_000, 4)],
        "/var/www/downloads": [("installer.dmg", false, 412_000_000, 12)],
        "/var/www/写真アルバム": [("東京タワー.jpg", false, 3_100_000, 15)],
        "/var/log": [("access.log", false, 98_000_000, 0.01), ("error.log", false, 1_200_000, 0.05)],
        "/home": [("demo", true, nil, 10)],
        "/home/demo": [("Documents", true, nil, 5), (".bashrc", false, 3_771, 100), ("notes.txt", false, 920, 1)],
        "/home/demo/Documents": [],
        "/etc": [("hosts", false, 213, 300), ("ssh", true, nil, 300)],
        "/etc/ssh": [("sshd_config", false, 3_282, 300)],
    ]

    static func listing(for path: String) -> [RemoteItem]? {
        guard let entries = tree[path] else { return nil }
        return entries.map { name, isDir, size, age in
            RemoteItem(path: path == "/" ? "/\(name)" : "\(path)/\(name)",
                       name: name, isDirectory: isDir, size: size, modified: d(age))
        }
    }
}
