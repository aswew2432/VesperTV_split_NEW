/*
 * app.js: start-up, the remote's keys and the Magic Remote pointer.
 */
(function (window, document) {
  'use strict';
  var V = window.V;

  function closestFocusable(node) {
    while (node && node !== document.body) {
      if (node.classList && node.classList.contains('focusable')) return node;
      node = node.parentNode;
    }
    return null;
  }

  V.app = {
    confirmExit: function () {
      V.ui.confirm('Leave VesperTV?', 'The app will close.', 'Exit', 'Stay').then(function (yes) {
        if (!yes) return;
        try { window.close(); } catch (e) { /* the TV keeps the app open */ }
        /* Older TVs ignore window.close(): ask the app manager as well. */
        setTimeout(function () {
          V.luna('luna://com.webos.applicationManager', 'closeByAppId', { id: V.APP_ID });
        }, 600);
      });
    },

    /* Loads a playlist into the catalog. Resolves true when it is ready. */
    usePlaylist: function (pl) {
      V.loading.show('Loading ' + pl.name + '…');
      return V.catalog.init(pl).then(function () {
        V.loading.hide();
        V.playlists.setActive(pl.id);
        V.nav.sync();
        return true;
      }, function (e) {
        V.loading.hide();
        V.catalog.pl = null;
        V.nav.sync();
        return V.ui.netFail(e, function () { return V.app.usePlaylist(pl); }).then(function (r) {
          return r === true;
        });
      });
    },

    onKey: function (e) {
      var k = e.keyCode || e.which || 0;
      if (V.loading.count > 0) {
        /* A long download: Back cancels it. */
        if (V.isBack(k)) { V.net.cancel(); V.toast('Cancelled'); }
        e.preventDefault();
        return;
      }
      var handled;
      if (V.modal.isOpen()) handled = V.modal.key(k, e);
      else if (V.player.isOpen() && V.player.wantsKeys()) handled = V.player.key(k, e);
      else handled = V.nav.key(k, e);
      if (handled) e.preventDefault();
    },

    clock: function () {
      var el = V.$('#header-clock');
      if (el) el.textContent = V.clock();
    },

    start: function () {
      V.player.init();
      V.shell.build();
      V.app.clock();
      setInterval(V.app.clock, 30000);
      V.on(document, 'keydown', V.app.onKey);
      V.on(document, 'mouseover', function (e) {
        var t = closestFocusable(e.target);
        if (t && t !== V.focus.cur && V.focus.layer().contains(t)) V.focus.set(t, true);
      });
      V.on(document, 'click', function (e) {
        /* Runs after the element's own click handler, which may have opened
         * a dialog, started a video or moved the focus (a sidebar section,
         * a tab, "All groups"): leave that focus alone, and only take the
         * focus back when the clicked element is still on the visible
         * layer and nothing else has it. */
        var t = closestFocusable(e.target), layer = V.focus.layer(), c = V.focus.cur;
        if (!t || t.offsetWidth === 0 || !layer.contains(t)) return;
        if (c && c !== t && c.offsetWidth > 0 && layer.contains(c)) return;
        V.focus.set(t, true);
      });
      document.addEventListener('error', function (e) {
        if (e.target && e.target.tagName === 'IMG') e.target.classList.add('broken');
      }, true);

      V.nav.push(V.ui.home());
      var pl = V.playlists.active();
      if (pl) {
        V.app.usePlaylist(pl).then(function () { V.nav.home(); });
      }
    }
  };

  V.app.start();
})(window, document);
