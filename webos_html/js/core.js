/*
 * VesperTV for LG TVs — a plain HTML/JS webOS app (webos_html/).
 *
 * core.js: the namespace, DOM helpers, storage, focus (spatial) navigation,
 * the screen stack, dialogs, toasts and the loading overlay.
 *
 * Written for the old browser of a 2018-2019 TV (webOS 4.x): ES5 syntax only
 * (var, function, no arrow functions, no template strings, no modules), and
 * addEventListener everywhere.
 */
(function (window, document) {
  'use strict';

  var V = window.V = {};
  V.VERSION = '0.2.0';
  V.APP_ID = 'com.vespertv.app';
  V.RELAY = 'https://pair.vespertv.app';
  /* The fetch helper: the relay's own /api/fetch (the suggested choice) or
   * tools/webos_html/fetch_helper.py on a computer in the network.
   * Empty = direct requests only. dev-notes/webos-html.md. */
  V.RELAY_FETCH = V.RELAY + '/api/fetch';
  V.HELPER_EXAMPLE = 'http://192.168.1.10:8765/fetch';

  /* ------------------------------------------------------------ DOM ---- */

  V.$ = function (sel, root) { return (root || document).querySelector(sel); };
  V.$$ = function (sel, root) {
    return Array.prototype.slice.call((root || document).querySelectorAll(sel));
  };
  V.el = function (tag, cls, text) {
    var e = document.createElement(tag);
    if (cls) e.className = cls;
    if (text !== null && text !== undefined) e.textContent = String(text);
    return e;
  };
  V.add = function (parent, child) { parent.appendChild(child); return child; };
  V.clear = function (node) {
    while (node.firstChild) node.removeChild(node.firstChild);
  };
  V.show = function (node, on) {
    if (!node) return;
    if (on) node.classList.remove('hidden');
    else node.classList.add('hidden');
  };
  V.on = function (target, type, fn) {
    target.addEventListener(type, fn, false);
  };
  /* A focusable element: the remote moves between these, Enter clicks. */
  V.focusable = function (node, onClick, onFocus) {
    node.classList.add('focusable');
    node.setAttribute('tabindex', '-1');
    if (onClick) node.addEventListener('click', onClick, false);
    if (onFocus) node._onFocus = onFocus;
    return node;
  };
  V.isInput = function (node) {
    return !!node && (node.tagName === 'INPUT' || node.tagName === 'TEXTAREA');
  };
  V.trim = function (s) { return String(s === null || s === undefined ? '' : s).replace(/^\s+|\s+$/g, ''); };

  /* ---------------------------------------------------------- icons ---- */
  /* Inline SVG, drawn with currentColor so a button can colour its icon.
   * Shapes are simple on purpose: they must read at 10 feet. */

  var ICONS = {
    home: '<rect x="3" y="3" width="8" height="8" rx="2"/><rect x="13" y="3" width="8" height="8" rx="2"/><rect x="3" y="13" width="8" height="8" rx="2"/><rect x="13" y="13" width="8" height="8" rx="2"/>',
    live: '<rect x="2.5" y="6.5" width="19" height="13" rx="2.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M8 2.5l4 4 4-4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
    movies: '<rect x="3" y="4" width="18" height="16" rx="2.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M8 4v16M16 4v16M3 9h5M3 15h5M16 9h5M16 15h5" fill="none" stroke="currentColor" stroke-width="2"/>',
    series: '<rect x="3" y="5" width="18" height="14" rx="2.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M10 9l5 3-5 3z"/>',
    guide: '<rect x="3" y="4.5" width="18" height="16" rx="2.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M3 9.5h18M9 9.5v11M15 9.5v11" fill="none" stroke="currentColor" stroke-width="2"/>',
    heart: '<path d="M12 21.35l-1.45-1.32C5.4 15.36 2 12.28 2 8.5 2 5.42 4.42 3 7.5 3c1.74 0 3.41.81 4.5 2.09C13.09 3.81 14.76 3 16.5 3 19.58 3 22 5.42 22 8.5c0 3.78-3.4 6.86-8.55 11.54L12 21.35z"/>',
    recent: '<circle cx="12" cy="12" r="9" fill="none" stroke="currentColor" stroke-width="2"/><path d="M12 7v5.2l3.4 2" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"/>',
    playlists: '<rect x="3" y="4" width="18" height="12" rx="2.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M8 20h8M12 16v4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
    settings: '<path d="M4 7h9M19 7h1M4 12h3M13 12h7M4 17h11M21 17h-1" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/><circle cx="16" cy="7" r="2.2"/><circle cx="10" cy="12" r="2.2"/><circle cx="18" cy="17" r="2.2"/>',
    search: '<circle cx="10.5" cy="10.5" r="6.5" fill="none" stroke="currentColor" stroke-width="2.2"/><path d="M15.5 15.5L21 21" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"/>',
    play: '<path d="M8 5.2v13.6a.8.8 0 0 0 1.2.7l11-6.8a.8.8 0 0 0 0-1.4l-11-6.8A.8.8 0 0 0 8 5.2z"/>',
    plus: '<path d="M12 5v14M5 12h14" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"/>',
    phone: '<rect x="7" y="2.5" width="10" height="19" rx="2.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M11 18.5h2" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>',
    full: '<path d="M4 9V4h5M15 4h5v5M20 15v5h-5M9 20H4v-5" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"/>',
    close: '<path d="M6 6l12 12M18 6L6 18" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round"/>',
    star: '<path d="M12 17.3l6.2 3.7-1.6-7 5.4-4.7-7.2-.6L12 2 9.2 8.7 2 9.3l5.4 4.7-1.6 7z"/>',
    chevron: '<path d="M9 6l6 6-6 6" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>',
    back: '<path d="M15 6l-6 6 6 6" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"/>',
    check: '<path d="M5 12.5l4.5 4.5L19 7.5" fill="none" stroke="currentColor" stroke-width="2.8" stroke-linecap="round" stroke-linejoin="round"/>',
    subtitles: '<rect x="3" y="5" width="18" height="14" rx="2.5" fill="none" stroke="currentColor" stroke-width="2"/><path d="M7 15h4M13 15h4" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"/>'
  };
  V.icon = function (name, cls) {
    var s = document.createElement('span');
    s.className = 'icon' + (cls ? ' ' + cls : '');
    s.setAttribute('aria-hidden', 'true');
    s.innerHTML = '<svg viewBox="0 0 24 24" width="24" height="24" fill="currentColor" stroke="none">' + (ICONS[name] || '') + '</svg>';
    return s;
  };

  /* --------------------------------------------------------- format ---- */

  function pad2(n) { return (n < 10 ? '0' : '') + n; }
  V.clock = function (ms) {
    var d = new Date(ms === undefined ? Date.now() : ms);
    return pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  };
  V.duration = function (sec) {
    /* A stream without a length reports Infinity (or NaN): show 0:00. */
    sec = (typeof sec === 'number' && isFinite(sec)) ? Math.max(0, Math.floor(sec)) : 0;
    var h = Math.floor(sec / 3600), m = Math.floor((sec % 3600) / 60), s = sec % 60;
    return (h ? h + ':' + pad2(m) : String(m)) + ':' + pad2(s);
  };
  V.dayTime = function (ms) {
    var d = new Date(ms), days = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'];
    return days[d.getDay()] + ' ' + d.getDate() + ' ' + pad2(d.getMonth() + 1) + ' · ' + V.clock(ms);
  };
  V.ago = function (ms) {
    var s = Math.floor((Date.now() - ms) / 1000);
    if (s < 90) return 'just now';
    if (s < 3600) return Math.floor(s / 60) + ' min ago';
    if (s < 86400) return Math.floor(s / 3600) + ' h ago';
    return Math.floor(s / 86400) + ' d ago';
  };
  V.decodeEntities = function (s) {
    if (!s || s.indexOf('&') < 0) return s || '';
    return s.replace(/&(#x?[0-9A-Fa-f]+|[a-zA-Z]+);/g, function (all, body) {
      if (body.charAt(0) === '#') {
        var n = body.charAt(1) === 'x' || body.charAt(1) === 'X'
          ? parseInt(body.substring(2), 16) : parseInt(body.substring(1), 10);
        return isNaN(n) ? all : String.fromCharCode(n);
      }
      var named = { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'", nbsp: ' ' };
      return named[body] !== undefined ? named[body] : all;
    });
  };

  /* --------------------------------------------------------- storage ---- */

  var memory = {};
  var lsOk = (function () {
    try {
      window.localStorage.setItem('vespertv.probe', '1');
      window.localStorage.removeItem('vespertv.probe');
      return true;
    } catch (e) { return false; }
  })();
  function lsGet(k) {
    if (lsOk) { try { return window.localStorage.getItem(k); } catch (e) { /* fall through */ } }
    return Object.prototype.hasOwnProperty.call(memory, k) ? memory[k] : null;
  }
  function lsSet(k, v) {
    if (lsOk) {
      try { window.localStorage.setItem(k, v); return true; } catch (e) { /* quota */ }
    }
    memory[k] = v;
    return false;
  }
  V.storageOk = lsOk;
  V.store = {
    get: function (key, fallback) {
      var raw = lsGet('vespertv.' + key);
      if (raw === null) return fallback;
      try { return JSON.parse(raw); } catch (e) { return fallback; }
    },
    set: function (key, value) { return lsSet('vespertv.' + key, JSON.stringify(value)); }
  };

  var SETTINGS = {
    liveFormat: 'm3u8',   /* Xtream live links: m3u8 (HLS) or ts (MPEG-TS) */
    helper: '',           /* fetch helper address, '' = off */
    relay: V.RELAY,       /* phone pairing relay */
    rememberKeys: false   /* keep the last-used group (unused for now) */
  };
  V.settings = {
    get: function (key) {
      var all = V.store.get('settings', {});
      return Object.prototype.hasOwnProperty.call(all, key) ? all[key] : SETTINGS[key];
    },
    set: function (key, value) {
      var all = V.store.get('settings', {});
      all[key] = value;
      V.store.set('settings', all);
    },
    defaults: SETTINGS
  };

  function newId(prefix) {
    return prefix + Date.now().toString(36) + Math.floor(Math.random() * 1e6).toString(36);
  }

  /* -------------------------------------------------------- playlists ---- */

  V.playlists = {
    list: function () { return V.store.get('playlists', []); },
    save: function (list) { V.store.set('playlists', list); },
    activeId: function () { return V.store.get('active', null); },
    active: function () {
      var id = this.activeId(), list = this.list();
      for (var i = 0; i < list.length; i++) if (list[i].id === id) return list[i];
      return list.length ? list[0] : null;
    },
    setActive: function (id) { V.store.set('active', id); },
    add: function (pl) {
      var list = this.list();
      if (!pl.id) pl.id = newId('p');
      pl.createdAt = Date.now();
      list.push(pl);
      this.save(list);
      return pl;
    },
    update: function (pl) {
      var list = this.list();
      for (var i = 0; i < list.length; i++) if (list[i].id === pl.id) { list[i] = pl; break; }
      this.save(list);
    },
    remove: function (id) {
      this.save(this.list().filter(function (p) { return p.id !== id; }));
      V.favorites.drop(id);
      V.recent.drop(id);
      V.resume.drop(id);
      if (this.activeId() === id) {
        var rest = this.list();
        this.setActive(rest.length ? rest[0].id : null);
      }
    }
  };

  /* -------------------------------------------------------- favorites ---- */

  function itemKey(plId, kind, id) { return plId + '|' + kind + '|' + id; }

  V.favorites = {
    list: function (plId) {
      return V.store.get('favorites', []).filter(function (f) { return !plId || f.pl === plId; });
    },
    has: function (plId, kind, id) {
      var k = itemKey(plId, kind, id), list = V.store.get('favorites', []);
      for (var i = 0; i < list.length; i++) if (itemKey(list[i].pl, list[i].kind, list[i].id) === k) return true;
      return false;
    },
    /* Adds when missing, removes when present. Returns true when it is now a favorite. */
    toggle: function (item) {
      var list = V.store.get('favorites', []), k = itemKey(item.pl, item.kind, item.id), at = -1;
      for (var i = 0; i < list.length; i++) if (itemKey(list[i].pl, list[i].kind, list[i].id) === k) { at = i; break; }
      if (at >= 0) list.splice(at, 1);
      else {
        var copy = {};
        for (var name in item) copy[name] = item[name];
        copy.ts = Date.now();
        list.unshift(copy);
      }
      V.store.set('favorites', list);
      return at < 0;
    },
    drop: function (plId) {
      V.store.set('favorites', V.store.get('favorites', []).filter(function (f) { return f.pl !== plId; }));
    }
  };

  /* ------------------------------------------------- recently watched ---- */

  V.recent = {
    list: function (plId) {
      return V.store.get('recent', []).filter(function (r) { return !plId || r.pl === plId; });
    },
    push: function (item) {
      var list = V.store.get('recent', []), k = itemKey(item.pl, item.kind, item.id);
      list = list.filter(function (r) { return itemKey(r.pl, r.kind, r.id) !== k; });
      var copy = {};
      for (var name in item) copy[name] = item[name];
      copy.ts = Date.now();
      list.unshift(copy);
      if (list.length > 120) list.length = 120;
      V.store.set('recent', list);
      return copy;
    },
    remove: function (item) {
      var k = itemKey(item.pl, item.kind, item.id);
      V.store.set('recent', V.store.get('recent', []).filter(function (r) { return itemKey(r.pl, r.kind, r.id) !== k; }));
    },
    drop: function (plId) {
      V.store.set('recent', V.store.get('recent', []).filter(function (r) { return r.pl !== plId; }));
    }
  };

  /* ----------------------------------------------------- resume points ---- */

  V.resume = {
    get: function (plId, kind, id) {
      var all = V.store.get('resume', {});
      return all[itemKey(plId, kind, id)] || null;
    },
    set: function (plId, kind, id, pos, dur) {
      var all = V.store.get('resume', {});
      all[itemKey(plId, kind, id)] = { pos: pos, dur: dur, ts: Date.now() };
      /* Keep the store small: drop the oldest beyond 400 entries. */
      var keys = Object.keys(all);
      if (keys.length > 400) {
        keys.sort(function (a, b) { return all[a].ts - all[b].ts; });
        for (var i = 0; i < keys.length - 400; i++) delete all[keys[i]];
      }
      V.store.set('resume', all);
    },
    clear: function (plId, kind, id) {
      var all = V.store.get('resume', {});
      delete all[itemKey(plId, kind, id)];
      V.store.set('resume', all);
    },
    drop: function (plId) {
      var all = V.store.get('resume', {});
      for (var k in all) if (k.indexOf(plId + '|') === 0) delete all[k];
      V.store.set('resume', all);
    }
  };

  /* ---------------------------------------------------------- focus ---- */

  function rectOf(el) {
    var r = el.getBoundingClientRect();
    return {
      l: r.left, t: r.top, r: r.right, b: r.bottom,
      cx: (r.left + r.right) / 2, cy: (r.top + r.bottom) / 2
    };
  }

  /* Scrolls every scrollable ancestor just enough to show the element. */
  V.scrollIntoView = function (el) {
    var p = el.parentNode, margin = 28;
    while (p && p !== document.body && p.nodeType === 1) {
      var cs = window.getComputedStyle(p);
      var oy = cs.overflowY, ox = cs.overflowX;
      if ((oy === 'auto' || oy === 'scroll') && p.scrollHeight > p.clientHeight + 1) {
        var er = el.getBoundingClientRect(), pr = p.getBoundingClientRect();
        if (er.top < pr.top + margin) p.scrollTop -= (pr.top + margin - er.top);
        else if (er.bottom > pr.bottom - margin) p.scrollTop += (er.bottom - (pr.bottom - margin));
      }
      if ((ox === 'auto' || ox === 'scroll') && p.scrollWidth > p.clientWidth + 1) {
        var er2 = el.getBoundingClientRect(), pr2 = p.getBoundingClientRect();
        if (er2.left < pr2.left + margin) p.scrollLeft -= (pr2.left + margin - er2.left);
        else if (er2.right > pr2.right - margin) p.scrollLeft += (er2.right - (pr2.right - margin));
      }
      p = p.parentNode;
    }
  };

  V.focus = {
    cur: null,
    layer: function () {
      if (V.modal.isOpen()) return V.$('#modal');
      if (V.player && V.player.isOpen() && V.player.wantsKeys()) return V.$('#player');
      return V.$('#app');
    },
    set: function (el, noScroll) {
      if (!el || !el.classList) return;
      var old = this.cur;
      if (old && old !== el) {
        old.classList.remove('focused');
        if (V.isInput(old) && document.activeElement === old) old.blur();
      }
      this.cur = el;
      el.classList.add('focused');
      if (V.isInput(el)) { try { el.focus(); } catch (e) { /* not focusable yet */ } }
      if (!noScroll) V.scrollIntoView(el);
      if (typeof el._onFocus === 'function') { try { el._onFocus(); } catch (e) { /* never break navigation */ } }
    },
    clear: function () {
      if (this.cur) {
        this.cur.classList.remove('focused');
        if (V.isInput(this.cur) && document.activeElement === this.cur) this.cur.blur();
      }
      this.cur = null;
    },
    items: function (root) {
      return V.$$('.focusable', root || this.layer()).filter(function (el) {
        return el.offsetWidth > 0 && el.offsetHeight > 0 && !el.classList.contains('disabled');
      });
    },
    first: function (root, selector) {
      /* The sidebar and the top bar belong to the layer, but "the first
       * thing" means the first thing in the screen. */
      if (!root && !selector && this.layer() === V.$('#app')) root = V.$('#screen .screen:not(.hidden)') || V.$('#app');
      var list = selector ? V.$$(selector, root || this.layer()).filter(function (el) { return el.offsetWidth > 0; })
        : this.items(root);
      if (list.length) this.set(list[0]);
      return list.length > 0;
    },
    /* Spatial move: the nearest focusable element in that direction. */
    move: function (dir) {
      var cur = this.cur;
      if (!cur || !cur.offsetWidth) {
        return this.first();
      }
      var a = rectOf(cur), best = null, bestScore = Infinity;
      var list = this.items();
      for (var i = 0; i < list.length; i++) {
        var el = list[i];
        if (el === cur) continue;
        var b = rectOf(el), primary, secondary, overlap, dx = b.cx - a.cx, dy = b.cy - a.cy;
        if (dir === 'left' || dir === 'right') {
          if (dir === 'right' ? dx <= 2 : dx >= -2) continue;
          overlap = Math.min(a.b, b.b) - Math.max(a.t, b.t) > 4;
          primary = dir === 'right' ? b.l - a.r : a.l - b.r;
          secondary = Math.abs(dy);
        } else {
          if (dir === 'down' ? dy <= 2 : dy >= -2) continue;
          overlap = Math.min(a.r, b.r) - Math.max(a.l, b.l) > 4;
          primary = dir === 'down' ? b.t - a.b : a.t - b.b;
          secondary = Math.abs(dx);
        }
        var score = Math.max(primary, 0) + (overlap ? secondary * 0.5 : 1000 + secondary * 2);
        if (score < bestScore) { bestScore = score; best = el; }
      }
      if (!best) return false;
      this.set(best);
      return true;
    }
  };

  /* ------------------------------------------------- lazy images/rows ---- */

  var lazyTimer = null;
  V.lazy = {
    /* Loads <img data-src> and asks for EPG rows that are on screen. */
    run: function (root) {
      var vh = window.innerHeight || 1080;
      var imgs = V.$$('img[data-src]', root || document);
      for (var i = 0; i < imgs.length; i++) {
        var r = imgs[i].getBoundingClientRect();
        if (r.top < vh + 400 && r.bottom > -400) {
          imgs[i].src = imgs[i].getAttribute('data-src');
          imgs[i].removeAttribute('data-src');
        }
      }
      var rows = V.$$('.row[data-epg]', root || document);
      for (var j = 0; j < rows.length; j++) {
        var rr = rows[j].getBoundingClientRect();
        if (rr.top < vh + 200 && rr.bottom > -200 && !rows[j]._epgAsked) {
          rows[j]._epgAsked = true;
          if (typeof rows[j]._askEpg === 'function') rows[j]._askEpg();
        }
      }
    },
    schedule: function () {
      if (lazyTimer) return;
      lazyTimer = setTimeout(function () { lazyTimer = null; V.lazy.run(); }, 180);
    }
  };

  /* ----------------------------------------------------------- toast ---- */

  V.toast = function (text, ms) {
    var t = V.$('#toast');
    t.textContent = text;
    V.show(t, true);
    if (t._timer) clearTimeout(t._timer);
    t._timer = setTimeout(function () { V.show(t, false); }, ms || 2600);
  };

  /* --------------------------------------------------------- loading ---- */

  V.loading = {
    count: 0,
    show: function (text) {
      this.count++;
      V.$('#loading-text').textContent = text || 'Loading…';
      V.show(V.$('#loading'), true);
    },
    hide: function () {
      this.count = Math.max(0, this.count - 1);
      if (!this.count) V.show(V.$('#loading'), false);
    }
  };

  /* ----------------------------------------------------------- modal ---- */

  var KEYS = {
    LEFT: 37, UP: 38, RIGHT: 39, DOWN: 40, ENTER: 13, BACKSPACE: 8, ESC: 27,
    BACK: 461, RED: 403, GREEN: 404, YELLOW: 405, BLUE: 406, INFO: 457,
    PLAY: 415, PAUSE: 19, STOP: 413, REW: 412, FF: 417, MENU: 18, EXIT: 27
  };
  V.KEYS = KEYS;
  var DIRS = {};
  DIRS[KEYS.LEFT] = 'left'; DIRS[KEYS.UP] = 'up'; DIRS[KEYS.RIGHT] = 'right'; DIRS[KEYS.DOWN] = 'down';
  V.keyDir = function (k) { return DIRS[k] || null; };
  V.isBack = function (k) { return k === KEYS.BACK || k === KEYS.ESC || k === KEYS.BACKSPACE; };

  V.modal = {
    node: null, prev: null, onBack: null, onKey: null,
    isOpen: function () { return !!this.node; },
    open: function (dialog, opts) {
      opts = opts || {};
      var m = V.$('#modal');
      V.clear(m);
      m.appendChild(dialog);
      V.show(m, true);
      this.prev = V.focus.cur;
      this.node = dialog;
      this.onBack = opts.onBack || null;
      this.onKey = opts.onKey || null;
      V.focus.first(dialog, opts.first);
    },
    close: function () {
      var m = V.$('#modal');
      V.show(m, false);
      V.clear(m);
      this.node = null;
      this.onBack = null;
      this.onKey = null;
      var p = this.prev;
      this.prev = null;
      if (p && p.offsetWidth > 0 && document.body.contains(p)) V.focus.set(p, true);
      else V.focus.first();
    },
    key: function (k, e) {
      var dir = V.keyDir(k), c = V.focus.cur;
      if (V.isInput(c)) {
        if (k === KEYS.ENTER || dir === 'down' || dir === 'up') { V.focus.move(dir || 'down'); return true; }
        return false;                       /* typing: left and right move the caret */
      }
      if (dir) { V.focus.move(dir); return true; }
      if (k === KEYS.ENTER) {
        if (c) c.click();
        return true;
      }
      if (V.isBack(k)) {
        if (this.onBack) this.onBack();
        else this.close();
        return true;
      }
      if (this.onKey && this.onKey(k, e)) return true;
      return true;
    }
  };

  /* --------------------------------------------------------- screens ---- */

  V.HINT = 'OK  Select     Back  Back     Red  Favorite     Green  Search     Yellow  TV guide     Left  Sections';

  V.nav = {
    stack: [],
    top: function () { return this.stack[this.stack.length - 1] || null; },
    push: function (screen) {
      var host = V.$('#screen'), prev = this.top();
      if (prev) {
        prev._focus = V.focus.cur;
        V.show(prev.root, false);
        if (prev.onHide) prev.onHide();
      }
      var root = V.el('div', 'screen');
      screen.root = root;
      host.appendChild(root);
      this.stack.push(screen);
      V.focus.clear();
      screen.build(root);
      this.sync();
      if (!V.focus.cur) V.focus.first(root);
      return screen;
    },
    replace: function (screen) {
      var top = this.top();
      if (top) {
        if (top.onDestroy) top.onDestroy();
        if (top.root.parentNode) top.root.parentNode.removeChild(top.root);
        this.stack.pop();
      }
      return this.push(screen);
    },
    _pop: function () {
      var top = this.top();
      if (!top) return;
      if (top.onDestroy) top.onDestroy();
      if (top.root.parentNode) top.root.parentNode.removeChild(top.root);
      this.stack.pop();
    },
    back: function () {
      var top = this.top();
      if (!top) return;
      if (top.back && top.back()) return;
      if (this.stack.length === 1) { V.app.confirmExit(); return; }
      this._pop();
      var prev = this.top();
      V.show(prev.root, true);
      if (prev.onShow) prev.onShow();
      this.sync();
      var f = prev._focus;
      V.focus.clear();
      if (f && prev.root.contains(f) && f.offsetWidth > 0) V.focus.set(f, true);
      else V.focus.first(prev.root);
    },
    /* Back to a fresh home screen. */
    home: function () {
      while (this.stack.length > 1) this._pop();
      this.replace(V.ui.home());
    },
    /* A sidebar section: everything above the dashboard goes and the new
     * screen is pushed on top of it, so Back returns to the dashboard. */
    section: function (screen) {
      while (this.stack.length > 1) this._pop();
      if (!this.stack.length) this.push(V.ui.home());
      this.push(screen);
    },
    sync: function () {
      var top = this.top();
      V.$('#hint').textContent = top && top.hint ? top.hint : V.HINT;
      var pl = V.catalog && V.catalog.pl;
      V.$('#header-playlist').textContent = pl ? pl.name : 'No playlist';
      V.$('#header-playlist-type').textContent = pl
        ? (pl.type === 'xtream' ? 'Xtream Codes' : 'M3U') + '   ·   ' + V.ui.count(V.catalog.live.items.length, 'channel', 'channels')
        : 'Add one to start watching';
      V.shell.sync();
    },
    key: function (k, e) {
      var top = this.top();
      if (!top) return false;
      var cur = V.focus.cur, dir = V.keyDir(k);
      if (V.shell.inSide()) {
        /* In the sidebar: up and down walk it, right (or Back) goes back to
         * the screen, OK opens the section. */
        if (dir === 'up' || dir === 'down') { V.shell.step(dir === 'down' ? 1 : -1); return true; }
        if (dir === 'right' || V.isBack(k)) { V.shell.toScreen(); return true; }
        if (k === KEYS.ENTER) { if (cur) cur.click(); return true; }
        return true;
      }
      if (V.isInput(cur)) {
        /* The TV's own keyboard is open or was just closed: never walk away
         * from a field on the same Back press that closed the keyboard. */
        var since = Date.now() - (cur._typedAt || 0);
        if (V.isBack(k)) {
          if (since < 1200) return true;
          cur.blur();
          V.focus.move('down');
          return true;
        }
        if (k === KEYS.ENTER) { V.focus.move('down'); return true; }
        /* Left and right belong to the caret (and to the TV's keyboard);
         * up and down leave the field. */
        if (dir === 'up' || dir === 'down') { cur.blur(); V.focus.move(dir); return true; }
        return false;
      }
      if (dir) {
        if (top.arrow && top.arrow(dir)) return true;
        /* Nothing further left in the screen: the sidebar. */
        if (!V.focus.move(dir) && dir === 'left') { V.shell.toSide(); return true; }
        return true;
      }
      if (k === KEYS.ENTER) { if (cur) cur.click(); return true; }
      if (V.isBack(k)) { this.back(); return true; }
      if (top.key && top.key(k, e)) return true;
      /* Green and Yellow work on every browsing screen. */
      if (top.browse && V.catalog && V.catalog.pl) {
        if (k === KEYS.GREEN) { this.push(V.ui.search()); return true; }
        if (k === KEYS.YELLOW && V.catalog.live.items.length) { this.push(V.ui.guide(null)); return true; }
      }
      return false;
    }
  };

  /* ------------------------------------------------------------ shell ---- */
  /* The sidebar and the top bar: the parts of the frame that never change.
   * A screen says which section it belongs to (screen.side). */

  var SIDE = [
    { id: 'home', label: 'Home', icon: 'home', open: function () { V.nav.home(); } },
    { id: 'live', label: 'Live TV', icon: 'live', pl: true, open: function () { V.nav.section(V.ui.watch()); } },
    { id: 'movies', label: 'Movies', icon: 'movies', pl: true, open: function () { V.nav.section(V.ui.groups('vod')); } },
    { id: 'series', label: 'Series', icon: 'series', pl: true, open: function () { V.nav.section(V.ui.groups('series')); } },
    { id: 'guide', label: 'TV guide', icon: 'guide', pl: true, open: function () { V.nav.section(V.ui.guide(null)); } },
    { id: 'favorites', label: 'Favorites', icon: 'heart', pl: true, open: function () { V.nav.section(V.ui.favorites()); } },
    { id: 'recent', label: 'Recent', icon: 'recent', pl: true, open: function () { V.nav.section(V.ui.recent()); } },
    { id: 'playlists', label: 'Playlists', icon: 'playlists', open: function () { V.nav.section(V.ui.playlists()); } },
    { id: 'settings', label: 'Settings', icon: 'settings', open: function () { V.nav.section(V.ui.settings()); } }
  ];

  V.shell = {
    items: [],
    build: function () {
      var side = V.$('#side'), items = [];
      V.clear(side);
      SIDE.forEach(function (it) {
        var el = V.el('div', 'side-item');
        el.appendChild(V.icon(it.icon));
        el.appendChild(V.el('div', 'sl', it.label));
        el._side = it.id;
        V.focusable(el, function () { V.shell.go(it.id); });
        side.appendChild(el);
        items.push(el);
      });
      V.shell.items = items;
      V.$('#top-playlist-icon').appendChild(V.icon('playlists'));
      V.$('#top-playlist-chev').appendChild(V.icon('chevron'));
      V.$('#top-search-icon').appendChild(V.icon('search'));
      V.focusable(V.$('#top-playlist'), function () { V.shell.go('playlists'); });
      V.focusable(V.$('#top-search'), function () {
        if (V.catalog && V.catalog.pl) V.nav.push(V.ui.search());
        else V.toast('Add a playlist first');
      });
    },
    go: function (id) {
      var it = null;
      for (var i = 0; i < SIDE.length; i++) if (SIDE[i].id === id) it = SIDE[i];
      if (!it) return;
      if (V.modal.isOpen()) V.modal.close();
      if (V.player && V.player.isOpen()) V.player.close();
      if (it.pl && !(V.catalog && V.catalog.pl)) { V.toast('Add a playlist first'); return; }
      it.open();
    },
    sync: function () {
      var top = V.nav.top(), id = top && top.side ? top.side : '', hasPl = !!(V.catalog && V.catalog.pl);
      V.shell.items.forEach(function (el) {
        var it = null;
        for (var i = 0; i < SIDE.length; i++) if (SIDE[i].id === el._side) it = SIDE[i];
        el.classList.toggle('active', el._side === id);
        el.classList.toggle('dim', !!(it && it.pl) && !hasPl);
      });
    },
    inSide: function () {
      var c = V.focus.cur;
      return !!c && V.$('#side').contains(c);
    },
    toSide: function () {
      var list = V.shell.items, el = null, cur = V.focus.cur;
      /* Remember where the viewer was in the screen. */
      V.shell.from = (cur && cur !== V.$('#top-playlist') && cur !== V.$('#top-search') && V.$('#screen').contains(cur)) ? cur : null;
      for (var i = 0; i < list.length; i++) if (list[i].classList.contains('active')) el = list[i];
      V.focus.set(el || list[0], true);
    },
    toScreen: function () {
      var top = V.nav.top(), f = V.shell.from;
      if (!top) return;
      V.focus.clear();
      if (f && top.root.contains(f) && f.offsetWidth > 0) V.focus.set(f, true);
      else V.focus.first(top.root);
    },
    step: function (d) {
      var list = V.shell.items, at = list.indexOf(V.focus.cur);
      if (at < 0) { V.shell.toSide(); return; }
      V.focus.set(list[Math.max(0, Math.min(list.length - 1, at + d))], true);
    }
  };

  /* ----------------------------------------------------------- widgets ---- */

  V.ui = {};
  V.ui.button = function (label, onClick, cls, icon) {
    var b = V.el('div', 'btn' + (cls ? ' ' + cls : ''));
    if (icon) b.appendChild(V.icon(icon));
    b.appendChild(V.el('span', 'bl', label));
    return V.focusable(b, onClick);
  };
  V.ui.buttonLabel = function (b, text) {
    var l = b.querySelector('.bl');
    if (l) l.textContent = text; else b.textContent = text;
    return b;
  };
  V.ui.field = function (label, value, placeholder, type) {
    var wrap = V.el('div', 'field');
    wrap.appendChild(V.el('label', '', label));
    var input = V.el('input');
    input.type = type || 'text';
    input.value = value || '';
    if (placeholder) input.setAttribute('placeholder', placeholder);
    input.setAttribute('autocomplete', 'off');
    input.setAttribute('autocapitalize', 'off');
    input.setAttribute('spellcheck', 'false');
    V.focusable(input);
    V.on(input, 'input', function () { input._typedAt = Date.now(); });
    V.on(input, 'keydown', function () { input._typedAt = Date.now(); });
    wrap.appendChild(input);
    return { wrap: wrap, input: input };
  };
  V.ui.dialog = function (opts) {
    var d = V.el('div', 'dialog');
    if (opts.title) d.appendChild(V.el('h2', '', opts.title));
    var body = V.el('div', 'body');
    if (opts.text) body.textContent = opts.text;
    if (opts.node) body.appendChild(opts.node);
    d.appendChild(body);
    var btns = V.el('div', 'buttons');
    (opts.buttons || []).forEach(function (b) {
      btns.appendChild(V.ui.button(b.label, function () { b.onClick(); }, b.primary ? 'primary' : ''));
    });
    d.appendChild(btns);
    return d;
  };
  V.ui.alert = function (title, text, okLabel) {
    return new Promise(function (resolve) {
      var done = false;
      function end() { if (done) return; done = true; V.modal.close(); resolve(); }
      V.modal.open(V.ui.dialog({
        title: title, text: text,
        buttons: [{ label: okLabel || 'OK', primary: true, onClick: end }]
      }), { onBack: end });
    });
  };
  V.ui.confirm = function (title, text, yesLabel, noLabel) {
    return new Promise(function (resolve) {
      var done = false;
      function end(v) { if (done) return; done = true; V.modal.close(); resolve(v); }
      V.modal.open(V.ui.dialog({
        title: title, text: text,
        buttons: [
          { label: noLabel || 'Cancel', onClick: function () { end(false); } },
          { label: yesLabel || 'OK', primary: true, onClick: function () { end(true); } }
        ]
      }), { onBack: function () { end(false); } });
    });
  };
  /* options: [{value, label}]. Resolves with the value or null. */
  V.ui.choice = function (title, options, current) {
    return new Promise(function (resolve) {
      var done = false;
      function end(v) { if (done) return; done = true; V.modal.close(); resolve(v); }
      var list = V.el('div', 'rows');
      options.forEach(function (o) {
        var row = V.el('div', 'row');
        row.appendChild(V.el('div', 'name', o.label));
        if (o.value === current) row.appendChild(V.icon('check', 'tick'));
        V.focusable(row, function () { end(o.value); });
        list.appendChild(row);
      });
      V.modal.open(V.ui.dialog({
        title: title, node: list,
        buttons: [{ label: 'Cancel', onClick: function () { end(null); } }]
      }), { onBack: function () { end(null); } });
    });
  };
  V.ui.textDialog = function (title, lines) {
    return new Promise(function (resolve) {
      var done = false;
      function end() { if (done) return; done = true; V.modal.close(); resolve(); }
      var box = V.el('div', 'mono');
      box.textContent = lines.join('\n');
      V.modal.open(V.ui.dialog({
        title: title, node: box,
        buttons: [{ label: 'Close', primary: true, onClick: end }]
      }), { onBack: end });
    });
  };
})(window, document);
