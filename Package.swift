// swift-tools-version:5.9
// Nesta FTP Client — built with SwiftPM (no Xcode). See README.md and Scripts/build-app.sh.
import PackageDescription

// libssh2 + OpenSSL are linked statically from Homebrew so the app has no Homebrew runtime dependency
// (dylibs from Homebrew would also be rejected by Hardened Runtime library validation).
let brew = "/opt/homebrew/opt"
let staticSSH = [
    "\(brew)/libssh2/lib/libssh2.a",
    "\(brew)/openssl@4/lib/libssl.a",
    "\(brew)/openssl@4/lib/libcrypto.a",
]

let package = Package(
    name: "NestaFTPClient",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "NestaFTPClient", targets: ["NestaFTPClient"]),
        .executable(name: "nesta-cli", targets: ["nesta-cli"]),
    ],
    targets: [
        .systemLibrary(name: "CLibSSH2", path: "Sources/CLibSSH2"),
        .target(name: "CNestaCurl", path: "Sources/CNestaCurl", linkerSettings: [.linkedLibrary("curl")]),
        .target(
            name: "NestaCore",
            dependencies: ["CLibSSH2", "CNestaCurl"],
            path: "Sources/NestaCore",
            swiftSettings: [.unsafeFlags(["-Xcc", "-I/opt/homebrew/include"])],
            linkerSettings: [
                .unsafeFlags(staticSSH),
                .linkedLibrary("z"),
                .linkedFramework("Security"),
            ]
        ),
        .executableTarget(
            name: "NestaFTPClient",
            dependencies: ["NestaCore"],
            path: "Sources/NestaFTPClient",
            swiftSettings: [.unsafeFlags(["-Xcc", "-I/opt/homebrew/include"])]
        ),
        .executableTarget(
            name: "nesta-cli",
            dependencies: ["NestaCore"],
            path: "Sources/nesta-cli",
            swiftSettings: [.unsafeFlags(["-Xcc", "-I/opt/homebrew/include"])]
        ),
        // Unit tests as a plain executable (swift-testing macros are unreliable without Xcode).
        .executableTarget(
            name: "nesta-selftest",
            dependencies: ["NestaCore"],
            path: "Sources/nesta-selftest",
            swiftSettings: [.unsafeFlags(["-Xcc", "-I/opt/homebrew/include", "-enable-testing"])]
        ),
    ]
)
