# CLAUDE.md

Guidance for Claude Code (and other agents) working in this repository.

## What this is

**Veil** is a native macOS VPN client powered by Veil Core and written in
SwiftUI. Swift 6, macOS 14+. The iPhone/iPad app lives in `The-Veil-Foundation/veil-ios` and
pins a revision of this repository as a submodule. Keep `Sources/Veil/Models` and `Core`
building for iOS (`#if os(macOS)` around anything Mac-only). When updating the iOS pin
past the module rename, update both source group paths in the iOS Xcode project to
`macos/Sources/Veil/Models` and `macos/Sources/Veil/Core` in the same commit.

This is an **Xcode project** (`Veil.xcodeproj`, generated from `project.yml` via `xcodegen generate`), with `Package.swift` kept alongside for `swift test` (used by `veil-ios` submodule checks). Signing and version settings live in `Config/` (`Signing.xcconfig`, `Version.xcconfig`, `Shared.xcconfig`).

## Build and run

```bash
Scripts/fetch-veil-core.sh   # fetch the pinned release before building or testing
# Or build from the adjacent veil-core checkout with Scripts/build-veil-core.sh

open Veil.xcodeproj          # build/run/debug in Xcode (Cmd+R / Cmd+U)
xcodebuild -project Veil.xcodeproj -scheme Veil -derivedDataPath .build/xcode build
xcodebuild -project Veil.xcodeproj -scheme Veil -derivedDataPath .build/xcode test -destination 'platform=macOS'
Scripts/run-app.sh release   # build Veil.app via xcodebuild and launch it
xcodegen generate            # regenerate Veil.xcodeproj after editing project.yml or adding files
```

Xcode builds the full `Veil.app` bundle directly (executable `Veil`, bundle id `org.veil.app`, compiled `Resources/AppIcon.icon` Liquid Glass icon, localizations, `veil-core`, and `Contents/Library/VeilHelper`). Free/ad-hoc signing is configured in `Config/Signing.xcconfig`; set `DEVELOPMENT_TEAM` and signing identity there (or in gitignored `Config/Signing.local.xcconfig`) when a paid Apple Developer membership is available. The app is called **Veil** everywhere user-facing.

`Scripts/package-app.sh [version] [arch]` is the CI equivalent: no `open`, takes a version
argument and an optional architecture. `x86_64` cross-builds the Intel archive and names it
`dist/Veil-x86_64.app.zip` so it cannot be confused with the Apple Silicon `dist/Veil.app.zip`.

## Architecture

The macOS bundle ships one Rust executable, `veil-core`. The app uses
`VeilCoreProfileBuilder` for both `run` and `ping`. Xray and sing-box names
remain in Swift types and JSON formats. Tests need only the Veil Core executable.

- **System Proxy** runs Veil Core as the current user with local SOCKS and HTTP listeners.
- **TUN** uses the privileged helper to start Veil Core with native macOS utun.

### Layout

```
Sources/Veil/Models/            ProxyConfig, Subscription, AppSettings, Routing
Sources/Veil/Core/              parsing, config builders, cores, tunnel, routing, updates
Sources/Veil/Views/             ContentView, MenuBarContent, SettingsView, RoutingSheet, …
Sources/VeilHelperKit/          XPC protocol + input validation shared with the helper
Sources/VeilHelper/             the privileged launchd daemon
Scripts/                        fetch-*, cores.lock, run-app.sh, *-daemon.sh, set-version.sh
Tests/VeilTests/                parsers, link builder, config builders, security, routing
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

The helper keeps the core log in a root-owned file and serves bounded snapshots over XPC.
Reinstalling the daemon is unnecessary for the Swift test suite.

### Localization lives in `.lproj/Localizable.strings`

`Sources/Veil/Resources/Localizations/<lang>.lproj/Localizable.strings` holds all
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

### Geo routing

Do not use `geoip:private`; it needs `geoip.dat`. Use explicit private CIDRs.

### `SystemProxy.primaryService`

Must pick the interface holding the default route (`route -n get default`), **not** the first
service in the order — otherwise it configures a serial or USB device.

### Veil Core version

`Scripts/fetch-veil-core.sh` selects the release asset by architecture and checks
its SHA-256 against the release checksums. Test the actual bundled binary after any update.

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
swift test --filter 'ConfigValidatorTests|VeilCore|RuleTargetReachTests|PingProbe|ControlAPISwitchLiveTests'
```

The validator loads a profile through the authenticated loopback API of a temporary
Veil Core process with TUN and both proxy listeners disabled. Ping tests use loopback
fixtures and do not require a public test service.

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
