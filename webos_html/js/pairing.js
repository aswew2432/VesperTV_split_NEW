/*
 * pairing.js: "Add from my phone" for the web app.
 *
 * Same protocol as the Flutter app (lib/services/phone_pairing_service.dart):
 *   - the TV makes a random session id and a 32-byte key;
 *   - the QR code opens https://<relay>/p#<id>.<key> — the fragment, which
 *     browsers never send to a server, is the key;
 *   - the phone's page encrypts the playlist form with AES-256-GCM and PUTs
 *     only the ciphertext to /api/s/<id>;
 *   - the TV polls GET /api/s/<id>, opens the blob and deletes nothing
 *     itself (the relay drops it on the first read).
 *
 * The relay answers the TV's GET with CORS headers, so the poll is read
 * directly. A relay that wants X-VesperTV-App answers 403 to a plain GET;
 * net.js then repeats the request with that header (and the preflight the
 * relay answers with OPTIONS). If the relay cannot be read at all, the fetch
 * helper (Settings) is used.
 */
(function (window) {
  'use strict';
  var V = window.V;

  V.pairing = {
    /* onResult({mode, name, server, username, password, m3u, epg}),
     * onStatus(text). Returns {url, stop}. */
    start: function (onResult, onStatus) {
      var id = V.crypto.bytesToB64url(V.crypto.random(16));
      var key = V.crypto.bytesToB64url(V.crypto.random(32));
      var relay = (V.settings.get('relay') || V.RELAY).replace(/\/+$/, '');
      var url = relay + '/p#' + id + '.' + key;
      var stopped = false, timer = null, tries = 0, shown = '';

      function stop() {
        stopped = true;
        if (timer) clearTimeout(timer);
      }
      function say(text) {
        if (text === shown) return;
        shown = text;
        onStatus(text);
      }
      function poll() {
        if (stopped) return;
        V.net.get(relay + '/api/s/' + id, { appHeader: true, timeout: 15000 }).then(function (text) {
          if (stopped) return;
          var res = V.crypto.openRelay(text, key);
          if (res) { stop(); onResult(res); return; }
          say('The phone sent something this TV could not read. Open the code again and try once more.');
        }, function (e) {
          if (stopped) return;
          tries++;
          if (e.kind === 'http' && e.status === 404) say('Waiting for your phone…');
          else if (e.kind === 'blocked' || e.kind === 'timeout' || e.kind === 'helper') {
            say('This TV app cannot read the pairing server directly. Choose a fetch helper in Settings (VesperTV relay or a computer on your network), then open this page again.');
          } else say('Waiting for your phone… (' + e.message + ')');
          if (tries > 200) { stop(); say('The code expired. Press Back and open “From my phone” again.'); }
        }).then(function () {
          if (!stopped) timer = setTimeout(poll, 2500);
        });
      }
      poll();
      return { url: url, stop: stop };
    }
  };
})(window);
