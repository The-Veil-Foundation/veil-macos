# Changelog

All notable changes to Veil are recorded here. Versions follow
[Semantic Versioning](https://semver.org/).

## [1.26.2] — 2027-01-01

### Fixes

- Fixed the automatic update preference toggles in the Software Update window and Settings: `UpdateChecker.automaticallyChecks`, `automaticallyInstalls`, and `lastCheck` now participate in `@Observable` tracking so checking or unchecking them updates the UI immediately instead of getting stuck in its previous state.

## [1.26.1] — 2026-12-31

### Changed

- Simplified and unified the macOS UI across the main window, routing panes, sources, settings, sheets, and desktop widgets: one primary action button per screen, neutral routine destructive buttons until confirmation, unified semantic status green (`VeilColors.connected`), inline camera QR scanner and app picker instead of nested modal sheets, full-width clickable disclosure headers, consistent `GlassSegmentedControl` and glass capsule buttons, localized desktop widgets, and persisted main window state (`showLog`, `sortByPing`, `mode`).
- Aligned terminology and removed separator dots (`·`/`|`), duplicate error/version text, and inline help walls across all 12 localizations.
- Updated developer and copyright attribution across the app, widgets, bundle metadata, and documentation to The Veil Foundation.

## [1.26.0] — 2026-12-30

### Removed

- Removed Yggdrasil (`200::/7`) mesh support from the app and bundled core (settings, route sheet, `ProxyConfig` helpers, localization keys, and `veil-core` outbound/dependencies including `yggdrasil-proto` and `petrified`). Existing `store.json` files containing legacy `yggdrasil` settings continue to load cleanly.

### Changed

- Updated bundled `veil-core` to **v0.2.9** (Yggdrasil removed, `localProxyPort` support in `rv-android`, refreshed `THIRD_PARTY_LICENSES.txt`).

## [1.25.0] — 2026-12-25

### Added

- Interactive macOS desktop widgets (`Small`, `Medium`, and `Large`) showing live connection status, mode, uptime, ping, one-click connect/disconnect, and quick server switching in Full Color, Tinted, and Clear Liquid Glass styles.
- Open `veil://add/` links from subscription pages, the clipboard or a QR code. Veil shows the subscription URL and device ID settings for review before contacting the provider.
- Use the Server and Connection menus to add servers or subscriptions (⌘N), search (⌘F), refresh subscriptions (⌘R), test latency (⌘T), and delete selected manual servers (⌘⌫).

### Changed

- Removing a subscription now asks for confirmation in both the server list and Sources. Veil protects subscriptions in use by a connection, including group members and chain entries.
- Renamed the macOS Swift module and SwiftPM executable from `XrayClient` to `Veil`. Use `swift run Veil` for local development. Existing settings and subscriptions stay in place.

### Fixes

- Return in the server list only connects to a visible selection. Filtering, collapsing a section, or selecting servers for deletion can no longer trigger a connection to a hidden row.

## [1.24.2] — 2026-12-21

### Fixes

- Fixed tunnel recovery after wake from sleep and network outages: `lastNetwork` is now cleared on sleep, wake, disconnect, and before the online guard in `scheduleNetworkRefresh(force:)` so subsequent path updates always refresh the core instead of being suppressed by a stale snapshot.
- Added a prompt watchdog health check (`initialDelay: .seconds(3)`) after wake and network restore instead of waiting 180–300 seconds, and increased the post-wake refresh settling delay from 500 ms to 1 s.

## [1.24.1] — 2026-12-21

### Fixes & Parity

- Preserved full Xray JSON configs (`rawConfigJSON`) and passed them verbatim to `veil-core` so `finalmask`, `xhttpSettings`, `realitySettings`, `routing.rules`, `routing.balancers` strategies and `fallbackTag`, `burstObservatory`, and `dns` are kept intact. Single-object Xray JSON configs with `remarks` now import as one named profile with `alternates`, and JSON config lists store each entry's own object without duplicating it on alternates.
- Automatic subscription fetching (`requestAs == .automatic` with no custom User-Agent) now probes with `Happ/3.0.0` first and uses it when the panel returns a full config, falling back to Veil's default User-Agent otherwise (while propagating `maxDevicesReached` immediately).

## [1.24.0] — 2026-12-21

### Features

- Added optional **Detect exit countries on ping** (**Settings → Ping**, off by default): after pinging, Veil automatically checks the real exit country of reachable servers without a cached country and displays its flag on server rows (prepending the flag when the name has none, skipping duplicates, and showing a `→ 🇳🇱` badge when the actual exit differs from the flag in the name).
- Aligned the server list protocol badge width so `VLESS` and `HYSTERIA2` latency columns line up cleanly.

### Performance & Core

- Hoisted routing outbounds, balancers, and helper outbounds (`chain-entry`, `yggdrasil`) to top-level `shared_outbounds` and `shared_balancers` instead of duplicating them into every server profile, keeping large (3,000+ node) subscriptions compact and raising the helper config size guard to 16 MB.
- Updated to Veil Core 0.2.7 with `shared_outbounds` and `shared_balancers` support.

### Build & Infrastructure

- Migrated the macOS app to a native Xcode project (`Veil.xcodeproj`, generated from `project.yml`) with `Config/` xcconfig files ready for Developer ID / `NetworkExtension` signing, removing manual `.app` bundling scripts, the `vtool` SDK stamp workaround, and committed precompiled icon binaries (`Assets.car` / `AppIcon.icns`).
- Added `/android` and `/android/latest` release-cache routes and Android `User-Agent` tracking to the updates worker.

## [1.23.0] — 2026-12-19

### Features

- Added **Node chain (Relay)** support (`Entry → Exit`) so you can route traffic through an entry server (such as a local relay) before reaching the exit server, with a **Route** card below the connection header, a `Route & Relay Chain` editor sheet (including entry/exit swap), server row **Entry** badges, context menu actions, and a **Node chain** section in **Settings → Tunnel**.
- Added native **Yggdrasil (`200::/7`)** mesh support backed by Veil Core 0.2.6 (`petrified` Ironwood + `smoltcp` IPv6), with peer URI configuration (`tls://`, `tcp://`, `ws://`, `wss://`, `quic://`), optional dialing of Yggdrasil peers through the selected chain entry server (`Entry → Yggdrasil → 200::/7`), optional private key / link password (redacted from diagnostics), and full ping / exit-country / speedtest support for `200::/7` nodes.

### Core

- Updated to Veil Core 0.2.6 with native Yggdrasil v0.5 outbound support (`dialerProxy` chaining and `UtlsGolang` Ed25519 TLS peer handshakes) and explicit UDP-only exit guards for TUIC and WireGuard in server chains.

## [1.22.0] — 2026-12-19

### Features

- Show user server groups (**Groups** submenu) and subscription-declared balancer groups in the menu bar, respecting pinned subscription order.
- Added batch exit-country checks through Veil Core (`veil-core countries`) from the filter menu, subscription menu, and Settings, with local persistence in node annotations and automatic country-group matching.
- Stream live speedtest progress (selected server, phase, progress bar, and live Ping / Download / Upload readings) in the node diagnostic sheet.

### Fixes

- Updated to Veil Core 0.2.5, fixing exit-country checks (`ProbeUrl::parse` splitting on the comma in `ipwho.is` query parameters), adding NDJSON speedtest progress streaming, and broadening debug core log filtering.
- Enabled vertical scroll-wheel scrolling over the horizontal country/tag filter chip bar and compact source picker.
- Captured a baseline core log cursor before starting TUN so stale log lines from earlier sessions no longer appear on a fresh connection.

## [1.21.2] — 2026-12-19

### Updates

- Fixed update checks failing with HTTP `403` when behind shared VPN exit IPs by caching the latest release payload in the update proxy with stale-if-error fallback and pushing new releases straight from the release workflow.
- Added privacy-preserving daily, weekly, and monthly active installation counters (`X-Veil-Ping: d,w,m`) sent only to the update proxy, without any IP addresses, device IDs, or cross-request identifiers.

## [1.21.1] — 2026-12-19

### Diagnostics

- Copy a redacted report from the connection screen, logs or settings. Reports include the last failure and recent connection events, even after a successful retry.

### Fixes

- Improved System Proxy service selection and error reporting. Veil now warns when proxy settings cannot be reapplied after a network change and lets you retry failed restores.
- Updated to Veil Core 0.2.4, fixing HTTP `GET` latency probes stalling for ~1.5–2.5 s (or timing out) while waiting for EOF on `204 No Content`, `304`, and `Content-Length` responses.

## [1.21.0] — 2026-12-18

### Before connecting

If you use TUN, reinstall the privileged helper from **Settings → Tunnel** after updating. This release requires helper protocol v12. System Proxy works without the helper.

### Network diagnostics

- Veil Core 0.2.3 measures TCP, ICMP and HTTP HEAD/GET latency and streams results as nodes respond. Under TUN, checks use the physical network interface.
- Hardened DNS caching in Veil Core after full libFuzzer runs across all 10 targets (truncated `SERVFAIL` responses are no longer cached) and cleaned up unused Swift code and 63 unused localization keys across all 12 languages.
- Check a node’s exit country or run a speed test from its context menu. Country filters and grouping use the measured result for the current session.
- Select **First available** to use the first healthy node in a group.

### Connection reliability

- Validate profiles before connecting and read traffic counters and connection health from Veil Core.
- Refresh the physical network after a change and restore DNS and routes after an interrupted tunnel.

## [1.20.1] — 2026-12-16

### Settings and usability

- Add a Simple / Advanced interface mode (on the welcome screen and in **Settings → General**) with sensible defaults for everyday users, and one-click service rule presets in **Routing → Rules**.
- Unify segmented selectors across Settings, Routing, and the main window's **Proxy / TUN** switch onto a draggable Liquid Glass control, and replace legacy bordered text boxes across **DNS**, **Groups**, **Subscriptions**, and **Rules** with clean System Settings inputs.
- Add a GPU-accelerated particle dissolve transition when switching themes, drive macOS appearance directly via `NSApp.appearance`, and fix AMOLED repaints.
- Clean up **Device ID** and **User-Agent** rows with inline info hints, add TUN MTU, data folder, and reset-settings controls, and remove unsupported legacy `sing-box` fields from DNS, Groups, Rules, and Control API.
- Stop generating redundant protocol and country-code auto-tags already shown beside server entries.

### Fixes

- Show connect/disconnect notifications even while Veil is in the foreground, localize notification text, and link to macOS Notification Settings when permission is denied.
- Respect manual group member selection, IPv4-only DNS, and the configured balancer strategy when custom routing rules are active in `veil-core`.
- Validate SOCKS/HTTP ports and persist User-Agent changes immediately without requiring Return.

## [1.20.0] — 2026-12-16

- Show a single Add Server action before the first import. Keep the server count and traffic rate centered in the bottom bar.
- Move server rows smoothly when filters change and reuse country and tag choices across selections.
- Skip latency checks and hide protocol labels for subscription notices with missing or invalid endpoints.

## [1.19.0] — 2026-12-14

This build keeps the draggable Liquid Glass Proxy/TUN switch from 1.18.0. If you installed the earlier 1.19.0 build (`3a414aef`), download the replacement archive manually. The updater only offers higher version numbers.

**TUN users** — Reinstall the helper once in **Settings → Tunnel** after updating. This release requires helper protocol 11.

### Routing

- Bundle Veil Core 0.2.0 for Apple Silicon and Intel. Rules can match TCP and UDP source ports, including ranges. In System Proxy mode, the source port belongs to the app’s connection to the local proxy.
- Keep port, network, process and domain conditions together. Rules targeting a specific server or group now use that target in custom mode.
- Honor the FakeIP setting and check edited server profiles with Veil Core before saving.

### Traffic and logs

- Keep the current transfer rate when opening or closing logs. Pause sampling while the window is hidden or compact and avoid spikes when switching interfaces.
- Keep cleared TUN logs out of the window and diagnostic exports after reconnecting. Clear affects the displayed history. The helper keeps its size-limited log on disk.
- Switch servers without an unnecessary restart and report the app and helper core versions in diagnostics.

### Privacy and usability

- Require opt-in for local AI control on new installations. Existing preferences are preserved. The routing preview excludes server credentials.
- Show subscription request details and Keychain fallback. Use a separate random device ID for each new source that requires one. Ignore stale refreshes after a subscription is removed.
- Support undo for manual server deletion, improve settings navigation and respect Reduce Motion.

## [1.18.0] — 2026-12-13

A milestone release: Veil for macOS now runs on our own unified Rust engine, **[veil-core](https://github.com/The-Veil-Foundation/veil-core)** (based on [yzewe/ryNet](https://github.com/yzewe/ryNet)), completely replacing `sing-box`, `Xray-core`, and `tun2socks` on macOS.

### Added

- **Unified Rust core (`veil-core` 0.1.0):** a single ~5.3 MB Rust binary now powers both System Proxy and native macOS `utun` TUN modes, bringing ~10× lower RAM usage (~4 MB peak RSS vs ~45 MB), ~8.5× faster cold startup (~2.7 ms vs ~23 ms), zero idle wakeups, and shrinking `Veil.app.zip` to ~13 MB.
- **Native protocol support across all 10 protocols:** VLESS (REALITY, TLS, Vision, post-quantum `mlkem768x25519plus`, XHTTP, gRPC, WebSocket, HTTPUpgrade), VMess AEAD, Trojan, Shadowsocks (AEAD & 2022), Hysteria2 (QUIC, Salamander, BBR/Brutal, port hopping), **TUIC v5**, **AnyTLS**, **WireGuard** (Noise_IKpsk2 over embedded `smoltcp`), SOCKS4/4a/5, and HTTP/HTTPS.
- **Native macOS `utun` & Darwin `libproc` per-process routing:** built-in Rust userspace TCP/UDP/DNS stack, `-ifscope` physical interface binding (`IP_BOUND_IF`/`IPV6_BOUND_IF`), upstream DNS caching and clean restoration on disconnect, multi-outbound `.server`/`.group` routing, and on-demand `geosite.dat`/`geoip.dat` loading.
- **Hot-swap Control API & fast parallel ping:** instant server switching over the loopback Clash-compatible Control API and parallel real-delay probing via `veil-core ping`.

### Changed

- **Bundle identifier migration (`dev.local.veil` → `org.veil.app`):** aligns macOS with the unified `org.veil.app` identifier across Veil platforms and updates the privileged helper Mach service to `org.veil.app.helper` (automatically removing the legacy `dev.local.veil.helper` LaunchDaemon and old `sing-box`/`tun2socks` binaries on reinstall). Servers (`Application Support/XrayClient`) and Keychain secrets (`com.veil.client`) are preserved; reinstall the helper once in **Settings** after updating.
- **Simplified Settings & native About window:** removed legacy `sing-box` TUN stack/strict-route/tun2socks toggles from Settings, and redesigned the About window to match the clean frameless native macOS About panel with the build's short git commit hash.
- **CI & release pipeline:** `Scripts/fetch-veil-core.sh` downloads pinned `veil-core` releases (`arm64` and `x86_64`) with SHA-256 verification.

## [1.17.1] — 2026-12-13

### Fixed

- Show the Software Update window immediately with live download progress when checking for updates with automatic install enabled, instead of downloading silently in the background.
- Show live checking and downloading status indicators in Settings and the main window update banner, and reuse an in-progress check or open the existing update window instead of starting a duplicate check.
- Check for updates on app launch (when automatic checks are enabled) and open the Software Update window automatically when a newer release is available.

## [1.17.0] — 2026-12-13

### Added

- Add an **AMOLED** theme option under Settings → General → Appearance → Theme
  with true-black `#000000` window, sheet, and scroll surfaces, tuned contrast
  across cards, search bar, log pane, drag previews, forms, lists, and release
  notes, smooth transitions, and full localization across all 12 languages.

### Changed

- Switch the main window to a hidden titlebar and extend the connection status
  header full-bleed behind the traffic lights with state-reactive ambient
  gradients and a draggable header region.
- Refine the status card layout, bottom dock traffic pill, and interface
  animations.

## [1.16.2] — 2026-12-10

### Changed

- Redesign the Settings → Rules screen from scratch: simplify the Routing
  sidebar to **Rules**, **Groups**, and **DNS**, fold Community Lists into
  Rules (trimmed to 13 relevant lists), tuck the legacy Xray geo database into
  a collapsed section at the bottom, and replace multi-field inline forms with
  scannable 1-line rules featuring colored `Direct` / `Proxy` / `Block` pills,
  drag-and-drop priority reordering, and a focused `RuleEditorSheet`.
- Move the Sources toggle into the bottom-right dock capsule alongside Log and
  Settings, embed the sort/filter menu inside the full-width search bar, add an
  edge-fade mask to the horizontally scrollable filter chips, and smooth the
  560pt compact layout transition.
- Make the dock Test Ping button a toggle: tapping while results are shown
  clears latencies and cancels in-flight probes; tapping again starts a fresh
  measurement.
- Hide tags and protocol badges in compact server rows so node names stay
  readable in narrow windows.
- Route update checks through an edge-cached Cloudflare Worker
  (`veil-updates.faustyu.xyz`, source in `worker/`, automatic fallback to
  GitHub Releases API) to avoid GitHub's 60 req/hr rate limit behind shared
  VPN IPs and record anonymous `(day, version, macOS major, arch)` counts with
  zero IP/HWID tracking. Update remaining repository links to
  `The-Veil-Foundation/veil-macos`.

### Fixed

- Stop the server list from jumping to center a row on mouse click by limiting
  `ScrollViewReader.scrollTo` to keyboard arrow navigation.
- Fix a duplicate bottom dock when Log is opened on the Sources view.

## [1.16.1] — 2026-12-10

### Added

- Add a `Show country filter chips` setting under Settings → General → Server
  list so parsed country chips can be hidden independently while auto-tags are
  enabled.

### Changed

- Replace the multi-row filter chips bar with a single horizontally scrollable
  row and replace the Connection / Sources segmented control with a Liquid
  Glass capsule switch.
- Refresh the Sources screen and node editor sheet with inset cards, capsule
  glass controls, a compact horizontal source picker, and live drag-and-drop
  reordering.
- Upgrade drag-and-drop on the main server list with rich card previews and
  drop-target insertion indicators.

### Fixed

- Sample up to 8 evenly distributed members when pinging balancer entries
  (across both proxy and direct ping modes) instead of probing only the first
  node, fixing false timeouts when the first member of a working balancer is
  unreachable.
- Render Markdown headings, wrapped bullet lists, and code blocks cleanly in
  the Software Update release notes instead of showing literal `###` and `-`
  markers.
- Fix a brief empty state when switching sources (such as opening Manual right
  after duplicating a server) and select Manual immediately after duplicating.

## [1.16.0] — 2026-12-10

### Added

- Support SOCKS (`socks://`, `socks5://`, `socks5h://`, `socks4://`,
  `socks4a://`, `tg://socks?...`) and HTTP/HTTPS (`http://`, `https://`)
  proxies across sing-box and Xray-core, including Clash/sing-box/Xray
  subscription payloads and a Subscription/Proxy selector in the Add sheet when
  an HTTP(S) URL is ambiguous.
- Include core versions (`sing-box`, `xray`, helper `sing-box`), architecture,
  live connection state, full macOS TUN/DNS/routing settings, skipped
  subscription node counts, and the redacted native TUN core log in exported
  diagnostics even when the log pane was never opened.

### Changed

- Refresh the macOS interface: floating Liquid Glass bottom dock, redesigned
  connection hero card and Proxy/TUN switch, inset status banners, updated
  subscription cards with uniform hover actions and click-to-expand notes,
  tighter server list spacing, responsive compact log pane, cleaned-up Add
  sheet, Update window and About dialog, and capsule buttons with a stable
  sidebar toggle in Settings.
- Reduce idle battery usage: allow macOS App Nap in native TUN mode when the
  GUI process owns no child cores, stretch the healthy watchdog interval to 3m
  (5m in Low Power Mode), increase derived balancer probe intervals from 1m to
  3m, and set a 10m `idle_timeout` on sing-box `urltest` groups.
- Move UI translations from a Swift table into standard `.lproj` resource
  bundles and allow `swift run XrayClient` to open the GUI directly during
  development.

### Fixed

- Prevent launching a second Veil instance from running crash cleanup,
  tearing down the live tunnel, or unlinking the primary instance's control
  socket.

## [1.15.1] — 2026-12-07

### Changed

- Switch servers by moving the running core's selector instead of restarting
  it, when the target is already part of the configuration. The tunnel and its
  routes stay up, so a switch no longer drops connections or re-resolves
  names. The core's control API is always served on a private loopback port
  for this; the "Clash-compatible API" setting still decides whether it is
  also reachable on the port above, for dashboards.
  Everything else — a mode change, an edited rule, a node the profile does not
  carry — still restarts the core.

### Fixed

- Make switching servers quick in TUN mode: the helper calls the tunnel up as
  soon as the route table sends traffic through it instead of sitting out a
  fixed second on every restart, and it validates the core configuration once
  per restart rather than twice.
- Build the sing-box profile once per connect instead of twice, and stop the
  previous core off the main thread so a switch no longer blocks the interface.

## [1.15.0] — 2026-12-07

### Added

- Add a setting that hides the Veil icon in the macOS menu bar without
  touching the Dock icon setting.

### Changed

- Update the bundled sing-box to 1.14.8. Xray-core 26.11.9 and tun2socks 2.7.0
  are already the current releases.

### Fixed

- Put the system proxy settings Veil replaced back on disconnect instead of
  switching every proxy off, undo a partially applied enable, and restore the
  saved settings on the next launch if a crash or force-quit left the machine
  pointing at a closed port.
- Refuse a subscription response larger than 16 MB or a URL that is not
  HTTP(S), so a broken panel or a hostile reply cannot be read into memory.
- Install the helper payload from a root-owned staging directory and re-check
  the app's cdhash before the copy, closing the window where a binary could be
  swapped between the signature check and installation.
- Build a status-menu server submenu when it is opened, not when the status
  menu is built, so a large subscription no longer allocates an item per server
  on the main thread.
- Replace the SECURITY.md template with a policy that names the reported
  versions, the private reporting channel and the trust boundaries.

## [1.14.5] — 2026-12-02

### Added

- Show available app updates in the main window, with a button to open the
  update window.

### Fixed

- Prevent System DNS from looping back into native TUN. Preserve hosts and
  mDNS precedence, try backup DNS servers when the primary fails, and refresh
  the resolver list when the network changes.

## [1.14.4] — 2026-12-02

### Fixed

- Update sing-box to 1.14.7 to restore VLESS/REALITY compatibility with
  Xray-core 26.9.8 and later. Update the bundled Xray-core to 26.11.9.
- Refresh the privileged helper payload so native TUN uses the updated sing-box.

### Added

- Show the running cores and their versions in the connection header.

## [1.14.3] — 2026-11-29

The GitHub release was withdrawn. The version tag remains in the history.

### Fixed

- Use separate latency colors for Proxy HEAD and Proxy GET, so a 500 ms HTTP
  probe is shown in orange. TCP and ICMP keep the direct-probe scale.
- Align the compact toolbar icons and keep the Proxy/TUN switch thumb inside its track.
- Refresh the server search field and highlight the filter button when filters are active.
- Keep server rows steady while resizing a narrow window.

## [1.14.2] — 2026-11-07

### Fixed

- TUN keeps working when a custom rule sends a LAN address through the proxy
  (for example a NAS at `192.168.10.25`). Opening the LAN range for that rule
  also pulled the router into the tunnel, and every connection failed with
  "network is unreachable" again. The IPv4 default gateway now stays on the
  physical interface while the rule's address still goes through the tunnel.
- The log pane follows the pointer steadily while you drag it taller or
  shorter, instead of jumping, and remembers its height once you let go.
- The Sources tab opens quickly on large subscriptions: server rows are built
  as they scroll into view instead of all at once.

## [1.14.1] — 2026-11-07

### Fixed

- TUN no longer breaks every connection on networks where DHCP hands out the
  router as both the gateway and the DNS server (for example `192.168.10.1`).
  Routing the system resolver into the tunnel also sent the gateway itself
  into the utun, so the core's direct dials failed with "network is
  unreachable". A resolver that is also the default gateway now keeps its
  physical route; a separate LAN resolver is still routed into the tunnel.
- Bring the existing main window forward when opening Veil from the menu bar.
- Render server rows as they approach the visible area and batch latency updates to keep large subscriptions responsive.

## [1.14.0] — 2026-11-07

### Added

- **Request as** for each subscription (Sources page, and the Add sheet).
  Panels decide what to send by the client asking: Veil introduced itself as
  `Veil/…`, which no panel's rules know, so it got a bare list of share links
  while Happ got the same subscription as a full Xray config with balancers.
  Pick *Xray config* or *sing-box config* to get the servers and balancer
  groups those clients get, or type a custom User-Agent. Changing it refetches
  at once, and diagnostics show the choice.
- The panel's per-host **Server Description** is shown in the server list in
  place of the protocol name, as Happ shows it. It is read from a share link's
  `#Name?serverDescription=<base64>` — which used to end up in the name — and
  from an Xray config's `meta.serverDescription`.
- **Balancer** setting (Settings → Connection): how a server with several
  nodes picks one when Xray runs it — Fastest (the default), Most stable,
  Round robin or Random. Xray used to pick a random node for every
  connection, where providers set their profiles up to use the fastest.

### Fixed

- A subscription that answers with a list of Xray configs — Remnawave's
  answer to clients it serves Xray JSON — is read instead of reported as
  unrecognised. Each config is listed as one entry named by its `remarks`,
  as Happ lists it — "Europe | Auto", not the panel's internal outbound tags —
  and balances over the nodes its own balancer picks from.

## [1.13.0] — 2026-11-05

### Added

- `Veil mcp`: the app binary is now an MCP server on stdio. Point Claude,
  Cursor or any MCP client at `/Applications/Veil.app/Contents/MacOS/Veil`
  with the argument `mcp` (Settings → Advanced → Copy MCP config). It starts
  Veil in the background if it is not running.
- **No AI** switch in Settings → Advanced. When on, Veil does not open the
  socket assistants talk to, and every MCP call is refused with that reason.

### Changed

- New app icon: the split Veil shield on graphite, made in Icon Composer
  (`Resources/AppIcon.icon`). macOS 26 draws it as a Liquid Glass icon with
  its dark, clear and tinted looks; older systems get the same artwork.

### Removed

- The HTTP control API on `127.0.0.1:9091`, its bearer token, port setting
  and "Let other programs configure Veil" switch. The same endpoints are now
  served over a `0600` Unix socket only the user's account can open, and only
  `Veil mcp` needs to know about it. The old token is deleted from the
  Keychain on launch.
- The website. It moved, with its history, to
  [The-Veil-Foundation/veil-site](https://github.com/The-Veil-Foundation/veil-site)
  and is still served at <https://veil.faustyu.xyz>. `docs/` keeps the control
  API contract (`agents.md`) and the design specs. The README links point at
  the site's own domain instead of the old `github.io` address.

## [1.12.0] — 2026-11-03

### Added

- Four ping modes, chosen in the list's menu or in Settings → Server list:
  **TCP** (a connection to the server, a QUIC handshake for Hysteria2 and TUIC),
  **ICMP**, and **Proxy HEAD** / **Proxy GET**, which send a request through
  each server to a test URL and time the answer. The proxy modes also catch a
  node that accepts connections but carries nothing. Proxy GET is the default;
  the test URL can be changed.
- The main window can be made narrow, down to 360 pt, for the side of the
  screen. Below about 560 pt it switches layout by itself: the connect button
  moves under the status, the toolbar shows icons only and the filter chips
  move into the view menu.
- Sorting, grouping, the alive filter, country and tag filters and the ping
  mode now live in one menu beside the search field. Its icon fills in while a
  filter is narrowing the list.
- Servers can be grouped by protocol. Country, tag and protocol sections fold
  like subscriptions do, and their header shows the fastest ping in the group.
- The iOS app catches up with the desktop. The server list now has subscription
  sections with notes, traffic and expiry, grouping, tag and protocol filters,
  sort by ping, pins, custom names and tags, and an arrange mode.
- New Sources tab on iOS. It shows what each subscription returned, what was
  skipped and why, and the groups the panel declared. Every node opens in an
  inspector as Xray JSON or a share link, and manual nodes can be edited there.
- Fastest-node and manual groups on iOS, your own or the panel's. Rules can send
  traffic to a single server or a group, not only to proxy, direct or block.
- Community rule lists, the full DNS editor (servers, detours, fake IP, DNS
  rules) and the geo database screen on iOS.
- iOS shows **Apply now** while connected when routing, DNS or groups changed.
  It reloads the core without dropping the VPN.
- iOS settings gain list options, the subscription User-Agent, device ID
  management and a diagnostics report that is redacted before it is shared.
- iOS long-press menus keep the everyday actions on top. **Advanced** swaps the
  open menu for the rarer ones, with Back to return, and the app behind is
  blurred while a menu is up.
- Grouping, sort by ping and every filter live in one menu in the iOS
  navigation bar.
- The iOS QR code is drawn with rounded dots and the app's mark, opens at once,
  and has proper Copy and Share buttons.

### Fixed

- Refreshing a subscription returns what the panel serves now. Responses went
  through the shared HTTP cache, so a panel or CDN that sent `Cache-Control`
  kept handing back the old node list and its old hosts. Subscriptions are now
  fetched without any cache, and what earlier builds cached is deleted at
  launch. A refresh that fails writes the reason to the log.
- Ping no longer reads 1–2 ms on every server while TUN is on. The probes
  followed the default route into the tunnel and were answered by its own
  network stack on this Mac. They are now pinned to the physical interface, and
  with fake-IP DNS the server's real address is looked up off the tunnel.
- In TUN mode, apps that use the system resolver are proxied properly when the
  DNS server is the router. The router sits on the LAN the tunnel leaves out, so
  every system lookup went to the router and the provider behind it instead of
  the core, and those apps got the provider's answers. Its address is now routed
  into the tunnel and its queries are handled by the core's DNS. This is one
  cause of "TUN does not proxy some apps"; if an app still bypasses the tunnel,
  please report which one.

### Changed

- The iOS app moved to its own repository,
  [veil-ios](https://github.com/The-Veil-Foundation/veil-ios), with its history.
  It still builds the shared `Models` and `Core` from here as a submodule.

- iOS still runs only Xray. A fastest-node group runs as an Xray `leastPing`
  balancer, and a manual group routes to its chosen member. Some things Xray
  cannot do are left out of the config instead of failing it: per-app and
  inverted rules, rule sets, and DNS-over-TLS servers.
- iOS traffic counters now include every server in a group, and servers given
  by IP are routed outside the tunnel so their ping is real.
- On iOS, presets that bypass the LAN now keep private networks off the VPN
  entirely, instead of sending them through the tunnel to be routed direct.
  Printers, NAS boxes and the router stay reachable at full speed. Switching
  presets while connected re-applies the routes without dropping the VPN.
- WireGuard servers from Xray JSON subscriptions are imported, and an IPv6
  WireGuard endpoint is written with brackets.

## [1.11.1]

### Fixed

- A routing rule with a port range no longer stops sing-box from starting.
  Ranges such as `1000-2000` were handed to the core as written, and sing-box
  only accepts `1000:2000`; they are now written in that form, and `1000:2000`
  is accepted as input too. Ports outside 1–65535, reversed ranges and entries
  that are not numbers are dropped from the rule instead of reaching the core.

## [1.11.0] — 2026-10-11

### Fixed

- Reopening the window from the menu bar no longer tears down a running TUN
  connection. The start-up work — crash cleanup, auto-connect, login-item
  registration — ran again on every reopen, and the crash cleanup stopped the
  live core while the app went on showing "Connected".
- The window no longer redraws its whole server list once a second while
  connected. The uptime clock is drawn by the system from the connection's
  start time; the app timer that drove it is gone.
- In TUN mode the helper reads only the last 32 KB of the core's log instead of
  the whole file, and the app asks for it only while the log pane is open. The
  log was fetched every two seconds for as long as the tunnel was up, window
  or no window.
- The helper's logs are capped at 4 MB while a tunnel runs, not only when it
  starts.
- Disconnecting, recovering after sleep and re-applying the system proxy no
  longer freeze the window: `networksetup` and the helper's XPC calls run on a
  serial queue off the main thread, in the order they were asked for.
- App Nap no longer throttles Veil and the cores it runs while a connection is
  up and the window is closed to the menu bar.
- Subscriptions, community lists and the update check are refreshed in the
  background while Veil sits in the menu bar, not only at launch.
- The temporary core configuration, which holds the node's credentials, is
  written owner-only and removed when the core stops. Every server switch used
  to leave one behind in the temp folder.
- The log pane is an AppKit text view: new output is appended, a selection
  survives the next line, and it follows the end only when already there.

### Changed

- The Clash-compatible API (port 9090) is off by default. Its secret was random
  per launch and never shown, so nothing outside Veil could use it — it was a
  listening port for nothing. It stays on for anyone whose rules use
  `clash_mode`.
- Xray bridges open a SOCKS port only, not an unused HTTP one beside it.
- The control API binds 127.0.0.1 itself rather than the wildcard address
  restricted to the loopback interface.
- The connection health check runs once a minute instead of every 30 seconds,
  re-checking 10 seconds after a miss, so a dead link is still caught in about
  70 seconds.
- Helper protocol version 7: reinstall the helper after updating.

## [1.10.0] — 2026-09-22

### Added

- A "Hide the Dock icon" setting under Settings › General › Window. Veil then
  runs from the menu bar alone — no Dock tile, no ⌘-Tab entry — and keeps
  running when the window is closed, whatever close-to-tray says, since the
  menu bar item is the only way back to it. The switch takes effect at once,
  without a relaunch.

### Fixed

- Credentials in a share link are percent-decoded once, not twice. A password
  containing `%40` arrived as one containing `@`, and one ending in a bare `%`
  decoded to nothing and was dropped — in both cases the node authenticated as
  somebody else, or not at all. Applies to VLESS, Trojan, Hysteria2, TUIC,
  AnyTLS and WireGuard.
- The builder percent-encodes `:` and `@` inside a credential itself. Leaving
  that to `URLComponents` produced a link that split in a different place on
  macOS 26 than on 15, so an exported password containing either delimiter came
  back truncated.
- A Hysteria2 link that carries its auth string in the query — `auth`,
  `auth_str`, `auth-str` or `password` — is read instead of being treated as a
  node with no password.
- A node with no credential is named as such when it is checked, instead of
  being handed to the core. A Hysteria2 server answers an empty password with
  its masquerade page, which sing-box reports as "authentication failed, status
  code: 404" — a message about the far end for a link that never carried a
  password.

## [1.9.0] — 2026-09-20

### Added

- WireGuard nodes keep their own `AllowedIPs`. The config editor wrote
  `0.0.0.0/0, ::/0` over whatever the peer was handed out with, so a peer that
  only reaches one private network became a full tunnel every time its config
  was opened. The list is parsed from a `wg-quick` paste, a `wireguard://`
  link and an outbound JSON block, shown as it stands, and passed to the core.

### Fixed

- A rule that names its own addresses or domains now outranks the preset's LAN
  bypass. The bypass exists so that a rule about an *application* does not drag
  that application's LAN traffic through the tunnel; it was also outranking
  "send 172.16.4.10 through this peer", which is a sentence about the LAN and
  nothing else, and which therefore did nothing at all.
- The TUN interface no longer routes around a private range a rule claims.
  `route_exclude_address` kept those packets off the tunnel entirely, so the
  core was never asked where they should go. The covering block opens up when a
  rule sends part of it somewhere other than direct; the rest of the block
  still goes straight out.
- A WireGuard endpoint pasted or shown as outbound JSON is read back. The
  1.11+ shape states the remote in its peer rather than at the top level, so
  the editor refused its own output.
- "Changes apply on the next connect or reconnect" is shown only when the
  routing actually differs from what the running core was started with, not
  whenever the panes are opened while connected.

## [1.8.0] — 2026-09-19

### Added

- A Sources page, the second mode of the main window. It lists every source
  behind the server list and, for each one, what the last fetch actually
  returned: the format recognised, how many servers and panel-declared groups
  came out of it, when it ran, and the traffic and expiry the panel reports.
  The subscription URL is never drawn — its path is the access token — so it
  stays in the Keychain, with a "Copy subscription link" command for when it
  is needed.
- Sources now say what they could not use. Entries a body carries that Veil
  cannot connect to — an outbound type it has no support for, a share link
  with an unknown scheme, a Mihomo YAML body — were dropped in silence, which
  is why a WireGuard peer could simply fail to appear. Each one is now counted
  by reason and shown on the Sources page.
- Any server can be read as its own configuration: the `wg-quick` file for a
  WireGuard peer, the outbound JSON its core will run, or the share link. A
  server Veil owns can be edited in that form, and "Check" runs the text past
  the core that will execute it — `sing-box check` or `xray run -test` — so a
  typo is named where it is typed. A subscription's server is read-only, with
  "Duplicate and edit" to take a copy into Manual.
- Tags, renaming, pinning and hiding for individual servers. These are yours,
  kept separately from what the panel sends, and they survive a refresh.
- The list can be grouped by subscription, by tag or by country, or left flat,
  and filtered by tag, by country and by search. Servers can be dragged into
  whatever order suits, with "Reset manual order" to go back.
- Subscriptions can be pinned and reordered, so the list opens on the one in
  use.
- Automatic groups. A group can state what it wants — this source, that
  country, that tag, that protocol, that fragment of a name — instead of
  naming its members, and the answer is worked out again whenever the list
  changes. A group over a subscription of fifty nodes stays right when the
  provider adds the fifty-first; a hand-picked one never did. "Fastest of
  everything" builds the group most people want in one click, and a source's
  own menu offers the same over just that source.
- Your own groups now appear in the server list, at the top, and can be
  connected to like any server. They were configurable but unreachable
  outside the routing rules, and there was nowhere to delete one; a group's
  own row now offers that, and opening the editor from it lands on the groups.
- A preset says what it actually installs: the rules it puts before your own
  and the ones it puts after, each with its target and its matchers.
- Settings are one window with a sidebar. Routing used to be a second window
  of its own, reached by a button inside a settings tab whose only content was
  that button; its five pages are now panes in the same list, each with an
  icon, and the Routing menu command opens them directly.
- Settings that are not self-explanatory carry an "i" beside their name, with
  the explanation a click away instead of a paragraph under every row: what
  each tunnel mode really routes, what the TUN stack setting can break, what
  the ports and the log level are for, what auto-updating sources does, and
  what blocking ads and trackers matches.
- Tags read out of a server's own name — the country, the protocol, a
  provider's own words like Premium or Trial — with a switch in Settings →
  General. Off by default: they are guesses about someone else's naming, and
  the country chips follow the same switch.
- The Sources tab can be hidden once subscriptions are set up.
- The log pane can be dragged to whatever height suits and remembers it, and
  it can be narrowed: a search box, a severity floor that understands both
  cores' spellings, and a count of how much is on screen against how much the
  core wrote. Copy takes what is shown rather than everything.
- The control API reaches the rest of the app. It can now list the sources and
  what each fetch skipped, refresh them, read and write the labels, pins and
  renames on individual nodes, read the redacted log and diagnostics, and push
  an edit into a connection that is already up. Subscription URLs and the
  device identifier remain out of reach by design, and `docs/agents.md` is the
  written contract for whoever is driving it.

### Changed

- A refresh keeps the identity of servers that are still there. Every fetch
  used to mint new ids, which silently broke group membership, routing rules
  naming a server, and the record of which server was last selected. Servers
  are now matched on address, port, protocol and key, falling back to name.

### Fixed

- The control API no longer escapes the slashes in every path it prints, which
  made the schema it hands an assistant read as `GET \/v1\/state`.
- A rule that sends a domain through a particular server or group now works
  in System Proxy mode. Turning the native sing-box inbound off — a TUN
  setting — also dropped that mode onto the single-server path, where there is
  one proxy outbound and every node- and group-specific target silently
  collapses onto it. System Proxy has no tunnel interface to own, so it now
  always builds the full profile. Where the collapse is still real, in TUN
  mode with the native inbound off, the rules editor says so instead of
  looking configured.
- Groups a panel declared can be named by a rule. The target picker only
  offered your own groups, although the profile has always been able to build
  a panel's.
- A routing rule naming a group with no members no longer breaks the profile.
  The group produces no outbound, so the rule named a tag the core had never
  heard of and sing-box refused to start. Such a rule now falls back to the
  default proxy, which is what it asked for.
- The update download now reports how far it has got. The progress bar was
  wired to `URLSession`'s task-specific delegate, which never delivers the
  byte counts for an async download, so it read `Zero KB of 73.7 MB` for the
  whole transfer and then jumped to the end. It now shows bytes, speed and
  time remaining as the file arrives.
- An update that cannot be installed says so instead of quitting. Veil
  replaces the bundle it is running from, and when that bundle is read-only —
  a copy macOS made because it was launched from a quarantined archive, or a
  folder the account cannot write to — the swap was impossible and the app
  simply closed. Both cases are now checked before anything is unpacked, and
  the window explains what to move where.
- An install that fails after Veil has quit is reported on the next launch.
  The swap runs from a detached script, which used to abort silently at the
  first error; it now rolls back to the working version, verifies the version
  it installed, and writes what happened to `~/Library/Logs/Veil/update.log`.

## [1.7.0] — 2026-09-19

### Added

- Balancer groups a panel declares are now used as declared. A subscription
  that answers with a sing-box or Xray config states its grouping outright —
  a `urltest` or `selector` outbound, a `routing.balancers` entry — and Veil
  reads that instead of re-deriving one from the node names. Each group shows
  up in the list as a single entry you can connect to, with its members
  underneath.
- An Intel build, `Veil-x86_64.app.zip`. Releases used to ship only the Apple
  Silicon archive, which Intel Macs refuse to open with "this application is
  not supported on this Mac". The updater now fetches the archive matching the
  Mac it runs on.
- `CONTRIBUTING.md`, a Contributor Covenant `CODE_OF_CONDUCT.md`, and a
  `CLAUDE.md` recording the rules that are easy to get wrong — the helper's
  cdhash pin, the TUN stack, the localization table, the build SDK.

### Changed

- The name heuristic that merges `NL - 1` and `NL - 2` into one balancer now
  runs only for subscriptions that are a list of share links. Those carry no
  grouping at all, so a guess is all there is; a config document does carry
  one, and guessing over it replaced the provider's intent with whatever their
  node names happened to look like.
- Veil is now licensed under the **GNU Affero General Public License v3.0**
  instead of MIT. The bundled cores keep their own licences and nothing in the
  app is paywalled; the change only requires that anyone who distributes a
  modified Veil, or runs one over a network, offers the source for it.
- The README is rewritten around what Veil actually does, with the protocol
  matrix, the two tunnel modes and the security model up front, and a Russian
  translation in `README.ru.md`.

### Removed

- `docs/PLAN.md`. The roadmap had outlived the work it described; the
  CHANGELOG and the issue tracker say what is done and what is next.

## [1.6.3] — 2026-09-19

### Fixed

- The Device ID on screen did not change when it was regenerated. The row read
  the identifier from a static store SwiftUI does not observe, so the new value
  only appeared once something unrelated redrew the row — pressing Copy, for
  instance, which is how it looked like copying was what rotated it.
- Veil no longer goes quiet after it updates itself. The helper pins its client
  by code hash and every build has a different one, so an installed update left
  a helper that refuses the app and a TUN mode that cannot start. The main
  window now says so and offers the reinstall, instead of leaving it to be
  found in Settings.

### Added

- The Device ID can be set by hand, for providers that issue one of their own.
  It is stored exactly as typed rather than folded into Veil's own format.

### Changed

- The subscription check interval is a list of useful intervals — hourly up to
  weekly — rather than a stepper that moved one hour at a time between 1 and
  168. An interval an earlier build stored stays selectable. The row is hidden
  altogether while auto-update is off, since it governs nothing then.

## [1.6.2] — 2026-09-19

### Fixed

- TUN mode carried no TCP traffic at all on a default install. The tunnel's
  network stack was left for the core to choose, and sing-box 1.14 — the
  version pinned in `Scripts/cores.lock` — chooses `mixed`, a gVisor UDP stack
  over a system TCP stack whose macOS half never answers a SYN. Pings were
  replied to, DNS resolved through the tunnel and the core logged nothing, so
  everything read as connected while every connection hung until it timed out.
  The tunnel now asks for `gvisor`, which handles both halves. Picking a stack
  by hand in Settings still overrides it.

## [1.6.1] — 2026-09-19

### Fixed

- Nodes that need the Xray bridge — XHTTP, mKCP, VLESS with post-quantum
  encryption — connected and then carried nothing, in both System Proxy and TUN
  mode. The bridge was built with Xray's `mux.cool` multiplexing switched on,
  which the servers these subscriptions come from do not accept: the handshake
  succeeded, the request went out addressed to `v1.mux.cool`, and every stream
  died with `failed to read metadata`. At the default log level none of that was
  printed, so the tunnel looked healthy while moving zero bytes. No outbound
  enables mux any more, which is also Xray's own default.
- The DNS catch-all can no longer be the bootstrap resolver. That entry is
  pinned to `direct` so a node's hostname can be resolved before the tunnel
  exists; selecting it as "Answer with" sent every lookup out in the clear, to
  the resolver the tunnel was turned on to get away from. It is now left out of
  the picker and corrected on the way to the core.
- TUN mode could report "tunnel up" over a tunnel that was already dead. The
  helper treated the appearance of a `utun` device as success, but sing-box
  creates the interface before it installs the routes that make it useful, so a
  core that failed on `auto_route` was still alive at that instant. The device
  now starts a grace period instead of ending the check.

### Changed

- The routing core's log now reaches the app's log window in TUN mode. It runs
  as root there and writes to a file the app cannot open, so the window used to
  show only the Xray bridge — a core that came up and then misbehaved left no
  trace at all. Terminal colour codes are stripped on the way in, in both modes.

## [1.6.0] — 2026-09-18

### Added

- In-app updates. Veil checks its GitHub releases, shows what changed, downloads
  the new build with a real byte counter and a Cancel button, and swaps the
  bundle on the next launch. A check the user asks for answers with a standard
  system alert when there is nothing to install, with a Version History button
  next to OK.
- An About window with the version, the build and the links people actually
  follow.
- Community rule lists: curated domain and IP lists that can be switched on in
  Routing and pointed at proxy, direct or block. The lists are cached on disk
  and refreshed on demand; only the chosen ids are stored in settings.
- Settings and Routing are windows of their own — ⌘, opens Settings — with the
  section switcher in the title bar instead of a tab strip below it.

### Changed

- The interface was rebuilt on native macOS components throughout: the groups
  editor no longer shows a checklist of every server that exists, the
  application picker has search, scopes and real checkboxes, and the DNS editor
  lays its fields out as labelled rows instead of stretched text fields.
- Release builds are stamped with the SDK they were built against, so the app
  renders in the current macOS style rather than the legacy one.
- All secrets now live in a single keychain item. Veil is signed ad hoc, so its
  code hash changes with every build and macOS asks for authorisation again —
  one item means one dialog instead of one per subscription per launch.
- The device identifier is 16 hexadecimal characters instead of a full UUID.
  Existing installs keep a stable prefix of the identifier they already had.
- The User-Agent carries only the client name and version. The device facts stay
  in the `X-Device-*` headers, which only the panel reads.
- Connecting and switching servers is faster: the SOCKS port is polled every
  25 ms instead of waiting out a fixed delay, the system proxy is configured off
  the main actor, and the primary network service is cached for 15 seconds and
  re-resolved when the network changes.
- Plans with no traffic cap are shown as unlimited instead of "Zero KB".

### Fixed

- The Xray access log no longer goes to standard output. A busy connection could
  produce thousands of lines a second, which flooded the log view and could take
  the app down with it; core output is now buffered and capped as well.
- Stopping a core waits for the process to exit, so the replacement can bind the
  SOCKS port instead of failing and being retried by the watchdog.
- The empty state in Groups is centred in the window.
- `Scripts/run-app.sh` quits the running copy before relaunching, instead of
  activating the old process and appearing to do nothing.

## [1.5.1] — 2026-09-18

### Fixed

- The tunnel no longer fails to start with "detour to an empty direct outbound
  makes no sense" when the DNS bootstrap resolver is set to `direct`. The
  `direct` detour is now omitted, matching sing-box 1.12+ semantics.

## [1.5.0] — 2026-09-18

### Added

- Rules can name a server or a group, not just "the proxy", so two applications
  can leave the machine through two different servers at once.
- Application rules: pick the app from a searchable list of what is installed
  and what is running. The list shows the executable name, which is what the
  core matches and rarely what is on the icon.
- Server groups — manual, or fastest-wins — that a rule can point at.
- A DNS editor: typed resolvers, per-resolver detours, DNS rules and FakeIP.
- A local control API on 127.0.0.1, off by default, for configuring Veil from
  outside it: rules, groups, resolver, preset, connect. Settings hands over a
  briefing to paste into an assistant.
- Settings for the native TUN inbound: strict route and the network stack.

### Changed

- The separate Subscription and Add Link buttons are now one Add button. It
  accepts a subscription URL, share links, a base64 subscription body, a
  wg-quick profile or a QR code, says what it detected while you type, and
  adds or fetches accordingly.
- sing-box owns the TUN interface, which is what makes application matching
  possible. tun2socks remains as a fallback.
- Your own rules now apply under every preset instead of only "Custom". They
  run after the LAN bypass and before the preset's country rules.
- `geosite:` and `geoip:` entries are no longer dropped from sing-box configs;
  they become rule-sets, which is what sing-box has wanted since 1.12.

The helper protocol is version 5, so **the helper has to be reinstalled** —
Settings → TUN Helper → Install. The app refuses to drive the 1.4.x helper
rather than starting a tunnel it knows is broken.

## [1.4.1] — 2026-09-14

### Fixed

- TUN mode failed to start with `utun123 did not come up`. The bundled
  tun2socks 2.7 parses POSIX-style flags, so the helper's `-device` was read as
  the shorthand `-d` with the value `evice`: tun2socks printed its usage and
  exited without ever creating the interface. The long flags now carry two
  dashes, and the argument list moved into `VeilHelperKit` with a test that
  pins the spelling — a flag this binary cannot parse is silent otherwise.
- The helper no longer waits out the full five seconds when tun2socks has
  already exited, and it reports the last line tun2socks logged instead of only
  saying the interface never appeared.

The helper protocol is version 4, so **the helper has to be reinstalled** —
Settings → TUN Helper → Install. The app refuses to talk to the 1.4.0 helper
rather than driving a tunnel it knows is broken.

## [1.4.0] — 2026-09-14

Phase 0 of `docs/PLAN.md`: the security work that had to land before anything
else was worth shipping. **Everyone upgrading from 1.3.x has to reinstall the
TUN helper once** — Settings → TUN Helper → Install. The old install put a
`NOPASSWD` rule in `/etc/sudoers.d`; the new installer removes it.

### Changed — the privileged helper

- TUN mode no longer runs root shell scripts. `install-helper.sh`, `tun-up.sh`,
  `tun-down.sh` and `tun-ping.sh` are gone, and so is the `NOPASSWD` sudoers
  rule they relied on. In their place is a launchd daemon (`Sources/VeilHelper`)
  that speaks a typed XPC protocol: start and stop the tunnel, pin server
  addresses, add and remove probe routes. No argument names a binary, a path or
  a command, and every address and port is validated again on the root side.
- Tunnel state moved out of `/tmp/xrayclient-*`, where any process could read it
  or pre-create it, into a root-owned `0600` file. The daemon replays that file
  on startup, so a crash can no longer leave the machine without a default
  route.
- The daemon accepts connections only from the app binary pinned at install
  time, and refuses every client when the pinned requirement is missing. Veil
  is ad-hoc signed — there is no paid Apple membership behind it — so the pin is
  a `cdhash` and the helper has to be reinstalled after the app is updated.

### Changed — secrets

- Subscription URLs (whose path is the access token) and device identifiers now
  live in the Keychain. `store.json` keeps only a marker, and is written `0600`
  inside a `0700` directory. If the Keychain is unavailable the URL stays in the
  file rather than being lost.
- The subscription fetch no longer logs the URL, the HWID or the token.
- Settings gained an **Export diagnostics** button that redacts credentials
  before it copies, so a report can be pasted into an issue unread.

### Changed — device identifier

- The HWID was the machine's `IOPlatformUUID`: stable across reinstalls and
  identical for every provider. New installs now mint a random identifier, one
  per subscription, rotatable from Settings.
- Installs that already talked to a panel carry their current identifier
  forward. Rotating silently would look like a new device and could trip
  `x-hwid-max-devices-reached` — that is, disconnect someone mid-use.

### Changed — Remnawave

- The whole response-header contract is parsed instead of three headers:
  `x-hwid-active`, `x-hwid-not-supported`, `x-hwid-max-devices-reached`,
  `subscription-userinfo`, `profile-title`, `profile-update-interval`,
  `announce`, `support-url`, `profile-web-page-url` and
  `subscription-refill-date`.
- The HWID goes in `X-Hwid` and nowhere else. It used to travel in two query
  parameters, two headers and the User-Agent — the last of which showed it to
  every proxy on the path. The User-Agent is now overridable per subscription.
- The response body is classified — `XRAY_JSON`, `XRAY_BASE64`, `SINGBOX`,
  Mihomo YAML, plain share links — and kept verbatim instead of being flattened
  into a node list.

### Changed — supply chain

- `Scripts/cores.lock` pins each bundled core's version and SHA-256, and the
  fetch scripts abort on a mismatch: Xray-core 26.3.27, sing-box 1.14.0,
  tun2socks 2.7.0 (arm64).
- Geo databases are staged, checked for size and content, and swapped in as a
  pair, with the previous pair kept for rollback. Routing with one new and one
  old database is worse than not updating at all.

### Fixed

- A fresh install adopted the machine's `IOPlatformUUID` as its HWID, because
  the legacy-identifier reader on macOS always succeeds. It is now consulted
  only when an earlier install actually left a store behind.
- Installing the helper from Settings ran the admin prompt and an XPC round trip
  on the main thread and discarded the error, so a cancelled password prompt
  looked like a button that does nothing. Both run off the main thread now, the
  row shows progress, and failures are shown.

[1.9.0]: https://github.com/The-Veil-Foundation/veil-macos/releases/tag/v1.9.0
[1.4.1]: https://github.com/The-Veil-Foundation/veil-macos/releases/tag/v1.4.1
[1.4.0]: https://github.com/The-Veil-Foundation/veil-macos/releases/tag/v1.4.0
