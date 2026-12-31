# Veil Update Proxy Worker

Tiny Cloudflare Worker deployed at `https://veil-updates.faustyu.xyz` that:

1. Caches `https://api.github.com/repos/The-Veil-Foundation/veil-macos/releases/latest` at `/` and `/latest`, and `https://api.github.com/repos/The-Veil-Foundation/veil-android/releases/latest` at `/android` and `/android/latest` at the edge for 5 minutes so users behind shared VPN exit IPs do not hit GitHub's anonymous rate limit (60 req/hr).
2. Increments an aggregate, non-identifying daily counter `(day, version, os, arch)` in Cloudflare D1 (`veil-updates-stats`).

## Privacy guarantees

- No IP addresses, cookies, HWIDs, or per-device identifiers are read or stored.
- Only `Veil/<version> (macOS <major>|Android <sdk>; <arch>)` from the `User-Agent` header and optional period flags (`X-Veil-Ping: d,w,m`, stating whether this is the first check for the current UTC day, ISO week, or month) are counted; any unrecognized User-Agent is recorded as `unknown`.
- Turning off automatic update checks in Veil stops these requests completely.

## Database schema

```sql
CREATE TABLE IF NOT EXISTS daily_checks (
  day TEXT NOT NULL,
  version TEXT NOT NULL,
  os TEXT NOT NULL,
  arch TEXT NOT NULL,
  checks INTEGER NOT NULL DEFAULT 0,
  dau INTEGER NOT NULL DEFAULT 0,
  wau INTEGER NOT NULL DEFAULT 0,
  mau INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (day, version, os, arch)
);

CREATE TABLE IF NOT EXISTS release_cache (
  key TEXT PRIMARY KEY,
  payload TEXT NOT NULL,
  etag TEXT,
  updated_at INTEGER NOT NULL
);
```

## Secrets

- `PUBLISH_SECRET` — bearer token for `POST /publish`, called by `.github/workflows/release.yml` (via the `UPDATE_PUBLISH_TOKEN` repo secret) right after both arm64 and Intel assets are uploaded so the D1 cache updates immediately even if Cloudflare's shared egress IP is rate-limited by GitHub.
- `GITHUB_TOKEN` (optional) — fine-grained read-only GitHub PAT (`5000 req/hr`) used when revalidating `releases/latest` with `If-None-Match`. Even without it, the Worker serves the D1 cached release on upstream `403`/`5xx` (stale-if-error).

## Example D1 SQL queries

Run in **Cloudflare Dashboard → Storage & Databases → D1 → veil-updates-stats → Console**:

**Daily unique installations (DAU) & total checks by version (last 30 days):**
```sql
SELECT day, version, SUM(dau) AS dau, SUM(checks) AS checks
FROM daily_checks
WHERE day >= date('now', '-30 days') AND version != 'unknown'
GROUP BY day, version
ORDER BY day DESC, dau DESC, checks DESC;
```

**Monthly active installations (MAU):**
```sql
SELECT substr(day, 1, 7) AS month, SUM(mau) AS mau, SUM(checks) AS checks
FROM daily_checks
WHERE version != 'unknown'
GROUP BY month
ORDER BY month DESC;
```

**Current ISO week active installations (WAU, Mon–Sun UTC):**
```sql
SELECT SUM(wau) AS wau, SUM(checks) AS checks
FROM daily_checks
WHERE day >= date('now', '-' || ((CAST(strftime('%w', 'now') AS INTEGER) + 6) % 7) || ' days')
  AND version != 'unknown';
```

**Architecture & macOS version split (last 7 days):**
```sql
SELECT os, arch, SUM(dau) AS dau, SUM(checks) AS checks
FROM daily_checks
WHERE day >= date('now', '-7 days') AND version != 'unknown'
GROUP BY os, arch
ORDER BY dau DESC, checks DESC;
```


## License

Copyright (C) 2026 The Veil Foundation.

This Cloudflare Worker is licensed under **GNU Affero General Public License v3.0 or later (`AGPL-3.0-or-later`)** — see [LICENSE](LICENSE).
