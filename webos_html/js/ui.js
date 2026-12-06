/*
 * ui.js: the screens — the dashboard, Live TV, groups, lists, movie and
 * series pages, search, favorites, recently watched, playlists, the
 * add-playlist form, phone pairing, settings and diagnostics.
 *
 * A screen is {title, side, hint, build(root), key(k), arrow(dir), back(),
 * onShow(), onHide(), onDestroy()}. V.nav keeps them on a stack; the
 * remote's Back pops it. "side" is the sidebar section the screen belongs
 * to (V.shell in core.js).
 */
(function (window, document) {
  'use strict';
  var V = window.V, K = V.KEYS;

  function scrollArea(root) {
    var sc = V.el('div', 'scroll');
    root.appendChild(sc);
    V.on(sc, 'scroll', V.lazy.schedule);
    return sc;
  }
  function count(n, one, many) { return n + ' ' + (n === 1 ? one : many); }
  function initials(name) {
    var words = V.trim(name).split(/\s+/), out = '';
    for (var i = 0; i < words.length && i < 2; i++) out += words[i].charAt(0).toUpperCase();
    return out || '?';
  }
  function favEntry(item) {
    var pl = V.catalog.pl;
    return {
      pl: pl.id, kind: item.kind, id: item.id, name: item.name, sub: item.sub || '',
      poster: item.poster || '', logo: item.logo || '', sid: item.sid, ext: item.ext,
      url: item.url, seriesId: item.seriesId, epgId: item.epgId, groupId: item.groupId
    };
  }
  function smallButton(label, onClick, cls, icon) {
    return V.ui.button(label, onClick, 'small' + (cls ? ' ' + cls : ''), icon);
  }
  function iconButton(icon, onClick, cls) {
    var b = V.el('div', 'btn small icon-only' + (cls ? ' ' + cls : ''));
    b.appendChild(V.icon(icon));
    return V.focusable(b, onClick);
  }
  function art(node, cls, src, name, contain) {
    if (src) {
      var img = V.el('img', cls + (contain ? ' contain' : ''));
      img.setAttribute('data-src', src);
      img.alt = '';
      node.appendChild(img);
      return img;
    }
    node.appendChild(V.el('div', cls + ' placeholder', initials(name)));
    return null;
  }

  /* Appends items in chunks and asks for the next chunk when the viewer
   * gets near the end, so a list of 20 000 movies is not one huge page. */
  function chunkList(container, items, make, size) {
    var i = 0, lastEnd = 0;
    size = size || 80;
    function more() {
      var end = Math.min(items.length, i + size);
      for (; i < end; i++) {
        var el = make(items[i], i), idx = i, prev = el._onFocus;
        el._onFocus = function () {
          if (prev) prev();
          if (idx >= lastEnd - 15 && idx < items.length - 1) more();
        };
        container.appendChild(el);
      }
      lastEnd = end;
      V.lazy.schedule();
      return i < items.length;
    }
    container._more = more;
    more();
  }

  /* ------------------------------------------------------------ rows ---- */

  /* opts: {slot, actions} — slot plays the channel in the Live TV panel's
   * video slot instead of full screen; actions adds the row buttons. */
  function liveRow(item, list, index, opts) {
    opts = opts || {};
    var pl = V.catalog.pl, row = V.el('div', 'row live');
    row.setAttribute('data-epg', '1');
    row.appendChild(V.el('div', 'num', item.num ? String(item.num) : ''));
    if (item.logo) {
      var img = V.el('img', 'logo');
      img.setAttribute('data-src', item.logo);
      img.alt = '';
      row.appendChild(img);
    }
    var mid = V.el('div', 'mid');
    mid.appendChild(V.el('div', 'name', item.name));
    var epg = V.el('div', 'epg');
    mid.appendChild(epg);
    row.appendChild(mid);
    if (opts.actions !== false) {
      var actions = V.el('div', 'actions');
      var favBtn = iconButton('heart', function () {
        var on = V.favorites.toggle(favEntry(item));
        favBtn.classList.toggle('on', on);
        V.toast(on ? 'Added to favorites' : 'Removed from favorites');
      }, V.favorites.has(pl.id, 'live', item.id) ? 'on' : '');
      actions.appendChild(favBtn);
      actions.appendChild(smallButton('Guide', function () { V.nav.push(V.ui.guide(item)); }));
      row.appendChild(actions);
    }
    V.focusable(row, function () {
      V.player.open(item, { list: list, index: index, slot: opts.slot || null });
    });
    row._item = item;
    row._askEpg = function () {
      V.epg.nowNext(item).then(function (nn) {
        V.clear(epg);
        if (nn.now) {
          epg.appendChild(V.el('b', '', nn.now.t));
          epg.appendChild(document.createTextNode('   ' + V.clock(nn.now.s) + '–' + V.clock(nn.now.e)));
        }
        if (nn.next) {
          if (nn.now) epg.appendChild(V.el('br'));
          epg.appendChild(document.createTextNode('Next ' + V.clock(nn.next.s) + '   ' + nn.next.t));
        }
      });
    };
    return row;
  }

  function card(item) {
    var c = V.el('div', 'card');
    art(c, 'poster', item.poster, item.name);
    c.appendChild(V.el('div', 'ct', item.name));
    c.appendChild(V.el('div', 'cs', item.year || (item.kind === 'series' ? 'Series' : 'Movie')));
    c._item = item;
    return V.focusable(c, function () { V.ui.openItem(item); });
  }

  /* A card for something saved (recent / favorite): a wide picture, the
   * title and a line that says what it is. */
  function savedCard(r, onOpen) {
    var c = V.el('div', 'card wide');
    art(c, 'poster', r.poster || r.logo, r.name, !!r.logo && !r.poster);
    var bar = V.el('div', 'cbar');
    bar.appendChild(V.el('div', 'ct', r.name));
    var sub = r.series ? r.series + (r.sub ? ' · ' + r.sub : '') : (r.sub || '');
    if (r.kind === 'live') sub = 'Live';
    else if (r.pos) sub += (sub ? '   ·   ' : '') + V.duration(r.pos);
    bar.appendChild(V.el('div', 'cs', sub));
    c.appendChild(bar);
    c._saved = r;
    return V.focusable(c, onOpen);
  }

  var KIND_LABEL = { live: 'Live', vod: 'Movie', series: 'Series', episode: 'Episode' };
  function savedRow(r, onOpen, extraButton) {
    var row = V.el('div', 'row saved');
    art(row, 'thumb', r.poster || r.logo, r.name, true);
    row.appendChild(V.el('div', 'tag', KIND_LABEL[r.kind] || ''));
    row.appendChild(V.el('div', 'name', r.name));
    var sub = r.sub || '';
    if (r.series) sub = r.series + (sub ? ' · ' + sub : '');
    if (r.kind === 'live') sub = 'Live';
    else if (r.pos && r.dur) sub += (sub ? '   ·   ' : '') + V.duration(r.pos) + ' / ' + V.duration(r.dur);
    else if (r.pos) sub += (sub ? '   ·   ' : '') + 'watched ' + V.duration(r.pos);
    row.appendChild(V.el('div', 'epg', sub));
    var actions = V.el('div', 'actions');
    if (extraButton) actions.appendChild(extraButton);
    row.appendChild(actions);
    return V.focusable(row, onOpen);
  }

  /* ---------------------------------------------------------- opening ---- */

  /* Finds the catalog item a saved (favorite / recent) entry points at. */
  V.ui.resolve = function (kind, ref) {
    if (ref.sid !== undefined || ref.url) return Promise.resolve(ref);
    var k = V.catalog[kind], found = null, i;
    for (i = 0; i < k.items.length; i++) if (k.items[i].id === ref.id) { found = k.items[i]; break; }
    if (found) return Promise.resolve(found);
    return V.catalog.ensureAll(kind).then(function () {
      for (var j = 0; j < k.items.length; j++) if (k.items[j].id === ref.id) return k.items[j];
      return ref;
    });
  };

  V.ui.openItem = function (item) {
    if (!item) return;
    if (item.kind === 'live') V.player.open(item);
    else if (item.kind === 'vod') V.nav.push(V.ui.movie(item));
    else if (item.kind === 'series') V.nav.push(V.ui.series(item));
    else if (item.kind === 'episode') {
      V.ui.resolve('series', { id: item.seriesId }).then(function (s) {
        V.nav.push(V.ui.series(s, item.id));
      });
    }
  };

  V.ui.openSaved = function (r) {
    if (r.kind === 'live') { V.player.open(r); return; }
    if (r.kind === 'episode') { V.player.open(r, { start: r.pos || 0 }); return; }
    if (r.kind === 'vod' && r.pos > 5) { V.player.open(r, { start: r.pos }); return; }
    V.ui.openItem(r);
  };

  V.ui.playVod = function (item, start, seriesName) {
    var copy = {};
    for (var k in item) copy[k] = item[k];
    if (seriesName) copy.seriesName = seriesName;
    V.player.open(copy, { start: start });
  };

  /* -------------------------------------------------------- net errors ---- */

  V.ui.netFail = function (e, retry) {
    if (e && e.kind === 'cancel') { V.toast('Cancelled'); return Promise.resolve(); }
    var helper = V.trim(V.settings.get('helper'));
    if (e && e.kind === 'blocked' && !helper) {
      return V.ui.confirm(
        'This server blocks direct requests',
        'The playlist server does not let a TV app read it directly (CORS). VesperTV can ask a fetch helper to read it for the TV.\n\n' +
        '•  The VesperTV relay (' + V.RELAY_FETCH + '): nothing to install or keep running, but it sees the playlist link, including your username and password.\n' +
        '•  A small program on a computer on your network (tools/webos_html/fetch_helper.py) keeps everything at home, but that computer must be on with the program running whenever the TV loads the playlist.',
        'Choose a helper', 'Not now'
      ).then(function (yes) {
        if (!yes) return;
        return V.ui.helperSetup().then(function (text) {
          if (text === null) return;
          V.settings.set('helper', text);
          V.toast(text ? 'Fetch helper on' : 'Fetch helper off');
          return retry();
        });
      });
    }
    var text = V.net.describe(e);
    if (e && e.kind === 'helper') {
      text += ' Open Settings > Fetch helper to choose another address, or turn it off to try without one.';
    }
    return V.ui.alert('Could not load', text, 'Try again').then(function () { return retry(); });
  };

  /* ---------------------------------------------------------- shelves ---- */

  /* A titled row of the dashboard: title, count badge and a "see all" link. */
  function shelf(sc, title, badge, moreLabel, onMore) {
    var sh = V.el('div', 'shelf'), head = V.el('div', 'shelf-head');
    head.appendChild(V.el('div', 'shelf-title', title));
    if (badge) head.appendChild(V.el('div', 'badge', badge));
    if (moreLabel) head.appendChild(V.ui.button(moreLabel, onMore, 'link', 'chevron'));
    sh.appendChild(head);
    sc.appendChild(sh);
    return sh;
  }

  function tile(title, sub, icon, onClick) {
    var t = V.el('div', 'tile');
    t.appendChild(V.icon(icon, 'tile-ic'));
    t.appendChild(V.el('div', 't', title));
    t.appendChild(V.el('div', 's', sub));
    return V.focusable(t, onClick);
  }

  /* ------------------------------------------------------------ home ---- */

  V.ui.home = function () {
    var screen = { title: 'VesperTV', side: 'home', hint: V.HINT, browse: true };

    function signature() {
      var pl = V.catalog.pl;
      if (!pl) return 'none';
      var r = V.recent.list(pl.id).slice(0, 14).map(function (x) {
        return x.kind + ':' + x.id + ':' + Math.round(x.pos || 0);
      }).join(',');
      return [pl.id, V.catalog.live.items.length, V.catalog.vod.groups.length, V.catalog.series.groups.length,
        V.favorites.list(pl.id).length, r].join('|');
    }

    function hero(sc, r, pl, account) {
      var h = V.el('div', 'hero');
      if (r && r.poster) {
        var bg = V.el('img', 'hero-bg');
        bg.alt = '';
        bg.src = r.poster;
        h.appendChild(bg);
      }
      var body = V.el('div', 'hero-body'), btns = V.el('div', 'buttons');
      if (r) {
        body.appendChild(V.el('div', 'kicker', 'Continue watching'));
        body.appendChild(V.el('div', 'hero-title', r.name));
        var meta = [];
        if (r.series) meta.push(r.series);
        if (r.sub) meta.push(r.sub);
        meta.push(V.duration(r.pos) + (r.dur ? ' of ' + V.duration(r.dur) : ''));
        body.appendChild(V.el('div', 'hero-meta', meta.join('   ·   ')));
        btns.appendChild(V.ui.button('Resume', function () { V.ui.openSaved(r); }, 'primary', 'play'));
        btns.appendChild(V.ui.button('Details', function () { V.ui.openItem(r); }, '', 'chevron'));
      } else {
        body.appendChild(V.el('div', 'kicker', 'Welcome back'));
        body.appendChild(V.el('div', 'hero-title', pl.name));
        body.appendChild(V.el('div', 'hero-meta', count(V.catalog.live.items.length, 'channel', 'channels') + '   ·   ' +
          count(V.catalog.vod.groups.length, 'movie group', 'movie groups') + '   ·   ' +
          count(V.catalog.series.groups.length, 'series group', 'series groups') + account));
        btns.appendChild(V.ui.button('Watch live TV', function () { V.nav.section(V.ui.watch()); }, 'primary', 'live'));
        btns.appendChild(V.ui.button('Search', function () { V.nav.push(V.ui.search()); }, '', 'search'));
      }
      body.appendChild(btns);
      h.appendChild(body);
      if (r && r.poster) {
        var p = V.el('img', 'hero-poster');
        p.alt = '';
        p.src = r.poster;
        h.appendChild(p);
      }
      sc.appendChild(h);
    }

    screen.build = function (root) {
      var pl = V.catalog.pl, i;
      screen._sig = signature();
      if (!pl) {
        var have = V.playlists.list().length > 0;
        var box = V.el('div', 'welcome');
        box.appendChild(V.el('div', 'kicker', have ? 'VESPERTV' : 'WELCOME TO VESPERTV'));
        box.appendChild(V.el('h2', '', have ? 'The playlist did not load' : 'Add your first playlist'));
        box.appendChild(V.el('p', '', have
          ? 'Open Playlists to try again or pick another one.'
          : 'Type your IPTV playlist with the remote, or send it from your phone with a QR code.'));
        var btns = V.el('div', 'buttons');
        if (have) {
          btns.appendChild(V.ui.button('Playlists', function () { V.nav.section(V.ui.playlists()); }, 'primary', 'playlists'));
        } else {
          btns.appendChild(V.ui.button('Add a playlist', function () { V.nav.push(V.ui.addPlaylist()); }, 'primary', 'plus'));
          btns.appendChild(V.ui.button('From my phone', function () { V.nav.push(V.ui.pairing()); }, '', 'phone'));
        }
        box.appendChild(btns);
        var feats = V.el('div', 'feats');
        [['live', 'Live TV', 'Channels with now & next'], ['movies', 'Movies & Series', 'Posters, plots and resume'],
          ['guide', 'TV guide', 'What is on, channel by channel'], ['phone', 'Phone pairing', 'The playlist comes from a QR code']
        ].forEach(function (f) {
          var el = V.el('div', 'feat');
          el.appendChild(V.icon(f[0]));
          el.appendChild(V.el('div', 'ft', f[1]));
          el.appendChild(V.el('div', 'fs', f[2]));
          feats.appendChild(el);
        });
        box.appendChild(feats);
        root.appendChild(box);
        return;
      }
      var account = '';
      if (V.catalog.info && V.catalog.info.user_info) {
        var ui = V.catalog.info.user_info;
        if (ui.exp_date && String(ui.exp_date) !== '0') {
          var exp = new Date(+ui.exp_date * 1000);
          account = '   ·   expires ' + exp.getDate() + '/' + (exp.getMonth() + 1) + '/' + exp.getFullYear();
        }
      }
      var sc = scrollArea(root);
      var recent = V.recent.list(pl.id);
      var cont = recent.filter(function (r) { return !r.live && r.pos > 5; });
      hero(sc, cont[0] || null, pl, account);

      if (recent.length) {
        var sh = shelf(sc, 'Recently Watched', String(recent.length), 'Manage all', function () { V.nav.section(V.ui.recent()); });
        var strip = V.el('div', 'cards');
        for (i = 0; i < recent.length && i < 14; i++) {
          (function (r) { strip.appendChild(savedCard(r, function () { V.ui.openSaved(r); })); })(recent[i]);
        }
        sh.appendChild(strip);
      }

      var favs = V.favorites.list(pl.id);
      if (favs.length) {
        var sh2 = shelf(sc, 'Favorites', String(favs.length), 'See all', function () { V.nav.section(V.ui.favorites()); });
        var strip2 = V.el('div', 'cards');
        for (i = 0; i < favs.length && i < 14; i++) {
          (function (f) { strip2.appendChild(savedCard(f, function () { V.ui.openSaved(f); })); })(favs[i]);
        }
        sh2.appendChild(strip2);
      }

      var sh3 = shelf(sc, 'Browse', '', '', null), tiles = V.el('div', 'tiles');
      var live = V.catalog.live.items.length;
      tiles.appendChild(tile('Live TV', count(live, 'channel', 'channels'), 'live', function () { V.nav.section(V.ui.watch()); }));
      tiles.appendChild(tile('Movies', count(V.catalog.vod.groups.length, 'group', 'groups'), 'movies', function () { V.nav.section(V.ui.groups('vod')); }));
      tiles.appendChild(tile('Series', count(V.catalog.series.groups.length, 'group', 'groups'), 'series', function () { V.nav.section(V.ui.groups('series')); }));
      tiles.appendChild(tile('TV guide', live ? 'What is on now' : 'No channels', 'guide', function () { V.nav.section(V.ui.guide(null)); }));
      tiles.appendChild(tile('Search', 'Channels, movies, series', 'search', function () { V.nav.push(V.ui.search()); }));
      tiles.appendChild(tile('Favorites', count(favs.length, 'title', 'titles'), 'heart', function () { V.nav.section(V.ui.favorites()); }));
      tiles.appendChild(tile('Recently watched', 'Pick up where you stopped', 'recent', function () { V.nav.section(V.ui.recent()); }));
      tiles.appendChild(tile('Playlists', pl.name, 'playlists', function () { V.nav.section(V.ui.playlists()); }));
      tiles.appendChild(tile('Settings', 'Format, helper, about', 'settings', function () { V.nav.section(V.ui.settings()); }));
      sh3.appendChild(tiles);
      V.lazy.schedule();
    };
    /* Coming back here (after watching something): show the new "Continue
     * watching" banner and counts — but only when something did change. */
    screen.onShow = function () {
      if (signature() === screen._sig) return;
      V.clear(screen.root);
      screen.build(screen.root);
      V.focus.clear();
      V.focus.first(screen.root);
    };
    return screen;
  };

  /* -------------------------------------------------------- Live TV ---- */

  /* Channels on the left, the video on the right — the list stays usable
   * while a channel plays in the slot. */
  V.ui.watch = function () {
    var screen = {
      title: 'Live TV', side: 'live', browse: true, dead: false,
      hint: 'OK  Watch     Up / Down  Channels     Left  Sections     Red  Favorite     Yellow  Guide     Blue  Full screen     Back  Back'
    };
    var listEl, slot, info, tabs = {}, mode = 'groups', group = null, playing = null, rows = [];

    function mark(item) {
      playing = item;
      rows.forEach(function (r) {
        r.classList.toggle('playing', !!item && !!r._item && r._item.id === item.id);
      });
      showInfo();
    }
    function showInfo() {
      V.clear(info);
      if (!playing) {
        info.appendChild(V.el('div', 'wi-title', 'Nothing is playing'));
        info.appendChild(V.el('div', 'wi-line', 'Choose a channel on the left and press OK.'));
        return;
      }
      info.appendChild(V.el('div', 'wi-title', playing.name));
      var now = V.el('div', 'wi-line', 'Loading the guide…'), next = V.el('div', 'wi-line dim', ''), desc = V.el('div', 'wi-desc', '');
      info.appendChild(now);
      info.appendChild(next);
      info.appendChild(desc);
      var mine = playing;
      V.epg.nowNext(playing).then(function (nn) {
        if (screen.dead || playing !== mine) return;
        now.textContent = nn.now ? 'Now   ' + V.clock(nn.now.s) + ' – ' + V.clock(nn.now.e) + '   ' + nn.now.t : 'No guide information for this channel.';
        next.textContent = nn.next ? 'Next   ' + V.clock(nn.next.s) + '   ' + nn.next.t : '';
        desc.textContent = (nn.now && nn.now.d) || '';
      });
    }
    function addRow(row) { rows.push(row); return row; }
    function setTabs() {
      tabs.all.classList.toggle('on', mode === 'all');
      tabs.groups.classList.toggle('on', mode === 'groups');
    }
    function focusFirstRow() {
      V.focus.clear();
      if (rows.length) V.focus.set(rows[0]); else V.focus.first(listEl);
    }
    function renderGroups() {
      mode = 'groups';
      group = null;
      setTabs();
      V.clear(listEl);
      rows = [];
      V.catalog.groups('live').forEach(function (g) {
        var row = V.el('div', 'row group');
        row.appendChild(V.el('div', 'name', g.name));
        row.appendChild(V.el('div', 'count', g.count !== undefined ? String(g.count) : ''));
        row.appendChild(V.icon('chevron', 'go'));
        V.focusable(row, function () { openGroup(g); });
        listEl.appendChild(row);
      });
      focusFirstRow();
    }
    function renderAll() {
      mode = 'all';
      group = null;
      setTabs();
      V.clear(listEl);
      rows = [];
      var items = V.catalog.live.items;
      chunkList(listEl, items, function (item, i) {
        return addRow(liveRow(item, items, i, { slot: slot, actions: false }));
      });
      mark(playing);
      focusFirstRow();
      V.lazy.run();
    }
    function openGroup(g) {
      mode = 'group';
      group = g;
      setTabs();
      V.clear(listEl);
      rows = [];
      listEl.appendChild(V.ui.button('All groups', function () { renderGroups(); }, 'small link back', 'back'));
      var status = V.el('div', 'sub count', 'Loading…');
      listEl.appendChild(status);
      V.catalog.items('live', g.id).then(function (items) {
        if (screen.dead || mode !== 'group' || group !== g) return;
        status.textContent = items.length ? count(items.length, 'channel', 'channels') : 'Nothing in this group.';
        if (!items.length) return;
        chunkList(listEl, items, function (item, i) {
          return addRow(liveRow(item, items, i, { slot: slot, actions: false }));
        });
        mark(playing);
        focusFirstRow();
        V.lazy.run();
      }, function (e) {
        if (screen.dead) return;
        status.textContent = V.net.describe(e);
      });
    }
    function ours() { return V.player.isOpen() && V.player.state().slot === slot; }

    screen.build = function (root) {
      var wrap = V.el('div', 'watch'), left = V.el('div', 'watch-list'), right = V.el('div', 'watch-right');
      var tabRow = V.el('div', 'watch-tabs');
      tabs.all = V.focusable(V.el('div', 'tab', 'ALL CHANNELS'), renderAll);
      tabs.groups = V.focusable(V.el('div', 'tab', 'GROUPS'), renderGroups);
      tabRow.appendChild(tabs.all);
      tabRow.appendChild(tabs.groups);
      left.appendChild(tabRow);
      var sc = scrollArea(left);
      listEl = V.el('div', 'rows');
      sc.appendChild(listEl);

      slot = V.el('div', 'watch-video');
      slot.appendChild(V.icon('play', 'wv-ic'));
      slot.appendChild(V.el('div', 'wv-text', 'Pick a channel'));
      V.focusable(slot, function () {
        if (ours()) V.player.setFull(true); else V.toast('Choose a channel on the left');
      });
      info = V.el('div', 'watch-info');
      var btns = V.el('div', 'buttons');
      btns.appendChild(smallButton('Full screen', function () {
        if (ours()) V.player.setFull(true); else V.toast('Choose a channel first');
      }, '', 'full'));
      btns.appendChild(smallButton('Audio / subtitles', function () {
        if (ours()) V.player.tracks(); else V.toast('Choose a channel first');
      }, '', 'subtitles'));
      btns.appendChild(smallButton('Guide', function () { V.nav.push(V.ui.guide(playing)); }, '', 'guide'));
      btns.appendChild(smallButton('Favorite', function () {
        if (!playing) { V.toast('Choose a channel first'); return; }
        var on = V.favorites.toggle(favEntry(playing));
        V.toast(on ? 'Added to favorites' : 'Removed from favorites');
      }, '', 'heart'));
      right.appendChild(slot);
      right.appendChild(info);
      right.appendChild(btns);
      wrap.appendChild(left);
      wrap.appendChild(right);
      root.appendChild(wrap);

      V.player.onChange = mark;
      renderGroups();
      showInfo();
    };
    screen.back = function () {
      if (ours()) { V.player.close(); return true; }
      return false;
    };
    screen.key = function (k) {
      var c = V.focus.cur, item = c && c._item;
      if (k === K.RED) {
        if (!item) return false;
        var on = V.favorites.toggle(favEntry(item));
        V.toast(on ? 'Added to favorites' : 'Removed from favorites');
        return true;
      }
      if (k === K.YELLOW) { V.nav.push(V.ui.guide(item || null)); return true; }
      if (k === K.BLUE) {
        if (ours()) V.player.setFull(true); else V.toast('Choose a channel first');
        return true;
      }
      return false;
    };
    /* Another screen is laid over this one, or this one is going away. */
    screen.onHide = function () { if (ours()) V.player.close(true); };
    screen.onDestroy = function () {
      screen.dead = true;
      if (V.player.onChange === mark) V.player.onChange = null;
      if (ours()) V.player.close(true);
    };
    return screen;
  };

  /* ---------------------------------------------------------- groups ---- */

  var KIND_TITLE = { live: 'Live TV', vod: 'Movies', series: 'Series' };

  V.ui.groups = function (kind) {
    var screen = { title: KIND_TITLE[kind], side: kind === 'vod' ? 'movies' : (kind === 'series' ? 'series' : 'live'), hint: V.HINT, browse: true };
    screen.build = function (root) {
      var groups = V.catalog.groups(kind);
      root.appendChild(V.el('div', 'sub', groups.length ? count(groups.length, 'group', 'groups') + '   ·   choose one' : 'Nothing here yet'));
      var sc = scrollArea(root), list = V.el('div', 'rows');
      groups.forEach(function (g) {
        var row = V.el('div', 'row group');
        row.appendChild(V.el('div', 'name', g.name));
        row.appendChild(V.el('div', 'count', g.count !== undefined ? String(g.count) : ''));
        row.appendChild(V.icon('chevron', 'go'));
        V.focusable(row, function () { V.nav.push(V.ui.items(kind, g)); });
        list.appendChild(row);
      });
      sc.appendChild(list);
    };
    screen.key = function (k) {
      if (k === K.GREEN) { V.nav.push(V.ui.search()); return true; }
      if (k === K.YELLOW && kind === 'live') { V.nav.push(V.ui.guide(null)); return true; }
      return false;
    };
    return screen;
  };

  /* ----------------------------------------------------------- items ---- */

  V.ui.items = function (kind, group) {
    var screen = { title: group.name, side: kind === 'vod' ? 'movies' : (kind === 'series' ? 'series' : 'live'), hint: V.HINT, browse: true, list: [], dead: false };
    screen.build = function (root) {
      root.appendChild(V.el('div', 'sub', kind === 'live'
        ? 'OK plays the channel   ·   in the player Up / Down changes channel'
        : 'OK opens it   ·   Red adds it to favorites'));
      var sc = scrollArea(root);
      var status = V.el('div', 'sub', 'Loading…');
      sc.appendChild(status);
      var container = V.el('div', kind === 'live' ? 'rows' : 'cards');
      sc.appendChild(container);
      V.catalog.items(kind, group.id).then(function (items) {
        if (screen.dead) return;
        screen.list = items;
        status.textContent = items.length
          ? count(items.length, kind === 'live' ? 'channel' : 'title', kind === 'live' ? 'channels' : 'titles')
          : 'Nothing in this group.';
        status.classList.add('count');
        if (!items.length) return;
        chunkList(container, items, function (item, i) {
          return kind === 'live' ? liveRow(item, items, i) : card(item);
        });
        if (!V.focus.cur) V.focus.first(root);
        V.lazy.run();
      }, function (e) {
        if (screen.dead) return;
        status.textContent = V.net.describe(e);
        sc.appendChild(V.ui.button('Try again', function () { V.nav.replace(V.ui.items(kind, group)); }, 'primary'));
        V.focus.clear();
        V.focus.first(sc);
      });
    };
    screen.onDestroy = function () { screen.dead = true; };
    screen.key = function (k) {
      if (k === K.GREEN) { V.nav.push(V.ui.search()); return true; }
      if (k === K.YELLOW && kind === 'live') {
        var item = null, c = V.focus.cur;
        if (c && c._item) item = c._item;
        V.nav.push(V.ui.guide(item));
        return true;
      }
      if (k === K.RED && kind !== 'live') {
        var card = V.focus.cur;
        if (!card || !card._item) return false;
        var on = V.favorites.toggle(favEntry(card._item));
        V.toast(on ? 'Added to favorites' : 'Removed from favorites');
        return true;
      }
      return false;
    };
    return screen;
  };

  /* ----------------------------------------------------------- movie ---- */

  V.ui.movie = function (ref) {
    var screen = { title: ref.name, side: 'movies', hint: 'OK  Select     Back  Back', browse: true, dead: false, item: null, info: null };
    var buttons = null;
    screen.build = function (root) {
      var wrap = V.el('div', 'detail');
      root.appendChild(wrap);
      var poster = V.el('img', 'poster');
      poster.alt = '';
      if (ref.poster) poster.src = ref.poster;
      wrap.appendChild(poster);
      var info = V.el('div', 'info');
      wrap.appendChild(info);
      info.appendChild(V.el('div', 'title', ref.name));
      var meta = V.el('div', 'meta', 'Loading…');
      info.appendChild(meta);
      var plot = V.el('div', 'plot');
      info.appendChild(plot);
      var btns = V.el('div', 'buttons');
      info.appendChild(btns);
      var pl = V.catalog.pl;

      buttons = function () {
        V.clear(btns);
        var item = screen.item, saved = V.resume.get(pl.id, 'vod', item.id);
        if (saved && saved.pos > 5) {
          btns.appendChild(V.ui.button('Resume from ' + V.duration(saved.pos), function () { V.ui.playVod(item, saved.pos); }, 'primary', 'play'));
          btns.appendChild(V.ui.button('Start over', function () { V.ui.playVod(item, 0); }));
        } else {
          btns.appendChild(V.ui.button('Play', function () { V.ui.playVod(item, 0); }, 'primary', 'play'));
        }
        var favBtn = V.ui.button(V.favorites.has(pl.id, 'vod', item.id) ? 'In favorites' : 'Add to favorites', function () {
          var on = V.favorites.toggle(favEntry(item));
          V.ui.buttonLabel(favBtn, on ? 'In favorites' : 'Add to favorites');
          favBtn.classList.toggle('on', on);
          V.toast(on ? 'Added to favorites' : 'Removed from favorites');
        }, V.favorites.has(pl.id, 'vod', item.id) ? 'on' : '', 'heart');
        btns.appendChild(favBtn);
        if (!V.focus.cur || !btns.contains(V.focus.cur)) V.focus.clear();
        if (!V.focus.cur) V.focus.first(btns);
      };

      V.ui.resolve('vod', ref).then(function (item) {
        if (screen.dead) return;
        screen.item = item;
        return V.catalog.vodInfo(item).then(function (d) {
          if (screen.dead) return;
          screen.info = d;
          screen.title = d.name || item.name;
          V.nav.sync();
          if (d.poster) poster.src = d.poster;
          var bits = [];
          if (d.year) bits.push(d.year);
          if (d.dur) bits.push(V.duration(d.dur));
          if (d.rating) bits.push('Rating ' + d.rating);
          if (d.genre) bits.push(d.genre);
          meta.textContent = bits.join('   ·   ') || 'Movie';
          plot.textContent = d.plot || '';
          if (d.ext) item.ext = d.ext;
          item.subtitles = d.subtitles || [];
          buttons();
        });
      }).catch(function (e) {
        if (screen.dead) return;
        meta.textContent = V.net.describe(e);
        if (screen.item) buttons();
      });
    };
    /* Coming back from the player: the resume point may have changed. */
    screen.onShow = function () { if (screen.item && buttons) buttons(); };
    screen.onDestroy = function () { screen.dead = true; };
    return screen;
  };

  /* ---------------------------------------------------------- series ---- */

  V.ui.series = function (ref, focusEpisodeId) {
    var screen = { title: ref.name, side: 'series', hint: 'OK  Select     Back  Back', browse: true, dead: false, item: null, data: null, season: 0 };
    var showSeason = null;
    screen.build = function (root) {
      var wrap = V.el('div', 'detail');
      root.appendChild(wrap);
      var left = V.el('div', 'info series-info');
      wrap.appendChild(left);
      var poster = V.el('img', 'poster small');
      poster.alt = '';
      if (ref.poster) poster.src = ref.poster;
      left.appendChild(poster);
      left.appendChild(V.el('div', 'title', ref.name));
      var meta = V.el('div', 'meta', 'Loading…');
      left.appendChild(meta);
      var plot = V.el('div', 'plot');
      left.appendChild(plot);
      var right = V.el('div', 'series-right');
      wrap.appendChild(right);
      var tabs = V.el('div', 'buttons');
      right.appendChild(tabs);
      var sc = V.el('div', 'scroll');
      right.appendChild(sc);
      V.on(sc, 'scroll', V.lazy.schedule);
      var list = V.el('div', 'rows');
      sc.appendChild(list);
      var pl = V.catalog.pl;

      showSeason = function (index) {
        var d = screen.data;
        screen.season = index;
        V.$$('.btn', tabs).forEach(function (b, i) { b.classList.toggle('primary', i === index); });
        var cur = V.focus.cur;
        if (cur && cur._ep) focusEpisodeId = cur._ep.id;
        V.clear(list);
        var eps = d.seasons[index].episodes, focusEl = null;
        eps.forEach(function (e) {
          var row = V.el('div', 'row');
          row.appendChild(V.el('div', 'num', e.ep ? String(e.ep) : ''));
          row.appendChild(V.el('div', 'name', e.name));
          var saved = V.resume.get(pl.id, 'episode', e.id);
          row.appendChild(V.el('div', 'epg', (e.dur ? V.duration(e.dur) : '') +
            (saved && saved.pos > 5 ? '   ·   watched ' + V.duration(saved.pos) : '')));
          V.focusable(row, function () {
            var s = V.resume.get(pl.id, 'episode', e.id);
            V.ui.playVod(e, s && s.pos > 5 ? s.pos : 0, d.name);
          });
          row._ep = e;
          if (e.id === focusEpisodeId) focusEl = row;
          list.appendChild(row);
        });
        if (!eps.length) list.appendChild(V.el('div', 'sub', 'No episodes listed for this season.'));
        if (focusEl) V.focus.set(focusEl);
        else if (V.focus.cur && !root.contains(V.focus.cur)) V.focus.clear();
        if (!V.focus.cur) V.focus.first(list);
      };

      V.ui.resolve('series', ref).then(function (item) {
        if (screen.dead) return;
        screen.item = item;
        return V.catalog.seriesInfo(item).then(function (d) {
          if (screen.dead) return;
          screen.data = d;
          screen.title = d.name || item.name;
          V.nav.sync();
          if (d.poster) poster.src = d.poster;
          var bits = [];
          if (d.year) bits.push(d.year);
          if (d.rating) bits.push('Rating ' + d.rating);
          if (d.genre) bits.push(d.genre);
          bits.push(count(d.seasons.length, 'season', 'seasons'));
          meta.textContent = bits.join('   ·   ');
          plot.textContent = d.plot || '';
          var start = 0;
          d.seasons.forEach(function (s, i) {
            if (focusEpisodeId) {
              for (var j = 0; j < s.episodes.length; j++) if (s.episodes[j].id === focusEpisodeId) start = i;
            }
            tabs.appendChild(V.ui.button(s.name, function () { showSeason(i); }, i === start ? 'primary' : ''));
          });
          if (!d.seasons.length) {
            meta.textContent = 'No episodes were listed for this series.';
            return;
          }
          showSeason(start);
        });
      }).catch(function (e) {
        if (screen.dead) return;
        meta.textContent = V.net.describe(e);
      });
    };
    /* Coming back from the player: the watched marks may have changed. */
    screen.onShow = function () { if (screen.data && screen.data.seasons.length && showSeason) showSeason(screen.season); };
    screen.onDestroy = function () { screen.dead = true; };
    return screen;
  };

  /* ---------------------------------------------------------- search ---- */

  V.ui.search = function () {
    var screen = { title: 'Search', hint: 'Type with the TV keyboard   ·   Back  Back', dead: false };
    screen.build = function (root) {
      var f = V.ui.field('Search', '', 'Channel, movie or series name');
      f.wrap.classList.add('search-box');
      root.appendChild(f.wrap);
      var status = V.el('div', 'sub', 'Type at least two letters.');
      root.appendChild(status);
      var sc = scrollArea(root), list = V.el('div', 'rows');
      sc.appendChild(list);
      var timer = null, query = '';
      function run() {
        var text = V.trim(f.input.value);
        if (text === query) return;
        query = text;
        V.clear(list);
        if (text.length < 2) { status.textContent = 'Type at least two letters.'; return; }
        status.textContent = 'Searching…';
        var mine = query;
        V.catalog.search(text, function (done, total) {
          if (screen.dead || mine !== query) return;
          status.textContent = 'Loading the catalog for search… ' + done + ' / ' + total;
        }).then(function (results) {
          if (screen.dead || mine !== query) return;
          V.clear(list);
          if (!results.length) { status.textContent = 'Nothing found for “' + text + '”.'; return; }
          status.textContent = count(results.length, 'result', 'results') + (results.length >= 400 ? ' (first 400)' : '');
          results.forEach(function (item) {
            var row = V.el('div', 'row');
            row.appendChild(V.el('div', 'tag', KIND_LABEL[item.kind] || ''));
            row.appendChild(V.el('div', 'name', item.name));
            var group = '';
            for (var i = 0; i < V.catalog[item.kind].groups.length; i++) {
              if (V.catalog[item.kind].groups[i].id === item.groupId) { group = V.catalog[item.kind].groups[i].name; break; }
            }
            row.appendChild(V.el('div', 'epg', group));
            V.focusable(row, function () { V.ui.openItem(item); });
            list.appendChild(row);
          });
        }, function (e) {
          if (screen.dead || mine !== query) return;
          status.textContent = V.net.describe(e);
        });
      }
      V.on(f.input, 'input', function () {
        if (timer) clearTimeout(timer);
        timer = setTimeout(run, 600);
      });
    };
    screen.onDestroy = function () { screen.dead = true; };
    return screen;
  };

  /* ------------------------------------------------------- favorites ---- */

  V.ui.favorites = function () {
    var screen = { title: 'Favorites', side: 'favorites', hint: 'OK  Open     Back  Back     Red  Remove', browse: true, dead: false };
    screen.build = function (root) {
      var pl = V.catalog.pl;
      var items = V.favorites.list(pl.id);
      root.appendChild(V.el('div', 'sub', items.length ? count(items.length, 'title', 'titles') : 'Nothing yet. Press Red on a channel, movie or series to add it.'));
      var sc = scrollArea(root), list = V.el('div', 'rows');
      sc.appendChild(list);
      items.forEach(function (f) {
        var row = savedRow(f, function () { V.ui.openSaved(f); }, iconButton('close', function () {
          V.favorites.toggle(f);
          V.nav.replace(V.ui.favorites());
        }));
        row._fav = f;
        list.appendChild(row);
      });
      V.lazy.schedule();
    };
    screen.key = function (k) {
      if (k !== K.RED) return false;
      var c = V.focus.cur;
      if (!c || !c._fav) return false;
      V.favorites.toggle(c._fav);
      V.toast('Removed from favorites');
      V.nav.replace(V.ui.favorites());
      return true;
    };
    return screen;
  };

  /* ---------------------------------------------------------- recent ---- */

  V.ui.recent = function () {
    var screen = { title: 'Recently watched', side: 'recent', hint: 'OK  Open     Back  Back     Red  Remove', browse: true, dead: false };
    screen.build = function (root) {
      var pl = V.catalog.pl;
      var items = V.recent.list(pl.id);
      root.appendChild(V.el('div', 'sub', items.length ? count(items.length, 'title', 'titles') + '   ·   OK resumes where you stopped' : 'Nothing yet.'));
      var sc = scrollArea(root), list = V.el('div', 'rows');
      sc.appendChild(list);
      items.forEach(function (r) {
        var row = savedRow(r, function () { V.ui.openSaved(r); }, iconButton('close', function () {
          V.recent.remove(r);
          if (r.kind !== 'live') V.resume.clear(r.pl, r.kind, r.id);
          V.nav.replace(V.ui.recent());
        }));
        row._recent = r;
        list.appendChild(row);
      });
      V.lazy.schedule();
    };
    screen.key = function (k) {
      if (k !== K.RED) return false;
      var c = V.focus.cur;
      if (!c || !c._recent) return false;
      var r = c._recent;
      V.recent.remove(r);
      if (r.kind !== 'live') V.resume.clear(r.pl, r.kind, r.id);
      V.nav.replace(V.ui.recent());
      return true;
    };
    return screen;
  };

  /* ------------------------------------------------------- playlists ---- */

  V.ui.playlists = function () {
    var screen = { title: 'Playlists', side: 'playlists', hint: 'OK  Select     Back  Back' };
    screen.build = function (root) {
      var list = V.playlists.list(), activeId = V.playlists.activeId();
      root.appendChild(V.el('div', 'sub', list.length ? count(list.length, 'playlist', 'playlists') + '   ·   pick the one to watch' : 'No playlists yet.'));
      var sc = scrollArea(root), rows = V.el('div', 'rows');
      sc.appendChild(rows);
      list.forEach(function (p) {
        var row = V.el('div', 'row');
        row.appendChild(V.icon('playlists', 'lead'));
        row.appendChild(V.el('div', 'name', p.name));
        if (p.id === activeId) row.appendChild(V.icon('check', 'tick'));
        row.appendChild(V.el('div', 'epg', p.type === 'xtream' ? 'Xtream Codes' : 'M3U'));
        var actions = V.el('div', 'actions');
        if (p.id !== activeId || !V.catalog.pl) {
          actions.appendChild(smallButton('Use', function () {
            V.app.usePlaylist(p).then(function (ok) { if (ok) V.nav.home(); });
          }, 'primary'));
        }
        actions.appendChild(smallButton('Edit', function () { V.nav.push(V.ui.addPlaylist(p)); }));
        actions.appendChild(smallButton('Remove', function () {
          V.ui.confirm('Remove this playlist?', '“' + p.name + '” and its favorites and watch history will be removed from this TV.', 'Remove', 'Keep')
            .then(function (yes) {
              if (!yes) return;
              var wasActive = V.catalog.pl && V.catalog.pl.id === p.id;
              V.playlists.remove(p.id);
              if (wasActive) { V.catalog.pl = null; V.epg.reset(); V.nav.home(); }
              else V.nav.replace(V.ui.playlists());
            });
        }));
        row.appendChild(actions);
        V.focusable(row, function () {
          V.app.usePlaylist(p).then(function (ok) { if (ok) V.nav.home(); });
        });
        rows.appendChild(row);
      });
      var btns = V.el('div', 'buttons');
      btns.appendChild(V.ui.button('Add a playlist', function () { V.nav.push(V.ui.addPlaylist()); }, list.length ? '' : 'primary', 'plus'));
      btns.appendChild(V.ui.button('From my phone', function () { V.nav.push(V.ui.pairing()); }, '', 'phone'));
      sc.appendChild(btns);
    };
    return screen;
  };

  V.ui.addPlaylist = function (draft) {
    draft = draft || { type: 'xtream' };
    var screen = { title: draft.id ? 'Edit playlist' : 'Add a playlist', side: 'playlists', hint: 'OK  Type / select     Back  Back' };
    var type = draft.type === 'm3u' ? 'm3u' : 'xtream';
    screen.build = function (root) {
      var sc = scrollArea(root), form = V.el('div', 'form');
      sc.appendChild(form);
      var tabs = V.el('div', 'buttons');
      var bX = V.ui.button('Xtream Codes', function () { setType('xtream'); });
      var bM = V.ui.button('M3U URL', function () { setType('m3u'); });
      tabs.appendChild(bX);
      tabs.appendChild(bM);
      form.appendChild(tabs);
      var f = {
        name: V.ui.field('Name', draft.name, 'e.g. My provider'),
        server: V.ui.field('Server address', draft.server, 'http://host:port'),
        username: V.ui.field('Username', draft.username, ''),
        password: V.ui.field('Password', draft.password, '', 'password'),
        m3u: V.ui.field('M3U playlist address', draft.m3uUrl, 'http://…/get.php?…'),
        epg: V.ui.field('Guide (XMLTV) address — optional', draft.epgUrl, 'http://…/xmltv.php?…')
      };
      form.appendChild(f.name.wrap);
      form.appendChild(f.server.wrap);
      form.appendChild(f.username.wrap);
      form.appendChild(f.password.wrap);
      form.appendChild(f.m3u.wrap);
      form.appendChild(f.epg.wrap);
      var btns = V.el('div', 'buttons');
      btns.appendChild(V.ui.button('Save and connect', save, 'primary'));
      btns.appendChild(V.ui.button('Cancel', function () { V.nav.back(); }));
      form.appendChild(btns);

      function setType(t) {
        type = t;
        bX.classList.toggle('primary', t === 'xtream');
        bM.classList.toggle('primary', t === 'm3u');
        V.show(f.server.wrap, t === 'xtream');
        V.show(f.username.wrap, t === 'xtream');
        V.show(f.password.wrap, t === 'xtream');
        V.show(f.m3u.wrap, t === 'm3u');
      }
      setType(type);

      function save() {
        var pl = {
          id: draft.id, type: type, name: V.trim(f.name.input.value),
          server: V.normalizeServer(f.server.input.value),
          username: V.trim(f.username.input.value), password: f.password.input.value,
          m3uUrl: V.trim(f.m3u.input.value), epgUrl: V.trim(f.epg.input.value),
          liveFormat: draft.liveFormat || V.settings.get('liveFormat')
        };
        var problem = '';
        if (type === 'xtream') {
          if (!pl.server) problem = 'Type the server address, for example http://host:port';
          else if (!pl.username || !pl.password) problem = 'Type the username and password.';
        } else if (!/^https?:\/\//i.test(pl.m3uUrl)) {
          problem = 'Type the full M3U address, starting with http:// or https://';
        }
        if (problem) { V.ui.alert('Check the form', problem); return; }
        if (!pl.name) pl.name = type === 'xtream' ? pl.server.replace(/^https?:\/\//, '') : 'Playlist';
        if (pl.id) V.playlists.update(pl); else V.playlists.add(pl);
        V.playlists.setActive(pl.id);
        V.app.usePlaylist(pl).then(function (ok) { if (ok) V.nav.home(); });
      }
    };
    return screen;
  };

  /* --------------------------------------------------------- pairing ---- */

  V.ui.pairing = function () {
    var screen = { title: 'Add from my phone', side: 'playlists', hint: 'Back  Cancel' };
    var session = null;
    screen.build = function (root) {
      var box = V.el('div', 'pair'), left = V.el('div', 'pair-qr'), right = V.el('div', 'pair-text');
      var img = V.el('img');
      img.alt = 'QR code';
      left.appendChild(img);
      right.appendChild(V.el('h2', '', 'Scan this code with your phone'));
      right.appendChild(V.el('p', '', 'The phone opens a small form. Type your playlist there and it appears on this TV. Nothing is stored on the pairing server: the form is encrypted on the phone and only this TV can read it.'));
      var urlBox = V.el('div', 'mono');
      right.appendChild(urlBox);
      var status = V.el('div', 'pair-status', 'Waiting for your phone…');
      right.appendChild(status);
      var btns = V.el('div', 'buttons');
      btns.appendChild(V.ui.button('Cancel', function () { V.nav.back(); }));
      right.appendChild(btns);
      box.appendChild(left);
      box.appendChild(right);
      root.appendChild(box);
      session = V.pairing.start(function (res) {
        V.nav.replace(V.ui.addPlaylist({
          type: res.mode === 'm3u' ? 'm3u' : 'xtream', name: res.name, server: res.server,
          username: res.username, password: res.password, m3uUrl: res.m3u, epgUrl: res.epg
        }));
        V.toast('Got it. Check the details and press Save and connect.', 4000);
      }, function (text) { status.textContent = text; });
      urlBox.textContent = session.url;
      try {
        var q = window.qrcode(0, 'M');
        q.addData(session.url);
        q.make();
        img.src = q.createDataURL(6, 4);
      } catch (e) {
        img.classList.add('hidden');
        status.textContent = 'The QR code could not be drawn. Type the address above on your phone.';
      }
    };
    screen.onDestroy = function () { if (session) session.stop(); };
    return screen;
  };

  /* -------------------------------------------------------- settings ---- */

  /* Where the fetch helper runs. Resolves with an address, '' (off) or null
   * (nothing changed). */
  V.ui.helperSetup = function () {
    var cur = V.trim(V.settings.get('helper'));
    var isRelay = cur === V.RELAY_FETCH;
    return V.ui.choice('Fetch helper', [
      { value: V.RELAY_FETCH, label: 'VesperTV relay (pair.vespertv.app) — no computer needed' },
      { value: 'pc', label: 'A computer on my network…' },
      { value: '', label: 'Off — only servers that allow direct access' }
    ], isRelay ? V.RELAY_FETCH : (cur ? 'pc' : '')).then(function (v) {
      if (v === null) return null;
      if (v !== 'pc') return v;
      return V.ui.textPrompt('Fetch helper address', 'The address of the helper on your network, for example ' + V.HELPER_EXAMPLE,
        isRelay ? '' : cur);
    });
  };

  V.ui.textPrompt = function (title, label, value) {
    return new Promise(function (resolve) {
      var done = false;
      function end(v) { if (done) return; done = true; V.modal.close(); resolve(v); }
      var f = V.ui.field(label, value || '', '');
      var d = V.ui.dialog({
        title: title, node: f.wrap,
        buttons: [
          { label: 'Cancel', onClick: function () { end(null); } },
          { label: 'Save', primary: true, onClick: function () { end(V.trim(f.input.value)); } }
        ]
      });
      V.modal.open(d, { onBack: function () { end(null); }, first: 'input' });
    });
  };

  V.ui.settings = function () {
    var screen = { title: 'Settings', side: 'settings', hint: 'OK  Change     Back  Back' };
    screen.build = function (root) {
      root.appendChild(V.el('div', 'sub', 'Press OK on a line to change it'));
      var sc = scrollArea(root), list = V.el('div', 'rows');

      function line(label, value, onClick, icon) {
        var row = V.el('div', 'row');
        if (icon) row.appendChild(V.icon(icon, 'lead'));
        row.appendChild(V.el('div', 'name', label));
        row.appendChild(V.el('div', 'epg', value));
        V.focusable(row, onClick);
        list.appendChild(row);
        return row;
      }
      var pl = V.catalog.pl;

      line('Live stream format', V.settings.get('liveFormat') === 'ts' ? 'MPEG-TS (.ts)' : 'HLS (.m3u8)', function () {
        V.ui.choice('Live stream format', [
          { value: 'm3u8', label: 'HLS (.m3u8) — the usual choice' },
          { value: 'ts', label: 'MPEG-TS (.ts) — for panels without HLS' }
        ], V.settings.get('liveFormat')).then(function (v) { if (v) { V.settings.set('liveFormat', v); V.nav.replace(V.ui.settings()); } });
      }, 'live');
      line('Fetch helper', V.trim(V.settings.get('helper')) || 'Off', function () {
        V.ui.helperSetup().then(function (text) {
          if (text !== null) { V.settings.set('helper', text); V.nav.replace(V.ui.settings()); }
        });
      }, 'playlists');
      line('Pairing server', V.settings.get('relay') || V.RELAY, function () {
        V.ui.textPrompt('Pairing server', 'The address the phone opens', V.settings.get('relay') || V.RELAY).then(function (text) {
          if (text === null) return;
          V.settings.set('relay', text.replace(/\/+$/, '') || V.RELAY);
          V.nav.replace(V.ui.settings());
        });
      }, 'phone');
      line('Clear downloaded data', 'Playlist and guide files kept on this TV', function () {
        V.idb.clear().then(function () { V.toast('Cleared. They are downloaded again the next time.'); });
      }, 'close');
      line('Clear watch history', 'Recently watched and resume points', function () {
        V.ui.confirm('Clear watch history?', 'Recently watched and resume points for this playlist will be removed.', 'Clear', 'Keep')
          .then(function (yes) {
            if (!yes || !pl) return;
            V.recent.drop(pl.id);
            V.resume.drop(pl.id);
            V.toast('Watch history cleared');
          });
      }, 'recent');
      line('Diagnostics', 'What this TV supports', function () { V.nav.push(V.ui.diagnostics()); }, 'settings');
      line('About', 'VesperTV ' + V.VERSION + ' for LG TV (HTML)', function () {
        V.ui.alert('About', 'VesperTV ' + V.VERSION + ' — a plain HTML app for LG webOS TVs.\n\n' +
          'It plays what the TV’s own browser can play. Live pause, rewind, a second sound and Multiview are not part of it.');
      }, 'star');
      sc.appendChild(list);
    };
    return screen;
  };

  V.ui.diagnostics = function () {
    var screen = { title: 'Diagnostics', side: 'settings', hint: 'Back  Back' };
    screen.build = function (root) {
      var sc = scrollArea(root), box = V.el('div', 'mono');
      sc.appendChild(box);
      var btns = V.el('div', 'buttons');
      sc.appendChild(btns);
      var v = document.createElement('video');
      function type(t) { var r = v.canPlayType(t); return r ? r : 'no'; }
      function lines() {
        var pl = V.catalog.pl, last = V.net.last, out = [];
        out.push('VesperTV ' + V.VERSION + '   app ' + V.APP_ID);
        out.push('');
        out.push('Browser      ' + navigator.userAgent);
        out.push('Storage      localStorage ' + (V.storageOk ? 'ok' : 'NOT available') + ', IndexedDB ' + (window.indexedDB ? 'ok' : 'no'));
        out.push('webOS services ' + (V.lunaAvailable() ? 'ok' : 'NOT available'));
        out.push('WebCrypto    ' + (window.crypto && window.crypto.subtle ? 'ok' : 'no (pairing uses the built-in AES)'));
        out.push('Video        HLS ' + type('application/x-mpegURL') + ', MP4 ' + type('video/mp4') + ', TS ' + type('video/mp2t') +
          ', mediaId ' + ('mediaId' in v ? 'ok' : 'no'));
        out.push('Fetch helper ' + (V.trim(V.settings.get('helper')) || 'off'));
        out.push('Pairing      ' + (V.settings.get('relay') || V.RELAY));
        if (last) {
          var host = '';
          try { host = last.url.replace(/^https?:\/\/([^\/?#]+).*$/, '$1'); } catch (e) { host = '?'; }
          out.push('Last request ' + last.tier + '   ' + host + (last.error ? '   ' + last.error : '   ok'));
        }
        if (pl) {
          out.push('Playlist     ' + pl.name + ' (' + pl.type + ')');
          out.push('Loaded       ' + V.catalog.live.items.length + ' channels, ' + V.catalog.vod.items.length + ' movies, ' +
            V.catalog.series.items.length + ' series');
        } else {
          out.push('Playlist     none loaded');
        }
        return out;
      }
      function show() { box.textContent = lines().join('\n'); }
      show();
      btns.appendChild(V.ui.button('Refresh', show));
      btns.appendChild(V.ui.button('Test the pairing server', function () {
        var relay = (V.settings.get('relay') || V.RELAY).replace(/\/+$/, '');
        V.net.get(relay + '/p', { timeout: 15000, noHelper: true }).then(function () {
          V.ui.alert('Pairing server', 'The pairing server answers and can be read from this TV.');
        }, function (e) {
          V.ui.alert('Pairing server', 'The pairing server cannot be read directly from this TV app (' + V.net.describe(e) +
            '). Phone pairing then needs a fetch helper (Settings > Fetch helper).');
        });
      }));
      btns.appendChild(V.ui.button('Test the fetch helper', function () {
        var helper = V.trim(V.settings.get('helper'));
        if (!helper) { V.ui.alert('Fetch helper', 'The fetch helper is off. Turn it on in Settings.'); return; }
        var probe = 'https://example.com/';
        V.net.xhrGet(helper + (helper.indexOf('?') >= 0 ? '&' : '?') + 'url=' + encodeURIComponent(probe), { timeout: 25000 })
          .then(function () { V.ui.alert('Fetch helper', 'The helper answered. It is working.'); },
            function (e) { V.ui.alert('Fetch helper', 'The helper did not work: ' + V.net.describe(e)); });
      }));
    };
    return screen;
  };

  /* Small pieces other files use. */
  V.ui.liveRow = liveRow;
  V.ui.card = card;
  V.ui.favEntry = favEntry;
  V.ui.chunkList = chunkList;
  V.ui.scrollArea = scrollArea;
  V.ui.smallButton = smallButton;
  V.ui.count = count;
  V.ui.initials = initials;
})(window, document);
