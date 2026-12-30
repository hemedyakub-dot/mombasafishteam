// Browser test: Dispatch, fish for an order taken from Shimoni or shop stock. Database side: orders_take_fish_from_shimoni.
// Usage: SUPABASE_BUNDLE=... PLAYWRIGHT=... node tests/dispatch-order-stock.test.js   (SHOT=/path.png for a picture)
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');
const ROOT = path.resolve(__dirname, '..');
let n = 0, failed = 0;
const ok = (c, name, extra) => { n++; if (c) console.log('ok ' + n + ' - ' + name); else { failed++; console.log('not ok ' + n + ' - ' + name + (extra !== undefined ? '   # got: ' + JSON.stringify(extra) : '')); } };
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const JWT = b64({ alg: 'HS256', typ: 'JWT' }) + '.' + b64({ sub: 'u1', aal: 'aal2', exp: Math.floor(Date.now() / 1000) + 3600, role: 'authenticated', session_id: 's1' }) + '.sig';
const CATALOGUE_HTML = `<!DOCTYPE html><html><body>
<div class="card" data-name="Sardines (Simusimu)" data-price="600" data-unit="kg"></div>
<div class="card" data-name="Prawns Jumbo" data-price="4500" data-unit="kg" data-batch="2"></div>
<div class="card" data-name="EPS Foam Cooler (Max 10 kg)" data-price="900" data-unit="pc" data-box="10"></div>
</body></html>`;

function makeState(canSwitch) {
  const O = (no, status, items) => ({ order_number: no, tracking_code: 'TRK' + no.slice(-3), customer_name: 'Amina Test', contact: '0712345678', county: 'Nairobi', destination: 'Nairobi', items,
    stage: 1, status, payment_status: status === 'Pending Payment' ? 'pending' : 'paid', created_at: '2026-12-29T12:00:00Z', stage_changed_at: null, dispatched_at: null, delivery_type: 'upcountry', rider_name: null, rider_phone: null, eta_note: null });
  const st = {
    tai: { on: true, can_switch: canSwitch, catalogue_items: 59, catalogue_ok_at: new Date(Date.now() - 3 * 60000).toISOString(), catalogue_error: null },
    nextId: 900,
    orders: [
      O('NRB-DEC 801', 'Pending Payment', 'Sardines (Simusimu) — 1 kg — KES 600; Red Snapper — 1 kg — KES 700; Octopus (Pweza) — 1 kg — KES 1,200 | Items total: KES 2,500 | Placed on website'),
      O('NRB-DEC 802', 'Prepaid', 'Tuna Steak — 1 kg — KES 1,000 | Items total: KES 1,000'),
    ],
    items: [
      { id: 11, order_number: 'NRB-DEC 801', item_name: 'Sardines (Simusimu) — 1 kg — KES 600', qty: '1', state: 0, sort_order: 0, added_at: null, added_via: null },
      { id: 12, order_number: 'NRB-DEC 801', item_name: 'Red Snapper — 1 kg — KES 700', qty: '1', state: 0, sort_order: 1, added_at: '2026-12-29T15:20:00Z', added_via: 'customer' },
      { id: 13, order_number: 'NRB-DEC 801', item_name: 'Octopus (Pweza) — 1 kg — KES 1,200', qty: '1', state: 0, sort_order: 2, added_at: '2026-12-29T15:25:00Z', added_via: 'dispatch' },
      { id: 21, order_number: 'NRB-DEC 802', item_name: 'Tuna Steak — 1 kg — KES 1,000', qty: '1', state: 0, sort_order: 0, added_at: null, added_via: null },
    ],
  };
  return st;
}

async function open(browser, base, st, page) {
  const ctx = await browser.newContext({ viewport: { width: 420, height: 1400 }, isMobile: true, hasTouch: true });
  const calls = [];
  await ctx.route('https://esm.sh/**', (r) => r.fulfill({ status: 200, contentType: 'text/javascript', body: fs.readFileSync(process.env.SUPABASE_BUNDLE) }));
  await ctx.route('https://cdnjs.cloudflare.com/**', (r) => r.fulfill({ status: 200, contentType: 'text/javascript', body: '' }));
  await ctx.route(/fonts\.(googleapis|gstatic)\.com/, (r) => r.abort());
  await ctx.route('https://mombasafish.com/catalogue.html', (r) => r.fulfill({ status: 200, contentType: 'text/html', headers: { 'access-control-allow-origin': '*' }, body: CATALOGUE_HTML }));
  await ctx.route('https://wa.me/**', (r) => r.fulfill({ status: 200, contentType: 'text/html', body: '<p>wa</p>' }));
  const json = (r, body) => r.fulfill({ status: 200, contentType: 'application/json', headers: { 'access-control-allow-origin': '*' }, body: JSON.stringify(body) });
  await ctx.route('https://tcpqbrchpxpshmqprbkv.supabase.co/**', (r) => {
    const u = new URL(r.request().url()), h = r.request().headers();
    if (r.request().method() === 'OPTIONS') return r.fulfill({ status: 200, headers: { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' } });
    const fn = u.pathname.startsWith('/rest/v1/rpc/') ? u.pathname.slice(13) : null, body = fn ? r.request().postDataJSON() || {} : null;
    if (fn) calls.push({ fn, body });
    if (u.pathname === '/auth/v1/token') return json(r, { access_token: JWT, token_type: 'bearer', expires_in: 3600, expires_at: Math.floor(Date.now() / 1000) + 3600, refresh_token: 'r', user: { id: 'u1', email: 'owner@test.invalid', aud: 'authenticated', factors: [] } });
    if (u.pathname === '/auth/v1/user') return json(r, { id: 'u1', email: 'owner@test.invalid', aud: 'authenticated', factors: [] });
    if (fn === 'mfm_staff_code_ok') return json(r, true);
    if (fn === 'mfm_old_lock_status') return json(r, { set: true, unlocked: true });
    if (fn === 'mfm_cp_board') return json(r, { retail: [], wholesale: [], enforced: true });
    if (fn === 'mfm_orders_taken') return json(r, st.taken || []);
    if (fn === 'mfm_order_stock') return json(r, { products: [{ id: 2, name: 'Tuna steak', unit: 'kg', shimoni: 8, shop: 3 }, { id: 4, name: 'Emperor', unit: 'kg', shimoni: 26.6, shop: 20 }, { id: 12, name: 'Octopus', unit: 'kg', shimoni: 1, shop: 19 }, { id: 29, name: 'Grouper', unit: 'kg', shimoni: 0, shop: 0 }],
      lines: [{ item: 21, text: 'Emperor Fish (Changu) — 1.5 kg — KES 1,050', pid: 4, qty: 1.5 }, { item: 22, text: 'Octopus (Pweza) — 1.5 kg — KES 1,800', pid: 12, qty: 1.5 }, { item: 23, text: 'Grouper Fish (Tewa) — 1.5 kg — KES 900', pid: 29, qty: 1.5 }, { item: 24, text: 'Oysters (Chaza) — 25 pc — KES 1,000', pid: null, qty: null }], taken: st.full || [] });
    if (fn === 'mfm_order_take') { st.full = body.p_lines.map((l, k) => ({ id: 50 + k, item: l.item, name: l.pid === 4 ? 'Emperor' : 'Octopus', qty: l.qty, unit: 'kg', pot: 'stock', place: l.from === 'shimoni' ? 'shimoni' : null, by: 'Hemed', kes: 743 })); st.taken = st.full.map((t) => Object.assign({ order: body.p_order }, t)); return json(r, {}); }
    if (fn === 'mfm_buy_void') { st.full = st.full.filter((t) => t.id !== body.p_id); st.taken = st.taken.filter((t) => t.id !== body.p_id); return json(r, {}); }
    if (fn === 'mfm_track_add_items_state') return json(r, st.tai);
    if (fn === 'mfm_set_track_add_items') { st.tai = Object.assign({}, st.tai, { on: body.p_on }); return json(r, st.tai); }
    if (fn === 'mfm_unpaid_add_item') {
      const kesv = Math.round(body.p_qty * body.p_unit_price), line = `${body.p_name} — ${body.p_qty} ${body.p_unit} — KES ${kesv.toLocaleString('en-KE')}`;
      const before = st.items.filter((i) => i.order_number === body.p_order).reduce((s, i) => s + Number(i.item_name.match(/KES ([0-9,]+)/)[1].replace(/,/g, '')), 0);
      st.items.push({ id: st.nextId++, order_number: body.p_order, item_name: line, qty: String(body.p_qty), state: 0, sort_order: 9, added_at: new Date().toISOString(), added_via: 'dispatch' });
      return json(r, { order: body.p_order, item_id: st.nextId - 1, line, line_kes: kesv, items_total_before: before, items_total: before + kesv });
    }
    if (fn === 'mfm_unpaid_remove_item') {
      const i = st.items.findIndex((x) => x.id === body.p_item), it = st.items.splice(i, 1)[0];
      return json(r, { order: it.order_number, removed: it.item_name, items_total: 1000 });
    }
    if (u.pathname === '/rest/v1/mfm_staff') return json(r, (h.accept || '').includes('object') ? { full_name: 'Hemed', role: 'owner' } : [{ full_name: 'Hemed', role: 'owner' }]);
    if (u.pathname === '/rest/v1/mfm_orders') return json(r, st.orders);
    if (u.pathname === '/rest/v1/mfm_old_orders') return json(r, page === 'old-orders.html' ? st.orders.map((o) => ({ order_number: o.order_number })) : []);
    if (u.pathname === '/rest/v1/mfm_order_items') return json(r, JSON.parse(JSON.stringify(st.items)));
    return json(r, fn ? null : []);
  });
  const pg = await ctx.newPage();
  const errors = []; pg.on('pageerror', (e) => errors.push(String(e)));
  pg.on('dialog', (d) => { pg.__dialogs = (pg.__dialogs || []).concat(d.message()); d.accept(d.type() === 'prompt' ? 'changed' : undefined); });
  await pg.goto(base + '/' + (page || 'staff.html'));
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

  {
    const { pg, calls, errors } = await open(browser, base, makeState(true), 'staff.html');
    const c = card(pg, 'NRB-DEC 802');
    ok(/Take fish from stock/i.test(await c.locator('[data-takefish]').innerText()), 'a paid order offers Take fish from stock');
    await c.locator('[data-takefish]').click(); await pg.waitForSelector('#fsSheet.on');
    const on = async (i) => (await pg.locator(`[data-fsl="${i}"] .seg3 .on`).allInnerTexts()).join();
    ok(/Shimoni/i.test(await on(0)) && /Shop/i.test(await on(1)) && /Neither/i.test(await on(2)), 'Shimoni first, shop when Shimoni is short, neither when there is none', [await on(0), await on(1), await on(2)]);
    ok(/Not enough in stock/.test(await pg.locator('[data-fsl="2"]').innerText()) && /record it on Buying/.test(await pg.locator('[data-fsl="3"]').innerText()), 'fish not in stock points to Buying');
    ok(/Take 2 items/i.test(await pg.textContent('#fsGo')), 'button counts the items', await pg.textContent('#fsGo'));
    await pg.click('[data-fsl="1"] [data-fsfrom="shimoni"]'); ok(/Only 1 kg there/.test(await pg.locator('[data-fsl="1"]').innerText()) && await pg.isDisabled('#fsGo'), 'more than Shimoni has is refused');
    await pg.fill('[data-fsq="1"]', '1'); ok(!(await pg.isDisabled('#fsGo')), 'fewer kilos can be written');
    if (process.env.SHOT) await pg.screenshot({ path: process.env.SHOT });
    await pg.click('#fsGo'); await pg.waitForFunction(() => !document.querySelector('#fsSheet').classList.contains('on')); await pg.waitForTimeout(300);
    const t = calls.find((x) => x.fn === 'mfm_order_take').body;
    ok(t.p_order === 'NRB-DEC 802' && JSON.stringify(t.p_lines) === '[{"item":21,"pid":4,"qty":1.5,"from":"shimoni"},{"item":22,"pid":12,"qty":1,"from":"shimoni"}]', 'saved', t);
    const txt = await card(pg, 'NRB-DEC 802').innerText(); ok(/Emperor 1.5 kg \(Shimoni\)/i.test(txt) && /Change fish taken/i.test(txt), 'the card shows what was taken', txt);
    await card(pg, 'NRB-DEC 802').locator('[data-takefish]').click(); await pg.waitForSelector('[data-fsrm="50"]'); ok(await pg.locator('[data-fsl]').count() === 2, 'taken lines are not offered again');
    await pg.click('[data-fsrm="50"]'); await pg.waitForFunction(() => document.querySelectorAll('[data-fsrm]').length === 1); ok(calls.some((x) => x.fn === 'mfm_buy_void' && x.body.p_id === 50), 'Put back');
    ok(errors.length === 0, 'no script errors', errors);
  }
  await browser.close(); server.close(); console.log((failed ? '# ' + failed + ' FAILED of ' : '# all ') + n + (failed ? '' : ' passed')); process.exit(failed ? 1 : 0);
})().catch((e) => { console.log('not ok - crashed: ' + e.message); process.exit(1); });
