# LG TV (webOS 4.x) — VesperTV as a plain HTML app (`webos_html/`)

Added 2026-12-05 (owner: "replace the Flutter webOS app with a plain HTML/JS
app for my old LG TV, as close to the Linux app as possible").

The Flutter webOS build (`dev-notes/webos.md`) needs **webOS TV 26 Re:New or
newer**, so it cannot run on a 2018–2019 LG TV (webOS 4.x). This is a separate,
small app for those TVs: HTML, CSS and ES5 JavaScript, no SDK and no build
step.

**State: written, packaged and checked on a PC. No TV has run it yet** — see
"Not verified yet" at the end.

## What is in it

Live TV, movies, series, groups, search, favorites, recently watched with
resume points, now & next, a TV guide, Xtream Codes and M3U playlists (with an
XMLTV guide), playlist entry with the remote and "add from my phone" (QR code).
Audio and subtitle choice where the TV reports its tracks.

Not in it, by agreement: Live pause & rewind, a second sound, Multiview. It
plays what the TV's own browser can play (HLS first; `.ts` as a fallback for
panels without HLS).

## How it gets data — the part that decides whether it works

A webOS app runs from a `file://` page, so **every** request it makes is
cross-origin and the browser only lets the app read the answer when the server
sends CORS headers. Most IPTV panels do not. The `<video>` element is not
restricted this way, so **streams always play straight from the provider**;
only the playlist, the guide and the pairing server need help.

`js/net.js` therefore tries, in order:

1. **direct** — a plain GET, no custom headers (a header would trigger a
   preflight most panels do not answer);
2. **the fetch helper** — `GET <helper>?url=<address>` — only after a refusal
   or a timeout, and only when a helper address is set (Settings > Fetch
   helper, or the dialog that appears the first time a server blocks a direct
   request).

`tools/webos_html/fetch_helper.py` is that helper: a standard-library Python 3
program that runs on a computer on the same network as the TV, fetches the
address and returns the body with `Access-Control-Allow-Origin: *`, exposing
`X-Fetch-Status` (the status the other server gave). It refuses private,
loopback and link-local addresses unless `--allow-private` is given, caps
size and time, and stores nothing.

```
python3 tools/webos_html/fetch_helper.py          # http://<this PC's IP>:8765/fetch
```

It is an open proxy for public addresses and it sees the playlist link
(including the username and password in it): keep it on the home network, do
not port-forward it, and it has to be running whenever the TV loads a
playlist. Nothing is hosted anywhere by default — the helper address is empty
until the viewer sets it.

## Phone pairing

Same protocol as the Flutter app (`lib/services/phone_pairing_service.dart`,
`assets/pair/pair.html`): the TV makes a random session id and a 32-byte key,
shows `https://pair.vespertv.app/p#<id>.<key>` as a QR code (the fragment is
never sent to a server), the phone's page encrypts the playlist form with
AES-256-GCM and `PUT`s only the ciphertext to `/api/s/<id>`, and the TV polls
for it. The decryption is plain JavaScript (`js/crypto.js`), checked against
OpenSSL, because WebCrypto on a `file://` page in webOS 4.x is unproven.

`tools/pair_relay/relay.py` sends **no CORS headers** and answers no
`OPTIONS`, so the TV app cannot read the relay directly: pairing works
**through the fetch helper** (it adds `X-VesperTV-App: 1` for
`PAIR_REQUIRE_APP=1`). Making it work without a helper would mean adding CORS
headers for `/api/s/` to the relay and redeploying it — not done.

## Remote

| Where | Keys |
|---|---|
| Browsing | arrows move, OK opens, Back goes back (Back on the first screen asks to leave) |
| | Red favorite / remove, Green search, Yellow TV guide |
| Guide | ◀ ▶ programmes, ▲ ▼ channels, OK details, Yellow jump to now |
| Player (live) | OK / Play / Pause shows the programme, ▲ ▼ change channel, Red favorite, Blue / Info more text, Yellow / Menu tracks, Back closes |
| Player (movie, episode) | OK / Play / Pause pauses, ◀ ▶ and REW / FF seek 10 s, ▲ ▼ next / previous in the list, Red favorite, Yellow / Menu tracks |
| Long download | Back cancels it |

## Files

```
webos_html/
  appinfo.json          id com.vespertv.app, type web, main index.html, requiredACG []
  index.html            the page; classic <script> tags only
  css/app.css           1920x1080 layout, one stylesheet
  icon.png largeIcon.png
  js/core.js            namespace V, storage, playlists, favorites, recent, resume,
                        focus, screens, dialogs, toasts
  js/net.js             XHR direct -> helper, Luna calls (PalmServiceBridge, then
                        webOS.service.request), IndexedDB cache
  js/crypto.js          AES-256-GCM in plain JS, base64url
  js/qrcode.js          qrcode-generator 2.0.4 (Kazuhiko Arase, MIT), unmodified
  js/parse.js           M3U, XMLTV, SRT -> WebVTT
  js/catalog.js         Xtream and M3U catalogs, groups, search, stream links
  js/epg.js             per-channel guide (Xtream) or XMLTV file, 3 at a time, cached
  js/player.js          <video>, source changes, retries, tracks, resume, channel zap
  js/ui.js              home, groups, lists, movie and series pages, search,
                        favorites, recent, playlists, pairing, settings, diagnostics
  js/guide.js           the TV guide grid
  js/pairing.js         "add from my phone"
  js/app.js             start-up, key routing, pointer focus
tools/webos_html/
  fetch_helper.py       the fetch helper described above
  smoke_test.js         headless check of the whole app (see below)
```

Rules the code follows for old TVs: `addEventListener` only (never property
handlers for media events); a source change removes every `<source>`, calls
`video.load()`, appends the new `<source>` and calls `video.load()` again; no
`type="module"` and no `crossorigin` (an installed app's origin,
`file://<app id>-webos`, differs from its own file path, so its bundled files
are cross-origin too); no request headers on streams, so tokens stay in the
query string; one media element; CSS without `gap`, `inset` or `:is()`.

## Build, check, install

```
npm install -g @webos-tools/cli
ares-package webos_html -o build/webos-html-dist      # com.vespertv.app_0.1.0_all.ipk
```

`ares-package` 3.2.6 minifies the JavaScript. The minified files were checked
to stay ES5 and to pass the same headless test as the sources.

The headless check loads the page in jsdom and drives it with the remote's key
codes against a fake panel (direct access blocked, like a real one), a fake
relay and the **real** fetch helper:

```
npm install --no-save jsdom@22
node tools/webos_html/smoke_test.js
```

79 checks: AES-GCM against OpenSSL, the parsers, playlists, groups, lists,
now & next, the player (source changes, zap, resume, tracks menu), search,
favorites, the guide, pairing, settings, diagnostics, M3U with an XMLTV guide,
cancelling a download, a restart with persisted data, and the helper's CORS
headers, status pass-through and private-address refusal.

Installing on the TV needs Developer Mode and the CLI key, which has not worked
for this TV yet (`ares-novacom --device <name> --getkey` → "Failed to get ssh
private key"):

```
ares-setup-device                       # name, TV IP, port 9922, user prisoner
# on the TV: Developer Mode -> Key Server on
ares-novacom --device <name> --getkey   # six-character passphrase
ares-install -d <name> com.vespertv.app_0.1.0_all.ipk
ares-launch -d <name> com.vespertv.app
```

The app id is the same as the Flutter build's, so installing this `.ipk`
**replaces** the Flutter app on the TV (and the other way round). Its version
is `0.1.0`, lower than the Flutter app's `1.0.77`: if the TV refuses it as a
downgrade, remove the Flutter app first —
`ares-install -d <name> --remove com.vespertv.app` — and install again.

## Decisions still open

1. **Where the helper runs.** Today the app asks for an address and nothing is
   hosted. The alternatives are a PC on the home network (included here) or an
   `/api/fetch` endpoint on the owner's relay — the latter always works
   without a PC but puts playlist links, with credentials, on that server, and
   needs a relay change and a redeploy.
2. **Relay CORS for pairing.** Not changed; pairing works through the helper.
3. **Releases.** `VesperTV-webos-html.ipk` (`.github/workflows/webos-html-build.yml`)
   would be a separate asset; `VesperTV-webos.ipk` is still the Flutter
   build. The workflow is manual, and GitHub only starts it once its file is
   on the default branch — on 2026-12-05 it was only on
   `arena/34f53c17-vespertv-split-new`, so the steps were run by hand.

## Not verified yet

- Nothing has run on a TV: HLS playback in the TV's browser, the source-change
  sequence, resume, the track menu through `luna://com.webos.media` (LG
  discourages direct calls and old TVs may not answer; the menu says so when
  the TV reports no tracks), the Magic Remote pointer, focus movement with a
  real layout, `window.close()` / `closeByAppId` on exit.
- The helper was only exercised against a local fake panel.
- Pairing was only exercised against a fake relay, not `pair.vespertv.app`.
- jsdom has no layout or video pipeline: a green check means the page's own
  code runs, not that the picture plays.
