// syscalls.js - the kernel. client.wasm is the program and decides everything;
// this file only carries bytes between its linear memory and the browser.
// Imports are numbered like a syscall table (module "k"); events go the
// other way as calls into the wasm's exports. Bytes for the wasm always land
// at IO (0x8000).
const IO = 0x8000, $ = (s) => document.querySelector(s);
const enc = new TextEncoder(), dec = new TextDecoder();
const cv = $('#c'), g = cv.getContext('2d'), ui = $('#ui');
let w, ws = null, tsId = null, tsKey = null, tsLoad = null;
const u8 = () => new Uint8Array(w.m.buffer);
const str = (p, n) => dec.decode(u8().subarray(p, p + n));
const out = (s, p = IO, max = 16384) => { const b = enc.encode(s ?? '').subarray(0, max); u8().set(b, p); return b.length; };
const aOf = (el) => +(el?.closest?.('[data-a]')?.dataset.a ?? -1);

// Patch the overlay to the new HTML instead of replacing it, so focus, caret,
// half-typed values and finished animations survive. A changed data-k means
// "this is new": the node is replaced so its arrival animation plays again.
function morph(old, nu) {
  const a = [...old.childNodes], b = [...nu.childNodes];
  b.forEach((n, i) => {
    const o = a[i];
    if (!o) return old.append(n);
    if (o.nodeType !== n.nodeType || o.nodeName !== n.nodeName || o.id !== n.id || o.className !== n.className && (o.hasAttribute?.('data-keep') || n.hasAttribute?.('data-keep')) ||
      (o.dataset?.k ?? '') !== (n.dataset?.k ?? '')) return o.replaceWith(n);
    if (n.nodeType === 3) { if (o.data !== n.data) o.data = n.data; return; }
    if (n.nodeType !== 1) return;
    for (const { name } of [...o.attributes]) if (!n.hasAttribute(name)) o.removeAttribute(name);
    for (const { name, value } of [...n.attributes]) if (o.getAttribute(name) !== value) o.setAttribute(name, value);
    if (o.tagName === 'INPUT') {
      if (document.activeElement !== o && o.value !== n.getAttribute('value')) o.value = n.getAttribute('value') ?? '';
      o.checked = n.hasAttribute('checked'); o.disabled = n.hasAttribute('disabled');
    }
    if (o.tagName === 'BUTTON') o.disabled = n.hasAttribute('disabled');
    if (!o.hasAttribute('data-keep')) morph(o, n);
  });
  for (let i = b.length; i < a.length; i++) a[i].remove();
}

// put(slot): where a string from the wasm goes.
const SLOTS = [
  (s) => { const t = document.createElement('template'); t.innerHTML = s; morph(ui, t.content); }, // 0 overlay
  (s) => { $('#live').textContent = s; },                                // 1 screen reader
  (s) => { document.title = s; },                                        // 2 tab title
  (s) => { document.documentElement.dataset.theme = s; },                // 3 theme
  (s) => s ? (document.documentElement.dataset.symbols = '') : delete document.documentElement.dataset.symbols, // 4
  (s) => { $('#inks').textContent = s; },                                // 5 the inks, as CSS
  (s) => $('meta[name=theme-color]').setAttribute('content', s),         // 6
  (s) => { cv.className = s; },                                          // 7 cursor
];
const ask = [() => $('#hd')?.offsetHeight ?? 72, () => $('#hero')?.offsetHeight ?? 240,
  () => +matchMedia('(prefers-reduced-motion: reduce)').matches,
  () => +matchMedia('(prefers-color-scheme: light)').matches, () => +('share' in navigator)];

const k = {
  0: (fb, cw, ch, x, y, rw, rh) => {                                    // blit the framebuffer
    if (cv.width !== cw || cv.height !== ch) { cv.width = cw; cv.height = ch; cv.style.width = cw * 2 + 'px'; cv.style.height = ch * 2 + 'px'; }
    g.putImageData(new ImageData(new Uint8ClampedArray(w.m.buffer, fb, cw * ch * 4), cw, ch), 0, 0, x, y, rw, rh);
  },
  1: (slot, p, n) => SLOTS[slot](str(p, n)),
  2: (kp, kn, o, max) => { try { return out(localStorage.getItem(str(kp, kn)), o, max); } catch { return 0; } },
  3: (kp, kn, vp, vn) => { try { localStorage.setItem(str(kp, kn), str(vp, vn)); } catch {} },
  4: (p, n) => {                                                        // WebSocket open
    ws = new WebSocket((location.protocol === 'https:' ? 'wss://' : 'ws://') + location.host + str(p, n));
    ws.binaryType = 'arraybuffer';
    const me = ws;
    ws.onopen = () => me === ws && w.wsopen();
    ws.onmessage = (e) => { if (me !== ws || !(e.data instanceof ArrayBuffer)) return; const b = new Uint8Array(e.data).subarray(0, 16384); u8().set(b, IO); w.wsmsg(b.length); };
    ws.onclose = (e) => me === ws && (ws = null, w.wsclose(e.code));
  },
  5: (p, n) => ws?.readyState === 1 && ws.send(u8().slice(p, p + n)),
  6: () => { const s = ws; ws = null; s?.close(); },
  7: (tag, post, up, un, bp, bn) =>                                     // fetch, answered later
    fetch(str(up, un), post ? { method: 'POST', headers: { 'content-type': 'application/json' }, body: str(bp, bn) } : {})
      .then(async (r) => w.fetched(tag, r.status, out(await r.text())), () => w.fetched(tag, 0, 0)),
  8: (p, n) => navigator.clipboard?.writeText(str(p, n)).catch(() => {}),
  9: (tp, tn, up, un) => navigator.share?.({ title: str(tp, tn), url: str(up, un) }).catch(() => {}),
  10: (p, n) => history.pushState(null, '', str(p, n)),
  11: (which, o, max) => out([location.pathname, location.search, location.origin][which], o, max),
  12: () => performance.now(),
  13: () => Date.now(),
  14: (p, n) => crypto.getRandomValues(u8().subarray(p, p + n)),
  15: (op, kp, kn, light) => {                                          // Turnstile: 0 render, 1 reset, 2 remove
    if (op === 1) return tsId !== null && window.turnstile?.reset(tsId);
    if (op === 2) { if (tsId !== null) window.turnstile?.remove(tsId); return (tsId = null); }
    tsKey = str(kp, kn);
    tsLoad ??= new Promise((ok, no) => { const s = document.createElement('script'); s.src = 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit'; s.onload = ok; s.onerror = () => { tsLoad = null; no(); }; document.head.append(s); });
    tsLoad.then(() => { const el = $('#cap'); if (!el || tsId !== null) return;
      tsId = turnstile.render(el, { sitekey: tsKey, theme: light ? 'light' : 'dark', appearance: 'interaction-only', 'refresh-expired': 'auto',
        callback: (t) => w.token(out(t)), 'expired-callback': () => w.token(0) }); }, (e) => console.error(e));
  },
  16: (p, n) => console.log(str(p, n)),
  17: (a, sel) => { const el = $(`[data-a="${a}"]`); if (!el) return; el.focus(); sel ? el.select() : el.setSelectionRange?.(el.value.length, el.value.length); },
  18: (i) => ask[i](),
};

const { instance } = await WebAssembly.instantiateStreaming(fetch('/client.wasm'), { k });
w = instance.exports;

// ---- interrupts: the browser's events, handed to the wasm ----
const size = () => w.resize(innerWidth, innerHeight);
size(); addEventListener('resize', size);
matchMedia('(prefers-color-scheme: light)').addEventListener('change', (e) => w.scheme(+e.matches));
addEventListener('popstate', () => w.route());
cv.addEventListener('pointermove', (e) => w.pmove(e.offsetX, e.offsetY));
cv.addEventListener('pointerleave', (e) => w.pleave(+(e.pointerType === 'mouse')));
cv.addEventListener('pointerup', (e) => w.pup(e.offsetX, e.button, +(e.pointerType === 'mouse')));
document.addEventListener('keydown', (e) => {
  const t = e.target, typing = t.tagName === 'INPUT';
  if (!typing && t !== cv && t !== document.body) return;
  if (w.key(typing ? aOf(t) : -1, out(e.key))) e.preventDefault();
});
ui.addEventListener('input', (e) => w.input(aOf(e.target), out(e.target.value)));
ui.addEventListener('click', (e) => { const a = aOf(e.target); if (a >= 0 && w.click(a)) e.preventDefault(); });
w.init();
const tick = (t) => { w.frame(t); requestAnimationFrame(tick); };
requestAnimationFrame(tick);
