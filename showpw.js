/* Adds an eye button to every password box, so people can check what they typed. */
(() => {
  const EYE = '<svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M2 12s3.6-7 10-7 10 7 10 7-3.6 7-10 7S2 12 2 12z"/><circle cx="12" cy="12" r="3"/>';
  const icon = shown => EYE + (shown ? '<path d="M3 3l18 18"/>' : '') + '</svg>';
  function add(i) {
    if (i.dataset.eye) return;
    i.dataset.eye = '1';
    const cs = getComputedStyle(i), w = document.createElement('span'), b = document.createElement('button');
    w.style.cssText = `position:relative;display:block;margin:${cs.marginTop} 0 ${cs.marginBottom}`;
    i.parentNode.insertBefore(w, i); w.append(i, b);
    i.style.margin = '0'; i.style.width = '100%'; i.style.boxSizing = 'border-box'; i.style.paddingRight = '52px';
    b.type = 'button';
    b.style.cssText = `all:unset;position:absolute;right:0;top:0;bottom:0;width:48px;display:flex;align-items:center;justify-content:center;cursor:pointer;color:${cs.color}`;
    b.onfocus = () => { if (b.matches(':focus-visible')) b.style.outline = '2px solid currentColor'; };
    b.onblur = () => { b.style.outline = ''; };
    const set = shown => {
      i.type = shown ? 'text' : 'password';
      i.autocapitalize = 'none'; i.spellcheck = false; i.setAttribute('autocorrect', 'off');
      b.innerHTML = icon(shown); b.setAttribute('aria-label', shown ? 'Hide password' : 'Show password'); b.title = shown ? 'Hide password' : 'Show password';
    };
    b.onclick = e => { e.preventDefault(); e.stopPropagation(); set(i.type === 'password'); };
    set(false);
    // hide it again when the person signs in or leaves the page
    if (i.form) i.form.addEventListener('submit', () => set(false));
    document.addEventListener('visibilitychange', () => { if (document.hidden) set(false); });
    i.addEventListener('keydown', e => { if (e.key === 'Enter') set(false); });
  }
  const scan = () => document.querySelectorAll('input[type=password]:not([data-eye])').forEach(add);
  scan();
  new MutationObserver(scan).observe(document.documentElement, { childList: true, subtree: true });
})();
