// Shared by investmentfund.html, buying.html and money.html: sign-in, messages, payment proofs.
import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
export const sb = createClient('https://tcpqbrchpxpshmqprbkv.supabase.co', 'sb_publishable_7YLqP3JMq8AFZQl4XF--bw_itOMj1gA');
export const $ = id => document.getElementById(id);
export const PAY = { mpesa:'Till', bank:'Bank', cash:'Cash' };
export const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
export const kes = n => (Number(n) < 0 ? '−' : '') + 'KES ' + Math.abs(Math.round(Number(n || 0))).toLocaleString('en-KE');
export const today = () => new Date().toLocaleDateString('en-CA', { timeZone:'Africa/Nairobi' });
export const day = d => new Date(String(d).slice(0, 10) + 'T12:00:00').toLocaleDateString('en-GB', { day:'numeric', month:'short', year:'numeric' });
export const newId = () => crypto.randomUUID();
let t;
export function msg(text, err){ const m = $('msg'); m.textContent = text; m.className = err ? 'err' : ''; clearTimeout(t); t = setTimeout(() => m.className = 'hide', err ? 8000 : 4500); }
export function picks(name, opts){ document.querySelector(`[data-name="${name}"]`).innerHTML = Object.entries(opts).map(([v, l]) => `<label><input type="radio" name="${name}" value="${v}" required><span>${l}</span></label>`).join(''); }
export const picked = name => document.querySelector(`input[name="${name}"]:checked`)?.value || null;
export const pick = (name, v) => { const i = document.querySelector(`input[name="${name}"][value="${v}"]`); if(i){ i.checked = true; i.dispatchEvent(new Event('change', { bubbles:true })); } };
export async function rpc(fn, args){ const { data, error } = await sb.rpc(fn, args); if(error){ msg(error.message, true); return null; } return data ?? true; }

// Sign-in: shows #login or #app; start() loads the page and returns false when this login may not see it
export function run(start){
  const boot = async () => {
    const { data:{ session } } = await sb.auth.getSession();
    $('app').classList.add('hide'); $('login').classList.toggle('hide', !!session);
    if(!session) return;
    if(await start()) $('app').classList.remove('hide'); else $('login').classList.remove('hide');
  };
  $('login').innerHTML = `<h1>${document.title.split(' · ')[0]}</h1><p class="sub">Sign in with the MombasaFish team login.</p><label for="em">Email</label><input id="em" type="email" autocomplete="username" required><label for="pw">Password</label><input id="pw" type="password" autocomplete="current-password" required><button class="go" id="in">Sign in</button>`;
  $('login').addEventListener('submit', async e => { e.preventDefault(); $('in').disabled = true; const { error } = await sb.auth.signInWithPassword({ email: $('em').value.trim(), password: $('pw').value }); $('in').disabled = false; if(error) return msg(error.message, true); $('pw').value = ''; boot(); });
  $('out').addEventListener('click', async () => { await sb.auth.signOut(); boot(); });
  boot();
}

/* ---- payment proof: pasted M-Pesa message and / or a screenshot ---- */
export function readMpesa(text){
  const s = String(text || ''), num = x => Math.round(Number(x.replace(/,/g, ''))), out = {};
  const code = (s.match(/\b[A-Z0-9]{10}\b/g) || []).find(c => /[A-Z]/.test(c) && /\d/.test(c)); if(code) out.ref = code;
  const a = s.match(/(?:Ksh|KES)\.?\s?([\d,]+(?:\.\d+)?)/i); if(a) out.amount = num(a[1]);
  const c = s.match(/transaction cost,?\s*(?:Ksh|KES)\.?\s?([\d,]+(?:\.\d+)?)/i); if(c) out.fee = num(c[1]);
  const d = s.match(/\b(\d{1,2})\/(\d{1,2})\/(\d{2,4})\b/); if(d) out.date = `${d[3].length === 2 ? '20' + d[3] : d[3]}-${d[2].padStart(2, '0')}-${d[1].padStart(2, '0')}`;
  return out;
}
async function shrink(file){   // a phone screenshot becomes a small JPEG
  const bmp = await createImageBitmap(file), k = Math.min(1, 1600 / Math.max(bmp.width, bmp.height)), c = document.createElement('canvas');
  c.width = Math.round(bmp.width * k); c.height = Math.round(bmp.height * k); c.getContext('2d').drawImage(bmp, 0, 0, c.width, c.height);
  return new Promise((ok, no) => c.toBlob(b => b ? ok(b) : no(new Error('image')), 'image/jpeg', .82));
}
let n = 0;
export function proofBox(el, onRead){
  const id = 'pf' + ++n;
  el.classList.add('proof');
  el.innerHTML = `<label for="${id}t">Payment proof: paste the M-Pesa message</label><textarea id="${id}t" maxlength="1000" placeholder="ABC1234567 Confirmed. Ksh…"></textarea>
    <label for="${id}f">or add a screenshot or receipt photo</label><input id="${id}f" type="file" accept="image/*"><div class="hint" id="${id}h"></div><img id="${id}i" alt="Chosen proof" hidden>`;
  const T = $(id + 't'), Fi = $(id + 'f'), H = $(id + 'h'), I = $(id + 'i');
  T.addEventListener('input', () => { const r = readMpesa(T.value); if(!r.ref && !r.amount){ H.textContent = ''; return; } H.textContent = 'Read from the message: ' + [r.amount && kes(r.amount), r.ref, r.date && day(r.date), r.fee && 'charge ' + kes(r.fee)].filter(Boolean).join(' · '); onRead?.(r); });
  Fi.addEventListener('change', () => { const f = Fi.files[0]; I.hidden = !f; if(f) I.src = URL.createObjectURL(f); });
  return { any: () => !!(T.value.trim() || Fi.files[0]), clear(){ T.value = ''; Fi.value = ''; H.textContent = ''; I.hidden = true; },
    async save(client){
      if(!this.any()) return true;
      let path = null;
      if(Fi.files[0]){
        let blob; try{ blob = await shrink(Fi.files[0]); }catch(_){ msg('That picture could not be read. Try a screenshot.', true); return false; }
        path = `${client}/${newId()}.jpg`;
        const { error } = await sb.storage.from('payment-proofs').upload(path, blob, { contentType:'image/jpeg' });
        if(error){ msg('The payment is saved, but the picture did not upload: ' + error.message + '. Use "Add proof" to try again.', true); return false; }
      }
      const { error } = await sb.rpc('mfm_proof_add', { p_client: client, p_message: T.value.trim() || null, p_path: path });
      if(error){ msg('The payment is saved, but the proof was not: ' + error.message + ' Use "Add proof" to try again.', true); return false; }
      this.clear(); return true;
    } };
}
export const proofBtn = e => `<button type="button" class="small" data-proof="${e.client}">${e.proofs ? '✓ Proof' : 'Add proof'}</button>`;
export function proofs(reload){   // one dialog for all lists on the page
  const d = document.createElement('dialog'); document.body.append(d);
  d.innerHTML = `<div class="row"><b>Payment proof</b><button type="button" class="small" data-x>Close</button></div><div id="pfList"></div><div id="pfNew"></div><button type="button" class="go" id="pfSave">Save proof</button>`;
  const box = proofBox(d.querySelector('#pfNew')); let cur;
  d.querySelector('[data-x]').onclick = () => d.close();
  document.addEventListener('click', async e => {
    const b = e.target.closest('[data-proof]'); if(!b) return;
    cur = b.dataset.proof; box.clear(); $('pfList').textContent = 'Loading…'; d.showModal();
    const list = await rpc('mfm_proof_list', { p_client: cur }); if(!Array.isArray(list)) { $('pfList').textContent = ''; return; }
    const out = [];
    for(const p of list){ let img = ''; if(p.path){ const { data } = await sb.storage.from('payment-proofs').createSignedUrl(p.path, 600); img = data ? `<img src="${esc(data.signedUrl)}" alt="Payment proof">` : '<p class="sub">The picture could not be opened.</p>'; } out.push(`${p.message ? `<pre>${esc(p.message)}</pre>` : ''}${img}<p class="sub">Added ${day(p.at)}${p.by ? ' by ' + esc(p.by) : ''}</p>`); }
    $('pfList').innerHTML = out.join('') || '<p class="sub">No proof yet.</p>';
  });
  $('pfSave').onclick = async () => { if(!box.any()) return msg('Paste the message or choose a picture.', true); $('pfSave').disabled = true; const ok = await box.save(cur); $('pfSave').disabled = false; if(ok){ d.close(); msg('Proof saved.'); reload(); } };
}
