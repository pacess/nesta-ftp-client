# Nesta FTP Client

`This app is named after Nesta Yeung Wing Man, whom I love.`

A personal macOS FTP / SFTP / FTPS client (macOS 13+, Apple Silicon).
Requirements: `NestaFTPClient_Requirements.md` (kept outside the repository). Architecture: [`docs/PROPOSAL.md`](docs/PROPOSAL.md).

## Status

The app is functionally complete. It connects with real SFTP (libssh2) and FTP/FTPS (system libcurl).

- **Auth:** A1–A4 auth, keyboard-interactive 2FA (TOTP auto-fill, Duo-style menus), host-key verification, FTPS certificate pinning.
- **Files:** browsing and transfers (3 at a time per window, mtime preserved), Finder drag and drop, window-to-window server transfers.
- **App:** profiles, bookmarks, the log, and four languages.

See *Manual test checklist* for what still needs to be tried by hand.

## Requirements to build

- Xcode Command Line Tools (`xcode-select --install`). **Xcode is not required.**
- Python 3 (included with the Command Line Tools)
- `brew install libssh2`. libssh2 and its OpenSSL (openssl@4) are linked **statically**, so the app has no Homebrew runtime dependency. libcurl is the system library.

## Build & run

```sh
Scripts/build-app.sh            # release build → build/Nesta FTP Client.app
Scripts/build-app.sh debug      # debug build
open "build/Nesta FTP Client.app"
Scripts/test.sh                 # self-tests (TOTP vectors, transfer engine, …)
python3 Scripts/check-strings.py  # every key used in code is in the catalog, in all 4 languages
```

Version numbers are `{major}.{minor:02}.{build:03}` (for example `1.01.002`). `Resources/version` holds major.minor. `Resources/build-number` goes up by one on every release build; commit it with the release. Debug builds and `NO_BUMP=1 Scripts/build-app.sh` reuse the current number.

The build script:
1. Builds with SwiftPM against the macOS 26.5 SDK. The macOS 27 SDK implements SwiftUI's `@State` as a macro, and that macro's plugin ships only with Xcode.
2. Assembles the `.app` bundle (`Resources/Info.plist`, bundle ID `com.nesta.ftpclient`).
3. Compiles `Resources/Localizable.xcstrings` into `.lproj` files (`Scripts/xcstrings2strings.py`, because `xcstringstool` needs Xcode), then copies the localized privacy prompts from `Resources/InfoPlist/`.
4. Signs with Hardened Runtime and no App Sandbox. Signing is ad-hoc by default. For Developer ID:
   `SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" Scripts/build-app.sh`

### Launch arguments

| Argument | Effect |
|---|---|
| `-connect "<profile name or UUID>"` | The first window connects to that profile at launch |
| `-showLocalPane YES` / `-showSidebar YES` | Shows the local pane or the folder tree |
| `-AppleLanguages '(ja)'` | Forces a language (`en`, `ja`, `zh-Hant`, `zh-Hans`) |
| `-NSRequiresAquaSystemAppearance YES` | Forces Light mode |

Environment variable `NESTA_CURL_VERBOSE=1` prints the FTP dialogue to stderr for debugging. libcurl masks the password.

### Command-line tool

`nesta-cli` (`swift build --product nesta-cli`) exercises the same engine without UI. For example:

```sh
NESTA_PASSWORD=… .build/out/Products/Debug/nesta-cli --host example.com --user me --method password2fa --2fa totp --ls /
.build/out/Products/Debug/nesta-cli --proto ftps --host example.com --user me --get /remote/file ~/Downloads
```

Secrets come only from `NESTA_PASSWORD`, `NESTA_PASSPHRASE` and `NESTA_TOTP_SEED`, or from an interactive prompt. They are never passed as arguments.

## Data locations

| What | Where |
|---|---|
| Profiles, bookmarks, `known_hosts` | `~/Library/Application Support/NestaFTPClient/` |
| Logs (English, daily files, 30-day retention by default) | `~/Library/Logs/NestaFTPClient/` |
| Passwords, passphrases, TOTP Seeds | Keychain, service `com.nesta.ftpclient` |

## Test servers

`Tools/mock-server/` contains local servers for testing. They need a Python venv with `paramiko pyotp pyftpdlib pyopenssl`.

- `mock_sftp_server.py`: SFTP accounts `pw`, `pw2fa`, `kbd`, `duo`, `key` and `key2fa`, covering A1–A4, TOTP and a Duo-style menu.
- `mock_ftp_server.py`: FTP, or FTPS with `--tls cert.pem`. Account `ftpuser` and anonymous.

Their credentials are test-only values documented in the scripts.

## Manual test checklist

These parts need a person at the keyboard. They were not automated.

- Dragging files from Finder onto the list (upload), and from the list to Finder (download through a file promise).
- Dragging between two windows connected to different servers.
- The TOTP prompt and the Duo menu sheet with the 1/2/3 buttons, using the `pw2fa` and `duo` mock accounts.
- The host-key sheet. Delete `known_hosts` to see the first-connection sheet, or edit it to see the changed-key warning.
- The conflict dialog (upload the same file twice).
- Closing a window or quitting while transfers run.
- Restoring windows after quitting with windows connected.

## Localization

`Resources/Localizable.xcstrings` is the single source of truth: semantic keys, with `en` as the base language plus `ja`, `zh-Hant` (Hong Kong terms) and `zh-Hans`. Run `Scripts/check-strings.py` after adding UI text. Server 2FA prompts, protocol names and the app name are never translated.

## Layout

```
Sources/
  NestaCore/        engine, no UI
    SSH/            libssh2 session, keyboard-interactive, known_hosts, SFTP file system
    FTP/            libcurl FTP/FTPS file system (FEAT, MLSD/LIST, MFMT, TLS pinning)
    FileSystem/     FileSystem protocol, local file system
    Transfer/       transfer queue (concurrency, conflicts, mtime, pause/resume)
    Security/       Keychain, TOTP (RFC 6238)
    Log/ Model/
  NestaFTPClient/   SwiftUI/AppKit app
    App/            entry point, menus, settings, profile/bookmark stores
    Connection/     per-window connection state, auth sheets
    Browser/        browsing model (history, search), log store
    Window/         WindowModel, main window, toolbar, status bar, panels, sheets
    FileList/       NSOutlineView list (virtualized, drag and drop, context menus)
    Theme/ Profiles/ Bookmarks/ Settings/
  nesta-cli/        command-line tool
  nesta-selftest/   self-tests (`Scripts/test.sh`)
  CLibSSH2/ CNestaCurl/   C module maps and shims
Resources/          Info.plist, entitlements, Localizable.xcstrings, InfoPlist/*.strings
Scripts/            build-app.sh, test.sh, xcstrings2strings.py, check-strings.py
Tools/mock-server/  local SFTP and FTP test servers
```
