# Veil Update Proxy Worker

Tiny Cloudflare Worker deployed at `https://veil-updates.faustyu.xyz` that:

1. Caches `https://api.github.com/repos/The-Veil-Foundation/veil-macos/releases/latest` at the edge for 5 minutes so users behind shared VPN exit IPs do not hit GitHub's anonymous rate limit (60 req/hr).
2. Increments an aggregate, non-identifying daily counter `(day, version, os, arch)` in Cloudflare D1 (`veil-updates-stats`).

## Privacy guarantees

- No IP addresses, cookies, HWIDs, or per-device identifiers are read or stored.
- Only `Veil/<version> (macOS <major>; <arch>)` from the `User-Agent` header is parsed; any other string is recorded as `unknown`.
- Turning off automatic update checks in Veil stops these requests completely.

## Database schema

```sql
CREATE TABLE IF NOT EXISTS daily_checks (
  day TEXT NOT NULL,
  version TEXT NOT NULL,
  os TEXT NOT NULL,
  arch TEXT NOT NULL,
  checks INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (day, version, os, arch)
);
```

## Example D1 SQL queries

Run in **Cloudflare Dashboard → Storage & Databases → D1 → veil-updates-stats → Console**:

**Daily update checks (approximate DAU) by version (last 30 days):**
```sql
SELECT day, version, SUM(checks) AS checks
FROM daily_checks
WHERE day >= date('now', '-30 days')
GROUP BY day, version
ORDER BY day DESC, checks DESC;
```

**Architecture & macOS version split (last 7 days):**
```sql
SELECT os, arch, SUM(checks) AS checks
FROM daily_checks
WHERE day >= date('now', '-7 days')
GROUP BY os, arch
ORDER BY checks DESC;
```
