// resolve-map-link — expand a short Google Maps link (maps.app.goo.gl /
// goo.gl) server-side and extract exact latitude/longitude, so the ERP can
// store coords from a pasted link. No Google API key needed.
//
// Deploy (Supabase dashboard -> Edge Functions -> Deploy new function, name
// "resolve-map-link", paste this file; or CLI: supabase functions deploy
// resolve-map-link). Keep JWT verification ON or OFF both work: the frontend
// sends the publishable key; this function only follows Google Maps links.
//
// SSRF guard: only https Google Maps hosts are fetched, redirects are
// followed manually (max 5) and every hop must stay on an allowed host.
const ALLOWED_HOSTS = new Set([
  "maps.app.goo.gl",
  "goo.gl",
  "www.google.com",
  "google.com",
  "maps.google.com",
  "www.google.co.in",
  "google.co.in",
]);

const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...cors, "Content-Type": "application/json" },
  });
}

function allowedUrl(raw: string): URL | null {
  try {
    const u = new URL(raw);
    if (u.protocol !== "https:") return null;
    if (!ALLOWED_HOSTS.has(u.hostname.toLowerCase())) return null;
    // Full google.com links must be Maps links, not arbitrary Google pages.
    if (/google\./.test(u.hostname) && !u.pathname.startsWith("/maps")) return null;
    return u;
  } catch {
    return null;
  }
}

function parseCoords(s: string): { latitude: number; longitude: number } | null {
  let text = s;
  try { text = decodeURIComponent(s); } catch { /* keep raw */ }
  const num = "(-?\\d{1,3}(?:\\.\\d+)?)";
  const patterns: Array<[RegExp, boolean]> = [
    [new RegExp(`!3d${num}!4d${num}`), false],
    [new RegExp(`[?&](?:q|query|destination|ll|center)=${num}[,;~ ]+${num}`, "i"), false],
    [new RegExp(`[?&]mlat=${num}&mlon=${num}`, "i"), false],
    [new RegExp(`[?&]mlon=${num}&mlat=${num}`, "i"), true],
    [new RegExp(`@${num},\\s*${num}`), false],
  ];
  for (const [re, swapped] of patterns) {
    const m = text.match(re);
    if (!m) continue;
    const latitude = Number(swapped ? m[2] : m[1]);
    const longitude = Number(swapped ? m[1] : m[2]);
    if (
      Number.isFinite(latitude) && Number.isFinite(longitude) &&
      Math.abs(latitude) <= 90 && Math.abs(longitude) <= 180 &&
      !(latitude === 0 && longitude === 0)
    ) return { latitude, longitude };
  }
  return null;
}

function extractPlaceId(s: string): string | null {
  let text = s;
  try { text = decodeURIComponent(s); } catch { /* keep raw */ }
  const m = text.match(/[?&](?:query_place_id|place_id)=([^&#]+)/i) ||
    text.match(/!1s(ChI[^!]+)/);
  return m ? m[1] : null;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: cors });
  if (req.method !== "POST") return json({ error: "POST only" }, 405);

  let url = "";
  try {
    const body = await req.json();
    url = String(body?.url || "").trim();
  } catch {
    return json({ error: "JSON body {url} required" }, 400);
  }
  let current = allowedUrl(url);
  if (!current) return json({ error: "Only Google Maps links are allowed" }, 400);

  // Already a full link with coords: no fetch needed.
  const direct = parseCoords(current.toString());
  if (direct) {
    return json({ ...direct, resolved_url: current.toString(), google_place_id: extractPlaceId(current.toString()) });
  }

  for (let hop = 0; hop < 5; hop++) {
    let res: Response;
    try {
      res = await fetch(current.toString(), {
        method: "GET",
        redirect: "manual",
        headers: { "User-Agent": "AquanicERP/1.0 (+https://aquanic.space)" },
      });
    } catch {
      return json({ error: "Could not reach Google Maps link" }, 502);
    }
    const location = res.headers.get("location");
    // Drain/cancel body; we only need headers.
    try { await res.body?.cancel(); } catch { /* ignore */ }
    if (location) {
      const next = allowedUrl(new URL(location, current).toString());
      if (!next) return json({ error: "Redirect left Google Maps" }, 400);
      const coords = parseCoords(next.toString());
      if (coords) {
        return json({ ...coords, resolved_url: next.toString(), google_place_id: extractPlaceId(next.toString()) });
      }
      current = next;
      continue;
    }
    const coords = parseCoords(current.toString());
    if (coords) {
      return json({ ...coords, resolved_url: current.toString(), google_place_id: extractPlaceId(current.toString()) });
    }
    return json({ error: "No coordinates found in link", resolved_url: current.toString() }, 422);
  }
  return json({ error: "Too many redirects" }, 422);
});
