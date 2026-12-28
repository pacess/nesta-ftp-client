# Nesta FTP Client

A personal macOS FTP / SFTP / FTPS client (macOS 13+, Apple Silicon).
Requirements: `NestaFTPClient_Requirements.md` (kept outside the repository). Architecture: [`docs/PROPOSAL.md`](docs/PROPOSAL.md).

## Status

**Prototype C: window skeleton.** It has the toolbar, the four-column file list, the status bar, the bottom Transfers/Log panel, the theme engine and four-language localization.
Profiles and the remote tree are **demo data** (`Sources/NestaFTPClient/Prototype/DemoData.swift`). Nothing connects to a network yet.

## Requirements to build

- Xcode Command Line Tools (`xcode-select --install`). **Xcode is not required.**
- Python 3 (included with the Command Line Tools)
- From Phase 2: `brew install libssh2` (statically linked into the app)

## Build & run

```sh
Scripts/build-app.sh            # release build → build/Nesta FTP Client.app
Scripts/build-app.sh debug      # debug build
open "build/Nesta FTP Client.app"
```

The script:
1. Builds with SwiftPM against the macOS 26.5 SDK. The macOS 27 SDK implements SwiftUI's `@State` as a macro, and that macro's plugin ships only with Xcode.
2. Assembles the `.app` bundle (`Resources/Info.plist`, bundle ID `com.nesta.ftpclient`).
3. Compiles `Resources/Localizable.xcstrings` into `.lproj/Localizable.strings` and `.stringsdict` files using `Scripts/xcstrings2strings.py`, because `xcstringstool` needs Xcode.
4. Signs with Hardened Runtime and no App Sandbox. Signing is ad-hoc by default. For Developer ID:
   `SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" Scripts/build-app.sh`

### Prototype launch arguments

| Argument | Effect |
|---|---|
| `-demoConnect <1…7>` | Connects to a demo profile at launch (1 red, 2 orange, 3 green, 4 blue, 5 yellow, 6 purple, 7 gray) |
| `-demoPanel YES` | Opens the bottom panel |
| `-AppleLanguages '(ja)'` | Forces a language (`en`, `ja`, `zh-Hant`, `zh-Hans`) |
| `-NSRequiresAquaSystemAppearance YES` | Forces Light mode |

Example: `open -n "build/Nesta FTP Client.app" --args -demoConnect 1 -AppleLanguages '(zh-Hant)'`

## Localization

`Resources/Localizable.xcstrings` is the single source of truth: semantic keys, with `en` as the base language plus `ja`, `zh-Hant` and `zh-Hans`. It stays editable in Xcode if Xcode is ever installed. Every user-visible string uses a key. Server 2FA prompts, protocol names and the app name are never translated.

## Layout

```
Sources/NestaFTPClient/
  App/         entry point, menus
  Theme/       Theme: derives all window colours from the profile's base colour (WCAG AA)
  Window/      WindowModel (per-window state), toolbar, status bar, bottom panel
  FileList/    NSOutlineView-based list (virtualized, sortable, lazy folder expansion)
  Profiles/ Bookmarks/ Settings/
  Prototype/   demo data, to be removed in Phase 2
Resources/     Info.plist, entitlements, Localizable.xcstrings
Scripts/       build-app.sh, xcstrings2strings.py
```
