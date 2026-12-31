<p align="center">
  <img src=".github/assets/logo.png" width="128" height="128" alt="Veil">
</p>

<h1 align="center">Veil</h1>

<p align="center">
  A fast, native VPN client for macOS.<br>
  Free and open source.
</p>

<p align="center">
  <a href="https://veil.faustyu.xyz">Website</a> ·
  <a href="https://github.com/The-Veil-Foundation/veil-ios">iOS</a> ·
  <a href="https://github.com/The-Veil-Foundation/veil-android">Android</a> ·
  <a href="https://github.com/The-Veil-Foundation/veil-macos/releases">Download</a> ·
  <a href="https://github.com/The-Veil-Foundation/veil-macos/issues">Issues</a>
</p>

<p align="center">
  <a href="https://github.com/The-Veil-Foundation/veil-macos/releases/latest"><img src="https://img.shields.io/github/v/release/The-Veil-Foundation/veil-macos" alt="Release"></a>
  <a href="https://www.gnu.org/licenses/gpl-3.0"><img src="https://img.shields.io/badge/License-GPL_v3-blue.svg" alt="License: GPL v3"></a>
  <a href="https://github.com/The-Veil-Foundation/veil-macos/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/The-Veil-Foundation/veil-macos/ci.yml?branch=main&label=build" alt="Build"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple&logoColor=white" alt="macOS 14+">
  <img src="https://img.shields.io/badge/core-veil--core-orange" alt="veil-core">
</p>

<p align="center">
  <a href="README.md">English</a> ·
  <a href="README.ru.md">Русский</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<p align="center">
  <img src=".github/assets/banner.png" width="100%" alt="Veil for macOS">
</p>

---

Veil is a SwiftUI client powered by **[veil-core](https://github.com/The-Veil-Foundation/veil-core)**
(a single ~5.3 MB Rust proxy & TUN engine based on [yzewe/ryNet](https://github.com/yzewe/ryNet)).
It brings a Happ / v2RayTun-style experience to the Mac: subscription profiles, one-click connect,
full-traffic tunnelling, and v2rayN-grade domain/IP/process routing — in a lightweight menu-bar app
that never asks for your password twice.

> **Disclaimer.** Veil is a client for proxy protocols intended for privacy, development,
> and lawful circumvention of censorship. You are responsible for complying with the laws
> and terms of service that apply to you. The bundled cores are third-party software under
> their own licences.

## Install

### Homebrew

```bash
brew tap the-veil-foundation/tap
brew install --cask veil
```

Or in a single command:

```bash
brew install --cask the-veil-foundation/tap/veil
```

### Direct download

Download `Veil.app.zip` on Apple Silicon or `Veil-x86_64.app.zip` on an Intel Mac from
the [latest release](https://github.com/The-Veil-Foundation/veil-macos/releases/latest), unzip it, and move
**Veil.app** to `/Applications`.

The app is ad-hoc signed, so on first launch right-click → **Open**, allow it under
**System Settings → Privacy & Security**, or run `xattr -dr com.apple.quarantine /Applications/Veil.app`.

Requires macOS 14 (Sonoma) or later, on Apple Silicon or Intel.

## Features

### Protocols

A single Rust binary (**[veil-core](https://github.com/The-Veil-Foundation/veil-core)**) handles
all protocols natively in both System Proxy and TUN modes: **VLESS** (REALITY, TLS, Vision,
post-quantum encryption, XHTTP, gRPC, WebSocket, HTTPUpgrade), **VMess AEAD**, **Trojan**,
**Shadowsocks** (AEAD & 2022), **Hysteria2**, **TUIC v5**, **AnyTLS**, **WireGuard**, **SOCKS**,
and **HTTP/HTTPS**.

### Two tunnel modes

- **System Proxy** — points the macOS SOCKS/HTTP proxy at Veil. No admin password. Covers
  browsers and proxy-aware apps.
- **TUN (all apps)** — routes *everything* (Telegram, terminal, games, UDP) through `veil-core`'s
  native macOS `utun` and custom Rust userspace TCP/UDP/DNS stack, with Darwin `libproc`
  per-process routing. One privileged-helper install, then server switches hot-swap with zero
  password prompts.

### Routing

Presets for **Global**, **Bypass LAN**, **Bypass China**, **Bypass Russia**, and **Custom**,
plus a full ordered rule editor: per-rule outbound (proxy / direct / block), domain and IP
matchers (`domain:`, `geosite:`, `keyword:`, `regexp:`, `geoip:cn`, `geoip:private`), port,
enable/disable and reordering. `geosite.dat` / `geoip.dat` databases download on demand from
Loyalsoldier, runetfreedom, v2fly, or a URL you supply. Ad and tracker blocking is one tap
(`geosite:category-ads-all`).

### Security

- **A privileged helper, not a sudoers rule.** Route, DNS and tunnel changes go through a
  launchd daemon that accepts a fixed set of typed commands from Veil and nothing else. No
  `NOPASSWD` entry, no root-owned shell scripts, no state in `/tmp`.
- **Subscription privacy.** Before import Veil shows which device details the provider
  receives. New subscriptions can use separate random IDs. Existing IDs stay unchanged.
  Turning off HWID still sends the model, OS version and User-Agent. Individual subscription
  preferences take precedence. URLs and IDs use Keychain. If writing fails, Veil warns in
  Settings → Subscriptions and keeps URLs in the local `0600` store and IDs in user defaults.
- **Diagnostics you can actually send.** *Settings → Privacy → Export diagnostics* produces a
  report with URLs, tokens and IDs already removed.
- **Pinned core.** `Scripts/fetch-veil-core.sh` downloads the pinned `veil-core` binary for your Mac and verifies its SHA-256 checksum.

### Everything else

- **Subscriptions** — each URL becomes its own profile group. Reads `Subscription-Userinfo`
  (traffic & expiry), `Profile-Title` and `Announce` headers. Auto-updates on an interval.
- **QR codes** — show any server as a QR (copy link or save PNG); import by scanning with the
  camera or decoding an image file.
- **Fast switching** — switching servers in the same mode keeps the transport up and only
  restarts the core. Sub-second, no password prompt.
- **Latency testing** — Veil Core streams TCP, ICMP and HTTP HEAD/GET results for nodes and
  groups. In TUN mode probes use the physical interface. Use the node menu to check the exit
  country or run a speed test on demand. Measured countries apply to filters and groups for this session.
- **Menu-bar control** — connect, disconnect and quick-switch without opening the window.
- **System integration** — launch at login via `SMAppService`, notifications on connect /
  disconnect / reconnect.
- **In-app updates** — checks releases and installs them for you.
- **12 languages** — English, Русский, 中文, Español, हिन्दी, العربية, Français, Português,
  Deutsch, 日本語, Bahasa Indonesia, Türkçe.
- **Safe shutdown** — restores routes and DNS on quit, and recovers from a crashed previous
  session so you are never left without internet.

## Usage

1. **Add servers** — *Subscription* to import a subscription URL, or *Add Link* to paste
   `vless://` / `vmess://` / `trojan://` / `ss://` / `hysteria2://` / `tuic://` / `anytls://` /
   `wireguard://` links, one per line. QR import works from an image file or the camera.
2. **Pick a mode** — *Proxy* for browsers, *TUN* for everything. The first TUN connection
   installs the privileged helper behind a single password prompt. Because Veil is ad-hoc
   signed, the helper pins that exact binary — reinstall it from *Settings* after an update.
3. **Connect** — click a server to select and connect. The connect button and the menu-bar item
   act on the remembered server.
4. **Route** — *Settings → Routing → Configure…*. Pick a preset or build your own rules.

### Subscription links

Open `veil://add/https://panel.example.com/sub/example` to review a subscription in Veil.
You can also paste the link into **Add** or scan it as a QR code. Veil contacts the
provider only after you confirm with **Add**.

For a Remnawave subscription page, use `veil://add/{{SUBSCRIPTION_LINK}}` as the macOS
button link. The destination must be an HTTP or HTTPS URL without embedded credentials.
You can percent-encode the entire destination once to preserve special characters.

## How it works

```
SwiftUI app (Veil)
 ├─ System Proxy → veil-core mixed SOCKS5/HTTP inbounds + Control API (hot-swap)
 └─ Native TUN   → privileged VeilHelper runs veil-core with native macOS utun
                   (Rust userspace TCP/UDP/DNS stack + Darwin libproc per-process routing)
```

## Build from source

Install Xcode. Building the optional local copy of Veil Core also requires Rust and Cargo.

```bash
git clone https://github.com/The-Veil-Foundation/veil-macos.git && cd veil-macos

Scripts/fetch-veil-core.sh   # downloads pinned veil-core (architecture detected automatically)
# or build locally from ../veil-core:
# Scripts/build-veil-core.sh

Scripts/run-app.sh release   # build Veil.app via Xcode and launch
# or open Veil.xcodeproj directly in Xcode (Cmd+R)
```

```bash
xcodebuild -project Veil.xcodeproj -scheme Veil -derivedDataPath .build/xcode test -destination 'platform=macOS'
```

Needs a Swift 6 toolchain (Xcode 16+). See [CONTRIBUTING.md](CONTRIBUTING.md) for the full
development setup, code style and PR checklist.

## Other platforms

- **iOS / iPadOS** — [veil-ios](https://github.com/The-Veil-Foundation/veil-ios). It shares the models and core code
  through a pinned submodule. Changes reach iOS when that pin is updated.
- **Android / Android TV** — [veil-android](https://github.com/The-Veil-Foundation/veil-android),
  a Kotlin Multiplatform client powered by Veil Core.

## Project layout

```
Sources/Veil/
  Entry.swift               executable entry point
  VeilApp.swift             main window, menu bar and app lifecycle
  Models/                   ProxyConfig, Subscription, AppSettings, Routing
  Core/                     link parsing, config builders, cores, tunnel, routing, updates
  Views/                    ContentView, MenuBarContent, SettingsView, RoutingSheet, …
  Resources/                veil-core (fetched, not in git)
Sources/VeilHelperKit/      XPC protocol + input validation shared with the helper
Sources/VeilHelper/         the privileged launchd daemon (runs veil-core for TUN)
Scripts/                    fetch-veil-core.sh, build-veil-core.sh, run-app.sh, *-daemon.sh
Tests/                      parsers, link builder, config builders, security, routing
docs/                       agents.md (MCP tools for assistants), design specs
```

## Contributing

Pull requests are welcome. Start with [CONTRIBUTING.md](CONTRIBUTING.md) — it covers the build,
code style, commit format and the PR checklist. By taking part you agree to the
[Code of Conduct](CODE_OF_CONDUCT.md).

## Acknowledgements

- [The-Veil-Foundation/veil-core](https://github.com/The-Veil-Foundation/veil-core) (based on [yzewe/ryNet](https://github.com/yzewe/ryNet)) — unified Rust proxy & TUN engine
- Rule databases: [Loyalsoldier/v2ray-rules-dat](https://github.com/Loyalsoldier/v2ray-rules-dat),
  [runetfreedom/russia-v2ray-rules-dat](https://github.com/runetfreedom/russia-v2ray-rules-dat),
  [v2fly](https://github.com/v2fly)

## Star History

<a href="https://star-history.com/#The-Veil-Foundation/veil-macos&Date">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="https://api.star-history.com/svg?repos=The-Veil-Foundation/veil-macos&type=Date&theme=dark">
    <source media="(prefers-color-scheme: light)" srcset="https://api.star-history.com/svg?repos=The-Veil-Foundation/veil-macos&type=Date">
    <img alt="Star History Chart" src="https://api.star-history.com/svg?repos=The-Veil-Foundation/veil-macos&type=Date">
  </picture>
</a>

## License

Copyright (C) 2026 The Veil Foundation.

Veil for macOS is free software, licensed under the **GNU General Public License v3.0 or later (`GPL-3.0-or-later`)** — see
[LICENSE](LICENSE). The Cloudflare Worker update proxy in [`worker/`](worker/) is licensed under
**GNU Affero General Public License v3.0 or later (`AGPL-3.0-or-later`)** — see [worker/LICENSE](worker/LICENSE).
The bundled [veil-core](https://github.com/The-Veil-Foundation/veil-core)
binary (based on [yzewe/ryNet](https://github.com/yzewe/ryNet)) is licensed under **GPL-3.0-or-later**.
See [THIRD_PARTY_LICENSES.txt](THIRD_PARTY_LICENSES.txt) for third-party notices and [TRADEMARKS.md](TRADEMARKS.md) for brand guidelines.
