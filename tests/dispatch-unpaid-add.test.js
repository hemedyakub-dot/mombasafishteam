// Browser test: Dispatch, Awaiting payment — add from the catalogue (no money fields), lines added after the order
// with Remove, and the switch for customers adding items on their tracking link. Database side: track_add_items_01.
// Usage: SUPABASE_BUNDLE=... PLAYWRIGHT=... node tests/dispatch-unpaid-add.test.js   (SHOT=/path.png for a picture)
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
  pg.on('dialog', (d) => { pg.__dialogs = (pg.__dialogs || []).concat(d.message()); d.accept(); });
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

  // ---- owner on Dispatch
  {
    const st = makeState(true);
    const { ctx, pg, calls, errors } = await open(browser, base, st, 'staff.html');
    await pg.click('.tab[data-f="unpaid"]');
    await pg.waitForSelector('.tai');
    const bar = await pg.locator('.tai').innerText();
    ok(/Customers can add items on their tracking link/.test(bar) && /59 items/.test(bar) && /3 min ago/.test(bar), 'Awaiting payment shows the switch with the catalogue copy', bar);
    ok(await pg.locator('.tai button.tai-sw[data-tai="off"]').count() === 1 && /ON/.test(await pg.locator('.tai-sw').innerText()), 'owner sees an ON switch');
    const c = card(pg, 'NRB-DEC 801');
    ok(await c.locator('.added-box.cust').count() === 1 && /customer added items/i.test(await c.locator('.ab-h').innerText()), 'unpaid card flags the customer\'s additions');
    const rows = await c.locator('.ab-row').allInnerTexts();
    ok(rows.length === 2 && /Red Snapper/.test(rows[0]) && /By the customer/.test(rows[0]) && /Octopus/.test(rows[1]) && /On Dispatch/.test(rows[1]), 'both added lines listed with who added them', rows);
    ok(await c.locator('[data-add="NRB-DEC 801"]').count() === 1 && /Add from the catalogue/i.test(await c.locator('[data-add]').innerText()), 'unpaid card has "Add from the catalogue"');
    if (process.env.SHOT) await c.screenshot({ path: process.env.SHOT });
    if (process.env.SHOTLIST) await pg.screenshot({ path: process.env.SHOTLIST, fullPage: true });

    // add from the catalogue: no money fields, new RPC, payment message with the new total
    await c.locator('[data-add="NRB-DEC 801"]').click();
    await pg.waitForSelector('#addSheet.on');
    ok((await pg.locator('#addTitle').innerText()) === 'Add an item · awaiting payment', 'sheet title says awaiting payment', await pg.locator('#addTitle').innerText());
    ok(!(await pg.locator('#addMoney').isVisible()) && await pg.locator('#addUnpaidNote').isVisible(), 'money fields hidden, unpaid note shown');
    await pg.waitForFunction(() => !document.querySelector('#addPick').disabled);
    await pg.selectOption('#addPick', 'Prawns Jumbo');
    ok((await pg.inputValue('#addQty')) === '2', 'prawns start at a 2 kg batch', await pg.inputValue('#addQty'));
    const sum = await pg.locator('#addSum').innerText();
    ok(/2,500/.test(sum) && /11,500/.test(sum) && !/owes/i.test(sum), 'summary shows items total now and after', sum);
    ok((await pg.locator('#addGo').textContent()) === 'Add item', 'button says Add item', await pg.locator('#addGo').textContent());
    await pg.click('#addGo');
    await pg.waitForSelector('#addDone:not([hidden])');
    const add = calls.find((x) => x.fn === 'mfm_unpaid_add_item');
    ok(add && add.body.p_order === 'NRB-DEC 801' && add.body.p_name === 'Prawns Jumbo' && add.body.p_unit === 'kg' && add.body.p_qty === 2 && add.body.p_unit_price === 4500 && !('p_paid_kes' in add.body),
      'adds with mfm_unpaid_add_item, no money', add && add.body);
    ok(!calls.some((x) => x.fn === 'mfm_add_order_item'), 'the paid-order add is not used');
    ok((await pg.locator('#addDoneTitle').innerText()) === 'Item added', 'done title says Item added');
    await pg.waitForFunction(() => /new total/.test(document.querySelector('#addTell').textContent));
    const tell = await pg.locator('#addTell').innerText(), href = await pg.locator('#addTell').getAttribute('href');
    const msg = decodeURIComponent(href.split('text=')[1] || '');
    ok(/Send the new total to Amina/i.test(tell) && href.startsWith('https://wa.me/254712345678?text='), 'WhatsApp button sends the new total to the customer', tell);
    ok(/Jumla ya kulipa: KES 11,500/.test(msg) && /4515459/.test(msg), 'payment message carries the new total', msg);
    ok(await pg.locator('#addUndo').isVisible(), 'Undo is offered');
    await pg.click('#addUndo');
    await pg.waitForFunction(() => !document.querySelector('#addSheet').classList.contains('on'));
    const und = calls.find((x) => x.fn === 'mfm_unpaid_remove_item');
    ok(und && und.body.p_item === 900, 'Undo takes the line off with mfm_unpaid_remove_item', und && und.body);
    ok(!calls.some((x) => x.fn === 'mfm_undo_item_add'), 'the paid-order undo is not used');

    // Remove on the card: asks first, then takes the line off
    await card(pg, 'NRB-DEC 801').locator('[data-unrm="12"]').click();
    await pg.waitForFunction(() => {   // wait for the reload to finish (Dispatch redraws once while loading)
      const c = [...document.querySelectorAll('.order')].find((x) => (x.querySelector('.ono') || {}).textContent.includes('NRB-DEC 801'));
      return c && !c.querySelector('[data-unrm="12"]') && c.querySelectorAll('.ab-row').length === 1;
    });
    const rm = calls.filter((x) => x.fn === 'mfm_unpaid_remove_item').pop();
    ok(rm.body.p_item === 12 && (pg.__dialogs || []).some((m) => /Remove this line from NRB-DEC 801/.test(m) && /Red Snapper/.test(m)), 'Remove asks first, then removes the customer\'s line', pg.__dialogs);
    const left = { cust: await card(pg, 'NRB-DEC 801').locator('.added-box.cust').count(), rows: await card(pg, 'NRB-DEC 801').locator('.ab-row').allInnerTexts(), boxes: await card(pg, 'NRB-DEC 801').locator('.added-box').count() };
    ok(left.cust === 0 && left.rows.length === 1 && /Octopus/.test(left.rows[0]), 'card updates: only the Dispatch addition is left', left);

    // the switch
    await pg.click('.tai-sw');
    await pg.waitForFunction(() => document.querySelector('.tai.off'));
    const sw = calls.find((x) => x.fn === 'mfm_set_track_add_items');
    ok(sw && sw.body.p_on === false && (pg.__dialogs || []).some((m) => /Turn off adding items/.test(m)), 'switching off asks first and saves', sw && sw.body);
    ok(/OFF/.test(await pg.locator('.tai-sw').innerText()), 'switch shows OFF');
    await pg.click('.tai-sw');
    await pg.waitForFunction(() => document.querySelector('.tai.on'));
    ok(calls.filter((x) => x.fn === 'mfm_set_track_add_items').pop().body.p_on === true, 'switching on again needs no question');

    // a paid order keeps the old way (money fields)
    await pg.click('.tab[data-f="todo"]');
    await card(pg, 'NRB-DEC 802').locator('[data-add="NRB-DEC 802"]').click().catch(() => {});
    const paidBtn = await card(pg, 'NRB-DEC 802').locator('[data-add]').count();
    if (paidBtn) {
      await pg.waitForSelector('#addSheet.on');
      ok((await pg.locator('#addTitle').innerText()) === 'Add fish to this order' && await pg.locator('#addMoney').isVisible() && !(await pg.locator('#addUnpaidNote').isVisible()), 'paid order: the usual add with money fields');
      await pg.click('#addBack');
    } else ok(false, 'paid order has its add button');
    ok(await card(pg, 'NRB-DEC 802').locator('.added-box').count() === 0, 'paid order has no added-lines box');
    ok(errors.length === 0, 'no page errors (owner)', errors);
    await ctx.close();
  }

  // ---- before the database change: no switch, no add button on unpaid cards, nothing breaks
  {
    const st = makeState(true); st.tai = null;
    const { ctx, pg, errors } = await open(browser, base, st, 'staff.html');
    await pg.click('.tab[data-f="unpaid"]');
    await pg.waitForSelector('.order');
    ok(await pg.locator('.tai').count() === 0 && await card(pg, 'NRB-DEC 801').locator('[data-add]').count() === 0, 'without the database change: no switch and no add button');
    ok(errors.length === 0, 'no page errors (before the database change)', errors);
    await ctx.close();
  }

  // ---- shop manager: sees the state, cannot switch
  {
    const st = makeState(false);
    const { ctx, pg, errors } = await open(browser, base, st, 'staff.html');
    await pg.click('.tab[data-f="unpaid"]');
    await pg.waitForSelector('.tai');
    ok(await pg.locator('.tai button').count() === 0 && /ON/.test(await pg.locator('.tai-st').innerText()), 'non-owner sees ON without a switch');
    ok(errors.length === 0, 'no page errors (staff)', errors);
    await ctx.close();
  }

  // ---- old orders page: no switch bar
  {
    const st = makeState(true);
    const { ctx, pg, errors } = await open(browser, base, st, 'old-orders.html');
    await pg.click('.tab[data-f="unpaid"]');
    await pg.waitForSelector('.order');
    ok(await pg.locator('.tai').count() === 1 && await pg.locator('.tai-sw').count() === 1, 'old orders page shows the customer switch too');
    ok(await card(pg, 'NRB-DEC 801').locator('[data-add="NRB-DEC 801"]').count() === 1, 'old orders page: add from the catalogue on an unpaid old order');
    ok(await card(pg, 'NRB-DEC 801').locator('.added-box').count() === 1, 'old orders page still lists added lines');
    ok(errors.length === 0, 'no page errors (old page)', errors);
    await ctx.close();
  }

  await browser.close(); server.close();
  console.log(`\n${n - failed}/${n} passed`);
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
