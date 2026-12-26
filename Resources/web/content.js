// Tern page helper. Runs in Tern's own isolated JavaScript world (pages cannot see it or its messages).
// Password capture & autofill, media state, and the compact page model used by the AI tools.
(() => {
  if (window.__tern) return;
  const post = (m) => { try { webkit.messageHandlers.tern.postMessage(m); } catch (e) { /* no handler */ } };
  const isTop = window.top === window;

  const visible = (el) => {
    if (!el || !el.isConnected) return false;
    const r = el.getBoundingClientRect();
    if (r.width < 1 && r.height < 1) return false;
    const s = getComputedStyle(el);
    return s.visibility !== 'hidden' && s.display !== 'none' && +s.opacity !== 0;
  };
  const clean = (s, n = 80) => { s = String(s || '').replace(/\s+/g, ' ').trim(); return s.length > n ? s.slice(0, n - 1) + '…' : s; };
  const setValue = (el, v) => {
    const proto = el instanceof HTMLTextAreaElement ? HTMLTextAreaElement.prototype : el instanceof HTMLSelectElement ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
    const setter = Object.getOwnPropertyDescriptor(proto, 'value')?.set;
    if (setter) setter.call(el, v); else el.value = v;
    el.dispatchEvent(new Event('input', { bubbles: true }));
    el.dispatchEvent(new Event('change', { bubbles: true }));
  };

  // ---------------- passwords ----------------
  const TEXTY = /^(text|email|tel|search|url|)$/i;
  const pwFields = (root = document) => [...root.querySelectorAll('input[type=password]')].filter(visible);
  const userFieldFor = (pw) => {
    const scope = pw.form || pw.closest('form, [role=form], main, body') || document.body;
    const inputs = [...scope.querySelectorAll('input')].filter((i) => visible(i) && TEXTY.test(i.type) && i !== pw);
    const before = inputs.filter((i) => i.compareDocumentPosition(pw) & Node.DOCUMENT_POSITION_FOLLOWING);
    const named = before.filter((i) => /user|email|login|account|phone|id/i.test(`${i.autocomplete} ${i.name} ${i.id} ${i.type}`));
    return named[named.length - 1] || before[before.length - 1] || null;
  };
  const otpField = () => [...document.querySelectorAll('input')].find((i) => visible(i) && !i.value && (i.autocomplete === 'one-time-code' ||
    (/otp|totp|2fa|mfa|one.?time|verif|authenticat|security.?code|\bcode\b|pin/i.test(`${i.name} ${i.id} ${i.placeholder} ${i.getAttribute('aria-label') || ''}`) &&
     (/numeric|tel|text/.test(i.inputMode || i.type)) && (!i.maxLength || i.maxLength < 0 || (i.maxLength >= 4 && i.maxLength <= 10)))));

  let lastSent = '';
  const capture = (pw) => {
    if (!pw || !pw.value) return;
    const u = userFieldFor(pw);
    const key = (u?.value || '') + '\u0000' + pw.value;
    if (key === lastSent) return;
    lastSent = key;
    post({ type: 'credential', username: u?.value || '', password: pw.value });
  };
  const captureFrom = (el) => {
    const scope = el?.form || el?.closest?.('form') || document;
    const pws = pwFields(scope).filter((p) => p.value);
    if (pws.length) capture(pws[pws.length - 1]);
    else if (scope !== document) {
      const u = [...scope.querySelectorAll('input')].find((i) => visible(i) && TEXTY.test(i.type) && i.value && /user|email|login|account|identifier/i.test(`${i.autocomplete} ${i.name} ${i.id} ${i.type}`));
      if (u) post({ type: 'username', username: u.value });
    }
  };
  document.addEventListener('submit', (e) => captureFrom(e.target), true);
  document.addEventListener('click', (e) => {
    const b = e.target?.closest?.('button, input[type=submit], input[type=button], [role=button]');
    if (b) captureFrom(b);
  }, true);
  document.addEventListener('keydown', (e) => { if (e.key === 'Enter' && e.target?.tagName === 'INPUT') captureFrom(e.target); }, true);

  let reported = '';
  const scan = () => {
    const pw = pwFields().length > 0, otp = !!otpField();
    const k = `${pw}${otp}`;
    if (k !== reported && (pw || otp)) post({ type: 'login', password: pw, otp });
    reported = k;
  };
  let scanT = 0;
  const scanSoon = () => { clearTimeout(scanT); scanT = setTimeout(scan, 400); };
  new MutationObserver(scanSoon).observe(document, { childList: true, subtree: true });
  document.addEventListener('DOMContentLoaded', scanSoon);
  window.addEventListener('load', scanSoon);

  const fill = (username, password) => {
    const pws = pwFields();
    let n = 0;
    if (pws.length) {
      const pw = pws[0];
      const u = userFieldFor(pw);
      if (u && username && (!u.value || u.value === username)) { setValue(u, username); n++; }
      if (password) { setValue(pw, password); n++; }
      pw.focus();
    } else if (username) {
      const u = [...document.querySelectorAll('input')].find((i) => visible(i) && TEXTY.test(i.type) && !i.value && /user|email|login|account|identifier/i.test(`${i.autocomplete} ${i.name} ${i.id} ${i.type}`));
      if (u) { setValue(u, username); n++; }
    }
    return n;
  };
  const fillOTP = (code) => {
    const f = otpField();
    if (!f) return 0;
    // split boxes (one digit each)
    const boxes = [...(f.form || f.parentElement?.parentElement || document).querySelectorAll('input')].filter((i) => visible(i) && i.maxLength === 1);
    if (boxes.length >= code.length) { boxes.slice(0, code.length).forEach((b, i) => setValue(b, code[i])); return code.length; }
    setValue(f, code); f.focus();
    return 1;
  };

  // ---------------- media + icon ----------------
  let playing = false;
  const media = () => {
    const now = [...document.querySelectorAll('video, audio')].some((m) => !m.paused && !m.muted && m.currentTime > 0);
    if (now !== playing) { playing = now; post({ type: 'media', playing }); }
  };
  // The video to float: the one playing, else the largest that has a picture.
  const pip = async () => {
    const vs = [...document.querySelectorAll('video')];
    const mode = (v) => v.webkitPresentationMode;
    const out = vs.find((v) => mode(v) === 'picture-in-picture');
    if (out) { out.webkitSetPresentationMode('inline'); return true; }
    const area = (v) => { const r = v.getBoundingClientRect(); return r.width * r.height; };
    const v = vs.filter((x) => x.videoWidth > 0 && area(x) > 0 && x.webkitSupportsPresentationMode?.('picture-in-picture')).sort((a, b) => (b.paused ? 0 : 1) - (a.paused ? 0 : 1) || area(b) - area(a))[0];
    if (!v) return false;
    v.webkitSetPresentationMode('picture-in-picture');
    return true;
  };
  // A video that just started is still at 0 s for a moment, so look again a little later.
  ['play', 'playing', 'pause', 'ended', 'emptied', 'volumechange'].forEach((ev) => document.addEventListener(ev, () => { setTimeout(media, 50); setTimeout(media, 700); }, true));
  document.addEventListener('webkitpresentationmodechanged', (e) => post({ type: 'pip', on: e.target.webkitPresentationMode === 'picture-in-picture' }), true);
  const icon = () => {
    if (!isTop) return;
    const links = [...document.querySelectorAll('link[rel~="icon"], link[rel="shortcut icon"], link[rel="apple-touch-icon"]')];
    const best = links.sort((a, b) => (parseInt(b.sizes?.value) || 16) - (parseInt(a.sizes?.value) || 16)).find((l) => !/\.svg/.test(l.href) && (parseInt(l.sizes?.value) || 16) <= 64) || links[0];
    const href = best ? best.href : new URL('/favicon.ico', location.href).href;
    // Fetch it here, with the page's own connection: internal sites with a company certificate (or behind a login)
    // fail when Tern downloads the icon by itself, and showed a letter instead.
    fetch(href, { credentials: 'include' }).then((r) => (r.ok ? r.blob() : null)).then((b) => {
      if (!b || b.size > 512 * 1024 || !/^image\//.test(b.type || 'image/')) return post({ type: 'icon', href });
      const fr = new FileReader();
      fr.onload = () => post({ type: 'icon', href, data: String(fr.result) });
      fr.readAsDataURL(b);
    }).catch(() => post({ type: 'icon', href }));
  };
  window.addEventListener('load', () => setTimeout(icon, 300));

  // ---------------- reader view ----------------
  // Several long paragraphs that aren't inside a list of links: worth offering the reader.
  const looksLikeArticle = () => {
    let chars = 0, n = 0;
    for (const p of document.querySelectorAll('p')) {
      const len = p.textContent.trim().length;
      if (len < 120 || p.closest('li, nav, footer, aside, form')) continue;
      n++; chars += len;
      if (n >= 4 && chars > 1200) return true;
    }
    return false;
  };
  if (isTop && /^https?:/.test(location.protocol)) {
    window.addEventListener('load', () => setTimeout(() => { if (looksLikeArticle()) post({ type: 'article' }); }, 500));
  }
  const READER_CSS = [
    ':host { all: initial; }',
    '.r { position: fixed; inset: 0; overflow-y: auto; background: var(--bg); color: var(--fg); font: var(--size)/1.7 -apple-system-ui-serif, ui-serif, Georgia, "Thonburi", serif; -webkit-font-smoothing: antialiased; --bg: #fff; --fg: #1d1d1f; --dim: #6e6e73; --line: #e3e3e6; --link: #0a66c2; --soft: #f5f5f7; }',
    '.r.sepia { --bg: #f8f1e3; --fg: #3d3226; --dim: #7d6d58; --line: #e4d8c0; --link: #8a4b08; --soft: #f0e6d2; }',
    '.r.dark { --bg: #1c1c1e; --fg: #e4e4e6; --dim: #9a9aa0; --line: #38383a; --link: #6cb4ff; --soft: #2a2a2d; color-scheme: dark; }',
    'main { max-width: 680px; margin: 0 auto; padding: 72px 24px 120px; overflow-wrap: break-word; }',
    'header { font-family: system-ui, sans-serif; margin-bottom: 1.6em; padding-bottom: 1em; border-bottom: 1px solid var(--line); }',
    'header h1 { font-size: 1.75em; line-height: 1.25; margin: .2em 0 .4em; letter-spacing: -.01em; }',
    'header div { color: var(--dim); font-size: 14px; }',
    'h1, h2, h3, h4 { font-family: system-ui, sans-serif; line-height: 1.3; margin: 1.6em 0 .5em; } h2 { font-size: 1.35em; } h3 { font-size: 1.15em; }',
    'p { margin: 0 0 1.1em; } a { color: var(--link); } li { margin: .3em 0; }',
    'img, video, svg, iframe { max-width: 100%; height: auto; border-radius: 8px; } iframe { aspect-ratio: 16/9; width: 100%; border: 0; }',
    'figure { margin: 1.6em 0; } figcaption { font: 13px/1.5 system-ui, sans-serif; color: var(--dim); margin-top: .5em; }',
    'pre { background: var(--soft); padding: 14px 16px; border-radius: 8px; overflow-x: auto; font-size: .78em; line-height: 1.55; } code { font-family: ui-monospace, Menlo, monospace; font-size: .88em; } pre code { font-size: 1em; }',
    'blockquote { margin: 1.4em 0; padding-left: 1em; border-left: 3px solid var(--line); color: var(--dim); }',
    'table { border-collapse: collapse; display: block; overflow-x: auto; font-size: .85em; } td, th { border: 1px solid var(--line); padding: 6px 10px; text-align: left; } hr { border: 0; border-top: 1px solid var(--line); }',
    'nav { position: fixed; top: 14px; right: 18px; display: flex; gap: 2px; padding: 4px; border-radius: 10px; background: var(--soft); border: 1px solid var(--line); font: 13px system-ui, sans-serif; z-index: 1; }',
    'nav button { all: unset; box-sizing: border-box; min-width: 30px; height: 28px; padding: 0 8px; text-align: center; border-radius: 7px; cursor: pointer; color: var(--fg); } nav button:hover, nav button[aria-pressed=true] { background: var(--line); } nav button:focus-visible { outline: 2px solid var(--link); }',
    '@media (max-width: 440px) { nav [data-theme] { display: none; } }',
    '@media print { nav { display: none; } .r { position: static; overflow: visible; } }',
  ];
  let readerHost = null;
  const closeReader = () => {
    if (!readerHost) return;
    readerHost.host.remove(); document.documentElement.style.overflow = readerHost.overflow;
    document.removeEventListener('keydown', readerHost.key, true);
    readerHost = null;
    post({ type: 'reader', open: false });
  };
  const reader = ({ size = 19, theme = 'auto' } = {}) => {
    if (readerHost) { closeReader(); return { open: false }; }
    const doc = document.cloneNode(true);
    const art = new Readability(doc, { charThreshold: 300 }).parse();
    if (!art || (art.textContent || '').trim().length < 200) throw new Error('There is no article on this page to show in the reader.');
    const host = document.createElement('tern-reader');
    host.style.cssText = 'all: initial !important; position: fixed !important; inset: 0 !important; z-index: 2147483647 !important; display: block !important;';
    const root = host.attachShadow({ mode: 'closed' });
    const el = (tag, text, parent, cls) => { const e = document.createElement(tag); if (text) e.textContent = text; if (cls) e.className = cls; parent?.append(e); return e; };
    const style = el('style', '', root);
    const box = el('div', '', root, 'r'); box.tabIndex = -1;
    const bar = el('nav', '', box), main = el('main', '', box), head = el('header', '', main);
    el('div', location.hostname.replace(/^www\./, ''), head);
    el('h1', art.title || document.title, head);
    // Thai has no spaces between words, so time it by letters: about 1,000 a minute.
    const mins = Math.max(1, Math.round((art.textContent || '').trim().length / 1000));
    el('div', [art.byline, `${mins} min read`].filter(Boolean).join(' · '), head);
    const body = new DOMParser().parseFromString(art.content, 'text/html').body;
    body.querySelectorAll('script, style, link, meta, base, form, input, button, object, embed').forEach((n) => n.remove());
    body.querySelectorAll('iframe').forEach((n) => { if (!/^https:\/\/(www\.)?(youtube(-nocookie)?\.com\/embed|player\.vimeo\.com)\//.test(n.src)) n.remove(); });
    body.querySelectorAll('*').forEach((n) => [...n.attributes].forEach((a) => {
      if (/^on|^style$|^class$|^id$|^srcdoc$/i.test(a.name) || (/^(href|src|xlink:href)$/i.test(a.name) && /^\s*(javascript|vbscript):/i.test(a.value))) n.removeAttribute(a.name);
    }));
    body.querySelectorAll('img[loading]').forEach((n) => n.removeAttribute('loading'));
    main.append(...[...body.childNodes].map((n) => document.adoptNode(n)));
    const themes = ['auto', 'light', 'sepia', 'dark'], names = { auto: 'Auto', light: 'Light', sepia: 'Sepia', dark: 'Dark' };
    const show = () => {
      const t = theme === 'auto' ? (matchMedia('(prefers-color-scheme: dark)').matches ? 'dark' : 'light') : theme;
      box.className = 'r ' + t; box.style.setProperty('--size', size + 'px');
      bar.querySelectorAll('[data-theme]').forEach((b) => b.setAttribute('aria-pressed', String(b.dataset.theme === theme)));
    };
    const btn = (text, label, fn) => { const b = el('button', text, bar); b.setAttribute('aria-label', label); b.title = label; b.addEventListener('click', () => { fn(); show(); if (readerHost) post({ type: 'reader', open: true, size, theme }); }); return b; };
    btn('A−', 'Smaller text', () => { size = Math.max(14, size - 1); });
    btn('A+', 'Larger text', () => { size = Math.min(30, size + 1); });
    themes.forEach((t) => { btn(names[t], `${names[t]} colors`, () => { theme = t; }).dataset.theme = t; });
    btn('✕', 'Close reader (Esc)', closeReader);
    const key = (e) => { if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); closeReader(); } };
    readerHost = { host, key, overflow: document.documentElement.style.overflow };
    document.documentElement.append(host);
    READER_CSS.forEach((r) => r.split(/(?<=\}) /).forEach((x) => { try { style.sheet.insertRule(x, style.sheet.cssRules.length); } catch (e) { /* rule this WebKit doesn't know */ } }));
    document.documentElement.style.overflow = 'hidden';
    document.addEventListener('keydown', key, true);
    show(); box.focus();
    post({ type: 'reader', open: true });
    return { open: true, chars: art.textContent.length };
  };

  // ---------------- page model for AI tools ----------------
  const refs = new Map();        // e12 → element
  const ids = new WeakMap();     // element → e12
  let nextRef = 1;
  const refOf = (el) => { let r = ids.get(el); if (!r) { r = 'e' + nextRef++; ids.set(el, r); } refs.set(r, el); return r; };
  const byRef = (r) => { const el = refs.get(String(r || '').trim()); if (!el || !el.isConnected) throw new Error(`Element ${r} is gone — take a new page_snapshot`); return el; };

  const INTERACTIVE = 'a[href], button, input:not([type=hidden]), textarea, select, summary, [role=button], [role=link], [role=checkbox], [role=radio], [role=tab], [role=menuitem], [role=switch], [role=combobox], [role=textbox], [role=option], [contenteditable=""], [contenteditable=true]';
  const labelOf = (el) => {
    const a = el.getAttribute('aria-label'); if (a) return a;
    const lb = el.getAttribute('aria-labelledby');
    if (lb) { const t = lb.split(/\s+/).map((id) => document.getElementById(id)?.innerText || '').join(' '); if (t.trim()) return t; }
    if (el.id) { const l = document.querySelector(`label[for="${CSS.escape(el.id)}"]`); if (l?.innerText.trim()) return l.innerText; }
    const wrap = el.closest('label'); if (wrap && wrap !== el && wrap.innerText.trim()) return wrap.innerText;
    if (el.placeholder) return el.placeholder;
    if (el.tagName === 'INPUT' && /submit|button|reset/.test(el.type)) return el.value;
    const text = (el.tagName !== 'INPUT' && el.tagName !== 'SELECT' && el.tagName !== 'TEXTAREA') ? (el.innerText || '').trim() : '';
    if (text) return text;
    const img = el.querySelector?.('img[alt]'); if (img?.alt) return img.alt;
    return el.title || el.getAttribute('name') || el.textContent || '';
  };
  const roleOf = (el) => {
    const r = el.getAttribute('role'); if (r) return r;
    const t = el.tagName;
    if (t === 'A') return 'link';
    if (t === 'BUTTON' || t === 'SUMMARY') return 'button';
    if (t === 'SELECT') return 'select';
    if (t === 'TEXTAREA') return 'textbox';
    if (t === 'INPUT') {
      const ty = (el.type || 'text').toLowerCase();
      if (/submit|button|reset|image/.test(ty)) return 'button';
      if (ty === 'checkbox' || ty === 'radio') return ty;
      if (ty === 'password') return 'password';
      if (TEXTY.test(ty)) return ty === 'search' ? 'searchbox' : 'textbox';
      return ty;
    }
    if (el.isContentEditable) return 'textbox';
    return t.toLowerCase();
  };
  const shortHref = (a) => {
    try {
      const u = new URL(a.href, location.href);
      if (u.protocol === 'javascript:') return '';
      if (u.origin === location.origin && u.pathname === location.pathname && u.search === location.search && u.hash) return u.hash;
      const s = u.origin === location.origin ? u.pathname + u.search : u.host + u.pathname;
      return clean(s, 60);
    } catch (e) { return ''; }
  };
  const inView = (el) => { const r = el.getBoundingClientRect(); return r.bottom > 0 && r.right > 0 && r.top < innerHeight && r.left < innerWidth; };

  // Things a person would see as clickable but that have no role: game tiles, image grids, cards with a click handler.
  const EXTRA = '[onclick], [tabindex]:not([tabindex="-1"]), canvas, iframe, video';
  const pointer = (el) => { try { return getComputedStyle(el).cursor === 'pointer'; } catch (e) { return false; } };
  const extraClickable = (el, budget) => {
    if (el.matches(EXTRA)) return !el.parentElement?.closest(INTERACTIVE);
    if (budget.n-- <= 0 || !pointer(el)) return false;
    // only the outermost pointer element, and not inside a link or button
    return !(el.parentElement && pointer(el.parentElement)) && !el.parentElement?.closest(INTERACTIVE);
  };
  const looks = (el) => {
    const t = el.tagName;
    if (t === 'CANVAS' || t === 'VIDEO') { const r = el.getBoundingClientRect(); return `${Math.round(r.width)}×${Math.round(r.height)}`; }
    if (t === 'IFRAME') return el.title || el.name || (el.src ? shortHrefOf(el.src) : '');
    const l = labelOf(el); if (clean(l)) return l;
    const img = t === 'IMG' ? el : el.querySelector('img, svg title');
    if (img?.tagName === 'IMG') return img.alt || 'image ' + (img.currentSrc || img.src || '').split('/').pop().split('?')[0].slice(0, 40);
    const bg = getComputedStyle(el).backgroundImage;
    if (bg && bg !== 'none') return 'image ' + (bg.match(/url\("?([^")]*)/)?.[1] || '').split('/').pop().slice(0, 40);
    return '';
  };
  const shortHrefOf = (h) => { try { const u = new URL(h, location.href); return u.host + u.pathname; } catch (e) { return ''; } };

  function snapshot({ viewportOnly = false, maxItems = 120 } = {}) {
    const budget = { n: 6000 };
    const els = [];
    for (const el of document.body ? document.body.querySelectorAll('*') : []) {
      if (el.matches(INTERACTIVE) || /^H[123]$/.test(el.tagName) || extraClickable(el, budget)) els.push(el);
    }
    const lines = [];
    let more = 0, offscreen = 0;
    for (const el of els) {
      if (!visible(el)) continue;
      if (el.closest('[aria-hidden=true]')) continue;
      const iv = inView(el);
      if (viewportOnly && !iv) { offscreen++; continue; }
      if (lines.length >= maxItems) { more++; continue; }
      const t = el.tagName;
      if (/^H[123]$/.test(t)) { const tx = clean(el.innerText, 90); if (tx) lines.push('#'.repeat(+t[1]) + ' ' + tx); continue; }
      const extra = !el.matches(INTERACTIVE);
      const role = extra ? ({ CANVAS: 'canvas', IFRAME: 'iframe', VIDEO: 'video', IMG: 'image' }[el.tagName] || el.getAttribute('role') || 'clickable') : roleOf(el);
      let s = `${refOf(el)} ${role} "${clean(extra ? looks(el) : labelOf(el), 70)}"`;
      if (role === 'canvas') s += ' (inside: screenshot + mouse_click)';
      if (role === 'iframe') s += ' (its text: page_read · to act inside: screenshot + mouse_click)';
      if (role === 'link') { const h = shortHref(el); if (h) s += ' → ' + h; }
      else if (role === 'checkbox' || role === 'radio' || role === 'switch') s += (el.checked || el.getAttribute('aria-checked') === 'true') ? ' [x]' : ' [ ]';
      else if (role === 'select') s += ` = "${clean(el.selectedOptions?.[0]?.text, 40)}"`;
      else if (role === 'password') s += el.value ? ' (filled)' : '';
      else if (/textbox|searchbox|email|tel|url|number|date/.test(role) && 'value' in el) s += el.value ? ` = "${clean(el.value, 40)}"` : '';
      if (el.disabled || el.getAttribute('aria-disabled') === 'true') s += ' (disabled)';
      if (!viewportOnly && !iv) s += ' ·';
      lines.push(s);
    }
    const head = `${clean(document.title, 100)} — ${location.href}\nscroll ${Math.round(scrollY)}/${Math.max(0, document.documentElement.scrollHeight - innerHeight)} px${viewportOnly ? '' : '  (· = off screen)'}`;
    const tail = more ? `\n… ${more} more items (scroll and use viewport_only, or page_find)` : viewportOnly && offscreen ? `\n(${offscreen} items off screen)` : '';
    return head + '\n' + lines.join('\n') + tail;
  }

  function find({ text }) {
    const q = String(text || '').toLowerCase();
    if (!q) throw new Error('Give text to find');
    const out = [];
    const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    let n;
    while ((n = walker.nextNode()) && out.length < 12) {
      const v = n.nodeValue; const i = v.toLowerCase().indexOf(q);
      if (i < 0 || !n.parentElement || !visible(n.parentElement)) continue;
      const host = n.parentElement.closest(INTERACTIVE) || n.parentElement;
      const snip = clean(v.slice(Math.max(0, i - 50), i + q.length + 50), 130);
      out.push(`${refOf(host)} ${roleOf(host)}: "${snip}"`);
    }
    return out.length ? out.join('\n') : `No "${text}" on the page.`;
  }

  const findClickable = (text) => {
    const q = clean(text).toLowerCase();
    const cands = [...document.querySelectorAll(INTERACTIVE)].filter(visible);
    return cands.find((el) => clean(labelOf(el)).toLowerCase() === q) || cands.find((el) => clean(labelOf(el)).toLowerCase().includes(q));
  };

  function click({ ref, text }) {
    const el = ref ? byRef(ref) : findClickable(text || '');
    if (!el) throw new Error(`Nothing clickable with text "${text}"`);
    el.scrollIntoView({ block: 'center', inline: 'center' });
    const r = el.getBoundingClientRect();
    const o = { bubbles: true, cancelable: true, view: window, clientX: r.left + r.width / 2, clientY: r.top + r.height / 2 };
    el.dispatchEvent(new PointerEvent('pointerdown', o)); el.dispatchEvent(new MouseEvent('mousedown', o));
    el.focus?.();
    el.dispatchEvent(new PointerEvent('pointerup', o)); el.dispatchEvent(new MouseEvent('mouseup', o));
    el.click();
    return `clicked ${refOf(el)} ${roleOf(el)} "${clean(labelOf(el), 60)}"`;
  }

  const keyEv = (el, key, type) => {
    const codes = { Enter: 13, Escape: 27, Tab: 9, Backspace: 8, ArrowDown: 40, ArrowUp: 38, ArrowLeft: 37, ArrowRight: 39, Space: 32, ' ': 32 };
    el.dispatchEvent(new KeyboardEvent(type, { key, code: key.length === 1 ? 'Key' + key.toUpperCase() : key, keyCode: codes[key] || key.charCodeAt(0), which: codes[key] || 0, bubbles: true, cancelable: true }));
  };
  function press({ key, ref }) {
    const el = ref ? byRef(ref) : (document.activeElement || document.body);
    keyEv(el, key, 'keydown'); keyEv(el, key, 'keypress'); keyEv(el, key, 'keyup');
    if (key === 'Enter' && el.form && el.tagName === 'INPUT') el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit();
    return `pressed ${key}`;
  }

  // Code editors (GitLab / GitHub file editors, Monaco, CodeMirror, Ace) keep their text in their own model, not in a
  // field: setting a value does nothing and typing gets auto-indented. Tern pastes into them instead (see Automation).
  const EDITOR = '.monaco-editor, .cm-editor, .CodeMirror, .ace_editor';
  const editorOf = (el) => el.closest(EDITOR) || (el.querySelector && el.querySelector(EDITOR));
  function editorInput(ed) {
    return ed.querySelector('.native-edit-context, textarea.inputarea, .inputarea, .cm-content, .CodeMirror textarea, .ace_text-input, textarea, [contenteditable="true"]') || ed;
  }
  // Rich-text boxes (Draft.js, Lexical, ProseMirror, Slate: TikTok captions, Facebook posts, chat boxes) keep their text in
  // their own state too: execCommand text shows up but the app never sees it. Tern pastes into them (see RichPaste).
  const richHost = (el) => {
    if (!el) return null;
    if (el.isContentEditable) { let h = el; while (h.parentElement && h.parentElement.isContentEditable) h = h.parentElement; return h; }
    return el.querySelector && el.querySelector('[contenteditable="true"], [contenteditable=""], [contenteditable="plaintext-only"]');
  };
  function richText({ ref }) { const h = richHost(byRef(ref)); return h ? h.innerText : ''; }
  function focusEditor({ ref }) {
    const el = byRef(ref), ed = editorOf(el);
    if (!ed) return { editor: false, rich: !!richHost(el) };
    ed.scrollIntoView({ block: 'center' });
    const box = ed.getBoundingClientRect();
    const inp = editorInput(ed);
    inp.focus();
    const kind = ed.matches('.monaco-editor') ? 'Monaco' : ed.matches('.cm-editor') ? 'CodeMirror 6' : ed.matches('.CodeMirror') ? 'CodeMirror' : 'Ace';
    const text = ed.matches('.CodeMirror') && ed.CodeMirror ? ed.CodeMirror.getValue() : (ed.querySelector('.view-lines, .cm-content, .CodeMirror-code, .ace_text-layer') || ed).innerText;
    return { editor: true, kind, focused: document.activeElement === inp || ed.contains(document.activeElement), x: box.left + 40, y: box.top + 20, vw: innerWidth, empty: !text.trim() };
  }
  function editorText({ ref }) {
    const ed = editorOf(byRef(ref));
    if (!ed) return '';
    return (ed.querySelector('.view-lines, .cm-content, .CodeMirror-code, .ace_text-layer') || ed).innerText;
  }

  function type({ ref, text, submit, append }) {
    const el = richHost(byRef(ref)) || byRef(ref);
    el.scrollIntoView({ block: 'center' });
    el.focus();
    if (el.isContentEditable) {
      if (!append) { document.execCommand('selectAll'); document.execCommand('delete'); }
      document.execCommand('insertText', false, text);
    } else {
      setValue(el, (append ? el.value : '') + text);
    }
    if (submit) press({ key: 'Enter', ref });
    return `typed into ${ref}${submit ? ' and pressed Enter' : ''}`;
  }

  // For real mouse / key events (Mouse & keyboard mode): where an element is, and what is under a point.
  function rectOf({ ref, text }) {
    const el = ref ? byRef(ref) : findClickable(text || '');
    if (!el) throw new Error(`Nothing clickable with text "${text}"`);
    let r = el.getBoundingClientRect();
    if (r.top < 0 || r.left < 0 || r.bottom > innerHeight || r.right > innerWidth) { el.scrollIntoView({ block: 'center', inline: 'center' }); r = el.getBoundingClientRect(); }
    const cx = Math.min(Math.max(r.left + r.width / 2, 1), innerWidth - 1), cy = Math.min(Math.max(r.top + r.height / 2, 1), innerHeight - 1);
    let top = document.elementFromPoint(cx, cy);
    // A see-through layer over the target (a click catcher, an overlay stuck mid-fade) would take the real click.
    // Let clicks pass through it for this one click; uncover() puts it back.
    const hits = (t) => !t || t === el || el.contains(t) || t.contains(el);
    for (let i = 0; i < 6 && !hits(top) && seeThrough(top); i++) {
      top.setAttribute('data-tern-through', top.style.pointerEvents || '');
      top.style.setProperty('pointer-events', 'none', 'important');
      top = document.elementFromPoint(cx, cy);
    }
    const through = document.querySelectorAll('[data-tern-through]').length;
    const covered = top && top !== el && !el.contains(top) && !top.contains(el) ? `${roleOf(top)} "${clean(labelOf(top) || looks(top), 40)}"` : '';
    return { x: cx, y: cy, l: r.left, t: r.top, w: r.width, h: r.height, vw: innerWidth, ref: refOf(el), what: `${roleOf(el)} "${clean(labelOf(el) || looks(el), 60)}"`, covered, through };
  }
  function seeThrough(e) {
    if (e === document.body || e === document.documentElement || e.tagName === 'IFRAME' || e.tagName === 'CANVAS' || e.tagName === 'VIDEO' || e.tagName === 'IMG') return false;
    const cs = getComputedStyle(e);
    if (parseFloat(cs.opacity) < 0.05) return true;
    const clear = (c) => !c || c === 'transparent' || /rgba\(.*,\s*0(\.0+)?\)$/.test(c);
    if (!clear(cs.backgroundColor) || cs.backgroundImage !== 'none' || cs.backdropFilter && cs.backdropFilter !== 'none') return false;
    return !clean(e.innerText || '') && !e.querySelector('img, svg, canvas, video');
  }
  function uncover() {
    document.querySelectorAll('[data-tern-through]').forEach((e) => {
      const was = e.getAttribute('data-tern-through'); e.removeAttribute('data-tern-through');
      if (was) e.style.pointerEvents = was; else e.style.removeProperty('pointer-events');
    });
    return true;
  }
  // upload_file: the <input type=file> behind a ref (the input itself, inside it, or near it), marked so the page world can click it.
  function fileTarget({ ref, mark }) {
    const isFile = (e) => e && e.tagName === 'INPUT' && e.type === 'file';
    let el = ref ? byRef(ref) : null, inp = null;
    if (isFile(el)) inp = el;
    else if (el) {
      if (el.tagName === 'LABEL' && isFile(el.control)) inp = el.control;
      for (let a = el; !inp && a && a !== document.documentElement; a = a.parentElement) inp = a.querySelector('input[type=file]');
    }
    if (!inp) {
      // No ref: prefer the file field inside the newest open dialog (Facebook's post box), else the first one.
      const all = Array.from(document.querySelectorAll('input[type=file]'));
      const inDialog = all.filter((i) => i.closest('[role=dialog],dialog[open],[aria-modal=true]'));
      inp = inDialog[inDialog.length - 1] || all[0] || null;
    }
    if (!inp) return { found: false };
    document.querySelectorAll('[data-tern-upload]').forEach((x) => x.removeAttribute('data-tern-upload'));
    inp.setAttribute('data-tern-upload', mark);
    return { found: true, multiple: inp.multiple, accept: inp.accept || '', before: inp.files ? inp.files.length : 0 };
  }
  function fileCount({ mark }) {
    const inp = document.querySelector(`[data-tern-upload="${mark}"]`);
    return inp && inp.files ? Array.from(inp.files).map((f) => `${f.name} (${Math.round(f.size / 1024)} KB)`) : [];
  }
  function at({ x, y }) {
    const el = document.elementFromPoint(x, y);
    if (!el) return 'nothing (outside the page)';
    if (el.tagName === 'IFRAME') return `iframe "${clean(looks(el), 50)}"`;
    const host = el.closest(INTERACTIVE) || el;
    if (host === document.body || host === document.documentElement) return 'the page background';
    return `${refOf(host)} ${host.matches(INTERACTIVE) ? roleOf(host) : host.tagName.toLowerCase()} "${clean(labelOf(host) || looks(host), 60)}"`;
  }
  /// Before real typing: focus the field and select what is in it, so the keys replace it (or put the caret at the end to append).
  function prepareType({ ref, append }) {
    const el = richHost(byRef(ref)) || byRef(ref);
    el.scrollIntoView({ block: 'center' });
    el.focus();
    if (el.isContentEditable) {
      const r = document.createRange(); r.selectNodeContents(el); if (append) r.collapse(false);
      const sel = getSelection(); sel.removeAllRanges(); sel.addRange(r);
    } else if (typeof el.select === 'function' && !append) { el.select(); }
    else if ('value' in el && typeof el.setSelectionRange === 'function') { try { el.setSelectionRange(el.value.length, el.value.length); } catch (e) {} }
    return { empty: !(el.isContentEditable ? el.textContent : el.value) };
  }

  function select({ ref, value }) {
    const el = byRef(ref);
    if (el.tagName !== 'SELECT') throw new Error(`${ref} is not a <select>`);
    const v = String(value).toLowerCase();
    const opt = [...el.options].find((o) => o.value.toLowerCase() === v) || [...el.options].find((o) => o.text.trim().toLowerCase() === v) || [...el.options].find((o) => o.text.toLowerCase().includes(v));
    if (!opt) throw new Error(`No option "${value}" — options: ${[...el.options].slice(0, 15).map((o) => o.text.trim()).join(', ')}`);
    setValue(el, opt.value);
    return `selected "${opt.text.trim()}"`;
  }

  function scroll({ to, dy, report }) {
    if (report) { /* only say where the page is */ }
    else if (to === 'top') scrollTo(0, 0);
    else if (to === 'bottom') scrollTo(0, document.documentElement.scrollHeight);
    else if (to) byRef(to).scrollIntoView({ block: 'center' });
    else scrollBy(0, dy || innerHeight * 0.8);
    return `scroll ${Math.round(scrollY)}/${Math.max(0, document.documentElement.scrollHeight - innerHeight)} px`;
  }

  /// One look for wait_for (Tern repeats it).
  function check({ text, selector, gone }) {
    let all = [];
    if (selector) { try { all = [...document.querySelectorAll(selector)]; } catch (e) { return { error: `Not a valid CSS selector: ${selector}` }; } }
    if (!document.body) return { ok: false };
    const seen = [];
    if (text) seen.push(document.body.innerText.toLowerCase().includes(String(text).toLowerCase()));
    if (selector) seen.push(all.some(visible));
    return { ok: seen.every((x) => x !== !!gone) };
  }

  /// Fills one field and makes sure the page kept the value.
  function fillField(ref, value) {
    const el = byRef(ref), role = roleOf(el);
    if (el.disabled || el.getAttribute('aria-disabled') === 'true') throw new Error('is disabled');
    if (el.tagName === 'SELECT') { select({ ref, value }); return; }
    if (/^(checkbox|radio|switch)$/.test(role)) {
      if (!/^(true|false)$/i.test(value)) throw new Error(`is a ${role}: value must be true or false`);
      const on = () => ('checked' in el ? el.checked : el.getAttribute('aria-checked') === 'true'), want = /^true$/i.test(value);
      if (on() === want) return;
      if (role === 'radio' && !want) throw new Error('is a radio button: choose another one instead');
      el.click();   // a click, not .checked: React and others listen for it
      if ('checked' in el && on() !== want) throw new Error('did not change when clicked');
      return;
    }
    if (editorOf(el) || el.isContentEditable) throw new Error('is a rich-text or code editor: use type');
    if (el.tagName === 'INPUT' && /^(file|submit|button|reset|image)$/.test(el.type)) throw new Error(`is a ${el.type} input: use ${el.type === 'file' ? 'upload_file' : 'click'}`);
    if (el.tagName !== 'INPUT' && el.tagName !== 'TEXTAREA') throw new Error(`is a ${role}, not a field`);
    if (el.readOnly) throw new Error('is read-only: click it to open its picker');
    el.focus();
    setValue(el, value);
    if (value && !el.value) throw new Error(`did not accept the value${{ date: ' (use YYYY-MM-DD)', time: ' (use HH:MM)', 'datetime-local': ' (use YYYY-MM-DDTHH:MM)', month: ' (use YYYY-MM)', number: ' (digits only)' }[el.type] || ''}`);
    el.blur();
  }
  function fillForm({ fields }) {
    const errors = [];
    let filled = 0;
    for (const f of fields) { try { fillField(f.ref, String(f.value)); filled++; } catch (e) { errors.push(/^Element /.test(e.message) ? e.message : `${f.ref} ${e.message}`); } }
    return { filled, errors };
  }

  /// Data by CSS selectors, as JSON text.
  function extract({ rows, fields, limit = 100, max = 20000 }) {
    const all = (root, sel) => { try { return [...root.querySelectorAll(sel)]; } catch (e) { throw new Error(`Not a valid CSS selector: ${sel}`); } };
    const read = (el, attr) => {
      if (!el) return null;
      if (!attr) return String(el.innerText ?? el.textContent ?? '').replace(/[ \t ]+/g, ' ').replace(/\s*\n\s*/g, '\n').trim();
      if (attr === 'value' && 'value' in el) return el.type === 'password' ? '(hidden)' : el.value;
      if (attr === 'href' || attr === 'src') return el.hasAttribute(attr) ? String(typeof el[attr] === 'string' ? el[attr] : el.getAttribute(attr)) : null;
      return el.getAttribute(attr);
    };
    const specs = Object.keys(fields).sort().map((k) => {
      const m = /^(.*?)(?:@([\w:-]+))?$/s.exec(fields[k].trim()), many = k.endsWith('[]');
      return { name: many ? k.slice(0, -2) : k, many, sel: m[1].trim(), attr: m[2] || '' };
    });
    const one = (root) => {
      const o = {};
      for (const { name, many, sel, attr } of specs) {
        const els = sel ? all(root, sel) : root === document ? [document.body] : [root];
        o[name] = many ? els.slice(0, limit).map((e) => read(e, attr)) : read(els[0], attr);
      }
      return o;
    };
    if (!rows) { const s = JSON.stringify(one(document)); if (s.length > max * 2) throw new Error(`That is ${s.length} characters: use narrower selectors or a smaller limit`); return s; }
    const els = all(document, rows);
    if (!els.length) return `[]\nNothing on the page matches ${rows}`;
    const out = [];
    let size = 0;
    for (const e of els.slice(0, limit)) { const s = JSON.stringify(one(e)); if (out.length && size + s.length > max) break; out.push(s); size += s.length; }
    return `[${out.join(',\n')}]` + (out.length < els.length ? `\n${out.length} of ${els.length} rows` : '');
  }

  /// The browser's own list of what the page loaded; nothing is hooked, so pages can't tell.
  function requests({ filter = '', type = '', limit = 50 }) {
    const kinds = { fetch: 'api', xmlhttprequest: 'api', beacon: 'api', script: 'script', css: 'css', link: 'css', img: 'img', image: 'img' };
    const all = [...performance.getEntriesByType('navigation'), ...performance.getEntriesByType('resource')];
    const url = (s) => { try { const u = new URL(s); const q = [...new Set(u.searchParams.keys())].map((k) => k + '=…').join('&'); return clean(u.origin + u.pathname, 200) + (q ? '?' + clean(q, 80) : ''); } catch (e) { return clean(s, 100); } };
    const list = all.map((e) => ({ e, kind: e.entryType === 'navigation' ? 'page' : kinds[e.initiatorType] || 'other' }))
      .filter(({ e, kind }) => (!type || kind === type) && (!filter || e.name.toLowerCase().includes(filter.toLowerCase())));
    const shown = list.slice(-limit).map(({ e, kind }) => `${kind} ${Math.round(e.duration)}ms ${e.transferSize ? Math.max(1, Math.round(e.transferSize / 1024)) + 'KB' : '?KB'} ${url(e.name)}`);
    const notes = [list.length > shown.length ? `${shown.length} of ${list.length}` : '', all.length >= 250 ? 'the browser keeps only the first 250 or so' : '', shown.some((s) => s.includes(' ?KB ')) ? '?KB = cached, or the other site does not share it' : ''].filter(Boolean);
    return (shown.join('\n') || 'No matching requests.') + (notes.length ? `\n(${notes.join(' · ')})` : '');
  }

  // Markdown: Readability for the main article, Turndown (+GFM tables) to convert.
  // For AI reads: mark what is not rendered (filtered lists, closed menus) so it is left out, like a person would not see it.
  function markHidden() {
    const out = [];
    if (!document.body) return out;
    const w = document.createTreeWalker(document.body, NodeFilter.SHOW_ELEMENT, { acceptNode: (el) => {
      if (/^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE|BR|WBR|OPTION|OPTGROUP|SOURCE|TRACK|PARAM|AREA|MAP)$/.test(el.tagName)) return NodeFilter.FILTER_REJECT;
      if (el.getClientRects().length === 0 && getComputedStyle(el).display !== 'contents') { out.push(el); return NodeFilter.FILTER_REJECT; }
      return NodeFilter.FILTER_ACCEPT;
    } });
    while (w.nextNode() && out.length < 20000) { /* walk */ }
    out.forEach((el) => el.setAttribute('data-tern-hidden', ''));
    return out;
  }
  function markdown({ full = false, lean = false } = {}) {
    const hidden = lean ? markHidden() : [];
    try { return markdownOf(full, lean); } finally { hidden.forEach((el) => el.removeAttribute('data-tern-hidden')); }
  }
  function markdownOf(full, lean) {
    let html = '', title = document.title, byline = '';
    if (!full && typeof Readability !== 'undefined') {
      try {
        const doc = document.cloneNode(true);
        doc.querySelectorAll('[data-tern-hidden]').forEach((n) => n.remove());
        const art = new Readability(doc, { charThreshold: 300 }).parse();
        if (art && art.content && (art.textContent || '').trim().length > 200) { html = art.content; title = art.title || title; byline = art.byline || ''; }
      } catch (e) { /* fall back */ }
    }
    if (!html) {
      const body = document.body.cloneNode(true);
      body.querySelectorAll('script, style, noscript, svg, iframe, template, [aria-hidden=true], [data-tern-hidden], nav[aria-label*="breadcrumb" i]').forEach((n) => n.remove());
      html = body.innerHTML;
    }
    if (lean) {
      // For AI: drop citation markers, edit links and decorative images so the same page costs far fewer tokens.
      const d = document.createElement('div'); d.innerHTML = html;
      d.querySelectorAll('sup.reference, .mw-editsection, .noprint, [role=note] .hatnote, figure img, picture source').forEach((n) => n.remove());
      html = d.innerHTML;
    }
    const td = new TurndownService({ headingStyle: 'atx', codeBlockStyle: 'fenced', bulletListMarker: '-', emDelimiter: '*' });
    if (typeof turndownPluginGfm !== 'undefined') td.use(turndownPluginGfm.gfm);
    td.remove(['script', 'style', 'noscript', 'iframe', 'form', 'button', 'svg']);
    const tidy = (u) => { ['utm_source', 'utm_medium', 'utm_campaign', 'utm_content', 'utm_term'].forEach((k) => u.searchParams.delete(k)); return u.href; };
    td.addRule('img', { filter: 'img', replacement: (_c, n) => {
      const a = clean(n.alt, 80); const s = n.getAttribute('src') || '';
      if (lean) return a && a.length > 3 ? `[image: ${a}]` : '';
      return s && !s.startsWith('data:') ? `![${a}](${tidy(new URL(s, location.href))})` : a;
    } });
    td.addRule('abs-links', { filter: (n) => n.nodeName === 'A' && n.getAttribute('href'), replacement: (c, n) => {
      const t = c.trim(); if (!t) return '';
      try {
        const u = new URL(n.getAttribute('href'), location.href);
        if (!u.protocol.startsWith('http')) return t;
        if (lean && u.origin === location.origin && u.pathname === location.pathname) return t;   // same-page anchors
        if (lean && (t.startsWith('![') || t.startsWith('[image:'))) return t;
        return `[${t}](${tidy(u)})`;
      } catch (e) { return t; }
    } });
    let md = td.turndown(html).replace(/\n{3,}/g, '\n\n').trim();
    if (!/^#\s/.test(md)) md = `# ${title}\n\n${md}`;
    return { title, byline, markdown: md };
  }

  // Full-page capture: page size, and hiding sticky headers after the first frame.
  const hidden = [];
  async function prepareCapture() {
    const lazy = [...document.querySelectorAll('img[loading=lazy]')];
    lazy.forEach((i) => { i.loading = 'eager'; });
    const end = Date.now() + 2000;
    while (Date.now() < end && lazy.some((i) => !i.complete)) await new Promise((r) => setTimeout(r, 100));
    return lazy.length;
  }
  function pageMetrics() {
    const d = document.documentElement;
    return { height: Math.max(d.scrollHeight, document.body?.scrollHeight || 0), view: innerHeight, width: innerWidth, y: scrollY };
  }
  function hideFixed(on) {
    if (on) {
      for (const el of document.querySelectorAll('body *')) {
        const p = getComputedStyle(el).position;
        if ((p === 'fixed' || p === 'sticky') && visible(el)) { hidden.push([el, el.style.visibility]); el.style.visibility = 'hidden'; }
      }
    } else { while (hidden.length) { const [el, v] = hidden.pop(); el.style.visibility = v; } }
  }


  // ---------------- element details, picker and script helpers ----------------
  const uniq = (sel) => { try { return document.querySelectorAll(sel).length === 1; } catch (e) { return false; } };
  const looksGenerated = (v) => /\d{4,}|[a-f0-9]{8,}|^[:_]|__|--[a-z0-9]{5,}$/i.test(v);
  function selectorOf(el) {
    if (!(el instanceof Element)) return '';
    if (el.id && !looksGenerated(el.id) && uniq('#' + CSS.escape(el.id))) return '#' + CSS.escape(el.id);
    const tag = el.tagName.toLowerCase();
    for (const a of ['data-testid', 'data-test', 'data-qa', 'name', 'aria-label', 'placeholder', 'title', 'type', 'href']) {
      const v = el.getAttribute(a);
      if (!v || v.length > 80 || (a === 'href' && /^(#|javascript:)/.test(v))) continue;
      const sel = `${tag}[${a}="${CSS.escape(v)}"]`;
      if (uniq(sel)) return sel;
    }
    const parts = [];
    let cur = el;
    while (cur && cur.nodeType === 1 && cur !== document.body && parts.length < 6) {
      let p = cur.tagName.toLowerCase();
      if (cur.id && !looksGenerated(cur.id)) { parts.unshift('#' + CSS.escape(cur.id)); break; }
      const sib = cur.parentElement ? [...cur.parentElement.children].filter((c) => c.tagName === cur.tagName) : [];
      if (sib.length > 1) p += `:nth-of-type(${sib.indexOf(cur) + 1})`;
      parts.unshift(p);
      const sel = parts.join(' > ');
      if (uniq(sel)) return sel;
      cur = cur.parentElement;
    }
    return parts.join(' > ');
  }
  function describe(el) {
    const target = el.closest(INTERACTIVE) || el;
    const attrs = [...target.attributes].filter((a) => !/^(style|class)$/.test(a.name) || a.value.length < 60)
      .slice(0, 8).map((a) => `${a.name}="${clean(a.value, 50)}"`).join(' ');
    return { ref: refOf(target), role: roleOf(target), selector: selectorOf(target), tag: target.tagName.toLowerCase(),
             text: clean(labelOf(target) || target.innerText || target.value || '', 120),
             html: `<${target.tagName.toLowerCase()}${attrs ? ' ' + attrs : ''}>`, url: location.href };
  }
  function elementInfo({ ref }) {
    const d = describe(byRef(ref));
    return `${d.ref} ${d.role} "${d.text}"\nselector: ${d.selector}\n${d.html}`;
  }

  let picking = null;
  function pick({ on = true } = {}) {
    if (!isTop) return false;
    if (picking) { picking.stop(); picking = null; }
    if (!on) return false;
    const box = document.createElement('div');
    const tip = document.createElement('div');
    Object.assign(box.style, { position: 'fixed', zIndex: 2147483647, pointerEvents: 'none', border: '2px solid #1688c9', background: 'rgba(22,136,201,.12)', borderRadius: '4px', transition: 'all .05s', display: 'none' });
    Object.assign(tip.style, { position: 'fixed', zIndex: 2147483647, pointerEvents: 'none', background: '#1688c9', color: '#fff', font: '12px -apple-system, sans-serif', padding: '3px 7px', borderRadius: '5px', maxWidth: '320px', whiteSpace: 'nowrap', overflow: 'hidden', textOverflow: 'ellipsis', display: 'none' });
    document.documentElement.append(box, tip);
    let target = null;
    const move = (e) => {
      const el = document.elementFromPoint(e.clientX, e.clientY);
      if (!el || el === box) return;
      target = el.closest(INTERACTIVE) || el;
      const r = target.getBoundingClientRect();
      Object.assign(box.style, { display: 'block', left: r.left - 2 + 'px', top: r.top - 2 + 'px', width: r.width + 4 + 'px', height: r.height + 4 + 'px' });
      tip.textContent = `${roleOf(target)} “${clean(labelOf(target) || target.innerText, 50)}” — click to point the AI here · Esc cancels`;
      Object.assign(tip.style, { display: 'block', left: Math.max(4, Math.min(r.left, innerWidth - 330)) + 'px', top: (r.top > 30 ? r.top - 26 : r.bottom + 6) + 'px' });
    };
    const block = (e) => { e.preventDefault(); e.stopPropagation(); e.stopImmediatePropagation(); };
    const click = (e) => { block(e); if (target) post({ type: 'picked', element: describe(target) }); stop(); };
    const key = (e) => { if (e.key === 'Escape') { block(e); post({ type: 'picked', cancelled: true }); stop(); } };
    const opts = { capture: true };
    document.addEventListener('mousemove', move, opts);
    ['mousedown', 'mouseup', 'pointerdown', 'pointerup'].forEach((t) => document.addEventListener(t, block, opts));
    document.addEventListener('click', click, opts);
    document.addEventListener('keydown', key, opts);
    const stop = () => {
      document.removeEventListener('mousemove', move, opts);
      ['mousedown', 'mouseup', 'pointerdown', 'pointerup'].forEach((t) => document.removeEventListener(t, block, opts));
      document.removeEventListener('click', click, opts);
      document.removeEventListener('keydown', key, opts);
      box.remove(); tip.remove(); picking = null;
    };
    picking = { stop };
    return true;
  }

  /// Helpers handed to automation scripts as `tern`.
  function kit() {
    const logs = [];
    const q = (x) => {
      if (x instanceof Element) return x;
      const s = String(x || '');
      try { const el = document.querySelector(s); if (el) return el; } catch (e) { /* not a selector */ }
      const want = clean(s).toLowerCase();
      if (!want) return null;
      const cands = [...document.querySelectorAll(INTERACTIVE)].filter(visible);
      return cands.find((el) => clean(labelOf(el)).toLowerCase() === want) || cands.find((el) => clean(labelOf(el)).toLowerCase().includes(want)) ||
        [...document.querySelectorAll('body *')].find((el) => el.children.length === 0 && visible(el) && clean(el.textContent).toLowerCase().includes(want)) || null;
    };
    const t = {
      logs,
      $: (sel) => document.querySelector(sel),
      $$: (sel) => [...document.querySelectorAll(sel)],
      find: q,
      visible: (x) => visible(q(x)),
      sleep: (ms) => new Promise((r) => setTimeout(r, ms)),
      log: (...m) => { logs.push(m.map((x) => typeof x === 'string' ? x : JSON.stringify(x)).join(' ')); },
      async waitFor(x, ms = 10000) { const end = Date.now() + ms; for (;;) { const el = q(x); if (el && visible(el)) return el; if (Date.now() > end) return null; await t.sleep(200); } },
      click(x) { const el = q(x); if (!el) throw new Error(`Nothing matches ${x}`); el.scrollIntoView({ block: 'center' }); el.click(); return el; },
      type(x, text) { const el = q(x); if (!el) throw new Error(`Nothing matches ${x}`); el.focus(); setValue(el, String(text)); return el; },
      press(key, x) { const el = x ? q(x) : (document.activeElement || document.body); keyEv(el, key, 'keydown'); keyEv(el, key, 'keyup'); if (key === 'Enter' && el.form) el.form.requestSubmit ? el.form.requestSubmit() : el.form.submit(); },
      fillLogin() { post({ type: 'scriptFill' }); return t.sleep(400); },
      hasLoginForm: () => pwFields().length > 0,
      reload: () => { setTimeout(() => location.reload(), 50); return 'reloading'; },
      url: location.href,
    };
    return t;
  }

  // Frames inside the page (an Excel / Word document on SharePoint, an embedded app) tell Tern they exist,
  // so page_read can read their text too — cross-origin frames are out of reach of the top page.
  function frameText({ max = 20000 } = {}) {
    if (!document.body || innerWidth * innerHeight < 20000 || document.visibilityState === 'hidden') return null;
    let text = (document.body.innerText || '').replace(/\n{3,}/g, '\n\n').trim();
    // Edit boxes (a spreadsheet's formula bar, the Name Box) keep what they show in their value.
    const boxes = [...document.querySelectorAll('input:not([type=hidden]):not([type=password]), textarea')]
      .filter((el) => el.value && visible(el)).slice(0, 10)
      .map((el) => `${clean(el.getAttribute('aria-label') || el.title || el.name || el.id || 'field', 40)}: ${clean(el.value, 500)}`);
    if (boxes.length) text = boxes.join('\n') + (text ? '\n\n' + text : '');
    if (!text) return null;
    return { url: location.href, title: document.title, text: text.length > max ? text.slice(0, max) + '…' : text };
  }
  if (!isTop) {
    const hello = () => post({ type: 'frame' });
    if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', hello, { once: true }); else hello();
  }

  window.__tern = { pip, reader, frameText, fileTarget, fileCount, pick, elementInfo, kit, fill, fillOTP, rectOf, uncover, at, prepareType, focusEditor, editorText, richText, snapshot, find, click, type, select, press, scroll, check, fillForm, extract, requests, markdown, pageMetrics, hideFixed, prepareCapture, scan };
})();
