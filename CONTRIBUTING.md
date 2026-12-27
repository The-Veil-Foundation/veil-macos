# Contributing to Veil

## Setup

Install Xcode with a Swift 6 toolchain. Veil targets macOS 14+.
Fork the repo, then download the pinned Veil Core release before running tests.

```bash
git clone https://github.com/<your-fork>/veil-macos.git && cd veil-macos
Scripts/fetch-veil-core.sh
```

Xcode bundles the resulting executable into `Veil.app` via a build phase (and `Package.swift`
includes it for `swift test`). To test local core changes, install Rust with Cargo and run
`Scripts/build-veil-core.sh` with a checkout at `../veil-core`.

Build and run:

```bash
open Veil.xcodeproj          # build, run, and debug Veil.app in Xcode (Cmd+R / Cmd+U)
# or from the command line:
Scripts/run-app.sh release   # build Veil.app via xcodebuild and launch it
```

`Veil.xcodeproj` is generated from `project.yml` via `xcodegen generate` (run that after
editing `project.yml` or adding/removing source files). Signing and version settings live in
`Config/` (`Signing.xcconfig`, `Version.xcconfig`, `Shared.xcconfig`), with free ad-hoc signing
configured by default.

Tests:

```bash
xcodebuild -project Veil.xcodeproj -scheme Veil -derivedDataPath .build/xcode test -destination 'platform=macOS'
# or via SwiftPM (also used by veil-ios submodule checks):
swift test
```

For changes to opening the main window, run the following smoke test from a
logged-in macOS desktop. It opens a temporary app that uses Veil's main window
scene and checks that repeated opens, minimization and closing work.

```bash
Scripts/test-main-window.sh
```

### Updating Veil Core

Update the default version in `Scripts/fetch-veil-core.sh` and rerun the script for both architectures.
Verify profile validation, live probes, System Proxy and TUN before shipping.

### Working on TUN mode

TUN runs through a root launchd daemon (`Sources/VeilHelper`) that talks to the app over XPC.
The daemon pins its client by ad-hoc code hash, so **it must be reinstalled after every rebuild
of the app** — otherwise it refuses the new binary and TUN will not start. Reinstall from *Settings → Tunnel*.

Bump `VeilHelperInfo.protocolVersion` whenever helper behaviour changes, so an app running
against an already-installed older daemon rejects it instead of driving it.

Helper logs are root-owned:

```bash
sudo tail /Library/Application\ Support/Veil/helper/core.log
log show --predicate 'subsystem == "org.veil.app.helper"' --last 10m
```

### Validating generated configs

Check a generated run profile without opening sockets or setting up TUN.

```bash
Sources/Veil/Resources/veil-core check -c <file>
```

## Code Style

There is no linter config; match the surrounding code. The short version:

- 4-space indent, no trailing whitespace
- Explicit access control — `private` unless something outside the file needs it
- No force unwraps (`!`) or force casts (`as!`) outside tests
- Swift 6 strict concurrency: subprocess and network callbacks are `@Sendable`, so capture
  local copies and hop back with `Task { @MainActor in … }`
- User-facing strings go through `Loc` — never a bare literal in a view
- Doc comments (`///`) on types and non-obvious methods; comments explain *why*, not *what*

### Localization

Translations live in standard Apple `.lproj/Localizable.strings` resource bundles under
`Sources/Veil/Resources/Localizations/` (`defaultLocalization: "en"` in `Package.swift`).
The English string **is** the key, and `Loc` loads the selected `<lang>.lproj` bundle directly
so language switching works live without a restart.

Adding a string means adding `"key" = "translation";` to each `<lang>.lproj/Localizable.strings`
(plus `en.lproj/Localizable.strings`). `LocalizationTests` checks all files for completeness and
runtime lookup. Run `swift test` after editing them.

## Commits

One line, imperative mood, no prefix and no body. Describe the behaviour that changed, not the
code that changed.

```
Handle cancellation during latency checks
Restore physical DNS when the tunnel stops
Let a rule name the app it is for
```

## Branch Naming

Branch off `main`:

- `feat/singbox-native-routing`
- `fix/settings-and-update-followups`
- `docs/contributing-guide`

## Pull Requests

One logical change per PR. CI (`xcodebuild build` + `xcodebuild test` on macOS 26) has to be green.

Checklist:

- [ ] Tests added or updated
- [ ] `CHANGELOG.md` updated under the next version heading
- [ ] User-facing strings added to `Sources/Veil/Resources/Localizations/*.lproj/Localizable.strings`
- [ ] `Veil.xcodeproj` regenerated via `xcodegen generate` if files or targets changed
- [ ] `xcodebuild test` (or `swift test`) passes
- [ ] TUN or helper changes: daemon reinstalled and the tunnel actually brought up once
- [ ] Generated profiles pass `veil-core check -c`.

## Project Layout

```
project.yml                 XcodeGen spec for Veil.xcodeproj
Veil.xcodeproj/             Xcode project (Veil, VeilHelper, VeilHelperKit, VeilTests)
Config/                     Shared.xcconfig, Signing.xcconfig, Version.xcconfig, Info.plist, entitlements
Package.swift               SPM manifest kept alongside for swift test / veil-ios submodule
Sources/Veil/
  Entry.swift               executable entry point
  VeilApp.swift             main window, menu bar and app lifecycle
  Models/                   ProxyConfig, Subscription, AppSettings, Routing
  Core/                     link parsing, config builders, cores, tunnel, routing, updates
  Views/                    ContentView, MenuBarContent, SettingsView, RoutingSheet, …
  Resources/                Localizations/*.lproj and veil-core (fetched, gitignored)
Sources/VeilHelperKit/      XPC protocol + input validation shared with the helper
Sources/VeilHelper/         the privileged launchd daemon (native TUN and recovery)
Resources/                  AppIcon.icon (compiled natively by Xcode)
Scripts/                    fetch-veil-core.sh, build-veil-core.sh, run-app.sh, package-app.sh, *-daemon.sh
Tests/VeilTests/            parsers, link builder, config builders, security, routing
worker/                     Cloudflare Worker update proxy
docs/                       agents.md (local control API contract), design specs
```

## Adding a Protocol

A protocol touches four places:

1. `Models/ProxyConfig.swift` — add a `ProxyProtocol` case and any new fields.

2. `Core/LinkParser.swift` — parse the `scheme://` share link, and
   `Core/LinkBuilder.swift` — build it back. They must round-trip.
3. `Core/VeilCoreProfileBuilder.swift` — emit the outbound.
4. `Tests/VeilTests/ParserTests.swift` — a real-world link, parsed and rebuilt.

Then validate a generated config with the core's own checker.

## Releasing

Maintainers only:

```bash
Scripts/set-version.sh X.Y.Z          # writes VERSION and the project version
# add a ## [X.Y.Z] section to CHANGELOG.md, open a PR, merge it into main
Scripts/release.sh X.Y.Z              # or Actions → Release → Run workflow
```

CI and releases run only when started by hand. `release.yml` checks that the version matches
`VERSION` on main, extracts that CHANGELOG section into the release body — **a version with no
section fails the build** — creates the `vX.Y.Z` tag and attaches both archives.
`Scripts/ci.sh [branch] [debug|release]` runs build + test on a pushed branch.

## Reporting Bugs

Open a [GitHub issue](https://github.com/The-Veil-Foundation/veil-macos/issues) with:

- macOS version and chip (Apple Silicon / Intel)
- Veil version
- Tunnel mode (Proxy or TUN) and the protocol of the server
- Reproduction steps
- The output of *Settings → Privacy → Export diagnostics* — it has URLs, tokens and device
  identifiers already removed

Never paste a raw subscription URL into an issue. The path is the access token.

## Security

Do not open a public issue for a vulnerability. Report it privately through
[GitHub Security Advisories](https://github.com/The-Veil-Foundation/veil-macos/security/advisories/new).

## License

Contributions to the macOS app are licensed under **GPL-3.0-or-later** ([LICENSE](LICENSE));
contributions to `worker/` are licensed under **AGPL-3.0-or-later** ([worker/LICENSE](worker/LICENSE)).
Brand assets and names are governed by [TRADEMARKS.md](TRADEMARKS.md).
