/**
 * Veil Update Proxy & Anonymous Version Counter (Cloudflare Worker)
 *
 * Purpose:
 * 1. Cache GitHub Releases API responses for The-Veil-Foundation/veil-macos
 *    and The-Veil-Foundation/veil-android so users behind shared VPN exit IPs
 *    do not hit GitHub's 60 req/hr limit.
 * 2. Increment aggregate, non-identifying counters (day, app version, OS
 *    version, CPU architecture) in Cloudflare D1.
 *
 * Privacy guarantees:
 * - No IP addresses (CF-Connecting-IP, X-Forwarded-For, etc.) are read or stored.
 * - No cookies, HWIDs, device tokens, or per-user IDs are accepted or logged.
 * - Only the sanitized triplet (version, os, arch) parsed from the User-Agent
 *   header `Veil/<version> (macOS <major>|Android <sdk>; <arch>)` and optional
 *   period flags (`X-Veil-Ping: d,w,m`) are counted.
 */

const UPSTREAMS = {
  macos: {
    key: "latest",
    url: "https://api.github.com/repos/The-Veil-Foundation/veil-macos/releases/latest",
    source: "https://github.com/The-Veil-Foundation/veil-macos",
  },
  android: {
    key: "android-latest",
    url: "https://api.github.com/repos/The-Veil-Foundation/veil-android/releases/latest",
    source: "https://github.com/The-Veil-Foundation/veil-android",
  },
};
const CACHE_TTL_SECONDS = 300; // 5 minutes
const STALE_EDGE_TTL_SECONDS = 60; // 1 minute backoff on upstream error
const MAX_PUBLISH_BODY_BYTES = 512 * 1024;
const UA_PATTERN =
  /^Veil\/(\d+\.\d+\.\d+(?:-[A-Za-z0-9.]+)?)\s+\((macOS\s+\d+|Android\s+\d+);\s+(arm64|x86_64|arm64-v8a|armeabi-v7a|x86)\)/;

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

function parsePingFlags(headerValue, isKnownClient) {
  if (!isKnownClient || !headerValue || headerValue.length > 16) {
    return { dau: 0, wau: 0, mau: 0 };
  }
  const tokens = new Set(headerValue.split(",").map((part) => part.trim()));
  return {
    dau: tokens.has("d") ? 1 : 0,
    wau: tokens.has("w") ? 1 : 0,
    mau: tokens.has("m") ? 1 : 0,
  };
}

async function recordAnonymousCheck(db, userAgent, pingHeader) {
  const { version, os, arch } = parseAnonymousClient(userAgent);
  const { dau, wau, mau } = parsePingFlags(pingHeader, version !== "unknown");
  const day = new Date().toISOString().slice(0, 10);
  await db
    .prepare(
      "INSERT INTO daily_checks (day, version, os, arch, checks, dau, wau, mau) VALUES (?, ?, ?, ?, 1, ?, ?, ?) ON CONFLICT(day, version, os, arch) DO UPDATE SET checks = checks + 1, dau = dau + excluded.dau, wau = wau + excluded.wau, mau = mau + excluded.mau"
    )
    .bind(day, version, os, arch, dau, wau, mau)
    .run();
}

async function verifyBearerToken(provided, expected) {
  const encoder = new TextEncoder();
  const [providedHash, expectedHash] = await Promise.all([
    crypto.subtle.digest("SHA-256", encoder.encode(provided)),
    crypto.subtle.digest("SHA-256", encoder.encode(expected)),
  ]);
  return crypto.subtle.timingSafeEqual(providedHash, expectedHash);
}

function validateReleasePayload(body) {
  try {
    const parsed = JSON.parse(body);
    if (
      parsed &&
      typeof parsed.tag_name === "string" &&
      parsed.tag_name.length > 0 &&
      Array.isArray(parsed.assets)
    ) {
      return parsed;
    }
  } catch {
    // Fall through to null.
  }
  return null;
}

async function readCachedRelease(db, key) {
  try {
    const row = await db
      .prepare("SELECT payload, etag, updated_at FROM release_cache WHERE key = ?")
      .bind(key)
      .first();
    if (!row || typeof row.payload !== "string") return null;
    return {
      payload: row.payload,
      etag: typeof row.etag === "string" ? row.etag : null,
      updatedAt: Number(row.updated_at) || 0,
    };
  } catch {
    return null;
  }
}

async function writeCachedRelease(db, key, payload, etag, updatedAt) {
  await db
    .prepare(
      "INSERT INTO release_cache (key, payload, etag, updated_at) VALUES (?, ?, ?, ?) ON CONFLICT(key) DO UPDATE SET payload = excluded.payload, etag = excluded.etag, updated_at = excluded.updated_at"
    )
    .bind(key, payload, etag, updatedAt)
    .run();
}

async function touchCachedRelease(db, key, updatedAt) {
  await db
    .prepare("UPDATE release_cache SET updated_at = ? WHERE key = ?")
    .bind(updatedAt, key)
    .run();
}

function jsonReleaseResponse(body, maxAgeSeconds, cacheState) {
  return new Response(body, {
    status: 200,
    headers: {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": `public, max-age=${maxAgeSeconds}`,
      "X-Cache": cacheState,
    },
  });
}

async function fetchCachedLatest(env, ctx, target) {
  const cache = caches.default;
  const cacheKey = new Request(target.url, { method: "GET" });

  const cached = await cache.match(cacheKey);
  if (cached) return cached;

  const now = Math.floor(Date.now() / 1000);
  const stored = env.DB ? await readCachedRelease(env.DB, target.key) : null;

  if (stored && now - stored.updatedAt < CACHE_TTL_SECONDS) {
    const response = jsonReleaseResponse(stored.payload, CACHE_TTL_SECONDS, "D1-FRESH");
    ctx.waitUntil(cache.put(cacheKey, response.clone()));
    return response;
  }

  const headers = {
    Accept: "application/vnd.github+json",
    "User-Agent": `veil-updates-worker/1.0 (+${target.source})`,
  };
  if (env.GITHUB_TOKEN) {
    headers.Authorization = `Bearer ${env.GITHUB_TOKEN}`;
  }
  if (stored?.etag) {
    headers["If-None-Match"] = stored.etag;
  }

  let upstream = null;
  try {
    upstream = await fetch(target.url, { headers });
  } catch {
    upstream = null;
  }

  if (upstream && upstream.status === 304 && stored) {
    if (env.DB) {
      ctx.waitUntil(touchCachedRelease(env.DB, target.key, now).catch(() => {}));
    }
    const response = jsonReleaseResponse(stored.payload, CACHE_TTL_SECONDS, "REVALIDATED");
    ctx.waitUntil(cache.put(cacheKey, response.clone()));
    return response;
  }

  if (upstream && upstream.ok) {
    const body = await upstream.text();
    if (validateReleasePayload(body)) {
      const etag = upstream.headers.get("ETag");
      if (env.DB) {
        ctx.waitUntil(writeCachedRelease(env.DB, target.key, body, etag, now).catch(() => {}));
      }
      const response = jsonReleaseResponse(body, CACHE_TTL_SECONDS, "UPSTREAM");
      ctx.waitUntil(cache.put(cacheKey, response.clone()));
      return response;
    }
  }

  if (stored) {
    const response = jsonReleaseResponse(stored.payload, STALE_EDGE_TTL_SECONDS, "STALE");
    ctx.waitUntil(cache.put(cacheKey, response.clone()));
    return response;
  }

  const statusText = upstream ? `${upstream.status}` : "unreachable";
  return new Response(
    JSON.stringify({ error: `Upstream GitHub API answered ${statusText}` }),
    {
      status: 502,
      headers: { "Content-Type": "application/json; charset=utf-8" },
    }
  );
}

async function handlePublish(request, env, target = UPSTREAMS.macos) {
  if (!env.PUBLISH_SECRET || !env.DB) {
    return Response.json({ error: "Publish endpoint not configured" }, { status: 503 });
  }

  const auth = request.headers.get("Authorization") || "";
  if (!auth.startsWith("Bearer ")) {
    return Response.json({ error: "Unauthorized" }, { status: 401 });
  }
  const token = auth.slice("Bearer ".length);
  const valid = await verifyBearerToken(token, env.PUBLISH_SECRET);
  if (!valid) {
    return Response.json({ error: "Unauthorized" }, { status: 401 });
  }

  const contentLength = Number(request.headers.get("Content-Length") || 0);
  if (contentLength > MAX_PUBLISH_BODY_BYTES) {
    return Response.json({ error: "Payload too large" }, { status: 413 });
  }

  const body = await request.text();
  if (body.length > MAX_PUBLISH_BODY_BYTES) {
    return Response.json({ error: "Payload too large" }, { status: 413 });
  }

  const parsed = validateReleasePayload(body);
  if (!parsed) {
    return Response.json({ error: "Invalid release payload" }, { status: 400 });
  }

  const now = Math.floor(Date.now() / 1000);
  const etag = request.headers.get("X-Release-ETag") || null;
  await writeCachedRelease(env.DB, target.key, body, etag, now);
  await caches.default.delete(new Request(target.url, { method: "GET" }));

  return Response.json({
    ok: true,
    tag_name: parsed.tag_name,
    assets: parsed.assets.length,
  });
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

    if (request.method === "POST" && url.pathname === "/publish") {
      return handlePublish(request, env, UPSTREAMS.macos);
    }

    if (request.method !== "GET") {
      return new Response("Not Found\n", { status: 404 });
    }

    let target = null;
    if (url.pathname === "/" || url.pathname === "/latest") {
      target = UPSTREAMS.macos;
    } else if (url.pathname === "/android" || url.pathname === "/android/latest") {
      target = UPSTREAMS.android;
    }

    if (!target) {
      return new Response("Not Found\n", { status: 404 });
    }

    // Increment one anonymous, non-identifying daily counter (day, version, os, arch).
    if (env.DB) {
      ctx.waitUntil(
        recordAnonymousCheck(
          env.DB,
          request.headers.get("User-Agent"),
          request.headers.get("X-Veil-Ping")
        ).catch(() => {})
      );
    }

    return fetchCachedLatest(env, ctx, target);
  },
};
