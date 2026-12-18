# Contributing to Veil

## Setup

Install Xcode with a Swift 6 toolchain. Veil targets macOS 14+.
Fork the repo, then download the pinned Veil Core release before running tests.

```bash
git clone https://github.com/<your-fork>/veil-macos.git && cd veil-macos
Scripts/fetch-veil-core.sh
```

Swift Package Manager includes the resulting executable as a resource. To test local core
changes, install Rust with Cargo and run `Scripts/build-veil-core.sh` with a checkout at `../veil-core`.

Build and run:

```bash
Scripts/run-app.sh release
```

`run-app.sh` assembles `Veil.app` (Info.plist, icon, privileged helper payload, SDK version
stamp, ad-hoc codesign) and opens it. `swift run XrayClient` launches the GUI window directly
for quick UI or System Proxy work, though a real `.app` bundle is still required for TUN mode,
camera QR scanning, notifications, and the Liquid Glass look. `swift build` on its own is fine
for a compile check.

Tests:

```bash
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
Sources/XrayClient/Resources/veil-core check -c <file>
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
`Sources/XrayClient/Resources/Localizations/` (`defaultLocalization: "en"` in `Package.swift`).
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

One logical change per PR. CI (`swift build` + `swift test` on macOS 26) has to be green.

Checklist:

- [ ] Tests added or updated
- [ ] `CHANGELOG.md` updated under the next version heading
- [ ] User-facing strings added to `Sources/XrayClient/Resources/Localizations/*.lproj/Localizable.strings`
- [ ] `swift test` passes
- [ ] TUN or helper changes: daemon reinstalled and the tunnel actually brought up once
- [ ] Generated profiles pass `veil-core check -c`.

## Project Layout

```
Package.swift               SPM manifest — three targets, one executable
Sources/XrayClient/
  App.swift                 app entry, menu-bar extra, lifecycle
  Models/                   ProxyConfig, Subscription, AppSettings, Routing
  Core/                     link parsing, config builders, cores, tunnel, routing, updates
  Views/                    ContentView, MenuBarContent, SettingsSheet, RoutingSheet, …
  Resources/                veil-core (built, gitignored)
Sources/VeilHelperKit/      XPC protocol + input validation shared with the helper
Sources/VeilHelper/         the privileged launchd daemon (native TUN and recovery)
Scripts/                    fetch-veil-core.sh, build-veil-core.sh, run-app.sh, make-icon.sh, *-daemon.sh
Tests/XrayClientTests/      parsers, link builder, config builders, security, routing
docs/                       agents.md (local control API contract), design specs
```

## Adding a Protocol

A protocol touches four places:

1. `Models/ProxyConfig.swift` — add a `ProxyProtocol` case and any new fields.

2. `Core/LinkParser.swift` — parse the `scheme://` share link, and
   `Core/LinkBuilder.swift` — build it back. They must round-trip.
3. `Core/VeilCoreProfileBuilder.swift` — emit the outbound.
4. `Tests/XrayClientTests/ParserTests.swift` — a real-world link, parsed and rebuilt.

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

Contributions are licensed under [AGPLv3](LICENSE).
