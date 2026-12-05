/*
 * catalog.js: the Xtream Codes client and the one catalog the screens use
 * for both playlist types.
 *
 *   V.catalog.pl                 the active playlist
 *   V.catalog.groups(kind)       [{id, name, count}]   kind: live | vod | series
 *   V.catalog.items(kind, gid)   Promise([item])
 *   V.catalog.playUrl(item)      the stream address
 *   V.catalog.search(text)       Promise([item])
 *
 * Xtream: every live channel is loaded once (one request); movies and series
 * are loaded per group when opened, and all of them the first time a search
 * runs. M3U: the whole file is parsed once and kept in memory.
 */
(function (window) {
  'use strict';
  var V = window.V;

  function enc(s) { return encodeURIComponent(s === null || s === undefined ? '' : String(s)); }
  function serverBase(pl) { return V.trim(pl.server).replace(/\/+$/, ''); }
  function asList(r) { return Array.isArray(r) ? r : []; }
  function extOf(url) {
    var m = /\.([A-Za-z0-9]{2,4})(?:[?#]|$)/.exec(String(url || ''));
    return m ? m[1].toLowerCase() : 'mp4';
  }

  /* What people paste: "host:port", "http://host:port",
   * "http://host:port/player_api.php?username=…", "…/get.php?…". */
  V.normalizeServer = function (raw) {
    var s = V.trim(raw);
    if (!s) return '';
    if (!/^https?:\/\//i.test(s)) s = 'http://' + s;
    s = s.replace(/[?#].*$/, '');
    s = s.replace(/\/+(player_api|get|xmltv)\.php$/i, '');
    return s.replace(/\/+$/, '');
  };

  /* ---------------------------------------------------------- Xtream ---- */

  var X = V.xtream = {
    url: function (pl, action, extra) {
      var u = serverBase(pl) + '/player_api.php?username=' + enc(pl.username) + '&password=' + enc(pl.password);
      if (action) u += '&action=' + enc(action);
      if (extra) { for (var k in extra) u += '&' + enc(k) + '=' + enc(extra[k]); }
      return u;
    },
    get: function (pl, action, extra) {
      return V.net.getJson(this.url(pl, action, extra), { timeout: 90000 });
    },
    xmltvUrl: function (pl) {
      return serverBase(pl) + '/xmltv.php?username=' + enc(pl.username) + '&password=' + enc(pl.password);
    },
    login: function (pl) {
      return this.get(pl, '').then(function (r) {
        var ui = r && r.user_info;
        if (!ui || String(ui.auth) !== '1') {
          throw new V.NetError('auth', 0, 'The server did not accept this username and password.');
        }
        if (ui.status && String(ui.status).toLowerCase() !== 'active') {
          throw new V.NetError('auth', 0, 'This account is ' + ui.status + '.');
        }
        return r;
      });
    }
  };

  function groupsOf(r) {
    var out = [];
    asList(r).forEach(function (c) {
      if (!c || c.category_id === undefined) return;
      var name = V.trim(c.category_name || '');
      if (!name) return;
      out.push({ id: String(c.category_id), name: name });
    });
    return out;
  }
  function liveItems(r) {
    var out = [];
    asList(r).forEach(function (s, i) {
      if (!s || s.stream_id === undefined || s.stream_id === null) return;
      out.push({
        kind: 'live', id: String(s.stream_id), sid: s.stream_id,
        name: s.name || ('Channel ' + (i + 1)),
        groupId: String(s.category_id), logo: s.stream_icon || '',
        epgId: V.trim(s.epg_channel_id || ''), num: +s.num || (i + 1)
      });
    });
    out.sort(function (a, b) { return a.num - b.num; });
    return out;
  }
  function vodItems(r, groupId) {
    var out = [];
    asList(r).forEach(function (s, i) {
      if (!s || s.stream_id === undefined || s.stream_id === null) return;
      out.push({
        kind: 'vod', id: String(s.stream_id), sid: s.stream_id,
        name: s.name || ('Movie ' + (i + 1)), groupId: groupId,
        poster: s.stream_icon || '', ext: s.container_extension || 'mp4',
        year: String(s.year || '').substring(0, 4), rating: s.rating || ''
      });
    });
    return out;
  }
  function seriesItems(r, groupId) {
    var out = [];
    asList(r).forEach(function (s, i) {
      if (!s || s.series_id === undefined || s.series_id === null) return;
      out.push({
        kind: 'series', id: String(s.series_id), sid: s.series_id,
        name: s.name || ('Series ' + (i + 1)), groupId: groupId,
        poster: s.cover || '', year: String(s.releaseDate || s.year || '').substring(0, 4),
        rating: s.rating || '', plot: s.plot || ''
      });
    });
    return out;
  }
  function normSubs(list) {
    var out = [];
    asList(list).forEach(function (s) {
      if (!s || !s.subtitle_url) return;
      out.push({
        lang: s.subtitle_lang || s.subtitle_type || 'Subtitle',
        url: s.subtitle_url,
        ext: (s.subtitle_ext || extOf(s.subtitle_url)).toLowerCase()
      });
    });
    return out;
  }

  /* --------------------------------------------------------- catalog ---- */

  function emptyKind() { return { groups: [], items: [], loaded: {} }; }

  V.catalog = {
    pl: null,
    info: null,
    live: emptyKind(), vod: emptyKind(), series: emptyKind(),

    init: function (pl) {
      this.pl = pl;
      this.info = null;
      this.live = emptyKind();
      this.vod = emptyKind();
      this.series = emptyKind();
      V.epg.reset();
      return pl.type === 'xtream' ? this.initXtream(pl) : this.initM3U(pl);
    },

    initXtream: function (pl) {
      var self = this;
      return X.login(pl).then(function (info) {
        self.info = info;
        return Promise.all([
          X.get(pl, 'get_live_categories').then(function (r) { self.live.groups = groupsOf(r); }),
          X.get(pl, 'get_vod_categories').then(function (r) { self.vod.groups = groupsOf(r); }),
          X.get(pl, 'get_series_categories').then(function (r) { self.series.groups = groupsOf(r); }),
          X.get(pl, 'get_live_streams').then(function (r) { self.live.items = liveItems(r); })
        ]);
      });
    },

    initM3U: function (pl) {
      var self = this, key = 'm3u:' + pl.id;
      return V.idb.get(key).then(function (cached) {
        if (cached && cached.url === pl.m3uUrl && Date.now() - cached.at < 6 * 3600e3) return cached.text;
        return V.net.get(pl.m3uUrl, { timeout: 240000 }).then(function (text) {
          if (text.indexOf('#EXTINF') < 0 && !/^https?:\/\//m.test(text)) {
            throw new V.NetError('data', 0, 'That address did not return a playlist (M3U) file.');
          }
          V.idb.set(key, { url: pl.m3uUrl, at: Date.now(), text: text });
          return text;
        });
      }).then(function (text) {
        self.applyM3U(V.parseM3U(text));
      });
    },

    applyM3U: function (parsed) {
      var self = this, groups = { live: {}, vod: {}, series: {} }, seriesMap = {};
      function group(kind, name) {
        if (!groups[kind][name]) groups[kind][name] = { id: name, name: name };
      }
      for (var i = 0; i < parsed.length; i++) {
        var p = parsed[i], c = V.classifyM3U(p), g = p.group;
        if (c.kind === 'live') {
          group('live', g);
          self.live.items.push({
            kind: 'live', id: 'l' + i, name: p.name, groupId: g, logo: p.logo,
            epgId: p.epgId, url: p.url, num: self.live.items.length + 1
          });
        } else if (c.kind === 'vod') {
          group('vod', g);
          self.vod.items.push({
            kind: 'vod', id: 'v' + i, name: p.name, groupId: g, poster: p.logo,
            ext: extOf(p.url), url: p.url, year: '', rating: ''
          });
        } else {
          group('series', g);
          var sk = g + '\n' + c.series, s = seriesMap[sk];
          if (!s) {
            s = seriesMap[sk] = {
              kind: 'series', id: 's' + i, name: c.series, groupId: g, poster: p.logo,
              year: '', rating: '', plot: '', episodes: []
            };
            self.series.items.push(s);
          }
          if (!s.poster && p.logo) s.poster = p.logo;
          s.episodes.push({
            kind: 'episode', id: 'e' + i, name: p.name, sub: 'S' + c.season + 'E' + c.episode,
            season: c.season, ep: c.episode, ext: extOf(p.url), url: p.url,
            seriesId: s.id, dur: 0
          });
        }
      }
      ['live', 'vod', 'series'].forEach(function (kind) {
        var list = [];
        for (var name in groups[kind]) list.push(groups[kind][name]);
        self[kind].groups = list;
      });
    },

    groups: function (kind) {
      var k = this[kind], pl = this.pl, counts = {}, out = [], i;
      for (i = 0; i < k.items.length; i++) {
        counts[k.items[i].groupId] = (counts[k.items[i].groupId] || 0) + 1;
      }
      if (kind === 'live') {
        out.push({ id: '*', name: 'All channels', count: k.items.length });
        var fav = V.favorites.list(pl.id).filter(function (f) { return f.kind === 'live'; });
        if (fav.length) out.push({ id: 'fav', name: 'My favorites', count: fav.length });
      }
      for (i = 0; i < k.groups.length; i++) {
        var g = k.groups[i], c = counts[g.id] || 0;
        if (kind !== 'live' || c > 0) out.push({ id: g.id, name: g.name, count: c });
      }
      return out;
    },

    filterItems: function (kind, groupId) {
      var k = this[kind], pl = this.pl;
      if (groupId === '*') return k.items.slice(0);
      if (groupId === 'fav') {
        var ids = {};
        V.favorites.list(pl.id).forEach(function (f) { if (f.kind === kind) ids[f.id] = true; });
        return k.items.filter(function (it) { return ids[it.id]; });
      }
      return k.items.filter(function (it) { return it.groupId === groupId; });
    },

    items: function (kind, groupId) {
      var self = this, k = this[kind], pl = this.pl;
      if (pl.type === 'm3u' || kind === 'live' || k.loaded[groupId]) {
        return Promise.resolve(this.filterItems(kind, groupId));
      }
      if (groupId === '*') {
        return this.ensureAll(kind).then(function () { return self.filterItems(kind, '*'); });
      }
      return this.loadGroup(kind, groupId).then(function () { return self.filterItems(kind, groupId); });
    },

    loadGroup: function (kind, groupId) {
      var k = this[kind], pl = this.pl;
      var action = kind === 'vod' ? 'get_vod_streams' : 'get_series';
      return X.get(pl, action, { category_id: groupId }).then(function (r) {
        var fresh = kind === 'vod' ? vodItems(r, groupId) : seriesItems(r, groupId);
        k.items = k.items.filter(function (it) { return it.groupId !== groupId; }).concat(fresh);
        k.loaded[groupId] = true;
      });
    },

    /* Loads every group that is not loaded yet (three at a time). */
    ensureAll: function (kind, onProgress) {
      var self = this, k = this[kind];
      var todo = k.groups.filter(function (g) { return !k.loaded[g.id]; });
      if (!todo.length) return Promise.resolve();
      var next = 0, done = 0;
      function worker() {
        if (next >= todo.length) return Promise.resolve();
        var g = todo[next++];
        return self.loadGroup(kind, g.id).catch(function () { /* skip this group */ }).then(function () {
          done++;
          if (onProgress) onProgress(done, todo.length);
          return worker();
        });
      }
      return Promise.all([worker(), worker(), worker()]);
    },

    search: function (text, onProgress) {
      var self = this;
      text = V.trim(text).toLowerCase();
      if (text.length < 2) return Promise.resolve([]);
      return this.ensureAll('vod', onProgress).then(function () {
        return self.ensureAll('series', onProgress);
      }).then(function () {
        var out = [];
        ['live', 'vod', 'series'].forEach(function (kind) {
          var items = self[kind].items;
          for (var i = 0; i < items.length && out.length < 400; i++) {
            if (String(items[i].name).toLowerCase().indexOf(text) >= 0) out.push(items[i]);
          }
        });
        return out;
      });
    },

    playUrl: function (item) {
      var pl = this.pl;
      if (!pl || !item) return '';
      if (item.url) return item.url;
      var u = enc(pl.username) + '/' + enc(pl.password) + '/' + enc(item.sid);
      if (item.kind === 'live') {
        return serverBase(pl) + '/live/' + u + '.' + (V.settings.get('liveFormat') === 'ts' ? 'ts' : 'm3u8');
      }
      if (item.kind === 'vod') return serverBase(pl) + '/movie/' + u + '.' + (item.ext || 'mp4');
      if (item.kind === 'episode') return serverBase(pl) + '/series/' + u + '.' + (item.ext || 'mp4');
      return '';
    },

    vodInfo: function (item) {
      var pl = this.pl;
      if (pl.type !== 'xtream') {
        return Promise.resolve({
          name: item.name, plot: '', year: item.year, rating: item.rating, dur: 0,
          poster: item.poster, ext: item.ext, subtitles: []
        });
      }
      return X.get(pl, 'get_vod_info', { vod_id: item.sid }).then(function (r) {
        var info = (r && r.info) || {}, md = (r && r.movie_data) || {};
        return {
          name: info.name || md.name || item.name,
          plot: info.plot || info.description || '',
          year: String(info.year || info.releasedate || item.year || '').substring(0, 4),
          rating: info.rating || item.rating || '',
          dur: +info.duration_secs || 0,
          poster: info.movie_image || item.poster,
          genre: info.genre || '', cast: info.cast || '', director: info.director || '',
          ext: md.container_extension || info.container_extension || item.ext,
          subtitles: normSubs(info.subtitles || (r && r.subtitles))
        };
      });
    },

    seriesInfo: function (item) {
      var pl = this.pl;
      if (pl.type !== 'xtream') return Promise.resolve(this.m3uSeries(item));
      return X.get(pl, 'get_series_info', { series_id: item.sid }).then(function (r) {
        var info = (r && r.info) || {}, eps = (r && r.episodes) || {}, seasons = [];
        Object.keys(eps).forEach(function (key) {
          var list = eps[key];
          if (!Array.isArray(list)) return;
          var n = +key;
          if (isNaN(n)) n = seasons.length + 1;
          var out = list.map(function (e) {
            var ei = e.info || {};
            return {
              kind: 'episode', id: String(e.id), sid: e.id,
              name: e.title || ('Episode ' + (e.episode_num || '')),
              sub: 'S' + n + 'E' + (e.episode_num || '?'), season: n, ep: +e.episode_num || 0,
              ext: e.container_extension || 'mp4',
              dur: +e.duration || +ei.duration_secs || 0,
              plot: ei.plot || ei.description || '', seriesId: item.id,
              subtitles: normSubs(e.subtitles || ei.subtitles)
            };
          });
          out.sort(function (a, b) { return a.ep - b.ep; });
          seasons.push({ num: n, name: 'Season ' + n, episodes: out });
        });
        seasons.sort(function (a, b) { return a.num - b.num; });
        return {
          name: info.name || item.name,
          plot: info.plot || info.description || item.plot || '',
          year: String(info.releaseDate || info.year || item.year || '').substring(0, 4),
          rating: info.rating || item.rating || '', poster: info.cover || item.poster,
          genre: info.genre || '', cast: info.cast || '', seasons: seasons
        };
      });
    },

    m3uSeries: function (item) {
      var bySeason = {}, seasons = [];
      (item.episodes || []).forEach(function (e) {
        var key = e.season || 1;
        (bySeason[key] || (bySeason[key] = [])).push(e);
      });
      Object.keys(bySeason).forEach(function (key) {
        var list = bySeason[key].slice(0);
        list.sort(function (a, b) { return (a.ep || 0) - (b.ep || 0); });
        seasons.push({ num: +key, name: 'Season ' + key, episodes: list });
      });
      seasons.sort(function (a, b) { return a.num - b.num; });
      return {
        name: item.name, plot: item.plot || '', year: item.year || '', rating: item.rating || '',
        poster: item.poster, seasons: seasons
      };
    }
  };
})(window);
