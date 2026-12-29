// Browser test: the tracking page (index.html) while an order awaits payment — total to pay, adding items from the
// mombasafish.com catalogue, removing the customer's own additions. Database side: migration track_add_items_01.
// Usage: PLAYWRIGHT=... node tests/track-add-items.test.js        (SHOT=/path.png saves a picture of the open catalogue)
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');
const ROOT = path.resolve(__dirname, '..');
let n = 0, failed = 0;
const ok = (c, name, extra) => { n++; if (c) console.log('ok ' + n + ' - ' + name); else { failed++; console.log('not ok ' + n + ' - ' + name + (extra !== undefined ? '   # got: ' + JSON.stringify(extra) : '')); } };

const CAT = [
  { name: 'Emperor Fish (Changu)', price: 700, unit: 'kg', cooler: false, weight: null, batch: null },
  { name: 'Sardines (Simusimu)', price: 600, unit: 'kg', cooler: false, weight: null, batch: null },
  { name: 'Prawns Jumbo', price: 4500, unit: 'kg', cooler: false, weight: null, batch: 2 },
  { name: 'Oysters (Chaza)', price: 40, unit: 'pc', cooler: false, weight: 0.06, batch: null },
  { name: 'The Pilau Box (3 kg everyday box)', price: 2200, unit: 'pc', cooler: false, weight: 3, batch: null },
  { name: 'EPS Foam Cooler (Max 10 kg)', price: 900, unit: 'pc', cooler: true, weight: null, batch: null },
  { name: 'Weird <b>name</b> & co', price: 100, unit: 'pc', cooler: false, weight: null, batch: null },
];

// one order on the server, changed by the add/remove calls like the database would
function makeState(kind) {
  const st = {
    kind, nextId: 500,
    items: [
      { id: 101, item_name: 'Sardines (Simusimu) — 1 kg — KES 600', qty: '1', state: 0, added_via: null },
      { id: 102, item_name: 'The Pilau Box (3 kg everyday box) — 1 pc — KES 2,200', qty: '1', state: 0, added_via: null },
      { id: 103, item_name: 'Red Snapper — 1 kg — KES 700', qty: '1', state: 0, added_via: 'customer' },
    ],
  };
  st.itemsKes = () => st.items.reduce((s, it) => s + Number(it.item_name.match(/KES ([0-9,]+)/)[1].replace(/,/g, '')), 0);
  st.bundle = () => {
    const paid = st.kind === 'paid';
    const shop = paid ? null : { open: st.kind !== 'off', why: st.kind === 'off' ? 'off' : null, items_kes: st.itemsKes(),
      delivery_kes: st.kind === 'nodelivery' ? null : 500, courier: st.kind === 'nodelivery' ? null : 'Bus parcel', discount_kes: st.kind === 'disc' ? 100 : null,
      total_kes: st.itemsKes() + (st.kind === 'nodelivery' ? 0 : 500) - (st.kind === 'disc' ? 100 : 0) };
    return { found: true, order: { order_number: 'TST-DEC 901', customer_name: 'Amina Test', contact: '07** *** 001', destination: 'Nairobi', items: 'text',
      stage: paid ? 1 : 1, awaiting_payment: !paid, date_ordered: '2026-12-29', placed_at: new Date().toISOString(), dispatched_at: null, confirmed_at: null,
      delivery_type: 'upcountry', rider_name: null, rider_phone: null, eta_note: null }, items: st.items, route: null, loyalty: null, refund: null, payment: null, shop };
  };
  return st;
}

async function open(browser, base, st, hash, opts) {
  const ctx = await browser.newContext({ viewport: { width: 400, height: 1100 }, isMobile: true, hasTouch: true });
  const calls = [];
  await ctx.route(/fonts\.(googleapis|gstatic)\.com/, (r) => r.abort());
  await ctx.route(/cdn\.shopify\.com/, (r) => r.abort());
  await ctx.route(/cloudflareinsights/, (r) => r.abort());
  const json = (r, body, status) => r.fulfill({ status: status || 200, contentType: 'application/json', headers: { 'access-control-allow-origin': '*' }, body: JSON.stringify(body) });
  await ctx.route('https://tcpqbrchpxpshmqprbkv.supabase.co/**', (r) => {
    const u = new URL(r.request().url());
    if (r.request().method() === 'OPTIONS') return r.fulfill({ status: 200, headers: { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' } });
    const fn = u.pathname.replace('/rest/v1/rpc/', ''), body = r.request().postDataJSON() || {};
    calls.push({ fn, body });
    if (fn === 'track_order_bundle') return json(r, st.bundle());
    if (fn === 'mfm_track_catalogue') return json(r, { found: true, open: true, why: null, max_kg: 50, max_pc: 100, lines_left: 14, items: CAT });
    if (fn === 'mfm_track_add_item') {
      if (opts && opts.addError) return json(r, { code: 'P0001', message: opts.addError }, 400);
      const c = CAT.find((x) => x.name === body.p_name), kes = Math.round(c.price * body.p_qty);
      const line = `${c.name} — ${body.p_qty} ${c.unit} — KES ${kes.toLocaleString('en-KE')}`;
      st.items.push({ id: st.nextId++, item_name: line, qty: String(body.p_qty), state: 0, added_via: 'customer' });
      return json(r, { ok: true, found: true, item_id: st.nextId - 1, line, line_kes: kes, items_total: st.itemsKes() });
    }
    if (fn === 'mfm_track_remove_item') {
      const i = st.items.findIndex((x) => x.id === body.p_item);
      const it = st.items.splice(i, 1)[0];
      return json(r, { ok: true, found: true, removed: it.item_name, items_total: st.itemsKes() });
    }
    return json(r, null);
  });
  const pg = await ctx.newPage();
  const errors = []; pg.on('pageerror', (e) => errors.push(String(e)));
  await pg.goto(base + '/?order=TST-DEC%20901&code=TESTCODE9' + (hash || ''));
  await pg.waitForSelector('#result.on', { timeout: 15000 });
  return { ctx, pg, calls, errors };
}

(async () => {
  const server = http.createServer((req, res) => {
    let f = path.join(ROOT, decodeURIComponent(req.url.split('?')[0]));
    if (f.endsWith('/')) f += 'index.html';
    if (!f.startsWith(ROOT) || !fs.existsSync(f)) { res.writeHead(404); return res.end(); }
    const type = f.endsWith('.html') ? 'text/html' : f.endsWith('.js') ? 'text/javascript' : f.endsWith('.webp') ? 'image/webp' : f.endsWith('.jpg') ? 'image/jpeg' : 'application/octet-stream';
    res.writeHead(200, { 'content-type': type }); res.end(fs.readFileSync(f));
  }).listen(0);
  const base = 'http://127.0.0.1:' + server.address().port;
  const browser = await chromium.launch({ executablePath: process.env.CHROME || '/usr/bin/google-chrome', args: ['--no-sandbox'] });

  // ---- 1. awaiting payment, delivery known
  {
    const st = makeState('open');
    const { ctx, pg, calls, errors } = await open(browser, base, st);
    const note = await pg.locator('.pay-note').innerText();
    ok(/Total to pay/i.test(note) && /4,000/.test(note.replace(/\u00a0/g, ' ')), 'pay note shows the total to pay (items 3,500 + delivery 500)', note);
    ok(/Bus parcel/.test(note) && /4515459/.test(note), 'pay note shows the courier and the till', note);
    ok(await pg.locator('#rShop:not(.hidden)').count() === 1, 'add-items box shows on an unpaid order');
    ok(await pg.locator('#rBasket .btag').count() === 1 && /you added/i.test(await pg.locator('#rBasket .btag').innerText()), 'the customer\'s earlier addition is marked');
    ok(await pg.locator('#rBasket [data-rm="103"]').count() === 1 && await pg.locator('#rBasket [data-rm]').count() === 1, 'only the customer\'s own addition has Remove');
    ok(await pg.locator('#shopPanel.hidden').count() === 1, 'catalogue starts closed');

    await pg.click('#shopOpen');
    await pg.waitForSelector('#shopList .ci');
    ok(calls.some((c) => c.fn === 'mfm_track_catalogue' && c.body.p_order === 'TST-DEC 901' && c.body.p_code === 'TESTCODE9'), 'catalogue asked with order number and code');
    const groups = await pg.locator('.shop-grp').allInnerTexts();
    ok(groups.length === 3 && /kg/i.test(groups[0]) && /Boxes/i.test(groups[1]) && /Cooler/i.test(groups[2]), 'catalogue grouped: by the kg, boxes and packs, coolers', groups);
    ok(await pg.locator('.ci-n', { hasText: 'Weird <b>name</b> & co' }).count() === 1 && await pg.locator('.ci-n b').count() === 0, 'item names are shown as text, not HTML');

    await pg.fill('#shopQ', 'prawn');
    ok(await pg.locator('#shopList .ci').count() === 1, 'search narrows the list', await pg.locator('#shopList .ci').count());
    await pg.click('[data-ci]');
    ok((await pg.locator('.ci-v').innerText()) === '2 kg', 'prawns start at one 2 kg batch', await pg.locator('.ci-v').innerText());
    await pg.click('[data-qd="1"]');
    ok((await pg.locator('.ci-v').innerText()) === '4 kg', '+ adds a whole batch', await pg.locator('.ci-v').innerText());
    await pg.click('[data-qd="-1"]'); await pg.click('[data-qd="-1"]');
    ok((await pg.locator('.ci-v').innerText()) === '2 kg', '− stops at one batch', await pg.locator('.ci-v').innerText());
    ok(/9,000/.test((await pg.locator('[data-cgo]').innerText()).replace(/\u00a0/g, ' ')), 'Add button shows the price of the chosen weight', await pg.locator('[data-cgo]').innerText());
    if (process.env.SHOT) await pg.screenshot({ path: process.env.SHOT, fullPage: true });

    await pg.click('[data-cgo]');
    await pg.waitForFunction(() => document.querySelectorAll('#rBasket .bitem').length === 4);
    const add = calls.find((c) => c.fn === 'mfm_track_add_item');
    ok(add && add.body.p_name === 'Prawns Jumbo' && add.body.p_qty === 2 && add.body.p_order === 'TST-DEC 901' && add.body.p_code === 'TESTCODE9', 'add sends the item name, weight, order and code (no price)', add && add.body);
    ok(add && !('p_price' in add.body) && !('p_unit_price' in add.body), 'the page never sends a price');
    ok(/Added: Prawns Jumbo — 2 kg — KES 9,000/.test(await pg.locator('#toast').innerText()), 'toast confirms the line', await pg.locator('#toast').innerText());
    ok(/13,000/.test((await pg.locator('.pay-note').innerText()).replace(/\u00a0/g, ' ')), 'total to pay updates to 13,000', await pg.locator('.pay-note').innerText());
    ok(await pg.locator('#rBasket [data-rm]').count() === 2, 'the new line can be removed too');
    ok(await pg.locator('#shopPanel:not(.hidden)').count() === 1, 'catalogue stays open after adding');
    ok(await pg.locator('#result.on').count() === 1, 'ticket stayed on screen during the refresh');

    // a pieces item: oysters step by 1
    await pg.fill('#shopQ', 'oyst');
    await pg.click('[data-ci]');
    ok((await pg.locator('.ci-v').innerText()) === '1 pc', 'pieces start at 1');
    await pg.click('[data-qd="1"]');
    ok((await pg.locator('.ci-v').innerText()) === '2 pcs', 'pieces go up by one');
    await pg.click('[data-cx]');
    ok(await pg.locator('.ci.open').count() === 0, 'Cancel closes the chooser');

    // remove: two taps
    await pg.click('#rBasket [data-rm="103"]');
    ok(/Tap again/.test(await pg.locator('#rBasket [data-rm="103"]').innerText()) && !calls.some((c) => c.fn === 'mfm_track_remove_item'), 'first tap only asks to confirm');
    await pg.click('#rBasket [data-rm="103"]');
    await pg.waitForFunction(() => document.querySelectorAll('#rBasket .bitem').length === 3);
    const rm = calls.find((c) => c.fn === 'mfm_track_remove_item');
    ok(rm && rm.body.p_item === 103 && rm.body.p_code === 'TESTCODE9', 'remove sends the line id with order and code', rm && rm.body);
    ok(/Removed: Red Snapper/.test(await pg.locator('#toast').innerText()), 'toast confirms the removal');
    ok(/12,300/.test((await pg.locator('.pay-note').innerText()).replace(/\u00a0/g, ' ')), 'total to pay goes down to 12,300', await pg.locator('.pay-note').innerText());
    ok(errors.length === 0, 'no page errors', errors);
    await ctx.close();
  }

  // ---- 2. the database refuses: the message is shown and nothing changes
  {
    const st = makeState('open');
    const { ctx, pg, errors } = await open(browser, base, st, '#add', { addError: 'This order is already paid, so it can no longer be changed here. Message us on WhatsApp 0113 286 336 to add more.' });
    await pg.waitForSelector('#shopList .ci');
    ok(await pg.locator('#shopPanel:not(.hidden)').count() === 1, '#add opens the catalogue straight away');
    await pg.click('[data-ci="1"]');
    await pg.click('[data-cgo]');
    await pg.waitForSelector('#toast.on.err');
    ok(/already paid/.test(await pg.locator('#toast').innerText()), 'refusal message shown', await pg.locator('#toast').innerText());
    ok(await pg.locator('#rBasket .bitem').count() === 3 && await pg.locator('.ci.open').count() === 1, 'nothing added, chooser stays open');
    ok(errors.length === 0, 'no page errors (refused add)', errors);
    await ctx.close();
  }

  // ---- 3. delivery not set yet: no "total to pay", delivery to be confirmed
  {
    const st = makeState('nodelivery');
    const { ctx, pg } = await open(browser, base, st);
    const note = (await pg.locator('.pay-note').innerText()).replace(/\u00a0/g, ' ');
    ok(!/Total to pay/i.test(note) && /to be confirmed/i.test(note) && /3,500/.test(note), 'without delivery: items total and "to be confirmed"', note);
    await ctx.close();
  }

  // ---- 4. switched off: totals shown, no add box
  {
    const st = makeState('off');
    const { ctx, pg } = await open(browser, base, st);
    ok(await pg.locator('#rShop.hidden').count() === 1 && await pg.locator('#rBasket [data-rm]').count() === 0, 'switched off: no add box and no Remove');
    ok(/Total to pay/.test(await pg.locator('.pay-note').innerText()), 'switched off: total to pay still shown');
    await ctx.close();
  }

  // ---- 5. paid order: nothing new
  {
    const st = makeState('paid');
    const { ctx, pg, errors } = await open(browser, base, st);
    ok(await pg.locator('#rShop.hidden').count() === 1 && await pg.locator('.pay-note').count() === 0, 'paid order: no add box, no pay note');
    ok(await pg.locator('#rBasket .btag').count() === 1 && await pg.locator('#rBasket [data-rm]').count() === 0, 'paid order: addition still marked, no Remove');
    ok(errors.length === 0, 'no page errors (paid)', errors);
    await ctx.close();
  }

  // ---- 6. the Track button still works by hand (the click event is not taken as a quiet refresh)
  {
    const st = makeState('open');
    const { ctx, pg, calls } = await open(browser, base, st);
    const before = calls.filter((c) => c.fn === 'track_order_bundle').length;
    await pg.click('#go');
    await pg.waitForFunction(() => document.querySelector('#go').textContent === 'Track order');
    await pg.waitForSelector('#result.on');
    ok(calls.filter((c) => c.fn === 'track_order_bundle').length === before + 1, 'Track button looks the order up again');
    await ctx.close();
  }

  await browser.close(); server.close();
  console.log(`\n${n - failed}/${n} passed`);
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
