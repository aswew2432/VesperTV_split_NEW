# LG TV (webOS 4.x) — VesperTV as a plain HTML app (`webos_html/`)

Added 2026-12-05 (owner: "replace the Flutter webOS app with a plain HTML/JS
app for my old LG TV, as close to the Linux app as possible").

The Flutter webOS build (`dev-notes/webos.md`) needs **webOS TV 26 Re:New or
newer**, so it cannot run on a 2018–2019 LG TV (webOS 4.x). This is a separate,
small app for those TVs: HTML, CSS and ES5 JavaScript, no SDK and no build
step.

**State: the owner reports the 0.1.0 build runs on the TV (2026-12-06).** The
0.2.0 redesign below was checked in jsdom and looked at in headless Chromium
at 1920x1080 against a fake panel; it has not been on a TV yet — see "Not
verified yet" at the end.

## What is in it

Live TV, movies, series, groups, search, favorites, recently watched with
resume points, now & next, a TV guide, Xtream Codes and M3U playlists (with an
XMLTV guide), playlist entry with the remote and "add from my phone" (QR code).
Audio and subtitle choice where the TV reports its tracks.

The screen is laid out like IPTVnator (owner, 2026-12-06): a sidebar with the
sections (Home, Live TV, Movies, Series, TV guide, Favorites, Recent,
Playlists, Settings), a top bar with the playlist chip, search and the clock,
and a dashboard with "Continue watching", shelves and a tile grid. Live TV
keeps the channel list on the left and plays in a slot on the right, so the
list stays usable; Blue (or OK on the picture) goes full screen and Back
returns to the slot. The phone pairing screen is unchanged.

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
   or a timeout, and only when a helper is chosen (Settings > Fetch helper, or
   the dialog that appears the first time a server blocks a direct request).

There are two helpers with the same contract; the viewer picks one (owner,
2026-12-05: both, the relay suggested):

- **The VesperTV relay** — `https://pair.vespertv.app/api/fetch`
  (`tools/pair_relay/relay.py`, `GET /api/fetch?url=<address>`). Nothing to
  install or keep running, but the relay sees the playlist link, including
  the username and password in it. **Prepared, not deployed yet** (see
  "Relay update").
- **A computer on the network** — `tools/webos_html/fetch_helper.py`, a
  standard-library Python 3 program that fetches the address and returns the
  body with `Access-Control-Allow-Origin: *`, exposing `X-Fetch-Status` (the
  status the other server gave). It refuses private, loopback and link-local
  addresses unless `--allow-private` is given, caps size and time, and stores
  nothing.

```
python3 tools/webos_html/fetch_helper.py          # http://<this PC's IP>:8765/fetch
```

Both are open proxies for public addresses and see the playlist link: keep the
computer helper on the home network, do not port-forward it, and it has to be
running whenever the TV loads a playlist. The helper is off until the viewer
chooses one; the app never streams through it (the `<video>` element goes
straight to the provider).

## Phone pairing

Same protocol as the Flutter app (`lib/services/phone_pairing_service.dart`,
`assets/pair/pair.html`): the TV makes a random session id and a 32-byte key,
shows `https://pair.vespertv.app/p#<id>.<key>` as a QR code (the fragment is
never sent to a server), the phone's page encrypts the playlist form with
AES-256-GCM and `PUT`s only the ciphertext to `/api/s/<id>`, and the TV polls
for it. The decryption is plain JavaScript (`js/crypto.js`), checked against
OpenSSL, because WebCrypto on a `file://` page in webOS 4.x is unproven.

The relay update of 2026-12-05 adds CORS headers and an `OPTIONS` answer for
the TV's `GET /api/s/<id>` (the phone's `PUT` stays same-origin and gets
none), so the TV app reads the pairing server **directly** and no helper is
needed for pairing. A relay that wants `X-VesperTV-App` (`PAIR_REQUIRE_APP=1`)
answers 403 to a plain GET; `net.js` then repeats the request with that
header and remembers it for the next polls. The relay still has to answer the
preflight for that header. **Until the relay is redeployed** the old relay
sends no CORS headers, and pairing works through the fetch helper (which adds
`X-VesperTV-App: 1` when asked). Diagnostics has a "Test the pairing server"
button that tells which of the two is the case.

## Relay update (prepared 2026-12-05, **not deployed**)

`tools/pair_relay/relay.py`, `nginx-pair.conf`, `pair-relay.service` and
`tools/pair_relay/README.md` carry the change; no server was touched and the
owner's go-ahead is needed. It is off by default: without
`PAIR_FETCH_PROXY=1` the relay answers 404 for `/api/fetch`. The README has
the exact steps and the two `curl` checks (example.com only, no playlist
link). `tools/pair_relay/test_fetch.py` covers the new code (14 tests:
off by default, headers, status pass-through, redirects, refusals, size
limit, per-IP and concurrency caps, pairing CORS).

## Remote

| Where | Keys |
|---|---|
| Sidebar | Up / Down sections, Right or Back back to the screen, OK opens |
| Browsing | arrows move, OK opens, Back goes back (Back on the first screen asks to leave), Left at the left edge opens the sidebar |
| | Red favorite / remove, Green search, Yellow TV guide |
| Live TV | OK watches, Up / Down channels, Blue full screen, Yellow guide, Red favorite |
| Guide | Left / Right programmes, Up / Down channels, OK details, Yellow jump to now |
| Player, live, in the slot | the remote drives the list; OK on the picture (or Blue) goes full screen, Yellow guide, Red favorite on a channel row, Back closes |
| Player, live, full screen | Up / Down change channel, OK / Play / Pause shows the programme, Blue / Info back to the slot, Red favorite, Yellow / Menu tracks, Back back to the slot, then closes |
| Player (movie, episode) | OK / Play / Pause pauses, Left / Right and REW / FF seek 10 s, Up / Down next / previous in the list, Red favorite, Yellow / Menu tracks, Back closes |
| Long download | Back cancels it |

## Files

```
webos_html/
  appinfo.json          id com.vespertv.app, type web, main index.html, requiredACG []
  index.html            the shell (sidebar, top bar, screen, footer hint, player,
                        dialogs); classic <script> tags only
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
  js/ui.js              dashboard, Live TV (list + video slot), groups, lists, movie
                        and series pages, search, favorites, recent, playlists, pairing,
                        settings, diagnostics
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
ares-package webos_html -o build/webos-html-dist      # com.vespertv.app_0.2.0_all.ipk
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

95 checks: the shell (sidebar, top bar, dashboard tiles, the Live TV slot and
full screen), AES-GCM against OpenSSL, the parsers, playlists, groups, lists,
now & next, the player (source changes, zap, resume, tracks menu), search,
favorites, the guide, pairing (read directly: plain GET, 403, then the app
header), the helper choice (relay, computer, off) and both helpers' answers,
settings, diagnostics, M3U with an XMLTV guide, cancelling a download, a
restart with persisted data, and the real helper's CORS headers, status
pass-through and private-address refusal.

Installing on the TV needs Developer Mode and the CLI key, which has not worked
for this TV yet (`ares-novacom --device <name> --getkey` → "Failed to get ssh
private key"):

```
ares-setup-device                       # name, TV IP, port 9922, user prisoner
# on the TV: Developer Mode -> Key Server on
ares-novacom --device <name> --getkey   # six-character passphrase
ares-install -d <name> com.vespertv.app_0.2.0_all.ipk
ares-launch -d <name> com.vespertv.app
```

The app id is the same as the Flutter build's, so installing this `.ipk`
**replaces** the Flutter app on the TV (and the other way round). Its version
is `0.2.0` (0.1.0 before the redesign), lower than the Flutter app's `1.0.77`: if the TV refuses it as a
downgrade, remove the Flutter app first —
`ares-install -d <name> --remove com.vespertv.app` — and install again.

## Decisions (owner, 2026-12-05)

1. **Helper: both.** The relay's `/api/fetch` is the suggested choice and the
   PC program stays as the alternative (Settings > Fetch helper; the dialog
   after a blocked server offers the same choice).
2. **Pairing without the helper: yes.** The relay change is prepared (CORS +
   `OPTIONS` for `/api/s/`), not deployed.
3. **Releases: the HTML build replaces the Flutter one.**
   `release.yml` calls `.github/workflows/webos-html-build.yml`, which
   attaches `VesperTV-webos.ipk`; the Flutter webOS build is dropped from
   releases (its workflow stays for a manual run).
   Done by hand on 2026-12-06: `VesperTV-webos.ipk` on `v1.0.77` is now this
   app (65,702 bytes, built in CI from `d0a79fb`); the Flutter `.ipk` is no
   longer on that release. The release notes say it was built from the branch,
   not from the tag's commit. The build machine cannot reach
   `uploads.github.com`, so the upload ran as a one-off workflow that was
   deleted again. Later the same day the asset was replaced by the 0.2.0
   redesign (72,646 bytes, built in CI from `5250e74`, run 47621163945); the
   0.1.0 build is no longer on the release, and the notes say which commit
   the file was built from.
4. **Look: IPTVnator, phone pairing kept** (2026-12-06). Sidebar, top bar,
   dashboard with shelves and tiles, Live TV with the picture in a slot beside
   the list. Hints name the keys in words (no arrow glyphs); every screen was
   looked at in headless Chromium at 1920x1080.

Still open: the relay has to be redeployed before either the relay helper or
direct pairing works on a TV, and the workflows only run once they are on the
default branch — on 2026-12-05 they were only on
`arena/34f53c17-vespertv-split-new`, so the package was built by hand.

## Not verified yet

- The 0.2.0 redesign has not run on a TV (the owner reports 0.1.0 does): HLS
  playback in the TV's browser, the source-change
  sequence, resume, the track menu through `luna://com.webos.media` (LG
  discourages direct calls and old TVs may not answer; the menu says so when
  the TV reports no tracks), the Magic Remote pointer, focus movement with a
  real layout, `window.close()` / `closeByAppId` on exit.
- The helpers were only exercised against a local fake panel (and, for the
  relay's `/api/fetch`, against a local relay in `test_fetch.py`).
- Pairing was only exercised against a fake relay, not `pair.vespertv.app`,
  and not against the deployed one (it has not been updated yet).
- The relay helper shows in the app before the relay serves `/api/fetch`; a
  relay without it answers 404, which the app reports as a helper error.
- jsdom has no layout or video pipeline: a green check means the page's own
  code runs, not that the picture plays.
- The redesign was only looked at in headless Chromium (1920x1080, a fake
  panel and a canvas stream): pointer hover, focus movement with the TV's real
  layout and the slot / full-screen switch with a real stream are unverified.
