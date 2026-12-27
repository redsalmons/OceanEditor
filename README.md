# OceanDiary

Encrypted notes synced over mail ("Adamant Journal"). A portable C++ core (`packages/oceandiary_core`) is
shared by one Flutter app (`app/`) on iOS, Android, macOS, Windows and Linux. Licensed under the GNU Lesser
General Public License v3.0 (see `LICENSE`; the vendored `packages/appflowy_editor` keeps its own license).

## Layout

| Path | What |
|---|---|
| `packages/oceandiary_core/src` | C++17 core: OpenSSL crypto (XChaCha20-Poly1305, Ed25519, HPKE, X.509), SQLite store, sync engine, C API (`ocean_core.h`) |
| `packages/oceandiary_core/lib` | Dart FFI bindings (`OceanCore`) |
| `packages/oceandiary_core/{ios,macos,android,windows}` | Per-platform build glue (podspec / Gradle+CMake / CMake) |
| `packages/oceandiary_core/tests` | Core tests (26 tests, run with CTest) |
| `app/` | Flutter UI (responsive 3-pane / 2-pane / single stack) |
| `tools/` | OpenSSL build scripts |

## Prerequisites

* Flutter 3.44+, CMake 3.14+, Ninja, a C++17 compiler.
* OpenSSL >= 3.2 (HPKE). Mobile/desktop builds link a static `libcrypto` built by the scripts below.

## Build OpenSSL (once)

```sh
tools/build_openssl.sh all-apple      # macOS universal, iOS device, iOS simulator (arm64)
tools/build_openssl.sh xcframeworks   # packs ios/ and macos/ Frameworks/OpenSSLCrypto.xcframework
tools/build_openssl.sh all-android    # needs ANDROID_NDK_ROOT (arm64-v8a, armeabi-v7a, x86_64)
tools/build_openssl.sh all-linux      # linux-x86_64 + linux-arm64 (run on matching-arch Linux)
tools/build_openssl.sh libssl         # adds libssl.a next to libcrypto.a (required by libcurl)
tools/build_openssl.sh libssl-android # same for the Android targets

# libcurl for mail sync (SMTP/IMAP). Desktop builds use the system libcurl; mobile/linux need:
tools/build_zlib.sh all-linux         # static libz.a for the Linux targets (libcurl + core)
tools/build_curl.sh all-apple         # then: tools/build_curl.sh xcframeworks (packs ios/Frameworks/OceanDeps.xcframework)
tools/build_curl.sh all-android       # needs ANDROID_NDK_ROOT
tools/build_curl.sh linux-x86_64      # or linux-arm64; builds zlib automatically
```

`OceanDeps.xcframework` merges libcrypto + libssl + libcurl per iOS slice because Xcode only copies
headers from one vendored xcframework into a pod's header search path.

Windows (PowerShell, Developer prompt): `tools/setup_openssl_windows.ps1` installs `openssl` and `zlib` (payload
compression) via vcpkg, then export the printed `OPENSSL_ROOT_DIR` and `ZLIB_ROOT`.
The script uses `$env:VCPKG_ROOT` if set (otherwise clones vcpkg to `%USERPROFILE%\vcpkg`) and picks
`arm64-windows-static-md` on ARM64 hosts, `x64-windows-static-md` otherwise.
The OpenSSL tarball is fetched from GitHub; behind a proxy export `https_proxy` first.

## Core tests (any host with OpenSSL 3.2+)

```sh
cmake -S packages/oceandiary_core/src -B build/core -G Ninja -DCMAKE_PREFIX_PATH=/opt/homebrew/opt/openssl@3
cmake --build build/core && ctest --test-dir build/core --output-on-failure
```

## App

```sh
cd app
flutter test integration_test/core_ffi_test.dart -d macos   # FFI + pairing flow on the real native library
flutter test integration_test/app_test.dart -d macos        # UI flow
flutter build macos | ios | apk | windows
```

Notes: iOS simulator is arm64-only (no x86_64 OpenSSL slice); macOS requires 11.0+.

Windows (VS 2022 C++ workload, `OPENSSL_ROOT_DIR` exported, Developer Mode on for plugin symlinks):

```powershell
# core tests, from a Developer prompt (vcvarsall arm64 or x64)
cmake -S packages/oceandiary_core/src -B build/core-win -G Ninja -DCMAKE_BUILD_TYPE=Release -DOPENSSL_ROOT_DIR=$env:OPENSSL_ROOT_DIR
cmake --build build/core-win; ctest --test-dir build/core-win --output-on-failure
# app: run integration tests one file per command (several files in one run fail to reconnect on Windows)
flutter test integration_test/core_ffi_test.dart -d windows
flutter test integration_test/desktop_test.dart -d windows   # Ctrl+K/N/S, save on window close (also -d macos)
flutter build windows
```

Windows specifics:

* Secrets: `lib/secure_store.dart` calls `CryptProtectData` directly (current-user scope, `CRYPTPROTECT_UI_FORBIDDEN`,
  per-key entropy) and writes `%APPDATA%\com.oceandiary\oceandiary\<key>.dpapi` atomically. A blob that fails to
  decrypt (other user / machine, corruption) is kept and reported; it is never deleted or replaced. Keys stored by
  earlier builds through flutter_secure_storage are migrated on first read. Other platforms keep flutter_secure_storage
  (Keychain / Keystore / libsecret) unchanged.
* All platforms: a database without its key (e.g. Android Auto Backup restored files but not the Keystore, or a
  Windows profile moved) stops startup instead of silently creating a new identity. The error screen offers to rename
  the database aside (`oceandiary.db.unreadable-<ms>`, never deleted) and start as a new device.
* Closing the window saves the debounced edit (`AppLifecycleListener.onExitRequested`, fed by WM_CLOSE).
* Release/profile builds are single-instance (`Local\OceanDiary.SingleInstance`; a second launch focuses the running
  window). Debug builds skip this so `flutter run` / `flutter test` can relaunch. Minimum window size is 480×600.
* `Runner.rc` CompanyName/ProductName determine the data directory; do not rename them without a migration.

### Markdown editor

New and existing notes open in a single editable, formatted body. Type `# ` for
a heading, `**bold**` for emphasis, or `- [ ] ` for a task. Tab nests a task
under the preceding item; Shift+Tab lifts it one level. The compact icon strip
docks to the left of the document, outside the writing area. Its top eye button
opens editable Markdown source; the `{ }` button returns to formatted editing.
The T menu applies a paragraph style (Body or Heading 1-6) to the block under
the caret and marks the current style.
Fenced code blocks render as embedded cards with a language header and an edit
button. Common languages (shell, java, c/cpp, js/ts, python, html, ...) get
syntax highlighting; `mermaid` blocks render mind maps (`mindmap`) and
flowcharts (`flowchart`/`graph`) above their source. The edit button opens a
modal with a code/mindmap/flowchart type switch, a language picker, a monospace
source field and a live diagram preview; confirm writes back through the normal
autosave path, cancel leaves the block untouched. The block type is chosen
before the dialog opens (mind maps and flowcharts show a read-only type chip);
the toolbar's block menu inserts a code block, mind map or flowchart at the
caret - on the next line when the current line has text - with mermaid
templates prefilled for diagrams.
Both modes use the same encrypted note body and autosave path. Switching modes
alone does not write a revision.

The editor supports headings, emphasis, task lists with Tab/Shift+Tab nesting, fenced code blocks with
syntax highlighting, and `mermaid` mind maps / flowcharts with a live preview editor.

## Status

Working: identity (self-signed CA + device cert, `serial_no` = CA fingerprint), encrypted notes, chunking, envelopes,
device approval/endorsement, late-join key exchange, conflicts, tombstones, nested notebooks, tags, calendar view,
date grouping, `[[wikilink]]` note relations (outgoing links + backlinks + graph view), permanent purge,
in-memory mail transport for tests, and real SMTP/IMAP sync via libcurl (v1.6 protocol: envelope +
JSON-free body mails, 5 MiB cap, outbox queue with backoff, junk-folder reporting).
Not yet: IMAP IDLE, mobile background sync tasks, revocation distribution, tombstone purge, attachments.
Identity secrets are stored by the app in the platform secure store (Keychain / Keystore / DPAPI / libsecret);
the core never writes them to disk.

## Build-time configuration

Personal/deployment values are **not** baked into the source; inject your own at build time:

| Variable | Where | Effect |
|---|---|---|
| `OD_LICENSE_SERVER` | `flutter build --dart-define=OD_LICENSE_SERVER=https://you.example.com` | License-server base URL (default `http://localhost:8080`). |
| `OD_GOOGLE_CLIENT_ID` | CMake `-D` or env var of the same name | Google OAuth client id (Gmail mailbox login). |
| `OD_MS_CLIENT_ID` | CMake `-D` or env var | Microsoft OAuth client id (Outlook mailbox login). |
| `OD_GOOGLE_CLIENT_SECRET` | CMake `-D` or env var | Google OAuth client secret required by the token endpoint. |

The compiled-in defaults are placeholders (`your-google-client-id`, ...), so OAuth mailbox login and the
license server are inert until you supply your own values. The license public key used to verify `ODL1`
codes is embedded in `packages/oceandiary_core/src/od_license.cpp`; the matching private key is never
in this repository.
