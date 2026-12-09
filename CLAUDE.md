# CLAUDE.md

Guidance for Claude Code (and other agents) working in this repository.

## What this is

**Veil** — a native macOS VPN client for the Xray-core and sing-box proxy engines, written in
SwiftUI. Swift 6, macOS 14+. The iPhone/iPad app lives in `The-Veil-Foundation/veil-ios` and
compiles `Sources/XrayClient/Models` and `Core` from this repository as a submodule, so keep
those two folders building for iOS (`#if os(macOS)` around anything Mac-only).

This is a **Swift Package Manager executable**, not an Xcode project. There is no `.xcodeproj`
to open for the Mac app.

## Build and run

```bash
Scripts/fetch-xray.sh        # once — the three cores are gitignored SPM resources,
Scripts/fetch-singbox.sh     # so the build fails without them
Scripts/fetch-tun2socks.sh

swift build                  # compile check
swift test                   # tests
swift run XrayClient         # quick unbundled GUI launch (System Proxy / UI only)
Scripts/run-app.sh release   # assemble Veil.app and launch it
```

`swift run XrayClient` opens the GUI window directly for quick UI/System Proxy development,
while `Scripts/run-app.sh release` builds the full `Veil.app` bundle (executable renamed to
`Veil`, bundle id `dev.local.veil`) required for the TUN helper, camera QR `Info.plist`
permission, notifications, app icon, and the Liquid Glass SDK version stamp. The app is called
**Veil** everywhere user-facing.

`Scripts/package-app.sh [version] [arch]` is the CI equivalent: no `open`, takes a version
argument and an optional architecture. `x86_64` cross-builds the Intel archive and names it
`dist/Veil-x86_64.app.zip` so it cannot be confused with the Apple Silicon `dist/Veil.app.zip`.

## Architecture

Two cores, launched as subprocesses, chosen per server by `ProxyConfig.engine`:

| Core | Protocols |
| --- | --- |
| Xray-core | VLESS, VMess, Trojan, Shadowsocks — Reality/TLS, `tcp`/`ws`/`grpc`/`http`/`xhttp` |
| sing-box | Hysteria2, TUIC, WireGuard, AnyTLS |

Both expose SOCKS + HTTP inbounds on `127.0.0.1`. Two tunnel modes consume them:

- **System Proxy** — `networksetup` points the active service at those ports. No admin rights.
  Only proxy-aware apps route; Telegram, the terminal and UDP do not.
- **TUN** — `tun2socks` driven by a **root launchd daemon** (`dev.local.veil.helper`).

### Layout

```
Sources/XrayClient/Models/      ProxyConfig, Subscription, AppSettings, Routing
Sources/XrayClient/Core/        parsing, config builders, cores, tunnel, routing, updates
Sources/XrayClient/Views/       ContentView, MenuBarContent, SettingsSheet, RoutingSheet, …
Sources/VeilHelperKit/          XPC protocol + input validation shared with the helper
Sources/VeilHelper/             the privileged launchd daemon
Scripts/                        fetch-*, cores.lock, run-app.sh, *-daemon.sh, set-version.sh
Tests/XrayClientTests/          parsers, link builder, config builders, security, routing
docs/                           agents.md (MCP tools and the control contract), design specs
```

The website (veil.faustyu.xyz) lives in
[The-Veil-Foundation/veil-site](https://github.com/The-Veil-Foundation/veil-site), not here.

## Rules that are easy to get wrong

### The helper must be reinstalled after every app rebuild

The daemon pins its client by **ad-hoc cdhash** (there is no paid Apple membership), so a new
build is a new hash and the installed helper refuses it — TUN silently will not start. Run
`Scripts/install-daemon.sh` (one `osascript` admin prompt) after rebuilding. A missing
requirement file makes the daemon refuse *all* clients, by design.

Bump `VeilHelperInfo.protocolVersion` whenever helper behaviour changes, so the app rejects an
already-installed older daemon instead of driving it.

Helper logs are root-owned and never reach the app UI:

```bash
sudo tail /Library/Application\ Support/Veil/helper/tun2socks.log
log show --predicate 'subsystem == "dev.local.veil.helper"' --last 10m
```

### The TUN stack must be `gvisor`

sing-box 1.14's default `mixed` stack kills all TCP in TUN mode while every indicator still
says connected. Pin it.

### mux.cool must stay off

It silently kills bridged XHTTP nodes.

### Localization lives in `.lproj/Localizable.strings`

`Sources/XrayClient/Resources/Localizations/<lang>.lproj/Localizable.strings` holds all
translations, processed by SPM (`defaultLocalization: "en"`) and loaded by `Loc` via `Bundle`
so language switching works live without restarting. Every user-facing string goes through
`Loc`, and `LocalizationTests` verifies completeness across all 11 non-English languages.

### Swift 6 concurrency

Subprocess and network callbacks are `@Sendable`. Capture local copies and hop back with
`Task { @MainActor in … }`.

### SwiftUI exclusivity

Deleting from a collection bound to a `ForEach` must pass the id **by value**. Reading a
`$rule` binding inside `removeAll` traps with an exclusivity conflict (SIGABRT) — this was a
real crash in `RoutingSheet`.

### Xray routing

Do not use `geoip:private`; it needs `geoip.dat`. Use explicit private CIDRs.

### `SystemProxy.primaryService`

Must pick the interface holding the default route (`route -n get default`), **not** the first
service in the order — otherwise it configures a serial or USB device.

### Cores are pinned

`Scripts/cores.lock` records version + SHA-256 per architecture. Re-record with
`RECORD_HASHES=1 Scripts/fetch-xray.sh`; the release pipeline cross-builds the Intel zip on an
Apple Silicon runner with `TARGET_ARCH=x86_64 Scripts/fetch-*.sh`, so every core needs both an
`arm64` and an `x86_64` line. After bumping a core, **smoke-test the real
invocation**: tun2socks 2.7 switched to POSIX flags, read `-device` as `-d evice`, and exited
with a usage message — shipping a TUN mode that never came up.

### macOS appearance is decided by the build SDK

The current Tahoe / Liquid Glass look is gated on the SDK the binary links against, not the OS
it runs on. If the app looks dated, check the SDK before touching any view code — CI runs
`macos-26` for exactly this reason.

### AI access goes through `Veil mcp`

`Entry.swift` branches before SwiftUI starts: `Veil mcp` runs `Core/MCPBridge.swift`, a
stdio JSON-RPC server that forwards each tool call to the running app over
`ControlSocket` (`~/Library/Application Support/XrayClient/mcp.sock`, `0600`, same-uid
peers only). There is no token and no TCP port. **Nothing but protocol messages may go to
stdout in that mode** — log to stderr. `settings.noAI` removes the socket entirely.

## Validating generated configs

```bash
Sources/XrayClient/Resources/xray run -test -config <file>
Sources/XrayClient/Resources/sing-box check -c <file>
```

## Secrets

Subscription URLs (the path **is** the access token) and device identifiers live in the
Keychain (`Core/Keychain.swift`, service `com.veil.client`). `store.json` records only that
they exist, as a `0600` file in a `0700` directory (`Core/SecureFile.swift`). The HWID is a
random UUID, sent to panels as `X-Hwid` only — never in a query parameter or the User-Agent.
`Core/Redaction.swift` strips URLs, tokens and IDs from exported diagnostics.

Never print a subscription URL, token or device identifier to the log, a test fixture, or an
issue.

## Conventions

- Commits: one line, imperative, no prefix and no body — describe the behaviour that changed.
- Branches off `main`: `feat/…`, `fix/…`, `docs/…`.
- `CHANGELOG.md` gets an entry under the next version heading.
- Full contributor guide: [CONTRIBUTING.md](CONTRIBUTING.md).

## Releasing

```bash
Scripts/set-version.sh X.Y.Z    # writes VERSION and the project version
# add a ## [X.Y.Z] section to CHANGELOG.md — release.yml FAILS without it
# merge that into main, then:
Scripts/release.sh X.Y.Z        # or Actions → Release → Run workflow
```

Both workflows run **only when started by hand**; nothing runs on push, PR or tag.
`release.yml` checks the version against `VERSION` on main, refuses a version that is already
tagged, extracts that CHANGELOG section into the release body, creates the `vX.Y.Z` tag on
main's head and attaches `Veil.app.zip` and `Veil-x86_64.app.zip`. `--draft` and
`--prerelease` pass through. `Scripts/ci.sh [branch] [debug|release]` runs build + test on a
pushed branch and follows it.

## License

AGPLv3. Contributions are licensed under it.
