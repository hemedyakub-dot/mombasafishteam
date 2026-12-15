// Supabase Edge Function: whatsapp-alert. Sends a notification to staff phones when a WhatsApp chat needs them.
// The database calls it with a one-time job id; only a waiting job can be claimed, so a stranger calling it gets nothing.
// {"setup":true} makes the signing keys once and keeps them in Vault; later calls change nothing.
import webpush from "npm:web-push@3.6.7";

async function rpc(fn: string, body: unknown): Promise<any> {
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const r = await fetch(`${Deno.env.get("SUPABASE_URL")}/rest/v1/rpc/${fn}`, {
    method: "POST", signal: AbortSignal.timeout(10000), headers: { apikey: key, Authorization: `Bearer ${key}`, "Content-Type": "application/json" }, body: JSON.stringify(body),
  });
  if (!r.ok) throw new Error(`${fn} ${r.status}`);
  const t = await r.text(); return t ? JSON.parse(t) : null;
}
export async function send(job: string): Promise<void> {
  const c = await rpc("wa_push_claim", { p_job: job });
  if (!c?.keys) return;
  await Promise.all(c.devices.map(async (d: any) => {
    const host = new URL(d.endpoint).host;
    try {
      const q = webpush.generateRequestDetails(d, JSON.stringify(c.message), {
        vapidDetails: { subject: "https://mombasafish.com", ...c.keys }, TTL: 14400, urgency: "high", contentEncoding: "aes128gcm",
      });
      const r = await fetch(q.endpoint, { method: "POST", headers: q.headers as Record<string, string>, body: new Uint8Array(q.body as Uint8Array), redirect: "error", signal: AbortSignal.timeout(15000) });
      console.log(`whatsapp-alert ${host} ${r.status}`);
      if (r.status === 404 || r.status === 410) await rpc("wa_push_gone", { p_endpoint: d.endpoint });   // turned off on that phone
      else if (!r.ok) console.warn(`whatsapp-alert: ${(await r.text()).slice(0, 200)}`);
    } catch (e) { console.warn(`whatsapp-alert ${host}: ${(e as Error).message}`); }
  }));
}
Deno.serve(async (req: Request) => {
  if (req.method !== "POST") return new Response("POST only", { status: 405 });
  let b: any = {}; try { b = await req.json(); } catch { /* refused below */ }
  try {
    if (b?.setup === true) { await rpc("wa_push_keys_init", { p_keys: webpush.generateVAPIDKeys() }); return new Response("OK"); }
    if (!/^[0-9a-f]{8}-[0-9a-f-]{27}$/.test(String(b?.job ?? ""))) return new Response("Bad request", { status: 400 });
    await send(b.job); return new Response("OK");
  } catch (e) { console.error("whatsapp-alert:", (e as Error).message); return new Response("Failed", { status: 500 }); }
});
