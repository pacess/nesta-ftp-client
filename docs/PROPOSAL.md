# Nesta FTP Client — Project Structure & Module Proposal

Status: **approved 2026-12-28**, with the decisions below.

## Decisions (2026-12-28)
| Question | Decision |
|---|---|
| Xcode | **Not installed, and won't be.** Build with SwiftPM + `Scripts/build-app.sh`. The String Catalog is compiled to `.strings` by `Scripts/xcstrings2strings.py`. No XcodeGen project |
| Architecture | **Apple Silicon only**. libssh2 + OpenSSL linked statically from Homebrew |
| FTP | libcurl (system) |
| Signing | Ad-hoc for now. Developer ID added later through `SIGN_IDENTITY` |
| Queue / Log panel | Collapsible **bottom panel** |
| Duo | The whole menu arrives in **a single prompt** |
| Restore windows on launch | **On** by default |
| Bookmark click while disconnected | **Auto-connect** |

---

## 1. Build environment findings (blocking)

| Item | Found on this Mac | Impact |
|---|---|---|
| Xcode | **Not installed** (only Command Line Tools) | No `.xcodeproj` build, no `xcstringstool` (String Catalog compile), no `actool`, no Xcode signing UI |
| Swift | 6.4.2 (CLT) | OK |
| libssh2 | Homebrew, **arm64 only**, dynamically linked to Homebrew OpenSSL 4 | Fine for prototypes; not shippable as a Universal app |
| libcurl | In macOS SDK (`/usr/lib/libcurl`, universal) | Usable for FTP/FTPS with no extra dependency |
| Docker / local SSH test server | None | Prototype A must be tested against your real server |

**Recommendation:** install Xcode (26+) before Phase 1. The spec requires an Xcode project, a String Catalog and Hardened Runtime signing. All of these are first-class in Xcode and awkward without it.
While Xcode installs, I can start the prototypes with SwiftPM, because prototypes do not need localization or signing.

---

## 2. Repository layout

```
nesta-ftp-client/
├─ README.md                      # build instructions (§0.7)
├─ project.yml                    # XcodeGen spec → generates NestaFTPClient.xcodeproj (reproducible, diff-friendly)
├─ Scripts/
│  ├─ build-deps.sh               # builds Universal (arm64+x86_64) static OpenSSL 3 + libssh2 → Vendor/
│  ├─ package.sh                  # build, ad-hoc/Developer ID sign, Hardened Runtime, zip/dmg
│  └─ check-secrets.sh            # grep built settings/logs for leaked secrets (acceptance #12)
├─ Vendor/
│  └─ CLibSSH2.xcframework        # static, universal; module map exposes libssh2 to Swift
├─ Packages/
│  └─ NestaCore/                  # Swift package: all non-UI logic, unit-testable without the app
│     ├─ Sources/
│     │  ├─ CLibSSH2Shim/         # tiny C shim: kbd-interactive callback trampoline, macros libssh2 exposes as C macros
│     │  ├─ NestaCore/            # see §3
│     └─ Tests/NestaCoreTests/    # TOTP RFC 6238 vectors, otpauth parsing, FTP reply/MLSD parsing, Theme contrast, path normalisation, queue scheduling
├─ NestaFTPClient/                # app target
│  ├─ App/                        # @main, WindowGroup, Commands (menus, shortcuts), AppDelegate bridge
│  ├─ Window/                     # per-window WindowModel, NSToolbar host, status bar
│  ├─ FileList/                   # NSOutlineView wrapper (virtualized, columns, sort, disclosure, drag/drop)
│  ├─ LocalPane/                  # optional local pane (reuses FileList with a LocalFileSystem backend)
│  ├─ Sidebar/                    # optional directory tree
│  ├─ Profiles/                   # popover list, editor sheet, import/export
│  ├─ Bookmarks/                  # popover list, editor
│  ├─ Auth/                       # host-key sheet, kbd-interactive sheet (TOTP / Duo / generic), waiting UI
│  ├─ Transfers/                  # queue panel, conflict dialog
│  ├─ Log/                        # log panel
│  ├─ Settings/                   # Settings scene
│  ├─ Theme/                      # Theme environment + NSWindow tinting
│  └─ Resources/
│     ├─ Localizable.xcstrings    # en (base), ja, zh-Hant, zh-Hans
│     ├─ InfoPlist.xcstrings
│     └─ Assets.xcassets
└─ Prototypes/                    # A, B, C (throwaway, kept for reference)
```

---

## 3. Module design (`NestaCore`)

### 3.1 Protocol abstraction
```swift
protocol RemoteFileSystem: Actor {
    func list(_ path: RemotePath) async throws -> [RemoteItem]
    func stat(_ path: RemotePath) async throws -> RemoteItem
    func openRead(_ path: RemotePath, offset: UInt64) async throws -> any ByteSource
    func openWrite(_ path: RemotePath, offset: UInt64, truncate: Bool) async throws -> any ByteSink
    func setModificationDate(_ date: Date, for path: RemotePath) async throws   // §7.3
    func mkdir / rename / remove / removeDirectory / realpath
    func freeSpace(_ path: RemotePath) async -> UInt64?                         // nil → "—"
}
```
`ByteSource` and `ByteSink` are async chunk streams, so one transfer engine handles all four pairs: local→remote, remote→local, remote→remote (bounded buffer, §8) and local→local. A `LocalFileSystem` also implements the protocol, so the local pane uses the same code.

### 3.2 SSH / SFTP (libssh2)
- `SSHConnection` (actor): one TCP socket and one authenticated `LIBSSH2_SESSION`. It owns a **serial executor on a dedicated thread**, because a libssh2 session is not thread-safe. Non-blocking mode with a `poll()` loop, so cancellation and timeouts work.
- `SFTPChannelPool`: opens up to *N* SFTP channels on the **same** session (§3.3 "reuse"). If `libssh2_sftp_init` fails with a channel-limit error, it falls back to a second `SSHConnection`, after asking the user (that triggers 2FA again).
- `HostKeyVerifier`: SHA-256 fingerprint, stored in `~/Library/Application Support/NestaFTPClient/known_hosts` (OpenSSH format). It returns new, match or **changed**, and the UI shows a warning sheet.
- `AlgorithmPolicy`: modern key-exchange, cipher and MAC lists by default. A "compatibility mode" adds legacy algorithms (ssh-rsa/SHA-1, CBC, diffie-hellman-group1/14-sha1).
- Keep-alive through `libssh2_keepalive_config`. A disconnect detector moves the session to `.disconnected(reason)`.

### 3.3 Authentication state machine
```
connect → hostkey check → userauth_list
   A1: password            (or kbd-interactive round 1 recognised as password prompt)
   A2: password → kbd-interactive (2FA)
   A3: publickey(file, passphrase)
   A4: publickey → kbd-interactive (2FA)
```
- `KeyboardInteractiveBroker`: the libssh2 C callback is synchronous. The shim blocks the SSH thread on a semaphore while it hands `[Prompt(text, echo)]` plus the name and instruction to an `AsyncStream`. The UI or an auto-responder answers, and the callback then continues. This handles **any number of rounds and prompts** with no assumptions (§3.3).
- Responder chain for each prompt, in order:
  1. password-like prompt and a saved password → fill
  2. TOTP type with a seed → `TOTPGenerator` (waits for the next window if less than 3 s remain; one automatic retry with the next code)
  3. Duo type with auto-answer on → the configured answer
  4. otherwise → UI sheet (TOTP: digits only, whitespace stripped; Duo: raw menu text plus 1, 2, 3 buttons and a passcode field)
- After a response is sent: "Waiting for verification…" with Cancel, and a timeout (default 60 s, configurable).
- Responses are never logged and never stored. They exist only in a buffer that is zeroed after use.

### 3.4 FTP / FTPS
**Recommendation: libcurl** (system copy, universal, no extra dependency). It supports PASV, explicit TLS (`CURLUSESSL_ALL`), `FEAT`/`MLSD`/`MDTM`/`MFMT` through `CURLOPT_CUSTOMREQUEST`/`QUOTE`, streaming read/write callbacks (needed for the server-to-server relay), and offset resume. Self-signed certificates: "trust and remember" stores the SPKI SHA-256 pin and passes it with `CURLOPT_PINNEDPUBLICKEY`.
`FTPFileSystem` keeps one control connection for listing and opens its own curl handles for each transfer.

### 3.5 Profiles, secrets, bookmarks, settings
- `Profile` (Codable), stored in `Application Support/NestaFTPClient/profiles.json`. It holds **no secrets**, only `id`.
- `KeychainStore`: service `com.nesta.ftpclient`, account `"<profileID>.password" | ".passphrase" | ".totpSeed"`.
- `ProfileExporter`: secrets are excluded by default. An opt-in checkbox includes them, after a risk warning.
- `Bookmark`, stored in `bookmarks.json` (profile-bound or global).
- `AppSettings`: `UserDefaults` for simple preferences.

### 3.6 Transfer engine
- `TransferQueue` (actor, **one per window**, so the limit is counted per destination window, §7.2): FIFO, maximum 3 concurrent (configurable), with pause, resume, cancel, retry and clear-completed.
- `TransferJob`: expands folders recursively into file tasks. Folder mtimes are applied **after** all children finish. It skips `.DS_Store`, and resolves symlinks and aliases according to settings.
- Conflict resolution: `ConflictResolver` asks the UI once and can apply the answer to all remaining files (overwrite / skip / rename / overwrite only if newer).
- mtime is applied after the file is closed. A failure there is a **warning**, not a failed transfer.
- Partial downloads are written to `name.nesta-part`, then renamed atomically on success and deleted on failure (acceptance #18).
- Supports files over 4 GB (UInt64 offsets everywhere) and optional resume from an offset.

### 3.7 Log
- `LogStore` (one per window, plus a shared file writer): `yyyy-MM-dd HH:mm:ss` with a fixed `en_US_POSIX` locale, action, result and message. File entries are in English; UI entries use localized display text.
- A `Redactor` filters every message. Secrets also never reach the logger by construction, because they are typed as `Secret` wrappers whose `description` is `"<redacted>"`.
- Daily file rotation in `~/Library/Logs/NestaFTPClient/`, with configurable retention.

### 3.8 Theme
- `Theme(base: Color, intensity: .low/.medium/.high, colorScheme, isKeyWindow)` produces colors for the title bar, toolbar, list tint, status bar, panel and text colors. Text is black or white, chosen by WCAG relative luminance so contrast is at least 4.5:1, with unit tests. Dark mode lowers lightness and saturation.
- Neutral (system) colors apply while disconnected. The change animates in over about 0.3 s.

---

## 4. UI technology decisions

| Area | Choice | Why |
|---|---|---|
| Windows | SwiftUI `WindowGroup(for: WindowRestoration.self)` | Cmd+N, per-window state, restoration |
| Toolbar | SwiftUI `.toolbar` with `ToolbarItem` placements (customizable IDs) | Native collapse into the overflow menu. Fall back to an `NSToolbar` bridge if collapse priority cannot be controlled |
| File list | **AppKit `NSOutlineView`** in `NSViewRepresentable` | Smooth with 10k+ rows, disclosure triangles, `NSFilePromiseProvider`, custom pasteboard types, Finder-identical behaviour |
| Popovers, sheets, settings, queue and log panels | SwiftUI | Simpler code |
| Window tint | SwiftUI backgrounds plus `NSWindow.titlebarAppearsTransparent` and a background color | Lets the whole window take the profile color |

Drag and drop pasteboard types:
- Finder → app: `public.file-url`
- App → Finder: `NSFilePromiseProvider`. The delegate's `writePromiseTo:completionHandler:` starts the queue task and calls the completion handler when the task finishes, on a dedicated `OperationQueue`, so Finder never blocks.
- Window ↔ window: `com.nesta.ftpclient.remote-items` (JSON with the source window ID, profile ID and paths)

---

## 5. Prototypes (before Phase 1)

| | Goal | Deliverable | Needs from you |
|---|---|---|---|
| **A** | libssh2 connection + keyboard-interactive with multiple rounds (TOTP and Duo) | A command-line tool, `nesta-proto-auth`, that prints each round's prompts verbatim, reads answers from stdin (or computes TOTP from a seed in an environment variable), and reports the auth methods offered | You run it against your real servers (I will not handle your credentials) |
| **B** | `NSFilePromiseProvider` with a long download | A small app: drag a fake "remote" file (slow 2 GB synthetic stream) to Finder; checks that neither app freezes, progress updates, cancelling cleans up the partial file | You drag it to the Desktop and a Finder window |
| **C** | Window skeleton | Toolbar in the spec's order, empty list with four columns, status bar, neutral or colored theme toggle | Visual approval |

---

## 6. Phases
Same as requirement §12 (1 skeleton & l10n → 2 profiles & SFTP → 3 transfer engine → 4 2FA → 5 drag & drop & multi-window → 6 bookmarks, theme, status bar → 7 FTP/FTPS → 8 polish & packaging). Each phase ends with a build, unit tests and a short manual test checklist for you.

---

## 7. Open questions

1. **Xcode:** will you install Xcode? If not, I will build with SwiftPM plus a script that assembles the `.app`. In that case the String Catalog cannot be compiled natively, and I would convert it to `.strings` files at build time with a small script.
2. **Universal binary:** is it acceptable for prototypes and early phases to be arm64-only (Homebrew libssh2), with the Universal static build (`build-deps.sh`) added in Phase 8? Or do you need Intel from day one?
3. **FTP implementation:** do you agree with libcurl rather than a custom implementation?
4. **Code signing:** do you have a Developer ID certificate, or should packaging use ad-hoc signing?
5. **Queue and Log panel default:** the spec allows a popover, a bottom panel or a floating window. I propose a **collapsible bottom panel** as the default.
6. **Duo server behaviour:** does your Duo server send the menu as one prompt whose text contains the menu (typical `pam_duo`), or as an `instruction` field plus a separate prompt? Prototype A will show this, but knowing it in advance helps.
7. **Restore windows on launch:** off by default, or on?
8. **Bookmark click while disconnected:** prompt the user, or auto-connect? I propose auto-connect, with a one-time confirmation that can be disabled.
