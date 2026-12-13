/**
 * Veil Update Proxy & Anonymous Version Counter (Cloudflare Worker)
 *
 * Purpose:
 * 1. Cache the GitHub Releases API response for The-Veil-Foundation/veil-macos
 *    so users behind shared VPN exit IPs do not hit GitHub's 60 req/hr limit.
 * 2. Increment aggregate, non-identifying counters (day, app version, macOS
 *    major version, CPU architecture) in Cloudflare D1.
 *
 * Privacy guarantees:
 * - No IP addresses (CF-Connecting-IP, X-Forwarded-For, etc.) are read or stored.
 * - No cookies, HWIDs, device tokens, or per-user IDs are accepted or logged.
 * - Only the sanitized triplet (version, os_major, arch) parsed from the
 *   User-Agent header `Veil/<version> (macOS <major>; <arch>)` is counted.
 */

const UPSTREAM_URL =
  "https://api.github.com/repos/The-Veil-Foundation/veil-macos/releases/latest";
const CACHE_TTL_SECONDS = 300; // 5 minutes
const UA_PATTERN = /^Veil\/(\d+\.\d+\.\d+(?:-[A-Za-z0-9.]+)?)\s+\((macOS\s+\d+);\s+(arm64|x86_64)\)/;

/**
 * Extracts only the anonymous (version, os, arch) triplet from User-Agent.
 * Anything else is collapsed to "unknown" so arbitrary strings are never stored.
 */
function parseAnonymousClient(userAgent) {
  if (!userAgent) return { version: "unknown", os: "unknown", arch: "unknown" };
  const match = userAgent.match(UA_PATTERN);
  if (!match) return { version: "unknown", os: "unknown", arch: "unknown" };
  return { version: match[1], os: match[2], arch: match[3] };
}

async function recordAnonymousCheck(db, userAgent) {
  const { version, os, arch } = parseAnonymousClient(userAgent);
  const day = new Date().toISOString().slice(0, 10);
  await db
    .prepare(
      "INSERT INTO daily_checks (day, version, os, arch, checks) VALUES (?, ?, ?, ?, 1) ON CONFLICT(day, version, os, arch) DO UPDATE SET checks = checks + 1"
    )
    .bind(day, version, os, arch)
    .run();
}

async function fetchCachedLatest(ctx) {
  const cache = caches.default;
  const cacheKey = new Request(UPSTREAM_URL, { method: "GET" });

  const cached = await cache.match(cacheKey);
  if (cached) return cached;

  const upstream = await fetch(UPSTREAM_URL, {
    headers: {
      Accept: "application/vnd.github+json",
      "User-Agent": "veil-updates-worker/1.0 (+https://github.com/The-Veil-Foundation/veil-macos)",
    },
  });

  if (!upstream.ok) {
    return new Response(
      JSON.stringify({ error: `Upstream GitHub API answered ${upstream.status}` }),
      {
        status: 502,
        headers: { "Content-Type": "application/json; charset=utf-8" },
      }
    );
  }

  const body = await upstream.text();
  const response = new Response(body, {
    status: 200,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": `public, max-age=${CACHE_TTL_SECONDS}`,
    },
  });

  ctx.waitUntil(cache.put(cacheKey, response.clone()));
  return response;
}

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);

    if (url.pathname === "/health") {
      return new Response("ok\n", {
        status: 200,
        headers: { "Content-Type": "text/plain; charset=utf-8" },
      });
    }

    if (request.method !== "GET" || (url.pathname !== "/" && url.pathname !== "/latest")) {
      return new Response("Not Found\n", { status: 404 });
    }

    // Increment one anonymous, non-identifying daily counter (day, version, os, arch).
    if (env.DB) {
      ctx.waitUntil(recordAnonymousCheck(env.DB, request.headers.get("User-Agent")).catch(() => {}));
    }

    return fetchCachedLatest(ctx);
  },
};
