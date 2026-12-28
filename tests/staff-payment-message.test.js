// Browser test of the payment message sheet on Dispatch (staff.html), offline.
// Customers sometimes order with one number and use WhatsApp on another: the Awaiting payment card lets staff
// copy the message, copy the link, share it, or open WhatsApp to any number.
// Usage: SUPABASE_BUNDLE=... PLAYWRIGHT=... node tests/staff-payment-message.test.js
const path = require('path'), fs = require('fs'), http = require('http');
const { chromium } = require(process.env.PLAYWRIGHT || 'playwright');
const ROOT = path.resolve(__dirname, '..');
const PAGE = process.env.PAGE || 'staff.html';
let n = 0, failed = 0;
const ok = (c, name, extra) => { n++; if (c) console.log('ok ' + n + ' - ' + name); else { failed++; console.log('not ok ' + n + ' - ' + name + (extra !== undefined ? '   # got: ' + JSON.stringify(extra) : '')); } };
const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const JWT = b64({ alg: 'HS256', typ: 'JWT' }) + '.' + b64({ sub: 'u1', aal: 'aal1', amr: [{ method: 'password', timestamp: 1 }], exp: Math.floor(Date.now() / 1000) + 3600, role: 'authenticated' }) + '.sig';
const ORDERS = [
  { order_number: 'KWL-DEC 900', tracking_code: 'TESTCODE9', customer_name: 'TEST Zahra Mohamed', contact: '0700000001', county: 'Kwale', destination: 'Diani',
    items: 'Barracuda (Tengesi) — 1 kg — KES 700; Sardines (Simusimu) — 1 kg — KES 600 | Items total: KES 1,300 | Placed by TEST on Dispatch',
    stage: 1, status: 'Pending Payment', payment_status: 'pending', created_at: '2026-12-28T05:00:00Z', stage_changed_at: null, dispatched_at: null, delivery_type: 'upcountry', rider_name: null, rider_phone: null, eta_note: null },
  { order_number: 'NRB-DEC 901', tracking_code: 'TESTCODE8', customer_name: 'TEST Ali', contact: null, county: 'Nairobi', destination: 'Nairobi',
    items: 'Natural Honeycomb (Sega la Asali) — 1 kg — KES 2,200 | Items total: KES 2,200 | Placed by TEST on Dispatch',
    stage: 1, status: 'Pending Payment', payment_status: 'pending', created_at: '2026-12-28T06:00:00Z', stage_changed_at: null, dispatched_at: null, delivery_type: 'upcountry', rider_name: null, rider_phone: null, eta_note: null },
];
(async () => {
  const server = http.createServer((req, res) => {
    const f = path.join(ROOT, decodeURIComponent(req.url.split('?')[0]));
    if (!f.startsWith(ROOT) || !fs.existsSync(f)) { res.writeHead(404); return res.end(); }
    res.writeHead(200, { 'content-type': f.endsWith('.html') ? 'text/html' : 'text/javascript' }); res.end(fs.readFileSync(f));
  }).listen(0);
  const base = 'http://127.0.0.1:' + server.address().port;
  const browser = await chromium.launch({ executablePath: process.env.CHROME || '/usr/bin/google-chrome', args: ['--no-sandbox'] });
  const ctx = await browser.newContext({ viewport: { width: 400, height: 860 }, isMobile: true, hasTouch: true });
  await ctx.grantPermissions(['clipboard-read', 'clipboard-write'], { origin: base });
  await ctx.route('https://esm.sh/**', (r) => r.fulfill({ status: 200, contentType: 'text/javascript', body: fs.readFileSync(process.env.SUPABASE_BUNDLE) }));
  await ctx.route('https://cdnjs.cloudflare.com/**', (r) => r.fulfill({ status: 200, contentType: 'text/javascript', body: '/* not needed */' }));
  await ctx.route(/fonts\.(googleapis|gstatic)\.com/, (r) => r.abort());
  await ctx.route('https://wa.me/**', (r) => r.fulfill({ status: 200, contentType: 'text/html', body: '<p>WhatsApp</p>' }));
  const json = (r, body, status) => r.fulfill({ status: status || 200, contentType: 'application/json', headers: { 'access-control-allow-origin': '*' }, body: JSON.stringify(body) });
  await ctx.route('https://tcpqbrchpxpshmqprbkv.supabase.co/**', (r) => {
    const u = new URL(r.request().url()), h = r.request().headers();
    if (r.request().method() === 'OPTIONS') return r.fulfill({ status: 200, headers: { 'access-control-allow-origin': '*', 'access-control-allow-headers': '*', 'access-control-allow-methods': '*' } });
    if (u.pathname === '/auth/v1/token') return json(r, { access_token: JWT, token_type: 'bearer', expires_in: 3600, expires_at: Math.floor(Date.now() / 1000) + 3600, refresh_token: 'r', user: { id: 'u1', email: 'disp@test.invalid', aud: 'authenticated', factors: [] } });
    if (u.pathname === '/auth/v1/user') return json(r, { id: 'u1', email: 'disp@test.invalid', aud: 'authenticated', factors: [] });
    if (u.pathname === '/rest/v1/rpc/mfm_staff_code_ok') return json(r, true);
    if (u.pathname === '/rest/v1/rpc/mfm_old_unlocked') return json(r, true);
    if (u.pathname === '/rest/v1/mfm_staff') return json(r, (h.accept || '').includes('object') ? { full_name: 'TEST Dispatcher', role: 'dispatch' } : [{ full_name: 'TEST Dispatcher', role: 'dispatch' }]);
    if (u.pathname === '/rest/v1/mfm_orders') return json(r, ORDERS);
    if (u.pathname === '/rest/v1/mfm_order_delivery') return json(r, [{ order_number: 'KWL-DEC 900', courier: 'G4S', charge_kes: 1000, rate_id: null, recorded_by: 'TEST', recorded_at: '2026-12-28T05:00:00Z' }]);
    return json(r, []);
  });
  const pg = await ctx.newPage();
  const errors = []; pg.on('pageerror', (e) => errors.push(String(e))); pg.on('dialog', (d) => { errors.push('dialog ' + d.message()); d.dismiss(); });
  await pg.goto(base + '/' + PAGE);
  await pg.fill('#em', 'disp@test.invalid'); await pg.fill('#pw', 'x'); await pg.click('#in');
  await pg.waitForSelector('#appView:not(.hidden)', { timeout: 15000 });
  await pg.click('.tab[data-f="unpaid"]');
  await pg.waitForSelector('[data-paymsg="KWL-DEC 900"]', { timeout: 15000 });

  const card = pg.locator('.order', { has: pg.locator('[data-paymsg="KWL-DEC 900"]') });
  const sendHref = await card.locator('a.pay-notify').getAttribute('href');
  ok(/^https:\/\/wa\.me\/254700000001\?text=/.test(sendHref || ''), 'P1 the card still has "Send payment link" to the order phone', sendHref);
  ok(await card.locator('[data-paymsg]').isVisible() && /Copy message/.test(await card.locator('[data-paymsg]').textContent()), 'P2 and a "Copy message · other WhatsApp number" button under it');

  if (process.env.CARDSHOT) await card.screenshot({ path: process.env.CARDSHOT });
  await card.locator('[data-paymsg]').click();
  await pg.waitForSelector('#pmSheet.on');
  const msg = await pg.inputValue('#pmText');
  ok(/^Habari TEST, oda yako KWL-DEC 900 imepokelewa\. Jumla ya kulipa: KES 2,300 \(pamoja na usafiri KES 1,000\)\. Tafadhali lipa na M-Pesa Buy Goods Till 4515459 \(Hemed Yakub Hanzuan\) kukamilisha\. Fuatilia hapa: https:\/\/mombasafishteam\.netlify\.app\/\?order=KWL-DEC%20900&code=TESTCODE9$/.test(msg),
    'P3 the sheet shows the same payment message as the WhatsApp button (total with delivery, till, tracking link)', msg);
  ok(decodeURIComponent(sendHref.split('text=')[1]) === msg, 'P4 the message is identical to the one the green button sends');
  ok(/order phone 0700000001/.test(await pg.textContent('#pmFor')), 'P5 the sheet names the order and the phone on the order', await pg.textContent('#pmFor'));
  ok((await pg.getAttribute('#pmGo', 'aria-disabled')) === 'true', 'P6 Open WhatsApp waits for a number');

  await pg.click('#pmGo', { force: true });   // faded, but a finger can still tap it
  await pg.waitForTimeout(200);
  ok(pg.url().startsWith(base) && pg.context().pages().length === 1 && /Type the customer/.test(await pg.evaluate(() => document.body.innerText)), 'P7 tapping it without a number asks for one and stays on Dispatch');

  await pg.fill('#pmNum', '0712 345 678');
  let href = await pg.getAttribute('#pmGo', 'href');
  ok(href === 'https://wa.me/254712345678?text=' + encodeURIComponent(msg) && (await pg.getAttribute('#pmGo', 'aria-disabled')) === 'false', 'P8 a Kenyan 07… number becomes 254… with the message ready', href && href.slice(0, 40));
  ok(/\+254712345678/.test(await pg.textContent('#pmHint')), 'P9 the hint says which number WhatsApp will open', await pg.textContent('#pmHint'));
  for (const [typed, want] of [['0110 000 111', '254110000111'], ['+44 7700 900123', '447700900123'], ['0044 7700 900123', '447700900123'], ['712345678', '254712345678']]) {
    await pg.fill('#pmNum', typed);
    href = await pg.getAttribute('#pmGo', 'href');
    ok(href.startsWith('https://wa.me/' + want + '?text='), 'P10 "' + typed + '" opens WhatsApp to +' + want, href.slice(0, 32));
  }
  await pg.fill('#pmNum', '12345');
  ok((await pg.getAttribute('#pmGo', 'aria-disabled')) === 'true' && /does not look right/.test(await pg.textContent('#pmHint')), 'P11 a number that is too short is refused with a plain hint');

  await pg.fill('#pmNum', '0712345678');
  await pg.fill('#pmText', msg + ' Asante!');
  href = await pg.getAttribute('#pmGo', 'href');
  ok(decodeURIComponent(href.split('text=')[1]) === msg + ' Asante!', 'P12 an edited message is what WhatsApp opens with');

  await pg.click('#pmCopy');
  ok((await pg.evaluate(() => navigator.clipboard.readText())) === msg + ' Asante!', 'P13 Copy message puts the (edited) message on the clipboard');
  await pg.click('#pmCopyLink');
  ok((await pg.evaluate(() => navigator.clipboard.readText())) === 'https://mombasafishteam.netlify.app/?order=KWL-DEC%20900&code=TESTCODE9', 'P14 Copy link only puts just the payment link on the clipboard');
  ok((await pg.isHidden('#pmShare')) === !(await pg.evaluate(() => !!navigator.share)), 'P15 Share appears only where the phone can share');

  const pop = pg.waitForEvent('popup', { timeout: 5000 }).catch(() => null);
  await pg.click('#pmGo');
  const popped = await pop;
  ok(popped && popped.url().includes('254712345678'), 'P16 Open WhatsApp opens a new tab, Dispatch stays open', popped && popped.url().slice(0, 40));
  if (popped) await popped.close();

  await pg.mouse.click(200, 20);
  ok(await pg.isHidden('#pmSheet'), 'P17 tapping outside closes the sheet');

  const card2 = pg.locator('.order', { has: pg.locator('[data-paymsg="NRB-DEC 901"]') });
  ok((await card2.locator('a.pay-notify').count()) === 0 && await card2.locator('[data-paymsg]').isVisible(), 'P18 an order with no phone still offers Copy message · other number');
  await card2.locator('[data-paymsg]').click();
  await pg.waitForSelector('#pmSheet.on');
  ok(/Jumla ya kulipa: KES 2,200\./.test(await pg.inputValue('#pmText')) && /no phone on the order/.test(await pg.textContent('#pmFor')) && (await pg.inputValue('#pmNum')) === '',
    'P19 its sheet has its own total, says there is no phone, and starts with an empty number');
  await pg.click('#pmClose');
  ok(await pg.isHidden('#pmSheet'), 'P20 Close closes it');

  ok(errors.length === 0, 'P21 no script errors or pop-up dialogs', errors);
  if (process.env.SHOT) { await card.locator('[data-paymsg]').click(); await pg.fill('#pmNum', '0712 345 678'); await pg.screenshot({ path: process.env.SHOT }); }
  await browser.close(); server.close();
  console.log(`\n${n - failed}/${n} passed`);
  process.exit(failed ? 1 : 0);
})().catch((e) => { console.error(e); process.exit(1); });
