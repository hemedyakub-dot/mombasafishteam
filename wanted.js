// The wanted list, grouped by item. Shared by counter.html and shop-admin.html.
const h = t => String(t ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const n = x => +Number(x).toFixed(2);
const days = d => Math.max(0, Math.floor((Date.now() - new Date(d)) / 864e5));
const ago = d => { const x = days(d); return x === 0 ? 'today' : x === 1 ? '1 day' : x < 60 ? x + ' days' : Math.round(x / 30) + ' months'; };
const tone = d => days(d) >= 30 ? 'var(--coral)' : days(d) >= 7 ? 'var(--catch)' : 'var(--dim)';
function tel(p){ p = String(p || '').replace(/\D/g, ''); return p.startsWith('254') ? p : p.startsWith('0') ? '254' + p.slice(1) : /^[71]/.test(p) ? '254' + p : p; }
function wa(w, g){
  const what = `${g.name}${w.kg ? ` (${n(w.kg)} ${g.unit})` : ''}`;
  const core = g.shop > 0 ? `Good news from Mombasafish — the ${what} you asked for is now in stock! Karibu ukachukue au tukuletee.`
    : `Ni Mombasafish 🐟 — kuhusu ${what} uliyoiuliza. Bado unahitaji? Tukuwekee ikifika?`;
  return `https://wa.me/${tel(w.phone)}?text=${encodeURIComponent(`${w.name ? `Habari ${w.name}!` : 'Habari!'} 🐟 ${core} ${g.shop > 0 ? 'Lipa kwa M-Pesa Till 4515459 (Hemed Yakub Hanzuan). ' : ''}Piga simu 0787 668 888. Asante! 🌊`)}`;
}
const CSS = `.wg{border:1px solid var(--faint);border-radius:10px;margin-bottom:8px;background:var(--deep,#07474C);overflow:hidden}
.wg summary{list-style:none;cursor:pointer;padding:12px;display:grid;grid-template-columns:minmax(0,1fr) auto;gap:2px 10px;align-items:start}.wg summary::-webkit-details-marker{display:none}
.wg summary:focus-visible{outline:2px solid var(--foam);outline-offset:-2px}.wg .t{font-weight:700;font-size:15px;overflow-wrap:anywhere}.wg .t small{font-weight:400;color:var(--foam);margin-left:5px}
.wg .k{font-family:var(--mono);font-weight:700;font-size:17px;text-align:right}.wg .s{font-size:13px;color:var(--dim)}.wg .r{font-size:13px;text-align:right}.wg .w{grid-column:1/-1;font-size:13px;margin-top:3px}
.wp{border-top:1px solid var(--faint);padding:11px 12px}.wp .b{display:flex;flex-wrap:wrap;gap:6px;margin-top:8px}.wp a,.wp button,.wg .add{min-height:42px;padding:8px 11px;border-radius:8px;font:600 13px inherit;font-family:inherit;text-decoration:none;display:flex;align-items:center;justify-content:center;cursor:pointer;background:rgba(127,212,193,.1);border:1px solid var(--faint);color:var(--sand)}
.wp a.g{background:#1A7F40;border-color:#1A7F40;color:#fff;flex:1}.wp button.d{background:var(--foam);border-color:var(--foam);color:#04211f}.wg .add{width:calc(100% - 24px);margin:0 12px 12px;border-style:dashed;color:var(--foam)}
.wh{font-size:13px;color:var(--dim);margin:14px 0 6px;font-weight:700}`;
export function wantedList(box, { sb, toast, canAdd = false, onAdd, onChange }){
  if(!document.getElementById('wgcss')){ const s = document.createElement('style'); s.id = 'wgcss'; s.textContent = CSS; document.head.append(s); }
  let D = [];
  const where = g => g.shop > 0 ? `<span style="color:var(--foam)">✓ ${n(g.shop)} ${g.unit} in the shop. Call them.</span>`
    : g.way > 0 ? `<span style="color:var(--foam)">On its way from Shimoni: ${n(g.way)} ${g.unit}</span>`
    : g.shimoni > 0 ? `<span style="color:var(--catch)">${n(g.shimoni)} ${g.unit} in Shimoni${g.kg > g.shimoni ? `, ${n(g.kg - g.shimoni)} short` : g.kg ? ', enough for everyone' : ''}</span>`
    : `<span style="color:var(--coral)">${g.pid ? 'Not in the shop or Shimoni' : 'Not in our products'}</span>`;
  const TOLD = { queued:'WhatsApp message is going out', sending:'WhatsApp message is going out', accepted:'✓ Told on WhatsApp', held:'✓ Told on WhatsApp', delivered:'✓✓ Told on WhatsApp, delivered', read:'✓✓ Told on WhatsApp, read', unknown:'WhatsApp message: not sure it arrived. Call.', failed:'⚠ WhatsApp did not reach them. Call.' };
  const told = w => w.wa && TOLD[w.wa.s] ? `<div class="s" style="color:${['failed', 'unknown'].includes(w.wa.s) ? 'var(--coral)' : 'var(--foam)'}">${TOLD[w.wa.s]} · ${ago(w.wa.at) === 'today' ? 'today' : ago(w.wa.at) + ' ago'}</div>` : '';
  const person = (w, g) => `<div class="wp"><div style="display:flex;justify-content:space-between;gap:10px"><b style="overflow-wrap:anywhere">${h(w.name || 'Customer')}</b><b style="white-space:nowrap">${w.kg ? n(w.kg) + ' ' + g.unit : '<span style="color:var(--catch)">kilos?</span>'}</b></div>
      <div class="s">${h(w.phone)} · <span style="color:${tone(w.since)}">${ago(w.since) === 'today' ? 'asked today' : 'waiting ' + ago(w.since)}</span>${w.called ? ` · called back ${ago(w.called) === 'today' ? 'today' : ago(w.called) + ' ago'}` : ''}</div>${w.said ? `<div class="s">They said: ${h(w.said)}</div>` : ''}${told(w)}
      <div class="b"><a class="g" href="${wa(w, g)}" target="_blank" rel="noopener">WhatsApp</a><a href="tel:+${tel(w.phone)}">Call</a><button type="button" class="d" data-w="${w.id}" data-st="fulfilled">Sold ✓</button></div>
      <div class="b"><button type="button" data-w="${w.id}" data-st="follow_up">Call later</button><button type="button" data-w="${w.id}" data-kg="1">${w.kg ? 'Fix kilos' : 'Add kilos'}</button><button type="button" data-w="${w.id}" data-st="cancelled">Not needed</button></div></div>`;
  const card = g => `<details class="wg" data-key="${h(g.key)}"><summary><span class="t">${h(g.name)}${g.sw ? `<small>${h(g.sw)}</small>` : ''}</span><span class="k">${g.kg ? n(g.kg) + ' ' + g.unit : '—'}</span>
      <span class="s">${g.people} ${g.people === 1 ? 'person' : 'people'}${g.unsaid ? ` · ${g.unsaid} without kilos` : ''}</span><span class="r" style="color:${tone(g.since)}">${ago(g.since)}</span><span class="w">${where(g)}</span></summary>
      ${g.who.map(w => person(w, g)).join('')}${canAdd && !g.pid ? `<button type="button" class="add" data-new="${g.who[0].id}">＋ Add "${h(g.name)}" as a product</button>` : ''}</details>`;
  function draw(){
    const open = new Set([...box.querySelectorAll('details[open]')].map(d => d.dataset.key));
    if(!D.length){ box.innerHTML = '<div style="color:var(--dim);font-size:14px">No one is waiting.</div>'; return; }
    const parts = [['In the shop now: call these first', g => g.shop > 0], ['We have it in Shimoni', g => !(g.shop > 0) && (g.shimoni > 0 || g.way > 0)], ['To buy', g => !(g.shop > 0) && !(g.shimoni > 0 || g.way > 0)]];
    box.innerHTML = '<div class="s" style="font-size:13px;color:var(--dim)">Tap an item to see who needs it.</div>' + parts.map(([t, f]) => { const l = D.filter(f); return l.length ? `<div class="wh">${t}</div>${l.map(card).join('')}` : ''; }).join('');
    box.querySelectorAll('details').forEach(d => { if(open.has(d.dataset.key)) d.open = true; });
  }
  async function load(){ const { data, error } = await sb.rpc('wanted_groups'); if(error){ box.innerHTML = `<div style="color:var(--coral);font-size:13px">${h(error.message)}</div>`; return; } D = Array.isArray(data) ? data : []; draw(); }
  box.addEventListener('click', async e => {
    const a = e.target.closest('[data-new]'); if(a){ const g = D.find(x => x.who.some(w => String(w.id) === a.dataset.new)); onAdd?.(Number(a.dataset.new), g.name); return; }
    const b = e.target.closest('[data-w]'); if(!b) return;
    const g = D.find(x => x.who.some(w => String(w.id) === b.dataset.w)), w = g.who.find(x => String(x.id) === b.dataset.w), who = w.name || w.phone; let res, text;
    if(b.dataset.kg){ const q = prompt(`How many ${g.unit} of ${g.name} does ${who} need?`, w.kg || ''); if(q === null) return; res = await sb.rpc('wanted_set_kg', { p_id: w.id, p_kg: parseFloat(q.replace(',', '.')) || 0 }); text = 'Kilos saved'; }
    else {
      const st = b.dataset.st;
      if(st === 'cancelled' && !confirm(`Take ${who} off the list for ${g.name}? The record is kept.`)) return;
      if(st === 'fulfilled' && !confirm(`Did ${who} get the ${g.name}? They leave this list. Record the sale itself on the Counter.`)) return;
      res = await sb.rpc('set_wanted_status', { p_id: w.id, p_status: st, p_staff: 'staff' }); text = st === 'fulfilled' ? '✓ Off the list' : st === 'follow_up' ? 'Noted. Stays on the list' : 'Taken off the list';
    }
    if(res.error) return toast(res.error.message, true); toast(text); await load(); onChange?.();
  });
  return load;
}
