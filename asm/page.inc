; The page the server sends for / and every other non-API path: the app
; shell, its styles and the glue between client.wasm and the browser.
; One db per line of the page. 39 is a single quote, 10 a newline.

    db '<!doctype html>', 10
    db '<html lang="en">', 10
    db '<head>', 10
    db '<meta charset="utf-8">', 10
    db '<meta name="viewport" content="width=device-width, initial-scale=1">', 10
    db '<meta name="text-scale" content="scale">', 10
    db '<meta name="theme-color" content="#4d4553">', 10
    db '<title>c4oc</title>', 10
    db '<link rel="icon" href="/favicon.svg">', 10
    db '<link rel="preload" href="/font.woff2" as="font" type="font/woff2" crossorigin="anonymous">', 10
    db '<script>', 10
    db '  // Saved settings, applied before the first paint so nothing flashes (the', 10
    db '  // inks themselves are computed by client.wasm and land in #inks).', 10
    db '  try {', 10
    db '    var root = document.documentElement;', 10
    db '    var theme = localStorage.getItem(', 39, 'c4oc:theme', 39, ');', 10
    db '    if (theme !== ', 39, 'night', 39, ' && theme !== ', 39, 'paper', 39, ') theme = matchMedia(', 39, '(prefers-color-scheme: light)', 39, ').matches ? ', 39, 'paper', 39, ' : ', 39, 'night', 39, ';', 10
    db '    root.dataset.theme = theme;', 10
    db '    if (localStorage.getItem(', 39, 'c4oc:symbols', 39, ') === ', 39, '1', 39, ') root.dataset.symbols = ', 39, 39, ';', 10
    db '  } catch (e) {}', 10
    db '</script>', 10
    db '<style id="inks"></style>', 10
    db '<style>', 10
    db '@font-face { font-family: ', 39, 'Geist Pixel', 39, '; src: url(/font.woff2) format(', 39, 'woff2', 39, '); font-display: swap; }', 10
    db 'html { --ground: #4d4553; color-scheme: dark; }', 10
    db 'html[data-theme=', 39, 'night', 39, '] { color-scheme: dark; --fg: #f6efe3; --sub: var(--page-7); --panel: var(--page-2); --panel-hi: var(--page-3);', 10
    db '  --panel-lo: var(--page-1); --drop: var(--page-0); --warn: var(--red-6); --accent: var(--page-7); --accent-hi: #f6efe3;', 10
    db '  --accent-lo: var(--page-5); --on-accent: var(--page-0); }', 10
    db 'html[data-theme=', 39, 'paper', 39, '] { color-scheme: light; --fg: var(--page-0); --sub: var(--page-1); --panel: var(--page-6); --panel-hi: var(--page-7);', 10
    db '  --panel-lo: var(--page-5); --drop: var(--page-4); --warn: var(--red-2); --accent: var(--page-1); --accent-hi: var(--page-2);', 10
    db '  --accent-lo: var(--page-0); --on-accent: #f6efe3; }', 10
    db 'body { margin: 0; background: var(--ground); color: var(--fg); font-family: ', 39, 'Geist Pixel', 39, ', ui-monospace, monospace;', 10
    db '  font-synthesis: none; -webkit-font-smoothing: none; overflow: hidden; }', 10
    db 'button, input { font: inherit; }', 10
    db 'h1, h2, h3, strong, b { font-weight: normal; }', 10
    db 10
    db '/* The board: one canvas, one pixel to a 2 CSS px cell, drawn by client.wasm. */', 10
    db '#c { position: fixed; left: 0; top: 0; display: block; image-rendering: pixelated; touch-action: none; outline: none;', 10
    db '  animation: c4-fade 0.45s ease-out both; }', 10
    db '#c.clickable { cursor: pointer; }', 10
    db 10
    db '/* The UI', 39, 's printed parts: raised panels and buttons, lit from the upper left. */', 10
    db '.card { border-radius: 6px; background: var(--panel);', 10
    db '  box-shadow: inset 2px 2px 0 var(--panel-hi), inset -2px -2px 0 var(--panel-lo), 4px 4px 0 var(--drop); }', 10
    db '.btn { border: 0; border-radius: 4px; padding: 10px 18px; cursor: pointer; color: var(--fg); background: var(--panel);', 10
    db '  box-shadow: inset 2px 2px 0 var(--panel-hi), inset -2px -2px 0 var(--panel-lo), 3px 3px 0 var(--drop);', 10
    db '  text-decoration: none; display: inline-flex; align-items: center; justify-content: center; gap: 8px;', 10
    db '  transition: transform 0.12s ease-out, box-shadow 0.12s ease-out, background-color 0.12s ease-out, opacity 0.12s ease-out; }', 10
    db '.btn:active:not(:disabled) { transform: translate(2px, 2px);', 10
    db '  box-shadow: inset 2px 2px 0 var(--panel-lo), inset -2px -2px 0 var(--panel-hi), 1px 1px 0 var(--drop); }', 10
    db '.btn.primary { color: #f6efe3; background: var(--blue-3);', 10
    db '  box-shadow: inset 2px 2px 0 var(--blue-5), inset -2px -2px 0 var(--blue-2), 3px 3px 0 var(--drop); }', 10
    db '.btn.primary:active:not(:disabled) { box-shadow: inset 2px 2px 0 var(--blue-2), inset -2px -2px 0 var(--blue-5), 1px 1px 0 var(--drop); }', 10
    db '.btn.accent { color: var(--on-accent); background: var(--accent);', 10
    db '  box-shadow: inset 2px 2px 0 var(--accent-hi), inset -2px -2px 0 var(--accent-lo), 3px 3px 0 var(--drop); }', 10
    db '.btn.accent:active:not(:disabled) { box-shadow: inset 2px 2px 0 var(--accent-lo), inset -2px -2px 0 var(--accent-hi), 1px 1px 0 var(--drop); }', 10
    db '.btn:disabled { cursor: default; opacity: 0.55; }', 10
    db '.btn:focus-visible, .field:focus-visible, a:focus-visible, #c:focus-visible { outline: 2px solid var(--fg); outline-offset: 3px; }', 10
    db '.field { border: 0; border-radius: 4px; padding: 10px 12px; min-width: 0; color: var(--fg); background: var(--panel-lo);', 10
    db '  box-shadow: inset 2px 2px 0 var(--drop), inset -2px -2px 0 var(--panel-hi); }', 10
    db '.field::placeholder { color: var(--sub); opacity: 0.8; }', 10
    db '.chip { display: inline-block; flex: none; width: 18px; height: 18px; border-radius: 50%; position: relative; }', 10
    db '.chip.red { background: var(--red-4); box-shadow: inset 2px 2px 0 var(--red-6), inset -2px -2px 0 var(--red-2); }', 10
    db '.chip.yellow { background: var(--yellow-4); box-shadow: inset 2px 2px 0 var(--yellow-6), inset -2px -2px 0 var(--yellow-2); }', 10
    db 'html[data-symbols] .chip::after { content: ', 39, 39, '; position: absolute; inset: 4px; mask: var(--shape) center / contain no-repeat; }', 10
    db 'html[data-symbols] .chip.red::after { background: var(--red-1);', 10
    db '  --shape: url("data:image/svg+xml,%3Csvg xmlns=', 39, 'http://www.w3.org/2000/svg', 39, ' viewBox=', 39, '0 0 10 10', 39, '%3E%3Cpath d=', 39, 'M1 1l8 8M9 1l-8 8', 39, ' stroke=', 39, 'black', 39, ' stroke-width=', 39, '2.6', 39, '/%3E%3C/svg%3E"); }', 10
    db 'html[data-symbols] .chip.yellow::after { background: var(--yellow-1);', 10
    db '  --shape: url("data:image/svg+xml,%3Csvg xmlns=', 39, 'http://www.w3.org/2000/svg', 39, ' viewBox=', 39, '0 0 10 10', 39, '%3E%3Cpath d=', 39, 'M5 0.5L9.8 9.5H0.2Z', 39, '/%3E%3C/svg%3E"); }', 10
    db '.visually-hidden { position: absolute; width: 1px; height: 1px; overflow: hidden; clip-path: inset(50%); white-space: nowrap; }', 10
    db 'a { color: inherit; }', 10
    db '@keyframes c4-rise { from { opacity: 0; translate: 0 -10px; scale: 0.96; } }', 10
    db '@keyframes c4-fade { from { opacity: 0; } }', 10
    db '@keyframes c4-turn { from { opacity: 0; rotate: -90deg; scale: 0.6; } }', 10
    db '.rise { animation: c4-rise 0.28s cubic-bezier(0.2, 1.4, 0.4, 1) both; }', 10
    db '@media (prefers-reduced-motion: reduce) { .rise { animation-name: c4-fade; } }', 10
    db 10
    db '/* The header (wordmark, players, toggles). */', 10
    db 'header { position: fixed; top: 0; left: 0; right: 0; z-index: 2; display: grid; grid-template-columns: auto 1fr auto;', 10
    db '  grid-template-areas: ', 39, 'mark center toggle', 39, ';', 10
    db '  /* The wordmark and buttons sit at the same height on every page, however tall the players grow. */', 10
    db '  align-items: start; gap: 12px 16px; padding: 14px 20px;', 10
    db '  pointer-events: none; user-select: none; -webkit-user-select: none; }', 10
    db 'header > * { pointer-events: auto; }', 10
    db 'header .center { grid-area: center; display: flex; justify-content: center; align-items: center; min-height: 44px; min-width: 0; }', 10
    db '@media (max-width: 720px) { header { grid-template-columns: 1fr auto; grid-template-areas: ', 39, 'mark toggle', 39, ' ', 39, 'center center', 39, '; padding: 10px 12px; } }', 10
    db '.wordmark { grid-area: mark; font-size: 25px; line-height: 1; letter-spacing: 3px; text-decoration: none; justify-self: start;', 10
    db '  /* As tall as the buttons, with the letters centred on them. */', 10
    db '  display: flex; align-items: center; height: 44px; }', 10
    db '.wordmark .r { color: var(--red-4); text-shadow: 1px 0 0 var(--red-4), 2px 2px 0 var(--red-2), 3px 2px 0 var(--red-2); }', 10
    db '.wordmark .y { color: var(--yellow-4); text-shadow: 1px 0 0 var(--yellow-4), 2px 2px 0 var(--yellow-2), 3px 2px 0 var(--yellow-2); }', 10
    db '.tools { grid-area: toggle; display: flex; gap: 10px; }', 10
    db '.icon { width: 44px; height: 44px; padding: 0; }', 10
    db '.icon svg, .gear svg { width: 22px; height: 22px; fill: none; stroke: currentColor; stroke-width: 1.5; stroke-linecap: round; stroke-linejoin: round; }', 10
    db '.switched svg { animation: c4-turn 0.3s cubic-bezier(0.2, 1.4, 0.4, 1) both; }', 10
    db '@media (prefers-reduced-motion: reduce) { .switched svg { animation-name: c4-fade; } }', 10
    db 'html[data-theme=', 39, 'paper', 39, '] .sun, html:not([data-theme=', 39, 'paper', 39, ']) .moon { display: none; }', 10
    db 'html[data-symbols] .symbols, html[data-symbols] .symbols:active { transform: translate(2px, 2px); background: var(--panel-lo);', 10
    db '  box-shadow: inset 2px 2px 0 var(--drop), inset -2px -2px 0 var(--panel-hi), 1px 1px 0 var(--drop); }', 10
    db 10
    db '/* The player bar. */', 10
    db '.bar { display: grid; grid-template-columns: minmax(0, 1fr) auto minmax(0, 1fr); align-items: center; gap: 12px; width: min(640px, 100%); font-size: 18px; }', 10
    db '.player { display: flex; align-items: center; gap: 10px; min-width: 0; padding: 8px 12px; border-radius: 6px; color: var(--sub);', 10
    db '  transition: background-color 0.2s ease-out, box-shadow 0.2s ease-out, color 0.2s ease-out; }', 10
    db '.point { display: inline-block; }', 10
    db '.player.yellow { flex-direction: row-reverse; }', 10
    db '.player.active { color: var(--fg); background: var(--panel);', 10
    db '  box-shadow: inset 2px 2px 0 var(--panel-hi), inset -2px -2px 0 var(--panel-lo), 3px 3px 0 var(--drop); }', 10
    db '.player.away .name, .player.empty .name { opacity: 0.6; }', 10
    db '.player.away .chip { opacity: 0.45; }', 10
    db '.player .name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }', 10
    db '.player.yellow .name { text-align: right; }', 10
    db '.you { color: var(--sub); }', 10
    db '.clock { flex: none; font-variant-numeric: tabular-nums; }', 10
    db '.clock.low { color: var(--warn); }', 10
    db '.middle { display: flex; flex-direction: column; align-items: center; gap: 2px; }', 10
    db '.score { font-size: 25px; letter-spacing: 1px; font-variant-numeric: tabular-nums; }', 10
    db '.dash { margin: 0 6px; color: var(--sub); }', 10
    db '.watching { display: flex; align-items: center; gap: 4px; font-size: 14px; color: var(--sub); }', 10
    db '.watching svg { width: 14px; height: 14px; fill: none; stroke: currentColor; stroke-width: 1.5; }', 10
    db '@media (max-width: 520px) {', 10
    db '  .bar { gap: 6px; font-size: 16px; }', 10
    db '  .player { flex-wrap: wrap; padding: 6px 8px; gap: 2px 6px; }', 10
    db '  .player .name { flex: 1 1 0; }', 10
    db '  .clock { flex-basis: 100%; padding-left: 24px; }', 10
    db '  .player.yellow .clock { padding: 0 24px 0 0; text-align: right; }', 10
    db '}', 10
    db 10
    db '/* Home. */', 10
    db 'main { position: fixed; left: 0; right: 0; z-index: 1; display: flex; justify-content: center; padding: 8px 16px 0; pointer-events: none; }', 10
    db '.hero { display: flex; flex-direction: column; align-items: center; gap: 12px; max-width: 520px; text-align: center; pointer-events: auto; }', 10
    db 'h1 { margin: 0; font-size: 25px; }', 10
    db '.lede { margin: 0; color: var(--sub); }', 10
    db '.name { display: flex; align-items: center; gap: 10px; }', 10
    db '.name input { width: 14em; }', 10
    db '.icon-btn { align-self: stretch; padding: 0 12px; }', 10
    db '.icon-btn svg { width: 20px; height: 20px; fill: none; stroke: currentColor; stroke-width: 2; stroke-linecap: round; stroke-linejoin: round; }', 10
    db '.actions { display: flex; gap: 12px; margin-top: 4px; }', 10
    db '.play { font-size: 25px; padding: 14px 28px; }', 10
    db '.gear { padding: 0 14px; }', 10
    db '.captcha:empty { display: none; }', 10
    db '.meta { margin: 0; font-size: 15px; color: var(--sub); }', 10
    db '.bit { display: inline-block; }', 10
    db '.link { border: 0; padding: 0; background: none; color: inherit; text-decoration: underline; cursor: pointer; }', 10
    db '.settings { display: flex; flex-wrap: wrap; justify-content: center; gap: 8px 18px; margin: 0; padding: 12px 16px; border: 0; }', 10
    db '.settings legend { float: left; margin-right: 6px; color: var(--sub); }', 10
    db '.option { display: flex; align-items: center; gap: 6px; cursor: pointer; }', 10
    db '.option input { accent-color: var(--blue-4); }', 10
    db '.error { margin: 0; color: var(--warn); }', 10
    db '.practice { font-size: 15px; color: var(--sub); }', 10
    db 10
    db '/* A game at a link. */', 10
    db '.swap { display: grid; justify-items: center; }', 10
    db '.swap > * { grid-area: 1 / 1; }', 10
    db '.ghost { visibility: hidden; }', 10
    db '.stack { position: fixed; left: 50%; z-index: 1; transform: translateX(-50%); display: flex; flex-direction: column; align-items: center;', 10
    db '  gap: 8px; width: min(560px, calc(100vw - 24px)); pointer-events: none; }', 10
    db '.stack > * { pointer-events: auto; }', 10
    db '.panel { display: flex; flex-direction: column; align-items: center; gap: 12px; width: 100%; box-sizing: border-box; margin: 0; padding: 16px 20px; text-align: center; }', 10
    db '.panel.slim { flex-direction: row; justify-content: center; flex-wrap: wrap; padding: 10px 16px; }', 10
    db '.panel h2, .result h2 { display: flex; align-items: center; gap: 12px; margin: 0; font-size: 25px; }', 10
    db '.panel p { margin: 0; }', 10
    db '.sub { color: var(--sub); font-size: 15px; }', 10
    db '.row { display: flex; gap: 10px; width: 100%; }', 10
    db '.row .field { flex: 1; }', 10
    db '.field.link { font-size: 15px; text-decoration: none; cursor: text; }', 10
    db '.pill { margin: 0; padding: 6px 14px; border-radius: 999px; background: var(--panel);', 10
    db '  box-shadow: inset 2px 2px 0 var(--panel-hi), inset -2px -2px 0 var(--panel-lo); font-size: 15px; }', 10
    db '.toast { font-size: 18px; padding: 8px 18px; border-radius: 14px; text-align: center; }', 10
    db '@media (max-width: 480px) {', 10
    db '  .row { flex-wrap: wrap; }', 10
    db '  .row .field { flex-basis: 100%; }', 10
    db '  .row .btn { flex: 1; }', 10
    db '  .panel h2 { font-size: 20px; }', 10
    db '}', 10
    db 10
    db '/* Practice: the result card. */', 10
    db 'div.result { position: fixed; left: 50%; z-index: 1; transform: translateX(-50%); display: flex; align-items: center; gap: 24px; padding: 14px 18px 14px 24px; }', 10
    db 'div.result h2 { white-space: nowrap; }', 10
    db '</style>', 10
    db '</head>', 10
    db '<body>', 10
    db '<canvas id="c" tabindex="0" role="application"', 10
    db '  aria-label="Connect 4 board. Left and right arrows choose a column, Enter drops a piece, or press 1 to 7."></canvas>', 10
    db '<div id="ui"></div>', 10
    db '<p id="live" class="visually-hidden" aria-live="polite"></p>', 10
    db '<noscript>c4oc is a Connect 4 board drawn by WebAssembly; it needs JavaScript to boot.</noscript>', 10
    db '<script type="module">', 10
    db '// The kernel. client.wasm is the program and decides everything;', 10
    db '// this file only carries bytes between its linear memory and the browser.', 10
    db '// Imports are numbered like a syscall table (module "k"); events go the', 10
    db '// other way as calls into the wasm', 39, 's exports. Bytes for the wasm always land', 10
    db '// at IO (0x8000).', 10
    db 'const IO = 0x8000, $ = (s) => document.querySelector(s);', 10
    db 'const enc = new TextEncoder(), dec = new TextDecoder();', 10
    db 'const cv = $(', 39, '#c', 39, '), g = cv.getContext(', 39, '2d', 39, '), ui = $(', 39, '#ui', 39, ');', 10
    db 'let w, ws = null, tsId = null, tsKey = null, tsLoad = null;', 10
    db 'const u8 = () => new Uint8Array(w.m.buffer);', 10
    db 'const str = (p, n) => dec.decode(u8().subarray(p, p + n));', 10
    db 'const out = (s, p = IO, max = 16384) => { const b = enc.encode(s ?? ', 39, 39, ').subarray(0, max); u8().set(b, p); return b.length; };', 10
    db 'const aOf = (el) => +(el?.closest?.(', 39, '[data-a]', 39, ')?.dataset.a ?? -1);', 10
    db 10
    db '// Patch the overlay to the new HTML instead of replacing it, so focus, caret,', 10
    db '// half-typed values and finished animations survive. A changed data-k means', 10
    db '// "this is new": the node is replaced so its arrival animation plays again.', 10
    db '// Comings and goings, carried out as the wasm marked them: data-leave=', 39, 'grow', 39, 10
    db '// opens and closes by height (fields, settings), ', 39, 'fade', 39, ' just fades out', 10
    db '// (pills, toasts). A leaving node stays put, out of morph', 39, 's sight, until its', 10
    db '// animation is done. The wasm decided it should go; we only make it graceful.', 10
    db 'const still = () => matchMedia(', 39, '(prefers-reduced-motion: reduce)', 39, ').matches;', 10
    db 'const EASE = ', 39, 'cubic-bezier(0.215, 0.61, 0.355, 1)', 39, ';', 10
    db 'function growFrames(el) {', 10
    db '  const cs = getComputedStyle(el), gap = parseFloat(getComputedStyle(el.parentElement).rowGap) || 0;', 10
    db '  return [{ opacity: 0, height: ', 39, '0px', 39, ', paddingTop: ', 39, '0px', 39, ', paddingBottom: ', 39, '0px', 39, ', marginBottom: -gap + ', 39, 'px', 39, ', translate: ', 39, '0 -6px', 39, ' },', 10
    db '    { opacity: 1, height: el.offsetHeight + ', 39, 'px', 39, ', paddingTop: cs.paddingTop, paddingBottom: cs.paddingBottom, marginBottom: ', 39, '0px', 39, ', translate: ', 39, '0 0', 39, ' }];', 10
    db '}', 10
    db 'function arrive(n) {', 10
    db '  if (n.nodeType !== 1 || n.dataset.leave !== ', 39, 'grow', 39, ' || !n.isConnected) return;', 10
    db '  n.animate(still() ? [{ opacity: 0 }, { opacity: 1 }] : growFrames(n),', 10
    db '    { duration: still() ? 120 : 220, easing: EASE });', 10
    db '}', 10
    db 'function depart(o) {', 10
    db '  const how = o.nodeType === 1 && o.dataset.leave;', 10
    db '  if (!how) return o.remove();', 10
    db '  o.dataset.gone = ', 39, 39, '; o.inert = true; o.removeAttribute(', 39, 'role', 39, '); o.removeAttribute(', 39, 'aria-live', 39, ');', 10
    db '  const f = how === ', 39, 'grow', 39, ' && !still() ? growFrames(o).reverse() : [{ opacity: 1, translate: ', 39, '0 0', 39, ' }, { opacity: 0, translate: ', 39, '0 -6px', 39, ' }];', 10
    db '  o.style.boxSizing = ', 39, 'border-box', 39, '; o.style.clipPath = ', 39, 'inset(0 -8px -8px -8px)', 39, ';', 10
    db '  o.animate(f, { duration: how === ', 39, 'grow', 39, ' ? 220 : 160, easing: EASE, fill: ', 39, 'forwards', 39, ' }).finished.then(() => o.remove(), () => o.remove());', 10
    db '}', 10
    db 'function morph(old, nu) {', 10
    db '  const a = [...old.childNodes].filter((x) => !x.dataset || !(', 39, 'gone', 39, ' in x.dataset)), b = [...nu.childNodes];', 10
    db '  const born = [];', 10
    db '  b.forEach((n, i) => {', 10
    db '    const o = a[i];', 10
    db '    if (!o) { old.append(n); return born.push(n); }', 10
    db '    if (o.nodeType !== n.nodeType || o.nodeName !== n.nodeName || o.id !== n.id || o.className !== n.className && (o.hasAttribute?.(', 39, 'data-keep', 39, ') || n.hasAttribute?.(', 39, 'data-keep', 39, ')) ||', 10
    db '      (o.dataset?.k ?? ', 39, 39, ') !== (n.dataset?.k ?? ', 39, 39, ') || (o.dataset?.leave ?? ', 39, 39, ') !== (n.dataset?.leave ?? ', 39, 39, ')) {', 10
    db '      o.before(n); depart(o); return born.push(n);', 10
    db '    }', 10
    db '    if (n.nodeType === 3) { if (o.data !== n.data) o.data = n.data; return; }', 10
    db '    if (n.nodeType !== 1) return;', 10
    db '    for (const { name } of [...o.attributes]) if (!n.hasAttribute(name)) o.removeAttribute(name);', 10
    db '    for (const { name, value } of [...n.attributes]) if (o.getAttribute(name) !== value) o.setAttribute(name, value);', 10
    db '    if (o.tagName === ', 39, 'INPUT', 39, ') {', 10
    db '      if (document.activeElement !== o && o.value !== n.getAttribute(', 39, 'value', 39, ')) o.value = n.getAttribute(', 39, 'value', 39, ') ?? ', 39, 39, ';', 10
    db '      o.checked = n.hasAttribute(', 39, 'checked', 39, '); o.disabled = n.hasAttribute(', 39, 'disabled', 39, ');', 10
    db '    }', 10
    db '    if (o.tagName === ', 39, 'BUTTON', 39, ') o.disabled = n.hasAttribute(', 39, 'disabled', 39, ');', 10
    db '    if (!o.hasAttribute(', 39, 'data-keep', 39, ')) morph(o, n);', 10
    db '  });', 10
    db '  for (let i = b.length; i < a.length; i++) depart(a[i]);', 10
    db '  born.forEach(arrive);', 10
    db '}', 10
    db 10
    db '// put(slot): where a string from the wasm goes.', 10
    db 'const SLOTS = [', 10
    db '  (s) => { const t = document.createElement(', 39, 'template', 39, '); t.innerHTML = s; morph(ui, t.content); }, // 0 overlay', 10
    db '  (s) => { $(', 39, '#live', 39, ').textContent = s; },                                // 1 screen reader', 10
    db '  (s) => { document.title = s; },                                        // 2 tab title', 10
    db '  (s) => { document.documentElement.dataset.theme = s; },                // 3 theme', 10
    db '  (s) => s ? (document.documentElement.dataset.symbols = ', 39, 39, ') : delete document.documentElement.dataset.symbols, // 4', 10
    db '  (s) => { $(', 39, '#inks', 39, ').textContent = s; },                                // 5 the inks, as CSS', 10
    db '  (s) => $(', 39, 'meta[name=theme-color]', 39, ').setAttribute(', 39, 'content', 39, ', s),         // 6', 10
    db '  (s) => { cv.className = s; },                                          // 7 cursor', 10
    db '];', 10
    db 'const ask = [() => $(', 39, '#hd', 39, ')?.offsetHeight ?? 72, () => $(', 39, '#hero', 39, ')?.offsetHeight ?? 240,', 10
    db '  () => +matchMedia(', 39, '(prefers-reduced-motion: reduce)', 39, ').matches,', 10
    db '  () => +matchMedia(', 39, '(prefers-color-scheme: light)', 39, ').matches, () => +(', 39, 'share', 39, ' in navigator)];', 10
    db 10
    db 'const k = {', 10
    db '  0: (fb, cw, ch, x, y, rw, rh) => {                                    // blit the framebuffer', 10
    db '    if (cv.width !== cw || cv.height !== ch) { cv.width = cw; cv.height = ch; cv.style.width = cw * 2 + ', 39, 'px', 39, '; cv.style.height = ch * 2 + ', 39, 'px', 39, '; }', 10
    db '    g.putImageData(new ImageData(new Uint8ClampedArray(w.m.buffer, fb, cw * ch * 4), cw, ch), 0, 0, x, y, rw, rh);', 10
    db '  },', 10
    db '  1: (slot, p, n) => SLOTS[slot](str(p, n)),', 10
    db '  2: (kp, kn, o, max) => { try { return out(localStorage.getItem(str(kp, kn)), o, max); } catch { return 0; } },', 10
    db '  3: (kp, kn, vp, vn) => { try { localStorage.setItem(str(kp, kn), str(vp, vn)); } catch {} },', 10
    db '  4: (p, n) => {                                                        // WebSocket open', 10
    db '    ws = new WebSocket((location.protocol === ', 39, 'https:', 39, ' ? ', 39, 'wss://', 39, ' : ', 39, 'ws://', 39, ') + location.host + str(p, n));', 10
    db '    ws.binaryType = ', 39, 'arraybuffer', 39, ';', 10
    db '    const me = ws;', 10
    db '    ws.onopen = () => me === ws && w.wsopen();', 10
    db '    ws.onmessage = (e) => { if (me !== ws || !(e.data instanceof ArrayBuffer)) return; const b = new Uint8Array(e.data).subarray(0, 16384); u8().set(b, IO); w.wsmsg(b.length); };', 10
    db '    ws.onclose = (e) => me === ws && (ws = null, w.wsclose(e.code));', 10
    db '  },', 10
    db '  5: (p, n) => ws?.readyState === 1 && ws.send(u8().slice(p, p + n)),', 10
    db '  6: () => { const s = ws; ws = null; s?.close(); },', 10
    db '  7: (tag, post, up, un, bp, bn) =>                                     // fetch, answered later', 10
    db '    fetch(str(up, un), post ? { method: ', 39, 'POST', 39, ', headers: { ', 39, 'content-type', 39, ': ', 39, 'application/json', 39, ' }, body: str(bp, bn) } : {})', 10
    db '      .then(async (r) => w.fetched(tag, r.status, out(await r.text())), () => w.fetched(tag, 0, 0)),', 10
    db '  8: (p, n) => navigator.clipboard?.writeText(str(p, n)).catch(() => {}),', 10
    db '  9: (tp, tn, up, un) => navigator.share?.({ title: str(tp, tn), url: str(up, un) }).catch(() => {}),', 10
    db '  10: (p, n) => history.pushState(null, ', 39, 39, ', str(p, n)),', 10
    db '  11: (which, o, max) => out([location.pathname, location.search, location.origin][which], o, max),', 10
    db '  12: () => performance.now(),', 10
    db '  13: () => Date.now(),', 10
    db '  14: (p, n) => crypto.getRandomValues(u8().subarray(p, p + n)),', 10
    db '  15: (op, kp, kn, light) => {                                          // Turnstile: 0 render, 1 reset, 2 remove', 10
    db '    if (op === 1) return tsId !== null && window.turnstile?.reset(tsId);', 10
    db '    if (op === 2) { if (tsId !== null) window.turnstile?.remove(tsId); return (tsId = null); }', 10
    db '    tsKey = str(kp, kn);', 10
    db '    tsLoad ??= new Promise((ok, no) => { const s = document.createElement(', 39, 'script', 39, '); s.src = ', 39, 'https://challenges.cloudflare.com/turnstile/v0/api.js?render=explicit', 39, '; s.onload = ok; s.onerror = () => { tsLoad = null; no(); }; document.head.append(s); });', 10
    db '    tsLoad.then(() => { const el = $(', 39, '#cap', 39, '); if (!el || tsId !== null) return;', 10
    db '      tsId = turnstile.render(el, { sitekey: tsKey, theme: light ? ', 39, 'light', 39, ' : ', 39, 'dark', 39, ', appearance: ', 39, 'interaction-only', 39, ', ', 39, 'refresh-expired', 39, ': ', 39, 'auto', 39, ',', 10
    db '        callback: (t) => w.token(out(t)), ', 39, 'expired-callback', 39, ': () => w.token(0) }); }, (e) => console.error(e));', 10
    db '  },', 10
    db '  16: (p, n) => console.log(str(p, n)),', 10
    db '  17: (a, sel) => { const el = $(`[data-a="${a}"]`); if (!el) return; el.focus(); sel ? el.select() : el.setSelectionRange?.(el.value.length, el.value.length); },', 10
    db '  18: (i) => ask[i](),', 10
    db '};', 10
    db 10
    db 'const { instance } = await WebAssembly.instantiateStreaming(fetch(', 39, '/client.wasm', 39, '), { k });', 10
    db 'w = instance.exports;', 10
    db 10
    db '// ---- interrupts: the browser', 39, 's events, handed to the wasm ----', 10
    db 'const size = () => w.resize(innerWidth, innerHeight);', 10
    db 'size(); addEventListener(', 39, 'resize', 39, ', size);', 10
    db 'matchMedia(', 39, '(prefers-color-scheme: light)', 39, ').addEventListener(', 39, 'change', 39, ', (e) => w.scheme(+e.matches));', 10
    db 'addEventListener(', 39, 'popstate', 39, ', () => w.route());', 10
    db 'cv.addEventListener(', 39, 'pointermove', 39, ', (e) => w.pmove(e.offsetX, e.offsetY));', 10
    db 'cv.addEventListener(', 39, 'pointerleave', 39, ', (e) => w.pleave(+(e.pointerType === ', 39, 'mouse', 39, ')));', 10
    db 'cv.addEventListener(', 39, 'pointerup', 39, ', (e) => w.pup(e.offsetX, e.button, +(e.pointerType === ', 39, 'mouse', 39, ')));', 10
    db 'document.addEventListener(', 39, 'keydown', 39, ', (e) => {', 10
    db '  const t = e.target, typing = t.tagName === ', 39, 'INPUT', 39, ';', 10
    db '  if (!typing && t !== cv && t !== document.body) return;', 10
    db '  if (w.key(typing ? aOf(t) : -1, out(e.key))) e.preventDefault();', 10
    db '});', 10
    db 'ui.addEventListener(', 39, 'input', 39, ', (e) => w.input(aOf(e.target), out(e.target.value)));', 10
    db 'ui.addEventListener(', 39, 'click', 39, ', (e) => { const a = aOf(e.target); if (a >= 0 && w.click(a)) e.preventDefault(); });', 10
    db 'w.init();', 10
    db 'const tick = (t) => { w.frame(t); requestAnimationFrame(tick); };', 10
    db 'requestAnimationFrame(tick);', 10
    db '</script>', 10
    db '</body>', 10
    db '</html>', 10
