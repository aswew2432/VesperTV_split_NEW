/*
 * epg.js: the programme guide.
 *
 * Xtream: the panel is asked per channel (get_simple_data_table), three
 * channels at a time, and the answer is kept for 20 minutes.
 * M3U (or an Xtream panel that answers nothing): the XMLTV file at the
 * playlist's guide address is downloaded once, parsed, and looked up by
 * tvg-id (or by channel name when the playlist has no ids).
 */
(function (window) {
  'use strict';
  var V = window.V;
  var TTL = 20 * 60e3;

  function parseLocal(s) {
    var m = /^(\d{4})-(\d{2})-(\d{2})[ T](\d{2}):(\d{2})(?::(\d{2}))?/.exec(String(s || ''));
    if (!m) return 0;
    return new Date(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], +(m[6] || 0)).getTime();
  }
  function stamp(p, a, b) {
    var v = p[a] !== undefined && p[a] !== null && p[a] !== '' ? p[a] : p[b];
    if (v === undefined || v === null || v === '') return 0;
    if (typeof v === 'number') return v > 1e12 ? v : v * 1000;
    v = String(v);
    if (/^\d{9,13}$/.test(v)) { var n = +v; return n > 1e12 ? n : n * 1000; }
    return parseLocal(v);
  }
  function norm(list) {
    var out = [];
    for (var i = 0; i < list.length; i++) {
      var p = list[i];
      if (!p) continue;
      var s = stamp(p, 'start_timestamp', 'start'), e = stamp(p, 'stop_timestamp', 'end');
      if (!s || !e || e <= s) continue;
      out.push({ s: s, e: e, t: V.decodeEntities(p.title || '') || '—', d: V.decodeEntities(p.description || '') });
    }
    out.sort(function (a, b) { return a.s - b.s; });
    return out;
  }

  V.epg = {
    cache: {}, pending: {}, queue: [], running: 0,
    xml: null, xmlPromise: null, xmlError: null, gen: 0,

    reset: function () {
      this.gen++;
      this.cache = {};
      this.pending = {};
      this.queue = [];
      this.xml = null;
      this.xmlPromise = null;
      this.xmlError = null;
    },

    /* Three requests at a time, so a list of channels does not flood the panel. */
    throttle: function (fn) {
      var self = this;
      return new Promise(function (resolve, reject) {
        self.queue.push({ fn: fn, resolve: resolve, reject: reject });
        self.pump();
      });
    },
    pump: function () {
      var self = this;
      while (self.running < 3 && self.queue.length) {
        (function (job) {
          self.running++;
          job.fn().then(function (v) { self.running--; job.resolve(v); self.pump(); },
            function (e) { self.running--; job.reject(e); self.pump(); });
        })(self.queue.shift());
      }
    },

    programs: function (ch) {
      var self = this, pl = V.catalog.pl;
      if (!pl || !ch || ch.kind !== 'live') return Promise.resolve([]);
      var key = pl.id + '|' + ch.id, hit = this.cache[key], gen = this.gen;
      if (hit && Date.now() - hit.at < TTL) return Promise.resolve(hit.list);
      if (this.pending[key]) return this.pending[key];
      var job;
      if (pl.type === 'xtream') {
        job = this.throttle(function () {
          return V.xtream.get(pl, 'get_simple_data_table', { stream_id: ch.sid })
            .then(function (r) { return norm((r && r.epg_listings) || []); })
            .catch(function () { return []; })
            .then(function (list) { return list.length ? list : self.xmlLookup(ch); });
        });
      } else {
        job = this.xmlLookup(ch);
      }
      var p = job.then(function (list) {
        if (gen === self.gen) self.cache[key] = { at: Date.now(), list: list };
        delete self.pending[key];
        return list;
      }, function (e) {
        delete self.pending[key];
        throw e;
      });
      this.pending[key] = p;
      return p;
    },

    xmlLookup: function (ch) {
      var self = this;
      return this.ensureXml().then(function (xml) {
        if (!xml) return [];
        var id = ch.epgId || xml.nameToId[String(ch.name).toUpperCase()];
        return (id && xml.byId[id]) || [];
      }, function (e) {
        self.xmlError = e;
        return [];
      });
    },

    ensureXml: function () {
      var self = this, pl = V.catalog.pl;
      if (this.xml) return Promise.resolve(this.xml);
      if (this.xmlPromise) return this.xmlPromise;
      var url = V.trim(pl.epgUrl || '');
      if (!url && pl.type === 'xtream') url = V.xtream.xmltvUrl(pl);
      if (!url) return Promise.resolve(null);
      var key = 'xmltv:' + pl.id;
      var p = V.idb.get(key).then(function (cached) {
        if (cached && cached.url === url && Date.now() - cached.at < 12 * 3600e3) return cached.text;
        return V.net.get(url, { timeout: 300000 }).then(function (text) {
          V.idb.set(key, { url: url, at: Date.now(), text: text });
          return text;
        });
      }).then(function (text) {
        var now = Date.now();
        self.xml = V.parseXMLTV(text, now - 3 * 3600e3, now + 36 * 3600e3);
        return self.xml;
      });
      this.xmlPromise = p.catch(function (e) {
        self.xmlPromise = null;
        self.xmlError = e;
        throw e;
      });
      return this.xmlPromise;
    },

    /* {now, next, list} — never rejects. */
    nowNext: function (ch) {
      return this.programs(ch).then(function (list) {
        var now = Date.now(), cur = null, next = null;
        for (var i = 0; i < list.length; i++) {
          var p = list[i];
          if (p.s <= now && p.e > now) cur = p;
          else if (p.s > now) { next = p; break; }
        }
        return { now: cur, next: next, list: list };
      }, function () {
        return { now: null, next: null, list: [] };
      });
    },

    programAt: function (list, ms) {
      for (var i = 0; i < list.length; i++) if (list[i].s <= ms && list[i].e > ms) return list[i];
      return null;
    }
  };
})(window);
