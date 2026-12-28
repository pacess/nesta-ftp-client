// swift-tools-version:5.9
// Nesta FTP Client — built with SwiftPM (no Xcode). See README.md and Scripts/build-app.sh.
import PackageDescription

let package = Package(
    name: "NestaFTPClient",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "NestaFTPClient", targets: ["NestaFTPClient"])
    ],
    targets: [
        .executableTarget(
            name: "NestaFTPClient",
            path: "Sources/NestaFTPClient"
        )
    ]
)
