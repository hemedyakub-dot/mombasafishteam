// Browser test: old orders are finished on old-orders.html (owner, unlocked), not handed to Dispatch.
// The database side (no Mombasa check for old orders) is migration old_orders_03_dispatch_without_mombasa_check.
// Usage: SUPABASE_BUNDLE=... PLAYWRIGHT=... node tests/old-orders-finish.test.js
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');
const ROOT = path.resolve(__dirname, '..');
let n = 0, failed = 0;
const ok = (c, name, extra) => { n++; if (c) console.log('ok ' + n + ' - ' + name); else { failed++; console.log('not ok ' + n + ' - ' + name + (extra !== undefined ? '   # got: ' + JSON.stringify(extra) : '')); } };
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const JWT = b64({ alg: 'HS256', typ: 'JWT' }) + '.' + b64({ sub: 'u1', aal: 'aal2', exp: Math.floor(Date.now() / 1000) + 3600, role: 'authenticated', session_id: 's1' }) + '.sig';
const O = (no, stage, status, items) => ({ order_number: no, tracking_code: 'T' + no.slice(-3), customer_name: 'TEST ' + no, contact: '0700000001', county: 'Nairobi', destination: 'Nairobi', items, stage, status,
  payment_status: status === 'Pending Payment' ? 'pending' : 'paid', created_at: '2026-12-15T05:00:00Z', stage_changed_at: null, dispatched_at: null, delivery_type: 'upcountry', rider_name: null, rider_phone: null, eta_note: null });
const ORDERS = [
  O('NRB-DEC 801', 1, 'Prepaid', 'Sardines (Simusimu) — 2 kg — KES 1,200; Octopus (Pweza) — 1 kg — KES 1,200 | Items total: KES 2,400'),
  O('NRB-DEC 802', 2, 'Packed', 'Tuna Steak — 1 kg — KES 1,000 | Items total: KES 1,000'),
];
const ITEMS = [
  { id: 11, order_number: 'NRB-DEC 801', item_name: 'Sardines (Simusimu) — 2 kg — KES 1,200', qty: '2', state: 0, sort_order: 0, added_at: null },
  { id: 12, order_number: 'NRB-DEC 801', item_name: 'Octopus (Pweza) — 1 kg — KES 1,200', qty: '1', state: 1, sort_order: 1, added_at: null },
  { id: 21, order_number: 'NRB-DEC 802', item_name: 'Tuna Steak — 1 kg — KES 1,000', qty: '1', state: 2, sort_order: 0, added_at: null },
];

async function open(browser, base, page, old) {
  const ctx = await browser.newContext({ viewport: { width: 400, height: 1200 }, isMobile: true, hasTouch: true });
  const calls = [];
  await ctx.route('https://esm.sh/**', (r) => r.fulfill({ status: 200, contentType: 'text/javascript', body: fs.readFileSync(process.env.SUPABASE_BUNDLE) }));
  await ctx.route('https://cdnjs.cloudflare.com/**', (r) => r.fulfill({ status: 200, contentType: 'text/javascript', body: '' }));
  await ctx.route(/fonts\.(googleapis|gstatic)\.com/, (r) => r.abort());
  const json = (r, body) => r.fulfill({ status: 200, contentType: 'application/json', headers: { 'access-control-allow-origin': '*' }, body: JSON.stringify(body) });
  await ctx.route('https://tcpqbrchpxpshmqprbkv.supabase.co/**', (r) => {
    const u = new URL(r.request().url()), h = r.request().headers();
    if (r.request().method() === 'OPTIONS') return r.fulfill({ status: 200, headers: { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' } });
    if (u.pathname.startsWith('/rest/v1/rpc/')) calls.push({ fn: u.pathname.slice(13), body: r.request().postDataJSON() });
    if (u.pathname === '/auth/v1/token') return json(r, { access_token: JWT, token_type: 'bearer', expires_in: 3600, expires_at: Math.floor(Date.now() / 1000) + 3600, refresh_token: 'r', user: { id: 'u1', email: 'owner@test.invalid', aud: 'authenticated', factors: [] } });
    if (u.pathname === '/auth/v1/user') return json(r, { id: 'u1', email: 'owner@test.invalid', aud: 'authenticated', factors: [] });
    if (u.pathname === '/rest/v1/rpc/mfm_staff_code_ok') return json(r, true);
    if (u.pathname === '/rest/v1/rpc/mfm_old_lock_status') return json(r, { set: true, unlocked: true });
    if (u.pathname === '/rest/v1/rpc/mfm_cp_board') return json(r, { retail: [], wholesale: [], enforced: true });
    if (u.pathname === '/rest/v1/mfm_staff') return json(r, (h.accept || '').includes('object') ? { full_name: 'Hemed', role: 'owner' } : [{ full_name: 'Hemed', role: 'owner' }]);
    if (u.pathname === '/rest/v1/mfm_orders') return json(r, ORDERS);
    if (u.pathname === '/rest/v1/mfm_old_orders') return json(r, old ? ORDERS.map((o) => ({ order_number: o.order_number })) : []);
    if (u.pathname === '/rest/v1/mfm_order_items') return json(r, JSON.parse(JSON.stringify(ITEMS)));
    return json(r, u.pathname.startsWith('/rest/v1/rpc/') ? null : []);
  });
  const pg = await ctx.newPage();
  const errors = []; pg.on('pageerror', (e) => errors.push(String(e)));
  await pg.goto(base + '/' + page);
  await pg.fill('#em', 'owner@test.invalid'); await pg.fill('#pw', 'x'); await pg.click('#in');
  await pg.waitForSelector('#appView:not(.hidden)', { timeout: 15000 });
  await pg.waitForSelector('.order', { timeout: 15000 });
  return { ctx, pg, calls, errors };
}
const card = (pg, no) => pg.locator('.order', { has: pg.locator('.ono', { hasText: no }) });

(async () => {
  const server = http.createServer((req, res) => {
    const f = path.join(ROOT, decodeURIComponent(req.url.split('?')[0]));
    if (!f.startsWith(ROOT) || !fs.existsSync(f)) { res.writeHead(404); return res.end(); }
    res.writeHead(200, { 'content-type': f.endsWith('.html') ? 'text/html' : 'text/javascript' }); res.end(fs.readFileSync(f));
  }).listen(0);
  const base = 'http://127.0.0.1:' + server.address().port;
  const browser = await chromium.launch({ executablePath: process.env.CHROME || '/usr/bin/google-chrome', args: ['--no-sandbox'] });

  /* old-orders.html: the owner finishes old orders there */
  {
    const { ctx, pg, calls, errors } = await open(browser, base, 'old-orders.html', true);
    ok(await pg.isVisible('.old-hint') && /Finish old orders here/.test(await pg.textContent('.old-hint')), 'O1 the page says old orders are finished here, without a Mombasa check');
    ok(!(await pg.isVisible('.tab[data-f="mombasa"]')), 'O2 no Mombasa check tab on the old orders page');
    const c1 = card(pg, 'NRB-DEC 801'), c2 = card(pg, 'NRB-DEC 802');
    ok(await c1.locator('[data-packall]').isVisible() && (await c1.locator('.act.locked').count()) === 0, 'O3 a confirmed order offers "Mark all items packed" instead of a lock');
    ok((await pg.locator('[data-cpa], [data-cpo]').count()) === 0 && !/From Shimoni/i.test(await c2.innerText()), 'O4 no Mombasa arrival / check-out buttons or "From Shimoni" line');
    ok(await c2.locator('[data-d="NRB-DEC 802"]').isEnabled() && !/check out at Mombasa first/i.test(await c2.innerText()), 'O5 a packed old order can be dispatched straight away');

    await c1.locator('[data-packall]').click();
    await pg.waitForFunction(() => /are marked packed/.test(document.getElementById('msg').textContent), null, { timeout: 5000 }).catch(() => {});
    const packed = calls.filter((x) => x.fn === 'set_item_state').map((x) => x.body);
    ok(packed.length === 2 && packed.every((b) => b.p_state === 2) && packed.map((b) => b.p_item).sort().join() === '11,12', 'O6 Mark all items packed saves each unpacked item as packed', packed);
    ok(await c1.locator('[data-s="2"]').isVisible() && await c1.locator('[data-d="NRB-DEC 801"]').isEnabled(), 'O7 then Mark packed and Dispatch are both ready');

    const back = c2.locator('[data-back]');
    ok(await back.isVisible() && /Hand over to Dispatch instead/.test(await back.textContent()) && (await back.getAttribute('class')).includes('link'), 'O8 handing back to Dispatch is a small link now');
    let asked = '';
    pg.once('dialog', (d) => { asked = d.message(); d.dismiss(); });
    await back.click(); await pg.waitForTimeout(300);
    ok(/Mohammed will see it there/.test(asked) && !calls.some((x) => x.fn === 'mfm_old_order_return'), 'O9 it warns first, and Cancel keeps the order here', asked);
    pg.once('dialog', (d) => d.accept());
    await back.click(); await pg.waitForTimeout(500);
    ok(calls.some((x) => x.fn === 'mfm_old_order_return' && x.body.p_order === 'NRB-DEC 802'), 'O10 OK moves it, as before');
    ok(errors.length === 0, 'O11 no script errors on old-orders.html', errors);
    if (process.env.SHOT) await pg.screenshot({ path: process.env.SHOT, fullPage: true });
    await ctx.close();
  }

  /* staff.html: new orders keep the Mombasa check */
  {
    const { ctx, pg, errors } = await open(browser, base, 'staff.html', false);
    const c1 = card(pg, 'NRB-DEC 801'), c2 = card(pg, 'NRB-DEC 802');
    ok(await pg.isVisible('.tab[data-f="mombasa"]') && !(await pg.isVisible('.old-hint')), 'D1 Dispatch keeps its Mombasa check tab and has no old-orders note');
    ok(/check out at Mombasa first/i.test(await c2.innerText()) && (await c2.locator('[data-cpa]').count()) === 1 && (await c2.locator('[data-d]').count()) === 0, 'D2 a packed new order still waits for the Mombasa check-out');
    ok((await c1.locator('[data-packall]').count()) === 0 && (await c1.locator('.act.locked').count()) >= 1, 'D3 no "Mark all items packed" on Dispatch: staff pack fish by fish');
    ok((await pg.locator('[data-back]').count()) === 0, 'D4 no hand-over link on Dispatch');
    ok(errors.length === 0, 'D5 no script errors on staff.html', errors);
    await ctx.close();
  }
  await browser.close(); server.close();
  console.log(`\n${n - failed}/${n} passed`);
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
