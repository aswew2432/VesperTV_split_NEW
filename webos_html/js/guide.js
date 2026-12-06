/*
 * guide.js: the TV guide — channels down the left, programmes across.
 *
 * Xtream: each visible channel is asked for its programmes (V.epg); an M3U
 * playlist uses the XMLTV file that was parsed at load. Only the rows on
 * screen are loaded, so opening the guide does not ask for 5000 channels.
 */
(function (window, document) {
  'use strict';
  var V = window.V, K = V.KEYS;
  var PX = 9;            /* pixels per minute */
  var HOURS = 24;        /* how far ahead the guide reaches */
  var NAME_W = 360;      /* the channel column */
  var ROW_H = 74;
  var STEP = 40;         /* rows added at a time */

  V.ui.guide = function (focusChannel) {
    var screen = {
      title: 'TV guide',
      side: 'guide',
      hint: 'Left / Right  Programmes     Up / Down  Channels     OK  Details     Yellow  Now     Back  Back',
      dead: false, browse: false
    };
    var t0, t1, channels = [], rows = [], rendered = 0, scroller, inner, ruler, askTimer = null;

    function laneWidth() { return (t1 - t0) / 60000 * PX; }

    function renderRow(row) {
      V.clear(row.lane);
      var now = Date.now();
      (row.list || []).forEach(function (p) {
        if (p.e <= t0 || p.s >= t1) return;
        var left = Math.max(0, (p.s - t0) / 60000 * PX);
        var right = Math.min(laneWidth(), (p.e - t0) / 60000 * PX);
        var w = Math.max(26, right - left - 3);
        var b = V.el('div', 'prog' + (p.s <= now && p.e > now ? ' now' : ''));
        b.style.left = left + 'px';
        b.style.width = w + 'px';
        if (w > 60) {
          b.appendChild(V.el('div', 'pt', p.t));
          b.appendChild(V.el('div', 'ps', V.clock(p.s) + ' – ' + V.clock(p.e)));
        }
        b._p = p;
        b._row = row;
        V.focusable(b, function () { details(row.ch, p); });
        row.lane.appendChild(b);
      });
    }

    function askRow(row) {
      if (row.asked || !row.el) return;
      row.asked = true;
      V.epg.programs(row.ch).then(function (list) {
        if (screen.dead) return;
        row.list = list;
        renderRow(row);
      }, function () { row.asked = false; });
    }

    function askVisible() {
      askTimer = null;
      var vh = window.innerHeight || 1080;
      for (var i = 0; i < rendered; i++) {
        var r = rows[i].el.getBoundingClientRect();
        if (r.top < vh + 260 && r.bottom > -260) askRow(rows[i]);
      }
    }
    function scheduleAsk() {
      if (!askTimer) askTimer = setTimeout(askVisible, 220);
    }

    function more() {
      var end = Math.min(channels.length, rendered + STEP);
      for (var i = rendered; i < end; i++) {
        var ch = channels[i];
        var el = V.el('div', 'guide-row');
        var name = V.el('div', 'guide-name', (ch.num ? ch.num + '   ' : '') + ch.name);
        var lane = V.el('div', 'guide-lane');
        lane.style.left = NAME_W + 'px';
        lane.style.width = laneWidth() + 'px';
        el.appendChild(name);
        el.appendChild(lane);
        inner.appendChild(el);
        var row = { index: i, ch: ch, el: el, name: name, lane: lane, list: null, asked: false };
        name._row = row;
        name.style.left = scroller.scrollLeft + 'px';
        V.focusable(name, function () { V.player.open(ch, { list: channels, index: i }); });
        rows[i] = row;
      }
      rendered = end;
      scheduleAsk();
    }

    function onScroll() {
      var x = scroller.scrollLeft, y = scroller.scrollTop;
      ruler.style.top = y + 'px';
      for (var i = 0; i < rendered; i++) rows[i].name.style.left = x + 'px';
      scheduleAsk();
    }

    function pick(row, at) {
      var best = null, bestD = Infinity;
      V.$$('.prog', row.lane).forEach(function (b) {
        var p = b._p;
        var d = (p.s <= at && p.e > at) ? 0 : Math.min(Math.abs(p.s - at), Math.abs(p.e - at));
        if (d < bestD) { bestD = d; best = b; }
      });
      return best;
    }

    function details(ch, p) {
      var now = Date.now(), node = V.el('div');
      node.appendChild(V.el('div', 'dtime', V.dayTime(p.s) + ' – ' + V.clock(p.e) +
        (p.s <= now && p.e > now ? '   ·   on now' : '')));
      node.appendChild(V.el('div', 'ddesc', p.d || 'No description.'));
      V.modal.open(V.ui.dialog({
        title: p.t, node: node,
        buttons: [
          { label: 'Close', onClick: function () { V.modal.close(); } },
          { label: 'Watch ' + ch.name, primary: true, onClick: function () {
            V.modal.close();
            V.player.open(ch, { list: channels, index: channels.indexOf(ch) });
          } }
        ]
      }));
    }

    function jumpToNow() {
      var now = Date.now();
      scroller.scrollLeft = Math.max(0, (now - t0) / 60000 * PX - 160);
      var cur = V.focus.cur;
      if (cur && cur._row) {
        var b = pick(cur._row, now);
        if (b) V.focus.set(b);
      }
    }

    screen.build = function (root) {
      var now = Date.now();
      t0 = Math.floor((now - 60 * 60e3) / (30 * 60e3)) * 30 * 60e3;
      t1 = t0 + HOURS * 3600e3;
      channels = V.catalog.live.items;
      root.appendChild(V.el('div', 'sub', channels.length
        ? V.ui.count(channels.length, 'channel', 'channels') + '   ·   ' + V.dayTime(now)
        : 'No channels in this playlist.'));
      scroller = V.el('div', 'guide-scroll');
      root.appendChild(scroller);
      inner = V.el('div', 'guide-inner');
      inner.style.width = (NAME_W + laneWidth()) + 'px';
      scroller.appendChild(inner);
      ruler = V.el('div', 'guide-ruler');
      ruler.style.width = (NAME_W + laneWidth()) + 'px';
      inner.appendChild(ruler);
      for (var t = t0; t < t1; t += 30 * 60e3) {
        var s = V.el('span', '', V.clock(t));
        s.style.left = (NAME_W + (t - t0) / 60000 * PX) + 'px';
        ruler.appendChild(s);
      }
      var line = V.el('div', 'guide-now');
      line.style.left = (NAME_W + (now - t0) / 60000 * PX) + 'px';
      inner.appendChild(line);
      V.on(scroller, 'scroll', onScroll);
      if (!channels.length) return;
      var startAt = focusChannel ? channels.indexOf(focusChannel) : -1;
      while (rendered < channels.length && (startAt < 0 || rendered < startAt + 6)) more();
      scroller.scrollLeft = Math.max(0, (now - t0) / 60000 * PX - 160);
      if (startAt > 4) scroller.scrollTop = 52 + (startAt - 3) * ROW_H;
      onScroll();
      V.focus.set(rows[startAt > 0 ? startAt : 0].name);
      scheduleAsk();
    };

    /* The remote's arrows are handled here, not by the generic spatial move. */
    screen.arrow = function (dir) {
      var cur = V.focus.cur;
      if (!cur || !cur._row || !rows.length) {
        if (rows.length) V.focus.set(rows[0].name);
        return true;
      }
      var row = cur._row, onName = cur === row.name;
      if (dir === 'left' || dir === 'right') {
        if (onName) {
          if (dir === 'right') {
            /* What is on now, not the earliest block (which may still be
             * hidden under the channel column). */
            var first = pick(row, Date.now()) || V.$('.prog', row.lane);
            if (first) V.focus.set(first); else scroller.scrollLeft += 30 * PX;
          }
          /* Left from the channel column: let the frame take it (sidebar). */
          return dir !== 'left';
        }
        var blocks = V.$$('.prog', row.lane), i = blocks.indexOf(cur);
        var next = blocks[i + (dir === 'right' ? 1 : -1)];
        if (next) V.focus.set(next);
        else scroller.scrollLeft += (dir === 'right' ? 1 : -1) * 30 * PX;
        return true;
      }
      var step = dir === 'down' ? 1 : -1, r = row.index + step, fallback = null;
      if (dir === 'down' && r >= rendered) more();
      while (r >= 0 && r < rendered) {
        var target = rows[r];
        if (!fallback) fallback = target;
        var at = cur._p ? cur._p.s : Date.now();
        var b = onName ? null : pick(target, at);
        if (b) { V.focus.set(b); return true; }
        r += step;
      }
      if (fallback) V.focus.set(fallback.name);
      return true;
    };

    screen.key = function (k) {
      if (k === K.YELLOW) { jumpToNow(); return true; }
      return false;
    };
    screen.onDestroy = function () {
      screen.dead = true;
      if (askTimer) clearTimeout(askTimer);
    };
    return screen;
  };
})(window, document);
