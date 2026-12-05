/*
 * parse.js: the three text formats an IPTV playlist uses — M3U, XMLTV (the
 * guide) and SRT subtitles. All scanning by hand: an old TV should not build
 * a DOM for a 40 MB guide file.
 */
(function (window) {
  'use strict';
  var V = window.V;
  var dec = V.decodeEntities;

  /* -------------------------------------------------------------- M3U ---- */

  function parseInfo(s) {
    var attrs = {}, m, re = /([A-Za-z0-9_-]+)="([^"]*)"/g;
    while ((m = re.exec(s))) attrs[m[1].toLowerCase()] = dec(m[2]);
    var quoted = false, cut = -1;
    for (var i = 0; i < s.length; i++) {
      var ch = s.charAt(i);
      if (ch === '"') quoted = !quoted;
      else if (ch === ',' && !quoted) { cut = i; break; }
    }
    var name = cut >= 0 ? s.substring(cut + 1) : s;
    return {
      name: V.trim(dec(name)),
      group: V.trim(attrs['group-title'] || ''),
      logo: attrs['tvg-logo'] || attrs.logo || '',
      epgId: V.trim(attrs['tvg-id'] || ''),
      type: (attrs['tvg-type'] || '').toLowerCase(),
      url: ''
    };
  }

  /* Returns [{name, group, logo, epgId, type, url}]. */
  V.parseM3U = function (text) {
    var out = [], lines = String(text).split('\n'), cur = null, i, j;
    for (i = 0; i < lines.length; i++) {
      var line = lines[i];
      if (line.length && line.charCodeAt(line.length - 1) === 13) line = line.slice(0, -1);
      if (!line) continue;
      if (line.charCodeAt(0) === 35) {                       /* '#' */
        if (line.indexOf('#EXTINF:') === 0) cur = parseInfo(line.substring(8));
        else if (cur && line.indexOf('#EXTGRP:') === 0) cur.group = V.trim(line.substring(8));
        continue;
      }
      line = V.trim(line);
      if (!line) continue;
      if (!cur) {
        /* A bare list of addresses (no #EXTINF lines). */
        if (/^[a-z][a-z0-9+.-]*:\/\//i.test(line)) {
          cur = { name: '', group: '', logo: '', epgId: '', type: '', url: '' };
        } else continue;
      }
      cur.url = line;
      out.push(cur);
      cur = null;
    }
    for (j = 0; j < out.length; j++) {
      if (!out[j].name) out[j].name = 'Channel ' + (j + 1);
      if (!out[j].group) out[j].group = 'Uncategorized';
    }
    return out;
  };

  var SERIES_RE = /^(.*?)(?:[\s._-]+)?[Ss](\d{1,2})[\s._-]*[Ee](\d{1,3})(?![\d])/;
  var VOD_GROUP_RE = /\b(movie|movies|film|films|vod|cinema|series|season|seasons|show|shows|episode|episodes)\b/i;
  var VOD_URL_RE = /\.(mp4|mkv|avi|mov|m4v|webm|divx)(\?|$)/i;

  /* live | vod | series, plus the series parts when it is an episode. */
  V.classifyM3U = function (item) {
    var m = SERIES_RE.exec(item.name);
    var vodish = VOD_GROUP_RE.test(item.group) || item.type === 'movie' || item.type === 'series' || VOD_URL_RE.test(item.url);
    if (m && (vodish || item.type === 'series')) {
      return { kind: 'series', series: V.trim(m[1]) || item.group, season: +m[2], episode: +m[3] };
    }
    if (vodish) return { kind: 'vod' };
    return { kind: 'live' };
  };

  /* ------------------------------------------------------------ XMLTV ---- */

  function xmltvTime(s) {
    if (!s) return 0;
    var m = /^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?\s*([+-]\d{4})?/.exec(s);
    if (!m) return 0;
    var y = +m[1], mo = +m[2] - 1, d = +m[3], h = +m[4], mi = +m[5], se = +(m[6] || 0);
    if (m[7]) {
      var off = (+m[7].substring(1, 3)) * 60 + (+m[7].substring(3, 5));
      if (m[7].charAt(0) === '-') off = -off;
      return Date.UTC(y, mo, d, h, mi, se) - off * 60000;
    }
    return new Date(y, mo, d, h, mi, se).getTime();          /* no offset: local time */
  }
  function attr(block, name) {
    var at = block.indexOf(' ' + name + '="');
    if (at < 0) return '';
    var a = at + name.length + 3, b = block.indexOf('"', a);
    return b < 0 ? '' : dec(block.substring(a, b));
  }
  function tagText(block, tag) {
    var a = block.indexOf('<' + tag);
    if (a < 0) return '';
    a = block.indexOf('>', a);
    if (a < 0) return '';
    var b = block.indexOf('</' + tag + '>', a);
    if (b < 0) return '';
    var s = block.substring(a + 1, b);
    /* CDATA */
    if (s.indexOf('<![CDATA[') === 0) s = s.substring(9, s.length - 3);
    return V.trim(dec(s.replace(/<[^>]*>/g, '')));
  }

  /* {byId: {channelId: [{s,e,t,d}]}, nameToId: {NAME: id}}.
   * Only programmes from `from` to `to` (ms) are kept, so a week of guide
   * for 5000 channels does not sit in memory. */
  V.parseXMLTV = function (text, from, to) {
    var byId = {}, nameToId = {}, pos = 0, a, b, block, id, s, e;
    text = String(text);
    /* Channels: display-name -> id. */
    while (true) {
      a = text.indexOf('<channel ', pos);
      if (a < 0) break;
      b = text.indexOf('</channel>', a);
      if (b < 0) break;
      block = text.substring(a, b);
      pos = b + 10;
      id = attr(block, 'id');
      if (!id) continue;
      var dn = tagText(block, 'display-name');
      if (dn) {
        var key = dn.toUpperCase();
        if (!nameToId[key]) nameToId[key] = id;
      }
    }
    pos = 0;
    while (true) {
      a = text.indexOf('<programme ', pos);
      if (a < 0) break;
      b = text.indexOf('</programme>', a);
      var end = 12;
      if (b < 0) { b = text.indexOf('/>', a); end = 2; }   /* <programme … /> */
      if (b < 0) break;
      block = text.substring(a, b);
      pos = b + end;
      id = attr(block, 'channel');
      if (!id) continue;
      s = xmltvTime(attr(block, 'start'));
      e = xmltvTime(attr(block, 'stop'));
      if (!s || !e || e <= s) continue;
      if (e < from || s > to) continue;
      var list = byId[id] || (byId[id] = []);
      list.push({ s: s, e: e, t: tagText(block, 'title') || '—', d: tagText(block, 'desc') });
    }
    for (var k in byId) {
      byId[k].sort(function (p, q) { return p.s - q.s; });
    }
    return { byId: byId, nameToId: nameToId };
  };

  /* ------------------------------------------------------------- SRT ---- */

  V.srtToVtt = function (text) {
    text = String(text).replace(/\r\n?/g, '\n');
    if (text.indexOf('WEBVTT') === 0) return text;
    return 'WEBVTT\n\n' + text.replace(/(\d{1,2}:\d{2}:\d{2}),(\d{1,3})/g, '$1.$2');
  };

  /* ----------------------------------------------------------- tests ---- */

  V.parse = { xmltvTime: xmltvTime, parseInfo: parseInfo };
})(window);
