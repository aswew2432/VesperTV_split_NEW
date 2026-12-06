/*
 * player.js: playback through a plain <video> element.
 *
 * - The source is changed the way LG documents for old webOS: remove every
 *   <source>, call load(), then append the new <source> and load() again.
 * - No request headers can be set from a browser, so the provider has to
 *   accept the TV's own User-Agent (the same one its other apps send).
 * - Audio / subtitle tracks: the TV's media service (com.webos.media) is
 *   asked for the tracks of the playing stream through video.mediaId. This
 *   is not part of the public web API, so it is best effort; external
 *   subtitle files from the panel are loaded as WebVTT <track>s.
 */
(function (window, document) {
  'use strict';
  var V = window.V, K = V.KEYS;
  var video, root, st = null, prevFocus = null, fullPrev = null, token = 0;

  function $(id) { return document.getElementById(id); }

  /* Full screen, or laid over the video slot of the Live TV screen. */
  function place() {
    var r;
    if (st && st.slot && !st.full) {
      r = st.slot.getBoundingClientRect();
      root.style.left = r.left + 'px';
      root.style.top = r.top + 'px';
      root.style.width = r.width + 'px';
      root.style.height = r.height + 'px';
      root.classList.add('slot');
    } else {
      root.style.left = '';
      root.style.top = '';
      root.style.width = '';
      root.style.height = '';
      root.classList.remove('slot');
    }
  }
  function changed(item) {
    if (typeof V.player.onChange === 'function') { try { V.player.onChange(item); } catch (e) { /* the screen may be gone */ } }
  }

  function spinner(on) { V.show($('player-spin'), on); }
  function showControls(on, sticky) {
    V.show($('player-top'), on);
    V.show($('player-bottom'), on);
    if (st && st.hideTimer) { clearTimeout(st.hideTimer); st.hideTimer = null; }
    if (on && st && !sticky) {
      st.hideTimer = setTimeout(function () {
        if (st && st.mode === 'play' && !video.paused) showControls(false);
      }, 5000);
    }
  }
  function controlsVisible() { return !$('player-top').classList.contains('hidden'); }
  function osd(text, ms) {
    var o = $('player-osd');
    o.textContent = text;
    V.show(o, true);
    if (o._timer) clearTimeout(o._timer);
    o._timer = setTimeout(function () { V.show(o, false); }, ms || 2200);
  }

  function entry(item, live) {
    return {
      pl: st.plId, kind: item.kind, id: item.id, name: item.name, sub: item.sub || '',
      series: item.seriesName || '', poster: item.poster || '', logo: item.logo || '',
      sid: item.sid, ext: item.ext, url: item.url, seriesId: item.seriesId,
      epgId: item.epgId, live: live, pos: 0, dur: 0
    };
  }

  function savePosition(force) {
    if (!st || st.live) return;
    var now = Date.now();
    if (!force && now - st.lastSave < 5000) return;
    st.lastSave = now;
    var pos = 0, dur = 0;
    try { pos = video.currentTime || 0; dur = video.duration || 0; } catch (e) { return; }
    if (!isFinite(dur)) dur = 0;
    if (!pos) return;
    if (dur && pos > dur - 15) {
      V.resume.clear(st.plId, st.item.kind, st.item.id);
      var done = entry(st.item, false);
      done.pos = 0; done.dur = dur;
      V.recent.push(done);
      return;
    }
    V.resume.set(st.plId, st.item.kind, st.item.id, pos, dur);
    var r = entry(st.item, false);
    r.pos = pos; r.dur = dur;
    V.recent.push(r);
  }

  function updateTime() {
    if (!st) return;
    var pos = 0, dur = 0;
    try { pos = video.currentTime || 0; dur = video.duration || 0; } catch (e) { /* not ready */ }
    if (st.live) {
      $('player-pos').textContent = 'LIVE';
      $('player-dur').textContent = st.list && st.list.length ? 'Channel ' + (st.index + 1) + ' of ' + st.list.length : '';
      V.show($('player-bar'), false);
    } else {
      $('player-pos').textContent = V.duration(pos);
      $('player-dur').textContent = dur && isFinite(dur) ? V.duration(dur) : '';
      V.show($('player-bar'), true);
      var pct = dur && isFinite(dur) ? Math.min(100, Math.max(0, pos / dur * 100)) : 0;
      $('player-fill').style.width = pct.toFixed(2) + '%';
    }
  }

  function updateInfo() {
    var mine = st.token, item = st.item;
    $('player-title').textContent = item.name || '';
    $('player-desc').textContent = '';
    $('player-top').classList.remove('expanded');
    $('player-hint').textContent = st.live
      ? (st.slot && !st.full
        ? 'OK  Full screen      Up / Down  Channels      Yellow  Guide      Red  Favorite      Back  Close'
        : 'Up / Down  Channel      OK  Info      Yellow  Subtitles / audio      Red  Favorite      Back  Close')
      : 'OK  Pause      Left / Right  Seek      Yellow  Subtitles / audio      Red  Favorite      Back  Close';
    if (!st.live) {
      $('player-sub').textContent = (item.seriesName ? item.seriesName + ' · ' : '') + (item.sub || '');
      return;
    }
    var head = 'LIVE' + (st.list && st.list.length ? '   ·   ' + (st.index + 1) + ' / ' + st.list.length : '');
    $('player-sub').textContent = head;
    V.epg.nowNext(item).then(function (nn) {
      if (!st || st.token !== mine) return;
      st.nn = nn;
      var lines = [];
      if (nn.now) lines.push(V.clock(nn.now.s) + '  ' + nn.now.t);
      if (nn.next) lines.push('Next ' + V.clock(nn.next.s) + '  ' + nn.next.t);
      $('player-sub').textContent = head + (lines.length ? '   —   ' + lines.join('     ') : '');
      $('player-desc').textContent = (nn.now && nn.now.d) || (nn.next && nn.next.d) || '';
    });
  }

  function play() {
    try {
      var p = video.play();
      if (p && p.catch) p.catch(function () { /* the viewer can press OK */ });
    } catch (e) { /* not ready */ }
  }

  function load() {
    st.token = ++token;
    var mine = st.token;
    st.mode = 'loading';
    st.url = V.catalog.playUrl(st.item);
    st.sub = 'off';
    st.audio = null;
    st.luna = null;
    setMenu(null);
    setError(null);
    showControls(true);
    updateInfo();
    updateTime();
    spinner(true);
    /* LG's rule for changing the source on old webOS. */
    while (video.firstChild) video.removeChild(video.firstChild);
    try { video.load(); } catch (e) { /* ignore */ }
    var src = document.createElement('source');
    src.src = st.url;
    src.addEventListener('error', function () {
      /* Only for this load: the viewer may have changed channel meanwhile. */
      setTimeout(function () { if (st && st.token === mine) onError(); }, 400);
    }, false);
    video.appendChild(src);
    try { video.load(); } catch (e) { /* ignore */ }
    play();
  }

  function onError() {
    if (!st || st.mode === 'error') return;
    spinner(false);
    if (st.live && st.retries < 2) {
      if (st.retryTimer) return;            /* one retry at a time */
      st.retries++;
      osd('Trying again… (' + st.retries + ' of 2)');
      st.retryTimer = setTimeout(function () { if (st) load(); }, 3000);
      return;
    }
    st.mode = 'error';
    showControls(false);
    var box = $('player-error');
    V.clear(box);
    box.appendChild(V.el('h2', '', 'This stream did not play'));
    var text = 'The TV could not open ' + (st.live ? 'this channel' : 'this video') + '.';
    if (V.catalog.pl && V.catalog.pl.type === 'xtream' && st.item.kind === 'live') {
      text += ' If every channel fails, try the other live format in Settings (HLS or MPEG-TS).';
    }
    box.appendChild(V.el('div', 'body', text));
    var btns = V.el('div', 'buttons');
    btns.appendChild(V.ui.button('Try again', function () { st.retries = 0; load(); }, 'primary'));
    if (st.live && V.catalog.pl && V.catalog.pl.type === 'xtream') {
      btns.appendChild(V.ui.button('Use ' + (V.settings.get('liveFormat') === 'ts' ? 'HLS' : 'MPEG-TS'), function () {
        V.settings.set('liveFormat', V.settings.get('liveFormat') === 'ts' ? 'm3u8' : 'ts');
        st.retries = 0;
        load();
      }));
    }
    btns.appendChild(V.ui.button('Close', function () { V.player.close(); }));
    box.appendChild(btns);
    V.show(box, true);
    V.focus.clear();
    V.focus.first(box);
  }
  function setError(on) {
    var box = $('player-error');
    if (!on) { V.show(box, false); V.clear(box); }
  }

  /* ------------------------------------------------------ tracks menu ---- */

  function lunaInfo(cb) {
    var id = video.mediaId;
    if (!id || !V.lunaAvailable()) { cb(null); return; }
    var done = false, handle = { cancel: function () {} };
    function finish(v) {
      if (done) return;
      done = true;
      try { handle.cancel(); } catch (e) { /* already gone */ }
      cb(v);
    }
    handle = V.luna('luna://com.webos.media', 'subscribe', { mediaId: id }, function (r) {
      var pi = r && r.sourceInfo && r.sourceInfo.programInfo;
      if (pi) finish({ audio: pi.audioTrack || [], text: pi.textTrack || [] });
    }, function () { finish(null); }, true);
    setTimeout(function () { finish(null); }, 5000);
  }
  function trackLabel(t, i) {
    var lang = t.language || t.lang || '';
    var name = t.name || t.title || '';
    var bits = [];
    if (name) bits.push(name);
    if (lang && lang !== 'und') bits.push(lang);
    if (!bits.length && t.codec) bits.push(t.codec);
    return bits.length ? bits.join(' · ') : 'Track ' + (i + 1);
  }
  function selectAudio(index) {
    V.luna('luna://com.webos.media', 'selectTrack', { mediaId: video.mediaId, type: 'audio', index: index },
      function () { osd('Audio track changed'); }, function () { osd('This TV would not change the audio track'); });
  }
  function selectText(index) {
    V.luna('luna://com.webos.media', 'setSubtitleEnable', { mediaId: video.mediaId, enable: index >= 0 }, null, null);
    if (index >= 0) {
      V.luna('luna://com.webos.media', 'selectTrack', { mediaId: video.mediaId, type: 'text', index: index },
        function () { osd('Subtitles on'); }, function () { osd('This TV would not switch subtitles'); });
    }
  }
  function clearTracks() {
    V.$$('track', video).forEach(function (t) { video.removeChild(t); });
  }
  function attachTrack(label, lang, vtt) {
    clearTracks();
    var tr = document.createElement('track');
    tr.kind = 'subtitles';
    tr.label = label;
    tr.srclang = (lang || 'en').substring(0, 8);
    tr.src = 'data:text/vtt;charset=utf-8,' + encodeURIComponent(vtt);
    function show() { if (tr.track) tr.track.mode = 'showing'; }
    tr.addEventListener('load', show, false);
    video.appendChild(tr);
    setTimeout(show, 400);
  }
  function useExternalSub(i, done) {
    var s = st.subs[i], mine = st.token;
    if (st.subCache[s.url]) { done(st.subCache[s.url]); return; }
    osd('Loading subtitles…');
    V.net.get(s.url, { timeout: 40000 }).then(function (text) {
      var vtt = V.srtToVtt(text);
      st.subCache[s.url] = vtt;
      if (st.token === mine) done(vtt);
    }, function (e) {
      osd('The subtitle file could not be read: ' + V.net.describe(e), 4000);
      done(null);
    });
  }
  function closeMenu() {
    setMenu(null);
    if (st) { st.mode = 'play'; showControls(true); }
  }
  function setMenu(node) {
    var m = $('player-menu');
    V.clear(m);
    if (node) { m.appendChild(node); V.show(m, true); } else V.show(m, false);
  }
  function menuRow(label, onClick, active) {
    var row = V.el('div', 'row');
    row.appendChild(V.el('div', 'name', label + (active ? '   ✓' : '')));
    return V.focusable(row, onClick);
  }
  function openTracks() {
    if (!st) return;
    st.mode = 'menu';
    showControls(true, true);
    var box = V.el('div');
    box.appendChild(V.el('h3', '', 'Subtitles'));
    box.appendChild(menuRow('Off', function () {
      clearTracks();
      selectText(-1);
      st.sub = 'off';
      closeMenu();
    }, st.sub === 'off'));
    st.subs.forEach(function (s, i) {
      box.appendChild(menuRow(s.lang + ' (file)', function () {
        useExternalSub(i, function (vtt) {
          if (!st || !vtt) return;
          attachTrack(s.lang, s.lang, vtt);
          st.sub = 'ext' + i;
          closeMenu();
          osd('Subtitles: ' + s.lang);
        });
      }, st.sub === 'ext' + i));
    });
    var note = V.el('div', 'note', 'Checking the stream for more tracks…');
    box.appendChild(note);
    V.focus.clear();
    setMenu(box);
    V.focus.first(box);
    lunaInfo(function (info) {
      if (!st || st.mode !== 'menu' || !box.parentNode) return;
      st.luna = info;
      if (info && info.text && info.text.length) {
        box.insertBefore(V.el('h3', '', 'Subtitles in the stream'), note);
        info.text.forEach(function (t, i) {
          var idx = t.index === undefined ? i : t.index;
          var row = menuRow(trackLabel(t, i), function () {
            clearTracks();
            selectText(idx);
            st.sub = 'txt' + idx;
            closeMenu();
          }, st.sub === 'txt' + idx);
          box.insertBefore(row, note);
        });
      }
      if (info && info.audio && info.audio.length > 1) {
        box.insertBefore(V.el('h3', '', 'Audio'), note);
        info.audio.forEach(function (t, i) {
          var idx = t.index === undefined ? i : t.index;
          var row = menuRow(trackLabel(t, i), function () {
            selectAudio(idx);
            st.audio = idx;
            closeMenu();
          }, st.audio === idx);
          box.insertBefore(row, note);
        });
      }
      if (!info) note.textContent = 'This TV does not report the tracks of this stream.';
      else if (!(info.text && info.text.length) && !(info.audio && info.audio.length > 1)) note.textContent = 'The stream has one audio track and no subtitles.';
      else note.textContent = '';
      V.lazy.schedule();
    });
  }

  /* ----------------------------------------------------------- keys ---- */

  function seek(delta) {
    if (!st || st.live) return;
    var now = Date.now();
    if (now - st.lastSeek < 220) return;
    st.lastSeek = now;
    var pos = 0, dur = 0;
    try { pos = video.currentTime; dur = video.duration || 0; } catch (e) { return; }
    /* No length (a live stream in a "film" item): there is nothing to seek in. */
    if (!dur || !isFinite(dur)) return;
    var to = Math.max(0, Math.min(dur - 1, pos + delta));
    try { video.currentTime = to; } catch (e) { return; }
    showControls(true);
    updateTime();
    osd(V.duration(to));
  }
  function togglePause() {
    if (!st || st.live) return;
    if (video.paused) play(); else { try { video.pause(); } catch (e) { /* ignore */ } }
    showControls(true, video.paused);
  }
  function zap(dir) {
    if (!st || !st.live || !st.list || !st.list.length) return;
    var i = st.index + dir;
    if (i < 0 || i >= st.list.length) { osd(dir < 0 ? 'First channel' : 'Last channel'); return; }
    V.player.open(st.list[i], { list: st.list, index: i, slot: st.slot, full: st.full });
    osd((i + 1) + '   ' + st.list[i].name);
  }
  function toggleFavorite() {
    if (!st) return;
    var on = V.favorites.toggle(entry(st.item, st.live));
    osd(on ? 'Added to favorites' : 'Removed from favorites');
  }
  function toggleInfo() {
    var t = $('player-top');
    if (!controlsVisible()) { showControls(true, !!st.live); return; }
    if (!st.live) { showControls(false); return; }
    if ($('player-desc').textContent) t.classList.toggle('expanded');
    else showControls(false);
  }

  /* ---------------------------------------------------------- public ---- */

  V.player = {
    onChange: null,          /* function (item or null): the screen marks the playing row */
    isOpen: function () { return !!st; },
    state: function () { return st; },
    /* In a slot the remote drives the screen's list, not the player. */
    wantsKeys: function () { return !!st && (!st.slot || st.full || st.mode === 'menu' || st.mode === 'error'); },
    setFull: function (on) {
      if (!st || !st.slot || st.full === on) return;
      var keep = V.focus.cur;
      st.full = on;
      place();
      showControls(true);
      V.focus.clear();
      if (on) fullPrev = keep;
      else {
        var p = fullPrev;
        fullPrev = null;
        if (p && document.body.contains(p) && p.offsetWidth > 0) V.focus.set(p, true);
        else V.focus.set(st.slot, true);
      }
    },
    tracks: function () { if (st && st.mode === 'play') openTracks(); },

    /* item: a live channel, movie or episode from the catalog.
     * opts: {list, index, start} — the channel list for ▲/▼ and the
     * position to start at (default: the saved resume point). */
    open: function (item, opts) {
      opts = opts || {};
      if (!st) prevFocus = V.focus.cur;
      var pl = V.catalog.pl, live = item.kind === 'live' || !!item.live;
      var saved = live ? null : V.resume.get(pl.id, item.kind, item.id);
      var start = opts.start !== undefined ? opts.start : (saved ? saved.pos : 0);
      if (st) {
        if (st.retryTimer) clearTimeout(st.retryTimer);
        savePosition(true);
      }
      st = {
        item: item, live: live, plId: pl.id, list: opts.list || null, index: opts.index || 0,
        start: start > 3 ? start : 0, token: 0, mode: 'loading', url: '',
        retries: 0, retryTimer: null, hideTimer: null, lastSeek: 0, lastSave: 0,
        subs: item.subtitles || [], subCache: {}, sub: 'off', audio: null, luna: null, nn: null,
        slot: opts.slot || null, full: !!opts.full
      };
      var r = entry(item, live);
      r.pos = st.start;
      V.recent.push(r);
      V.show(root, true);
      place();
      if (!st.slot) V.focus.clear();
      load();
      changed(item);
    },

    /* quiet: the screen is going away, so do not move the focus. */
    close: function (quiet) {
      if (!st) return;
      savePosition(true);
      if (st.retryTimer) clearTimeout(st.retryTimer);
      if (st.hideTimer) clearTimeout(st.hideTimer);
      try { video.pause(); } catch (e) { /* ignore */ }
      while (video.firstChild) video.removeChild(video.firstChild);
      try { video.load(); } catch (e) { /* ignore */ }
      V.show(root, false);
      st = null;
      place();
      changed(null);
      if (quiet) { prevFocus = null; fullPrev = null; return; }
      /* The screen under the player may show a new resume point. */
      var top = V.nav.top();
      if (top && top.onShow) top.onShow();
      var p = prevFocus;
      prevFocus = null;
      V.focus.clear();
      if (p && document.body.contains(p) && p.offsetWidth > 0) V.focus.set(p, true);
      else V.focus.first();
    },

    key: function (k) {
      if (!st) return false;
      if (st.mode === 'error' || st.mode === 'menu') {
        var dir = V.keyDir(k);
        if (dir) { V.focus.move(dir); return true; }
        if (k === K.ENTER) { var c = V.focus.cur; if (c) c.click(); return true; }
        if (V.isBack(k)) {
          if (st.mode === 'menu') closeMenu(); else V.player.close();
          return true;
        }
        return true;
      }
      switch (k) {
        case K.BACK: case K.ESC: case K.BACKSPACE: case K.STOP:
          if (st.slot && st.full) V.player.setFull(false); else V.player.close();
          return true;
        case K.ENTER: case K.PLAY: case K.PAUSE:
          if (st.live) toggleInfo(); else togglePause();
          return true;
        case K.LEFT: case K.REW: seek(-10); return true;
        case K.RIGHT: case K.FF: seek(10); return true;
        case K.UP: zap(-1); return true;
        case K.DOWN: zap(1); return true;
        case K.RED: toggleFavorite(); return true;
        case K.YELLOW: case K.MENU: openTracks(); return true;
        case K.BLUE: case K.INFO:
          if (st.slot) V.player.setFull(!st.full); else toggleInfo();
          return true;
        default: return true;
      }
    },

    init: function () {
      video = $('video');
      root = $('player');
      V.on(video, 'loadedmetadata', function () {
        if (st && st.start > 0 && !st.started) {
          st.started = true;
          try { video.currentTime = st.start; } catch (e) { /* not seekable */ }
        }
      });
      V.on(video, 'loadeddata', function () {
        if (st && st.start > 0 && !st.started) {
          st.started = true;
          try { video.currentTime = st.start; } catch (e) { /* not seekable */ }
        }
      });
      V.on(video, 'canplay', function () {
        spinner(false);
        if (st && st.mode === 'loading') st.mode = 'play';
      });
      V.on(video, 'playing', function () {
        spinner(false);
        if (st) { st.retries = 0; if (st.mode === 'loading') st.mode = 'play'; }
        showControls(true);
      });
      V.on(video, 'waiting', function () { if (st && st.mode !== 'error') spinner(true); });
      V.on(video, 'pause', function () { if (st) showControls(true, true); });
      V.on(video, 'timeupdate', function () { if (st) { updateTime(); savePosition(false); } });
      V.on(video, 'durationchange', function () { if (st) updateTime(); });
      V.on(video, 'ended', function () {
        if (!st || st.live) return;
        V.resume.clear(st.plId, st.item.kind, st.item.id);
        var r = entry(st.item, false);
        r.dur = isFinite(video.duration) ? video.duration : 0;
        V.recent.push(r);
        showControls(true, true);
      });
      V.on(video, 'error', function () { onError(); });
      /* The TV's Home key: stop the sound in the background. */
      V.on(document, 'visibilitychange', function () {
        if (document.hidden && st) {
          savePosition(true);
          if (!st.live) { try { video.pause(); } catch (e) { /* ignore */ } }
        }
      });
      V.on(window, 'pagehide', function () { if (st) savePosition(true); });
    }
  };
})(window, document);
