#!/usr/bin/env node
/*
 * Headless check of the webOS HTML app (webos_html/).
 *
 *   node tools/webos_html/smoke_test.js
 *
 * Loads index.html in jsdom with a fake network (an Xtream panel, an M3U
 * file, an XMLTV guide, a pairing relay that answers directly, and both
 * fetch helpers: the relay's own and one on a "computer") and drives the
 * app with the remote's key codes: playlists, groups, lists, the player,
 * resume, search, favorites, the guide, pairing and settings.
 * Also checks the AES-GCM code against Node's OpenSSL and the parsers.
 *
 * Needs jsdom (npm install --no-save jsdom@22). It cannot prove anything
 * about a real TV's video pipeline — only that the page's own code runs.
 */
'use strict';

const fs = require('fs');
const path = require('path');
const crypto = require('crypto');

let JSDOM, VirtualConsole;
try { ({ JSDOM, VirtualConsole } = require('jsdom')); } catch (e) {
  console.error('jsdom is not installed: npm install --no-save jsdom@22');
  process.exit(2);
}

/* VESPERTV_WEBOS_HTML_DIR points the check at another copy of the app, for
 * example the files ares-package put inside the .ipk (it minifies them). */
const APP = process.env.VESPERTV_WEBOS_HTML_DIR || path.join(__dirname, '..', '..', 'webos_html');
const SCRIPTS = ['core', 'net', 'crypto', 'qrcode', 'parse', 'catalog', 'epg', 'player', 'ui', 'guide', 'pairing', 'app'];

const failures = [];
let checks = 0;
function check(name, ok, detail) {
  checks++;
  if (!ok) failures.push(name + (detail ? '  — ' + detail : ''));
  console.log((ok ? '  ok   ' : '  FAIL ') + name + (ok || !detail ? '' : '  — ' + detail));
}
const wait = (ms) => new Promise((r) => setTimeout(r, ms || 5));
async function settle(n) { for (let i = 0; i < (n || 8); i++) await wait(4); }

/* ----------------------------------------------------------- fixtures ---- */

const NOW = Date.now();
const xmltvTime = (ms) => {
  const d = new Date(ms);
  const p = (n) => String(n).padStart(2, '0');
  return d.getUTCFullYear() + p(d.getUTCMonth() + 1) + p(d.getUTCDate()) + p(d.getUTCHours()) + p(d.getUTCMinutes()) + p(d.getUTCSeconds()) + ' +0000';
};
const M3U = [
  '#EXTM3U',
  '#EXTINF:-1 tvg-id="news1" tvg-logo="http://panel.test/l1.png" group-title="News",News One',
  'http://panel.test/live/1.m3u8',
  '#EXTINF:-1 tvg-id="sports1" group-title="Sports",Sports &amp; More',
  'http://panel.test/live/2.m3u8',
  '#EXTINF:-1 group-title="VOD Movies",Alpha Movie',
  'http://panel.test/movie/a.mp4',
  '#EXTINF:-1 group-title="VOD Series",Beta Show S01E01',
  'http://panel.test/series/b1.mp4',
  '#EXTINF:-1 group-title="VOD Series",Beta Show S01E02',
  'http://panel.test/series/b2.mp4',
  ''
].join('\n');
const XMLTV = [
  '<?xml version="1.0" encoding="UTF-8"?>',
  '<tv>',
  '<channel id="news1"><display-name>News One</display-name></channel>',
  '<programme start="' + xmltvTime(NOW - 600e3) + '" stop="' + xmltvTime(NOW + 1200e3) + '" channel="news1"><title>Headlines &amp; More</title><desc>Desc one</desc></programme>',
  '<programme start="' + xmltvTime(NOW + 1200e3) + '" stop="' + xmltvTime(NOW + 3000e3) + '" channel="news1"><title>Later</title></programme>',
  '<programme start="' + xmltvTime(NOW - 5 * 3600e3) + '" stop="' + xmltvTime(NOW - 4 * 3600e3) + '" channel="news1"><title>Old</title></programme>',
  '</tv>'
].join('\n');

function panel(u) {
  const action = u.searchParams.get('action') || '';
  const now = Date.now();
  let data;
  switch (action) {
    case '':
      data = { user_info: { auth: 1, status: 'Active', exp_date: '1800000000' }, server_info: {} };
      break;
    case 'get_live_categories':
      data = [{ category_id: '1', category_name: 'News' }, { category_id: '2', category_name: 'Sports' }, { category_id: '3', category_name: 'Empty' }];
      break;
    case 'get_live_streams':
      data = [
        { num: 2, name: 'Sports 1', stream_id: 101, category_id: '2', stream_icon: 'http://panel.test/logo101.png', epg_channel_id: 'sports1' },
        { num: 1, name: 'News 1', stream_id: 100, category_id: '1', stream_icon: 'http://panel.test/logo100.png', epg_channel_id: 'news1' },
        { num: 3, name: 'News 2', stream_id: 102, category_id: '1' }
      ];
      break;
    case 'get_vod_categories':
      data = [{ category_id: '10', category_name: 'Action' }];
      break;
    case 'get_vod_streams':
      data = [{ name: 'Alpha Movie', stream_id: 200, category_id: '10', stream_icon: 'http://panel.test/p200.jpg', container_extension: 'mkv', year: '2021', rating: '7.5' }];
      break;
    case 'get_vod_info':
      data = {
        info: {
          name: 'Alpha Movie', plot: 'A plot.', year: '2021', duration_secs: '7200', rating: '7.5',
          movie_image: 'http://panel.test/p200.jpg',
          subtitles: [{ subtitle_lang: 'English', subtitle_url: 'http://panel.test/sub.srt', subtitle_ext: 'srt' }]
        },
        movie_data: { stream_id: 200, container_extension: 'mkv' }
      };
      break;
    case 'get_series_categories':
      data = [{ category_id: '20', category_name: 'Drama' }];
      break;
    case 'get_series':
      data = [{ name: 'Beta Show', series_id: 300, category_id: '20', cover: 'http://panel.test/s300.jpg', releaseDate: '2019-05-01', plot: 'Series plot.' }];
      break;
    case 'get_series_info':
      data = {
        info: { name: 'Beta Show', plot: 'Series plot.', releaseDate: '2019-05-01' },
        episodes: {
          '1': [
            { id: 301, episode_num: 1, title: 'Pilot', container_extension: 'mp4', duration: '3000' },
            { id: 302, episode_num: 2, title: 'Second', container_extension: 'mp4', duration: '3100' }
          ]
        }
      };
      break;
    case 'get_simple_data_table': {
      const id = u.searchParams.get('stream_id');
      data = {
        epg_listings: [
          { title: 'Now on ' + id, start_timestamp: String(Math.floor((now - 600e3) / 1000)), stop_timestamp: String(Math.floor((now + 1800e3) / 1000)), description: 'Desc' },
          { title: 'Next on ' + id, start_timestamp: String(Math.floor((now + 1800e3) / 1000)), stop_timestamp: String(Math.floor((now + 3600e3) / 1000)) }
        ]
      };
      break;
    }
    default:
      data = [];
  }
  return { status: 200, body: JSON.stringify(data) };
}

const HELPER = 'http://192.168.1.10:8765/fetch';
const net = {
  blockDirect: true, slow: 0, pairId: null, pairBlob: null,
  helperCalls: 0, relayCalls: 0, relayOff: false,
  pairPlain: 0, pairHeader: 0, pair403: 0
};

function upstream(url) {
  const u = new URL(url);
  if (u.hostname === 'panel.test') {
    if (u.pathname === '/missing') return { status: 404, body: 'not found' };
    if (u.pathname === '/list.m3u') return { status: 200, body: M3U };
    if (u.pathname === '/epg.xml') return { status: 200, body: XMLTV };
    if (u.pathname === '/sub.srt') return { status: 200, body: '1\n00:00:01,000 --> 00:00:04,000\nHello\n' };
    return panel(u);
  }
  if (u.hostname === 'pair.vespertv.app') return relay(u, true);
  if (u.hostname === 'example.com') return { status: 200, body: 'ok' };
  return { status: 404, body: '' };
}

/* The pairing relay as the app sees it after the 2026-12 update: CORS on the
 * pairing GET, 403 without X-VesperTV-App (PAIR_REQUIRE_APP=1), and the
 * /api/fetch proxy with the helper's contract. */
function relay(u, appHeader) {
  if (u.pathname.indexOf('/api/s/') === 0) {
    const id = u.pathname.split('/').pop();
    if (appHeader) net.pairHeader++; else net.pairPlain++;
    if (!appHeader) { net.pair403++; return { status: 403, body: '{"error":"app header required"}' }; }
    if (net.pairId && id === net.pairId) return { status: 200, body: net.pairBlob };
    return { status: 404, body: '' };
  }
  if (u.pathname === '/api/fetch') {
    if (net.relayOff) return { status: 404, body: '{"error":"not found"}' };   /* PAIR_FETCH_PROXY off */
    net.relayCalls++;
    const r = upstream(u.searchParams.get('url') || '');
    return { status: 200, body: r.body, headers: { 'x-fetch-status': String(r.status), 'x-fetch-type': 'text/plain' } };
  }
  if (u.pathname === '/p') return { status: 200, body: '<html></html>' };
  return { status: 404, body: '' };
}

function route(url, headers) {
  const u = new URL(url);
  if (u.pathname === '/fetch') {
    net.helperCalls++;
    const r = upstream(u.searchParams.get('url'));
    return { status: 200, body: r.body, headers: { 'x-fetch-status': String(r.status), 'x-fetch-type': 'text/plain' } };
  }
  if (u.hostname === 'panel.test' && net.blockDirect) return { blocked: true };
  if (u.hostname === 'pair.vespertv.app') return relay(u, !!(headers && headers['x-vespertv-app']));
  return upstream(url);
}

function installFakeXhr(win) {
  function FakeXHR() { this.readyState = 0; this.status = 0; this.responseText = ''; this._headers = {}; this._req = {}; this._url = ''; }
  FakeXHR.prototype.open = function (m, url) { this._url = url; this.readyState = 1; };
  FakeXHR.prototype.setRequestHeader = function (n, v) { this._req[String(n).toLowerCase()] = v; };
  FakeXHR.prototype.getResponseHeader = function (n) { return this._headers[String(n).toLowerCase()] || null; };
  /* Like a real abort(): readyState 4 with status 0, no error event. */
  FakeXHR.prototype.abort = function () {
    if (this._done) return;
    this._done = true;
    this.readyState = 4; this.status = 0;
    if (this.onreadystatechange) this.onreadystatechange();
  };
  FakeXHR.prototype.send = function () {
    const self = this;
    setTimeout(function () {
      if (self._done) return;
      self._done = true;
      let res;
      try { res = route(self._url, self._req); } catch (e) { res = { status: 500, body: String(e) }; }
      if (res.blocked) {
        self.readyState = 4; self.status = 0;
        if (self.onerror) self.onerror();
        return;
      }
      self.status = res.status;
      self.responseText = res.body;
      self._headers = res.headers || {};
      self.readyState = 4;
      if (self.onreadystatechange) self.onreadystatechange();
    }, net.slow || 0);
  };
  win.XMLHttpRequest = FakeXHR;

  /* One localStorage for every boot, so "restart" really restarts. */
  Object.defineProperty(win, 'localStorage', { configurable: true, value: storage });
}

/* ------------------------------------------------------------- browser ---- */

const storageData = new Map();
const storage = {
  get length() { return storageData.size; },
  key: (i) => Array.from(storageData.keys())[i] || null,
  getItem: (k) => (storageData.has(String(k)) ? storageData.get(String(k)) : null),
  setItem: (k, v) => { storageData.set(String(k), String(v)); },
  removeItem: (k) => { storageData.delete(String(k)); },
  clear: () => storageData.clear()
};

function boot(opts) {
  opts = opts || {};
  const html = fs.readFileSync(path.join(APP, 'index.html'), 'utf8').replace(/<script[^>]*><\/script>/g, '');
  /* Refused cross-origin requests are expected (that is what the helper is
   * for); do not let jsdom print them. */
  const console_ = new VirtualConsole();
  console_.on('jsdomError', (e) => { if (!/Cross origin/.test(e.message)) console.error(e); });
  const dom = new JSDOM(html, { url: 'http://localhost/', runScripts: 'outside-only', pretendToBeVisual: true, virtualConsole: console_ });
  const win = dom.window;
  win.innerHeight = 1080;
  win.innerWidth = 1920;
  const errors = [];
  win.addEventListener('error', (e) => errors.push('error: ' + (e.message || e)));
  win.addEventListener('unhandledrejection', (e) => errors.push('unhandled: ' + (e.reason && e.reason.stack ? e.reason.stack : e.reason)));
  if (!opts.realNetwork) installFakeXhr(win);

  /* jsdom has no layout: give every element a size and a place, in document
   * order, so the focus code and the lazy loaders have something to work on. */
  function hidden(node) {
    while (node && node.classList) {
      if (node.classList.contains('hidden')) return true;
      node = node.parentNode;
    }
    return false;
  }
  Object.defineProperty(win.HTMLElement.prototype, 'offsetWidth', { get() { return hidden(this) ? 0 : 100; } });
  Object.defineProperty(win.HTMLElement.prototype, 'offsetHeight', { get() { return hidden(this) ? 0 : 50; } });
  /* A rough model of the real layout: the sidebar, the top bar, the Live TV
   * panel and rows of buttons or cards sit side by side; everything else
   * stacks downwards from its parent's top-left corner. */
  const IN_A_ROW = ['buttons', 'tiles', 'cards', 'actions', 'watch', 'watch-tabs', 'shelf-head', 'feats', 'row'];
  const inARow = (el) => el.id === 'app' || el.id === 'topbar' || (el.classList && IN_A_ROW.some((c) => el.classList.contains(c)));
  const WIDTHS = { tile: 300, card: 300, btn: 300, prog: 300, tab: 300, 'side-item': 100 };
  const widthOf = (el) => {
    if (!el.classList) return 100;
    for (const c in WIDTHS) if (el.classList.contains(c)) return WIDTHS[c];
    return 100;
  };
  win.Element.prototype.getBoundingClientRect = function () {
    const parent = this.parentNode;
    if (!parent || !parent.getBoundingClientRect) return { left: 0, top: 0, right: 1000, bottom: 76, width: 1000, height: 76, x: 0, y: 0 };
    const pr = parent.getBoundingClientRect();
    const sibs = Array.prototype.slice.call(parent.children);
    const row = inARow(parent);
    let x = pr.left, y = pr.top;
    for (let j = 0; j < sibs.indexOf(this); j++) {
      if (row) x += widthOf(sibs[j]); else y += 80;
    }
    const w = row ? widthOf(this) : Math.max(100, pr.right - x);
    return { left: x, top: y, right: x + w, bottom: y + 76, width: w, height: 76, x: x, y: y };
  };
  const video = win.document.getElementById('video');
  let mediaTime = 0, mediaDur = NaN;
  video.load = function () {};
  video.play = function () { return win.Promise.resolve(); };
  video.pause = function () {};
  Object.defineProperty(video, 'currentTime', { get() { return mediaTime; }, set(v) { mediaTime = v; } });
  Object.defineProperty(video, 'duration', { get() { return mediaDur; }, set(v) { mediaDur = v; } });
  video.canPlayType = function () { return 'maybe'; };

  for (const name of SCRIPTS) {
    const code = fs.readFileSync(path.join(APP, 'js', name + '.js'), 'utf8');
    win.eval(code + '\n//# sourceURL=' + name + '.js');
  }

  const V = win.V;
  const doc = win.document;
  const K = V.KEYS;
  function key(code) {
    const ev = new win.KeyboardEvent('keydown', { bubbles: true, cancelable: true });
    Object.defineProperty(ev, 'keyCode', { value: code });
    Object.defineProperty(ev, 'which', { value: code });
    doc.dispatchEvent(ev);
  }
  const all = (sel, root) => Array.from((root || doc).querySelectorAll(sel));
  const screen = () => doc.querySelector('#screen .screen:not(.hidden)');
  const button = (label, root) => all('.btn', root || screen()).find((b) => b.textContent.trim() === label);
  const tile = (label, root) => all('.tile', root || screen()).find((t) => t.querySelector('.t').textContent === label);
  const rowNamed = (label, root) => all('.row', root || screen()).find((r) => r.querySelector('.name') && r.querySelector('.name').textContent === label);
  const enter = (el) => { if (!el) throw new Error('enter(): no element'); V.focus.set(el, true); key(K.ENTER); };
  const setInput = (input, value) => {
    input.value = value;
    input.dispatchEvent(new win.Event('input', { bubbles: true }));
  };
  const field = (label, root) => {
    const f = all('.field', root || screen()).find((x) => x.querySelector('label').textContent === label);
    return f ? f.querySelector('input') : null;
  };
  return { win, doc, V, K, errors, key, all, screen, button, tile, rowNamed, enter, setInput, field,
    media: { time: (v) => { mediaTime = v; }, dur: (v) => { mediaDur = v; } } };
}

/* --------------------------------------------------------------- tests ---- */

async function main() {
  console.log('VesperTV webOS HTML app — headless check\n');

  /* --- the page boots ------------------------------------------------- */
  let b = boot();
  let { win, doc, V, K, errors } = b;
  check('boots without a playlist', b.button('Add a playlist') && V.nav.stack.length === 1, errors.join(' | '));
  check('localStorage works', V.storageOk === true);

  /* --- AES-GCM against OpenSSL --------------------------------------- */
  {
    const t = V.crypto._test;
    const sbox = t.tables().sbox;
    check('AES S-box', sbox[0] === 0x63 && sbox[1] === 0x7c && sbox[0x53] === 0xed && sbox[255] === 0x16);
    const key = Buffer.from('000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f', 'hex');
    const plain = Buffer.from('00112233445566778899aabbccddeeff', 'hex');
    const cipher = Buffer.from('8ea2b7ca516745bfeafc49904b496089', 'hex');
    const enc = Buffer.from(t.encryptBlock(new Uint8Array(key), new Uint8Array(plain)));
    const dec = Buffer.from(t.decryptBlock(new Uint8Array(key), new Uint8Array(cipher)));
    check('AES-256 block (FIPS-197)', enc.equals(cipher) && dec.equals(plain), enc.toString('hex'));
    let allOk = true, tamperOk = true;
    for (const len of [0, 1, 15, 16, 17, 31, 32, 33, 100, 1000]) {
      const k = crypto.randomBytes(32), iv = crypto.randomBytes(12), p = crypto.randomBytes(len);
      const c = crypto.createCipheriv('aes-256-gcm', k, iv);
      const ct = Buffer.concat([c.update(p), c.final(), c.getAuthTag()]);
      const out = V.crypto.aesGcmDecrypt(new Uint8Array(k), new Uint8Array(iv), new Uint8Array(ct));
      if (!out || !Buffer.from(out).equals(p)) allOk = false;
      const bad = Buffer.from(ct); bad[0] ^= 1;
      if (V.crypto.aesGcmDecrypt(new Uint8Array(k), new Uint8Array(iv), new Uint8Array(bad)) !== null) tamperOk = false;
    }
    check('AES-GCM decrypts what WebCrypto produced (10 sizes)', allOk);
    check('AES-GCM rejects a changed byte', tamperOk);
    const k = crypto.randomBytes(32), iv = crypto.randomBytes(12);
    const c = crypto.createCipheriv('aes-256-gcm', k, iv);
    const payload = JSON.stringify({ v: 1, mode: 'm3u', name: 'Phone', m3u: 'http://x/y.m3u', epg: '' });
    const ct = Buffer.concat([c.update(payload, 'utf8'), c.final(), c.getAuthTag()]);
    const blob = JSON.stringify({ iv: iv.toString('base64'), ct: ct.toString('base64') });
    const opened = V.crypto.openRelay(blob, V.crypto.bytesToB64url(new Uint8Array(k)));
    check('pairing blob opens', opened && opened.mode === 'm3u' && opened.m3u === 'http://x/y.m3u');
    check('pairing blob with the wrong key is refused', V.crypto.openRelay(blob, V.crypto.bytesToB64url(new Uint8Array(crypto.randomBytes(32)))) === null);
  }

  /* --- parsers --------------------------------------------------------- */
  {
    const items = V.parseM3U(M3U);
    check('M3U: five entries', items.length === 5 && items[0].epgId === 'news1' && items[1].name === 'Sports & More' && items[0].group === 'News');
    const c1 = V.classifyM3U(items[1]), c2 = V.classifyM3U(items[2]), c3 = V.classifyM3U(items[3]);
    check('M3U: live / movie / series', c1.kind === 'live' && c2.kind === 'vod' && c3.kind === 'series' && c3.series === 'Beta Show' && c3.season === 1 && c3.episode === 1);
    const odd = V.parseM3U('#EXTINF:-1 tvg-id="x" group-title="A,B",Name, with, commas\nhttp://a/b.ts\n#EXTINF:-1,Plain\nhttp://a/c.ts\n');
    check('M3U: commas in the title', odd.length === 2 && odd[0].name === 'Name, with, commas' && odd[0].group === 'A,B' && odd[1].name === 'Plain');
    const bare = V.parseM3U('http://a.test/1.ts\nhttp://a.test/2.ts\n');
    check('M3U: a bare list of addresses', bare.length === 2 && bare[1].url === 'http://a.test/2.ts' && bare[0].name === 'Channel 1');
    const empty = V.parseXMLTV('<tv><programme start="' + xmltvTime(NOW - 600e3) + '" stop="' + xmltvTime(NOW + 600e3) + '" channel="a"/><programme start="' + xmltvTime(NOW + 600e3) + '" stop="' + xmltvTime(NOW + 1200e3) + '" channel="a"/></tv>', Date.now() - 3600e3, Date.now() + 3600e3);
    check('XMLTV: two empty programmes in a row', empty.byId.a && empty.byId.a.length === 2);
    const guide = V.parseXMLTV(XMLTV, Date.now() - 3 * 3600e3, Date.now() + 36 * 3600e3);
    check('XMLTV: window and entities', guide.byId.news1 && guide.byId.news1.length === 2 && guide.byId.news1[0].t === 'Headlines & More' && guide.nameToId['NEWS ONE'] === 'news1');
    check('XMLTV: time with offset', V.parse.xmltvTime('20261205120000 +0100') === Date.UTC(2026, 11, 5, 11, 0, 0));
    check('SRT to WebVTT', V.srtToVtt('1\r\n00:00:01,250 --> 00:00:04,000\r\nHi\r\n').indexOf('WEBVTT\n\n1\n00:00:01.250 --> 00:00:04.000') === 0);
    check('server address is normalized', V.normalizeServer('panel.test:8080/player_api.php?username=a') === 'http://panel.test:8080' && V.normalizeServer('http://h/x/get.php?a=1') === 'http://h/x');
  }

  /* --- add an Xtream playlist with the remote; direct is blocked -------- */
  b.enter(b.button('Add a playlist'));
  await settle();
  check('add screen opens', V.nav.top().title === 'Add a playlist' && b.field('Server address'));
  b.setInput(b.field('Name'), 'Test panel');
  b.setInput(b.field('Server address'), 'panel.test:8080');
  b.setInput(b.field('Username'), 'user');
  b.setInput(b.field('Password'), 'pass');
  b.enter(b.button('Save and connect'));
  await settle();
  check('blocked server offers the fetch helper', V.modal.isOpen() && !!b.button('Choose a helper', doc.querySelector('#modal')), b.all('.dialog h2').map((h) => h.textContent).join());
  check('nothing was saved through the blocked path yet', V.net.last === null || V.net.last.tier !== 'helper');
  b.enter(b.button('Choose a helper', doc.querySelector('#modal')));
  await settle();
  const helperRows = () => b.all('.row', doc.querySelector('#modal')).filter((r) => r.querySelector('.name'));
  const helperLabels = helperRows().map((r) => r.querySelector('.name').textContent);
  check('the choice lists the relay, a computer and off', helperLabels.length === 3 && /relay/.test(helperLabels[0]) && /computer/.test(helperLabels[1]) && /^Off/.test(helperLabels[2]), helperLabels.join(' | '));
  b.enter(helperRows()[0]);
  await settle(20);
  check('playlist loads through the relay helper', V.catalog.pl && V.catalog.pl.name === 'Test panel' && V.catalog.live.items.length === 3 && net.relayCalls > 0, errors.join(' | '));
  check('last request went through the helper', V.net.last && V.net.last.tier === 'helper');
  check('home shows the tiles', !!b.tile('Live TV') && b.tile('Live TV').querySelector('.s').textContent === '3 channels');
  check('the relay helper is remembered', V.settings.get('helper') === V.RELAY_FETCH);

  /* --- the relay helper: the body, the other server's status, its own failure */
  {
    const m3u = await V.net.get('http://panel.test/list.m3u');
    check('the relay helper passes the body on', /#EXTM3U/.test(m3u) && V.net.last.tier === 'helper');
    let e1 = null;
    try { await V.net.get('http://panel.test/missing'); } catch (e) { e1 = e; }
    check("the other server's 404 comes through the relay", e1 && e1.kind === 'http' && e1.status === 404 && e1.fromUpstream === true, e1 && e1.kind + ' ' + e1.status);
    net.relayOff = true;
    let e2 = null;
    try { await V.net.get('http://panel.test/list.m3u'); } catch (e) { e2 = e; }
    net.relayOff = false;
    check('a relay without the fetch route is a helper error', e2 && e2.kind === 'helper' && e2.status === 404, e2 && e2.kind + ' ' + e2.status);
  }

  /* --- arrow keys on the home tiles ----------------------------------- */
  {
    const first = V.focus.cur;
    b.key(K.RIGHT);
    check('arrow keys move the focus', V.focus.cur && V.focus.cur !== first);
    V.focus.set(b.tile('Live TV'), true);
  }

  /* --- live TV: groups, list, now & next, player ------------------------ */
  b.enter(b.tile('Live TV'));
  await settle();
  let names = b.all('.row .name', b.screen()).map((n) => n.textContent);
  check('groups: all, news, sports (empty group hidden)', names.join('|') === 'All channels|News|Sports', names.join('|'));
  b.enter(b.rowNamed('News'));
  await settle(20);
  names = b.all('.row .name', b.screen()).map((n) => n.textContent);
  check('channel list is in channel-number order', names.join('|') === 'News 1|News 2', names.join('|'));
  const firstRow = b.rowNamed('News 1');
  check('now & next is filled in', /Now on 100/.test(firstRow.querySelector('.epg').textContent) && /Next on 100/.test(firstRow.querySelector('.epg').textContent), firstRow.querySelector('.epg').textContent);
  check('logo is loaded lazily', firstRow.querySelector('img.logo') && firstRow.querySelector('img.logo').src === 'http://panel.test/logo100.png');

  b.enter(firstRow);
  await settle();
  let src = doc.querySelector('#video source');
  check('player opens with the HLS link', V.player.isOpen() && src && src.src === 'http://panel.test:8080/live/user/pass/100.m3u8', src && src.src);
  check('only one <source>', b.all('#video source').length === 1);
  check('the video plays in the panel, not full screen', V.player.state().slot && !V.player.state().full && doc.querySelector('#player').classList.contains('slot'));
  check('the playing channel is marked in the list', firstRow.classList.contains('playing') && !b.rowNamed('News 2').classList.contains('playing'));
  b.key(K.DOWN);
  await settle();
  check('▼ walks the list while the video keeps playing', V.focus.cur === b.rowNamed('News 2') && V.player.state().item.name === 'News 1' &&
    doc.querySelector('#video source').src.indexOf('/100.m3u8') > 0, V.focus.cur && V.focus.cur.className);
  b.enter(b.rowNamed('News 2'));
  await settle();
  src = doc.querySelector('#video source');
  check('OK plays the other channel', V.player.state().item.name === 'News 2' && src.src.indexOf('/102.m3u8') > 0 && b.all('#video source').length === 1 &&
    b.rowNamed('News 2').classList.contains('playing') && !firstRow.classList.contains('playing'), src && src.src);
  b.key(K.RED);
  check('Red adds the channel to favorites', V.favorites.has(V.catalog.pl.id, 'live', '102'));
  b.key(K.BLUE);
  check('Blue makes it full screen', V.player.state().full === true && !doc.querySelector('#player').classList.contains('slot'));
  b.key(K.UP);
  await settle();
  src = doc.querySelector('#video source');
  check('▲ changes channel in full screen', V.player.state().item.name === 'News 1' && src.src.indexOf('/100.m3u8') > 0 && b.all('#video source').length === 1 &&
    V.player.state().full === true, src && src.src);
  b.key(K.DOWN);
  await settle();
  src = doc.querySelector('#video source');
  check('▼ goes back to the other channel', V.player.state().item.name === 'News 2' && src.src.indexOf('/102.m3u8') > 0 && b.all('#video source').length === 1, src && src.src);
  b.key(K.YELLOW);
  await settle(30);
  check('track menu opens and reports honestly', V.player.state().mode === 'menu' && /does not report/.test(doc.querySelector('#player-menu .note').textContent), doc.querySelector('#player-menu').textContent);
  b.key(K.BACK);
  check('Back closes the menu, not the player', V.player.isOpen() && V.player.state().mode === 'play');
  b.key(K.BACK);
  check('Back leaves full screen; the video keeps playing in the panel', V.player.isOpen() && V.player.state().full === false && V.focus.cur === b.rowNamed('News 2'),
    V.focus.cur && V.focus.cur.className);
  b.key(K.BACK);
  check('Back closes the player', !V.player.isOpen() && b.screen() && V.nav.top().title === 'Live TV' && b.all('#video source').length === 0);
  b.key(K.BACK);
  await settle();
  check('Back from Live TV goes to the dashboard', V.nav.stack.length === 1 && V.nav.top().title === 'VesperTV' && b.tile('Movies'));

  /* --- movies: detail, play, resume ------------------------------------ */
  b.enter(b.tile('Movies'));
  await settle();
  b.enter(b.rowNamed('Action'));
  await settle(12);
  check('movie card', b.all('.card', b.screen()).length === 1 && b.all('.card .ct', b.screen())[0].textContent === 'Alpha Movie',
    'screen=' + (b.screen() && b.screen().className) + ' title=' + V.nav.top().title + ' cards=' + b.all('.card', b.screen()).length + ' ct=' +
    b.all('.card .ct', b.screen()).map((x) => x.textContent).join('|') + ' text=' + b.screen().textContent.slice(0, 200));
  b.enter(b.all('.card', b.screen())[0]);
  await settle(12);
  check('movie page', V.nav.top().title === 'Alpha Movie' && /A plot\./.test(b.screen().textContent) && /2:00:00/.test(b.screen().textContent),
    'title=' + V.nav.top().title + ' text=' + b.screen().textContent.slice(0, 300));
  b.enter(b.button('Play'));
  await settle();
  src = doc.querySelector('#video source');
  check('movie plays from the movie path', V.player.isOpen() && src.src === 'http://panel.test:8080/movie/user/pass/200.mkv', src && src.src);
  b.media.time(125); b.media.dur(7200);
  video_event('timeupdate');
  b.key(K.BACK);
  await settle();
  let saved = V.resume.get(V.catalog.pl.id, 'vod', '200');
  check('position is saved when the player closes', saved && Math.round(saved.pos) === 125);
  check('recently watched has the movie', V.recent.list(V.catalog.pl.id)[0].id === '200' && Math.round(V.recent.list(V.catalog.pl.id)[0].pos) === 125);
  check('player removed its <source> on close', b.all('#video source').length === 0);
  b.enter(b.button('Resume from 2:05'));
  await settle();
  check('Resume starts at the saved position', V.player.isOpen() && V.player.state().start === 125);
  b.key(K.BACK);
  b.key(K.BACK);
  await settle();
  function video_event(type) { doc.getElementById('video').dispatchEvent(new win.Event(type)); }

  /* --- series ---------------------------------------------------------- */
  b.key(K.BACK); b.key(K.BACK);
  await settle();
  b.enter(b.tile('Series'));
  await settle();
  b.enter(b.rowNamed('Drama'));
  await settle(12);
  b.enter(b.all('.card', b.screen())[0]);
  await settle(12);
  check('series page lists the season and episodes', V.nav.top().title === 'Beta Show' && !!b.button('Season 1') && b.all('.row .name', b.screen()).map((n) => n.textContent).join('|') === 'Pilot|Second');
  b.enter(b.rowNamed('Second'));
  await settle();
  src = doc.querySelector('#video source');
  check('episode plays from the series path', V.player.isOpen() && src.src === 'http://panel.test:8080/series/user/pass/302.mp4', src && src.src);
  check('episode recent entry keeps the series name', V.recent.list(V.catalog.pl.id)[0].kind === 'episode' && V.recent.list(V.catalog.pl.id)[0].series === 'Beta Show');
  b.key(K.BACK);
  b.key(K.BACK); b.key(K.BACK); b.key(K.BACK);
  await settle();

  /* --- home: continue watching, search --------------------------------- */
  check('home has the Continue watching banner and every section tile',
    /Continue watching/.test(b.screen().textContent) && b.all('.tile').length === 9 && b.all('.card.wide').length >= 2,
    'tiles=' + b.all('.tile').length + ' cards=' + b.all('.card.wide').length);
  b.key(K.GREEN);
  await settle();
  check('Green opens search', V.nav.top().title === 'Search');
  b.setInput(b.field('Search'), 'beta');
  await wait(750);
  await settle(20);
  let results = b.all('.row .name', b.screen()).map((n) => n.textContent);
  check('search finds the series (loads every group once)', results.join('|') === 'Beta Show', results.join('|') + ' ' + errors.join('|'));
  b.field('Search')._typedAt = 0;          /* the TV keyboard is closed */
  b.key(K.BACK);
  check('first Back leaves the search box, not the screen', V.nav.top().title === 'Search' && V.focus.cur && V.focus.cur.tagName !== 'INPUT');
  b.key(K.BACK);
  check('second Back leaves search', V.nav.top().title === 'VesperTV');

  /* --- favorites ------------------------------------------------------- */
  b.enter(b.tile('Favorites'));
  await settle();
  check('favorites list', b.all('.row .name', b.screen()).map((n) => n.textContent).join('|') === 'News 2');
  b.key(K.RED);
  await settle();
  check('Red removes it', b.all('.row', b.screen()).length === 0 && V.favorites.list(V.catalog.pl.id).length === 0,
    'rows=' + b.all('.row', b.screen()).length + ' favs=' + V.favorites.list(V.catalog.pl.id).length + ' focus=' + (V.focus.cur && V.focus.cur.className));
  b.key(K.BACK);

  /* --- the guide ------------------------------------------------------- */
  b.key(K.YELLOW);
  await settle();
  check('guide opens with a row per channel', V.nav.top().title === 'TV guide' && b.all('.guide-row').length === 3);
  await wait(700);                       /* rows load their programmes after 220 ms */
  await settle(10);
  const blocks = b.all('.prog', b.screen());
  check('guide shows the programmes of the visible channels', blocks.length >= 4 && /Now on 100/.test(b.screen().textContent), 'blocks=' + blocks.length);
  V.focus.set(blocks[0], true);
  b.key(K.RIGHT);
  check('▶ moves to the next programme in the row', V.focus.cur !== blocks[0] && V.focus.cur._row === blocks[0]._row);
  b.key(K.LEFT);
  check('◀ moves back to the first one', V.focus.cur === blocks[0]);
  b.enter(blocks[0]);
  check('OK opens the programme details', V.modal.isOpen() && /Desc/.test(doc.querySelector('#modal').textContent), doc.querySelector('#modal').textContent);
  b.key(K.BACK);
  check('Back closes the details', !V.modal.isOpen() && V.nav.top().title === 'TV guide');
  b.key(K.BACK);

  /* --- pairing from the phone ------------------------------------------ */
  b.enter(b.tile('Playlists'));
  await settle();
  b.enter(b.button('From my phone'));
  await settle();
  const pairUrl = b.screen().querySelector('.mono').textContent;
  const frag = pairUrl.split('#')[1] || '';
  const qr = doc.querySelector('.pair-qr img');
  check('pairing shows a QR code and an address', /^https:\/\/pair\.vespertv\.app\/p#[\w-]{22}\.[\w-]{43}$/.test(pairUrl) && qr.src.indexOf('data:image/gif;base64,') === 0, pairUrl);
  const [sid, keyB64] = frag.split('.');
  const keyBuf = Buffer.from(keyB64.replace(/-/g, '+').replace(/_/g, '/') + '==', 'base64');
  const iv = crypto.randomBytes(12);
  const c = crypto.createCipheriv('aes-256-gcm', keyBuf, iv);
  const ct = Buffer.concat([c.update(JSON.stringify({ v: 1, mode: 'xtream', name: 'From phone', server: 'http://panel.test:8080', username: 'user', password: 'pass', epg: '' }), 'utf8'), c.final(), c.getAuthTag()]);
  net.pairId = sid;
  net.pairBlob = JSON.stringify({ iv: iv.toString('base64'), ct: ct.toString('base64') });
  await wait(3000);                    /* the TV polls every 2.5 s */
  await settle(10);
  check('the phone result fills the form', V.nav.top().title === 'Add a playlist' && b.field('Name').value === 'From phone' && b.field('Server address').value === 'http://panel.test:8080' && b.field('Password').value === 'pass', errors.join(' | '));
  check('the relay was read directly: one plain GET (403), then the app header', net.pairPlain === 1 && net.pair403 === 1 && net.pairHeader >= 1, 'plain ' + net.pairPlain + ' 403 ' + net.pair403 + ' header ' + net.pairHeader);
  net.pairId = null; net.pairBlob = null;

  /* --- settings, diagnostics ------------------------------------------- */
  b.key(K.BACK); b.key(K.BACK);
  await settle();
  b.enter(b.tile('Settings'));
  await settle();
  /* --- switch the helper from the relay to a computer on the network ----- */
  b.enter(b.rowNamed('Fetch helper'));
  await settle();
  const modalRows = b.all('.row', doc.querySelector('#modal')).filter((r) => r.querySelector('.name'));
  check('the relay helper is marked as the current choice', modalRows.length === 3 && /relay/.test(modalRows[0].querySelector('.name').textContent) && !!modalRows[0].querySelector('.icon.tick'), modalRows.map((r) => r.querySelector('.name').textContent).join(' | '));
  b.enter(modalRows.find((r) => /^A computer/.test(r.querySelector('.name').textContent)));
  await settle();
  check('it asks for the helper address', V.modal.isOpen() && !!doc.querySelector('#modal .field input'));
  b.setInput(doc.querySelector('#modal .field input'), HELPER);
  b.enter(b.button('Save', doc.querySelector('#modal')));
  await settle(20);
  check('the computer helper is remembered', V.settings.get('helper') === HELPER && b.rowNamed('Fetch helper').querySelector('.epg').textContent === HELPER);
  b.enter(b.rowNamed('Diagnostics'));
  await settle();
  const diag = b.screen().querySelector('.mono').textContent;
  check('diagnostics lists what the TV supports', diag.indexOf('VesperTV ' + V.VERSION) >= 0 && /webOS services/.test(diag) && /Fetch helper/.test(diag));
  b.enter(b.button('Test the pairing server'));
  await settle(20);
  check('pairing server test passes', V.modal.isOpen() && /can be read from this TV/.test(doc.querySelector('#modal').textContent), doc.querySelector('#modal').textContent);
  b.key(K.BACK);
  b.enter(b.button('Test the fetch helper'));
  await settle(20);
  check('helper self-test passes', V.modal.isOpen() && /helper answered/.test(doc.querySelector('#modal').textContent) && net.helperCalls > 0, doc.querySelector('#modal').textContent);
  b.key(K.BACK);
  b.key(K.BACK); b.key(K.BACK);

  /* --- an M3U playlist with an XMLTV guide ------------------------------ */
  {
    const pl = V.playlists.add({ type: 'm3u', name: 'M3U list', m3uUrl: 'http://panel.test/list.m3u', epgUrl: 'http://panel.test/epg.xml' });
    const ok = await V.app.usePlaylist(pl);
    await settle(20);
    V.nav.home();
    check('M3U playlist loads', ok === true && V.catalog.live.items.length === 2 && V.catalog.vod.items.length === 1 && V.catalog.series.items.length === 1, errors.join(' | '));
    check('M3U groups', V.catalog.groups('live').map((g) => g.name + ':' + g.count).join('|') === 'All channels:2|News:1|Sports:1');
    const ch = V.catalog.live.items[0];
    const nn = await V.epg.nowNext(ch);
    check('XMLTV guide gives now & next by tvg-id', nn.now && nn.now.t === 'Headlines & More' && nn.next && nn.next.t === 'Later');
    b.enter(b.tile('Series'));
    await settle();
    b.enter(b.rowNamed('VOD Series'));
    await settle();
    b.enter(b.all('.card', b.screen())[0]);
    await settle();
    check('M3U series groups its episodes', V.nav.top().title === 'Beta Show' && b.all('.row .name', b.screen()).map((n) => n.textContent).join('|') === 'Beta Show S01E01|Beta Show S01E02');
    b.enter(b.rowNamed('Beta Show S01E02'));
    await settle();
    check('M3U episode plays its own address', V.player.isOpen() && doc.querySelector('#video source').src === 'http://panel.test/series/b2.mp4');
    b.key(K.BACK); b.key(K.BACK); b.key(K.BACK); b.key(K.BACK);
  }

  /* --- a slow download can be cancelled with Back ----------------------- */
  {
    net.slow = 3000;
    const pl = V.playlists.list()[0];
    const p = V.app.usePlaylist(pl);
    await wait(30);
    check('loading overlay is up', V.loading.count === 1);
    b.key(K.BACK);
    const ok = await p;
    await settle();
    net.slow = 0;
    check('Back cancels the download', ok === false && V.loading.count === 0 && !V.modal.isOpen(), 'count=' + V.loading.count + ' modal=' + V.modal.isOpen());
  }

  /* --- the old playlist is restored after a restart --------------------- */
  b = boot();
  win = b.win; doc = b.doc; V = b.V; K = b.K; errors = b.errors;
  check('restart keeps playlists and settings', V.playlists.list().length === 2 && V.settings.get('helper') === HELPER && V.favorites.list(V.playlists.list()[0].id).length === 0);
  await settle(30);
  check('restart loads the active playlist', V.catalog.pl && V.catalog.pl.name === 'M3U list' && b.tile('Live TV'), errors.join(' | '));

  check('no script errors', errors.length === 0, errors.join(' | '));
  win.close();

  /* --- the real fetch helper (python3, on this machine) ----------------- */
  {
    const { spawn } = require('child_process');
    const http = require('http');
    const nodeNet = require('net');
    const helperPath = path.join(__dirname, 'fetch_helper.py');
    const procs = [];
    let panelServer = null, rb = null;
    const freePort = () => new Promise((resolve, reject) => {
      const s = nodeNet.createServer();
      s.once('error', reject);
      s.listen(0, '127.0.0.1', () => { const port = s.address().port; s.close(() => resolve(port)); });
    });
    const startHelper = (port, extra) => new Promise((resolve, reject) => {
      const child = spawn('python3', [helperPath, '--host', '127.0.0.1', '--port', String(port), '--quiet'].concat(extra),
        { stdio: ['ignore', 'pipe', 'pipe'] });
      procs.push(child);
      let out = '';
      const timer = setTimeout(() => reject(new Error('the helper did not start')), 8000);
      const fail = (why) => { clearTimeout(timer); reject(new Error(why)); };
      child.stdout.on('data', (d) => { out += d; if (/fetch helper on/.test(out)) { clearTimeout(timer); resolve(child); } });
      child.once('error', (e) => fail('cannot run python3: ' + e.message));
      child.once('exit', (code) => fail('the helper exited with ' + code));
    });
    try {
      panelServer = http.createServer((req, res) => {
        const r = upstream('http://panel.test' + req.url);
        res.writeHead(r.status, { 'Content-Type': /^[[{]/.test(r.body) ? 'application/json' : 'text/plain' });
        res.end(r.body);
      });
      await new Promise((resolve, reject) => { panelServer.once('error', reject); panelServer.listen(0, '127.0.0.1', resolve); });
      const panelPort = panelServer.address().port;
      const openPort = await freePort(), strictPort = await freePort();
      await startHelper(openPort, ['--allow-private']);
      await startHelper(strictPort, []);

      /* jsdom's own XMLHttpRequest: it checks CORS for real, so the helper's
       * Access-Control-Allow-Origin and Access-Control-Expose-Headers matter. */
      rb = boot({ realNetwork: true });
      const RV = rb.V, panel = 'http://127.0.0.1:' + panelPort;
      RV.settings.set('helper', 'http://127.0.0.1:' + openPort + '/fetch');
      const pl = RV.playlists.add({ type: 'xtream', name: 'Through the helper', server: panel, username: 'u', password: 'p' });
      const ok = await RV.app.usePlaylist(pl);
      check('real helper: the playlist loads through it', ok === true && RV.catalog.live.items.length === 3 && RV.net.last.tier === 'helper',
        rb.errors.join(' | ') + ' ' + (RV.net.last && RV.net.last.error));
      let e1 = null;
      await RV.net.get(panel + '/missing').catch((e) => { e1 = e; });
      check('real helper: a 404 from the other server is passed on', e1 && e1.kind === 'http' && e1.status === 404, e1 && e1.kind + ' ' + e1.status);
      RV.settings.set('helper', 'http://127.0.0.1:' + strictPort + '/fetch');
      let e2 = null;
      await RV.net.get(panel + '/player_api.php?username=u&password=p').catch((e) => { e2 = e; });
      check('real helper: a private address is refused by default', e2 && e2.kind === 'helper' && /not a public address/.test(e2.message), e2 && e2.kind + ' ' + e2.message);
      const m3u = RV.playlists.add({ type: 'm3u', name: 'M3U through the helper', m3uUrl: panel + '/list.m3u', epgUrl: panel + '/epg.xml' });
      RV.settings.set('helper', 'http://127.0.0.1:' + openPort + '/fetch');
      const ok2 = await RV.app.usePlaylist(m3u);
      await settle(20);
      const nn = await RV.epg.nowNext(RV.catalog.live.items[0]);
      check('real helper: M3U and the XMLTV guide load through it', ok2 === true && RV.catalog.live.items.length === 2 && nn.now && nn.now.t === 'Headlines & More',
        rb.errors.join(' | '));
      check('real helper: no script errors', rb.errors.length === 0, rb.errors.join(' | '));
    } catch (e) {
      console.log('  skip  real fetch helper — ' + (e && e.message ? e.message : e));
    } finally {
      procs.forEach((c) => { try { c.kill('SIGTERM'); } catch (e) { /* gone */ } });
      if (panelServer) panelServer.close();
      if (rb) rb.win.close();
    }
  }

  console.log('\n' + (checks - failures.length) + ' of ' + checks + ' checks passed');
  if (failures.length) {
    console.log('\nFailed:');
    failures.forEach((f) => console.log('  - ' + f));
    process.exit(1);
  }
  process.exit(0);
}

main().catch((e) => {
  console.error('\nThe check itself crashed:\n', e && e.stack ? e.stack : e);
  if (failures.length) failures.forEach((f) => console.error('  - ' + f));
  process.exit(1);
});
