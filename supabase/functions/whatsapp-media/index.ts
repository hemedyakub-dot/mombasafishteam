// Supabase Edge Function: whatsapp-media. Fetches one received photo, voice note, video or document from Meta for staff.
// The caller's own staff sign-in is checked by mfm_wa_media first. Nothing is stored or logged, and the
// WhatsApp token never leaves the server. Always sent as plain bytes; the page decides what it may show.
const MAX = 25 * 1024 * 1024;
const CORS = {
  "Access-Control-Allow-Origin": "https://mombasafishteam.netlify.app",
  "Access-Control-Allow-Headers": "content-type, authorization, apikey, x-client-info",
  "Access-Control-Allow-Methods": "POST, OPTIONS", "Vary": "Origin",
};
const fail = (error: string, status: number) => new Response(JSON.stringify({ error }), { status, headers: { ...CORS, "Content-Type": "application/json" } });
const GONE = "WhatsApp no longer has this file. Ask the customer to send it again.";

export async function handle(req: Request): Promise<Response> {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  if (req.method !== "POST") return fail("POST only", 405);
  const auth = req.headers.get("authorization") ?? "";
  if (!/^Bearer \S+/.test(auth)) return fail("Sign in first.", 401);
  let id = "";
  try { id = String((await req.json()).id ?? ""); } catch { /* refused below */ }
  if (!id || id.length > 300) return fail("Choose a file first.", 400);
  const base = Deno.env.get("SUPABASE_URL") ?? "", service = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const rpc = (fn: string, body: unknown, authorization: string, apikey: string) => fetch(`${base}/rest/v1/rpc/${fn}`, {
    method: "POST", signal: AbortSignal.timeout(8000), headers: { "Content-Type": "application/json", Authorization: authorization, apikey }, body: JSON.stringify(body),
  });
  try {
    const t = await rpc("mfm_wa_media", { p_id: id }, auth, Deno.env.get("SUPABASE_ANON_KEY") ?? "");
    const m = await t.json();
    if (!t.ok) return m?.code === "P0001" || m?.code === "42501" ? fail(String(m.message), t.status) : fail("Could not open this file. Try again.", 502);
    if (!/^\d+$/.test(m.media_id)) return fail(GONE, 404);
    const k = await rpc("mfm_wa_media_key", {}, `Bearer ${service}`, service);
    const token = k.ok ? await k.json() : null;
    if (!token) { console.error("whatsapp-media: no token", k.status); return fail("Could not open this file. Try again.", 502); }
    const headers = { Authorization: `Bearer ${token}` };
    const info = await fetch(`https://graph.facebook.com/${m.version}/${m.media_id}?phone_number_id=${m.number}`, { headers, signal: AbortSignal.timeout(10000) });
    const j = await info.json().catch(() => null);
    if (!info.ok || !j?.url) {
      console.warn("whatsapp-media: Meta", info.status, j?.error?.code ?? "");
      return info.status === 400 || info.status === 404 ? fail(GONE, 404) : fail("WhatsApp did not answer. Try again.", 502);
    }
    if (Number(j.file_size) > MAX) return fail("This file is too large to open here. Ask them to send it to 0787 668 888.", 413);
    const u = new URL(j.url);
    if (u.protocol !== "https:" || !/(^|\.)(fbsbx\.com|facebook\.com|fbcdn\.net|whatsapp\.net)$/.test(u.hostname)) { console.error("whatsapp-media: unexpected host"); return fail("Could not open this file.", 502); }
    const f = await fetch(u, { headers: { ...headers, "User-Agent": "MombasaFish-inbox" }, signal: AbortSignal.timeout(40000) });
    if (!f.ok || !f.body) { console.warn("whatsapp-media: download", f.status); return f.status === 404 ? fail(GONE, 404) : fail("WhatsApp did not answer. Try again.", 502); }
    return new Response(f.body, { headers: { ...CORS, "Content-Type": "application/octet-stream", "X-Content-Type-Options": "nosniff", "Cache-Control": "no-store" } });
  } catch (e) { console.warn("whatsapp-media:", (e as Error).name); return fail("Could not open this file. Try again.", 502); }
}
Deno.serve(handle);
