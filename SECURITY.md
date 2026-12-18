# Security Policy

Veil is a macOS VPN client. It runs a privileged launchd helper for TUN mode
and launches the bundled Veil Core executable.

## Supported versions

Only the latest published release gets security fixes; there are no
long-term-support branches.

| Version | Supported |
| ------- | --------- |
| 1.19.x (current release) | yes |
| older releases | no — update first |

## Reporting a vulnerability

Use GitHub's private vulnerability reporting, which opens a draft advisory
only the maintainers can see:

<https://github.com/The-Veil-Foundation/veil-macos/security/advisories/new>

Please do not open a public issue for a security problem, and do not include
real subscription URLs, tokens, HWIDs or server addresses — the path of a
subscription URL *is* the access token. Replace them with placeholders.

What helps:

- the Veil version (Settings → About) and the macOS version;
- whether the connection used System Proxy or TUN mode;
- the steps that reproduce the problem and what you expected instead;
- matching log lines from Console, filtered by `dev.local.veil` or
  `dev.local.veil.helper`, with any address or token removed.

We aim to acknowledge a report within seven days and to agree on a disclosure
timeline with you. This is a volunteer project: there is no bug bounty and no
guaranteed fix date.

## Scope

In scope: the app, its privileged helper and installer, the local control and
MCP socket, the update flow, and the bundled core as shipped.

Out of scope: vulnerabilities in the upstream projects themselves — report
those to the relevant upstream maintainers — and anything that already requires
the user's account, their admin password, or root.

## What Veil already does

- No third-party Swift dependencies.
- The default build checks out an exact Veil Core commit and uses Cargo with
  `--locked`. Explicit release downloads are checked against the release SHA-256 manifest.
- A downloaded update is checked against the SHA-256 GitHub publishes for the
  release asset before it is unpacked. This does not replace signing, which
  needs a paid Apple Developer membership the project does not have.
- The local control API is a `0600` Unix socket that accepts same-uid peers
  only. MCP mode uses no TCP port and no token.
- The helper validates every configuration it runs: a size cap, an allowlist
  of sections, no filesystem paths, and loopback-only controllers.
- Update checks query `https://veil-updates.faustyu.xyz/latest` (open-source
  Cloudflare Worker in `worker/`, with automatic fallback to the GitHub
  Releases API) using only `User-Agent: Veil/<version> (macOS <major>; <arch>)`
  for aggregate daily version counts. No IP addresses, cookies, HWIDs or device
  identifiers are ever stored, and turning off automatic update checks stops
  these requests completely.
