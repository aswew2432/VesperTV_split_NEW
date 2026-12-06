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
  V.VERSION = '0.1.0';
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

  /* --------------------------------------------------------- format ---- */

  function pad2(n) { return (n < 10 ? '0' : '') + n; }
  V.clock = function (ms) {
    var d = new Date(ms === undefined ? Date.now() : ms);
    return pad2(d.getHours()) + ':' + pad2(d.getMinutes());
  };
  V.duration = function (sec) {
    sec = Math.max(0, Math.floor(sec || 0));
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
      if (V.player && V.player.isOpen()) return V.$('#player');
      return V.$('#screen');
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

  V.HINT = 'OK  Select     Back  Back     Red  Favorite     Green  Search     Yellow  TV guide';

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
    back: function () {
      var top = this.top();
      if (!top) return;
      if (top.back && top.back()) return;
      if (this.stack.length === 1) { V.app.confirmExit(); return; }
      if (top.onDestroy) top.onDestroy();
      if (top.root.parentNode) top.root.parentNode.removeChild(top.root);
      this.stack.pop();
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
      while (this.stack.length > 1) {
        var s = this.stack.pop();
        if (s.onDestroy) s.onDestroy();
        if (s.root.parentNode) s.root.parentNode.removeChild(s.root);
      }
      this.replace(V.ui.home());
    },
    sync: function () {
      var top = this.top();
      V.$('#header-title').textContent = top && top.title ? top.title : 'VesperTV';
      V.$('#hint').textContent = top && top.hint ? top.hint : V.HINT;
      var pl = V.catalog && V.catalog.pl;
      V.$('#header-playlist').textContent = pl ? pl.name : '';
    },
    key: function (k, e) {
      var top = this.top();
      if (!top) return false;
      var cur = V.focus.cur, dir = V.keyDir(k);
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
        V.focus.move(dir);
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

  /* ----------------------------------------------------------- widgets ---- */

  V.ui = {};
  V.ui.button = function (label, onClick, cls) {
    var b = V.el('div', 'btn' + (cls ? ' ' + cls : ''), label);
    return V.focusable(b, onClick);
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
        row.appendChild(V.el('div', 'name', o.label + (o.value === current ? '   ✓' : '')));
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
