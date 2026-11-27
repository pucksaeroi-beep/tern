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
  ['play', 'pause', 'ended', 'volumechange'].forEach((ev) => document.addEventListener(ev, () => setTimeout(media, 50), true));
  const icon = () => {
    if (!isTop) return;
    const links = [...document.querySelectorAll('link[rel~="icon"], link[rel="shortcut icon"], link[rel="apple-touch-icon"]')];
    const best = links.sort((a, b) => (parseInt(b.sizes?.value) || 16) - (parseInt(a.sizes?.value) || 16)).find((l) => !/\.svg/.test(l.href) && (parseInt(l.sizes?.value) || 16) <= 64) || links[0];
    post({ type: 'icon', href: best ? best.href : new URL('/favicon.ico', location.href).href });
  };
  window.addEventListener('load', () => setTimeout(icon, 300));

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

  function snapshot({ viewportOnly = false, maxItems = 120 } = {}) {
    const els = [...document.querySelectorAll(INTERACTIVE + ', h1, h2, h3')];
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
      const role = roleOf(el);
      let s = `${refOf(el)} ${role} "${clean(labelOf(el), 70)}"`;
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

  function type({ ref, text, submit, append }) {
    const el = byRef(ref);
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

  function select({ ref, value }) {
    const el = byRef(ref);
    if (el.tagName !== 'SELECT') throw new Error(`${ref} is not a <select>`);
    const v = String(value).toLowerCase();
    const opt = [...el.options].find((o) => o.value.toLowerCase() === v) || [...el.options].find((o) => o.text.trim().toLowerCase() === v) || [...el.options].find((o) => o.text.toLowerCase().includes(v));
    if (!opt) throw new Error(`No option "${value}" — options: ${[...el.options].slice(0, 15).map((o) => o.text.trim()).join(', ')}`);
    setValue(el, opt.value);
    return `selected "${opt.text.trim()}"`;
  }

  function scroll({ to, dy }) {
    if (to === 'top') scrollTo(0, 0);
    else if (to === 'bottom') scrollTo(0, document.documentElement.scrollHeight);
    else if (to) byRef(to).scrollIntoView({ block: 'center' });
    else scrollBy(0, dy || innerHeight * 0.8);
    return `scroll ${Math.round(scrollY)}/${Math.max(0, document.documentElement.scrollHeight - innerHeight)} px`;
  }

  async function waitFor({ text, ms }) {
    const limit = Math.min(+ms || (text ? 15000 : 1000), 15000);
    const end = Date.now() + limit;
    if (!text) { await new Promise((r) => setTimeout(r, limit)); return `waited ${limit} ms`; }
    const q = String(text).toLowerCase();
    while (Date.now() < end) {
      if ((document.body?.innerText || '').toLowerCase().includes(q)) return `"${text}" is on the page`;
      await new Promise((r) => setTimeout(r, 250));
    }
    throw new Error(`"${text}" did not appear within ${limit / 1000} s`);
  }

  // Markdown: Readability for the main article, Turndown (+GFM tables) to convert.
  function markdown({ full = false, lean = false } = {}) {
    let html = '', title = document.title, byline = '';
    if (!full && typeof Readability !== 'undefined') {
      try {
        const art = new Readability(document.cloneNode(true), { charThreshold: 300 }).parse();
        if (art && art.content && (art.textContent || '').trim().length > 200) { html = art.content; title = art.title || title; byline = art.byline || ''; }
      } catch (e) { /* fall back */ }
    }
    if (!html) {
      const body = document.body.cloneNode(true);
      body.querySelectorAll('script, style, noscript, svg, iframe, template, [aria-hidden=true], nav[aria-label*="breadcrumb" i]').forEach((n) => n.remove());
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

  window.__tern = { fill, fillOTP, snapshot, find, click, type, select, press, scroll, waitFor, markdown, pageMetrics, hideFixed, prepareCapture, scan };
})();
