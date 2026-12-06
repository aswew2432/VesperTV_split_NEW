# LG TV (webOS) — VesperTV as an installable .ipk

Added 2026-12-03 (owner: "make it web os build also and make it same look and
feature for lg tv"; then "no flutter it ok but i want same look for web os").

**State: the `.ipk` builds in CI (first green run 2026-12-05), no TV has seen
it.** The build needed three fixes, all in the build tooling, none in the app:
`wakelock_plus` pinned for the SDK's Dart, the newer framework APIs the app
uses translated for the SDK's Flutter (`tools/webos/patch_old_sdk.py`), and the
`video_player_android` stand-in gaining `isAudioPassthroughEnabled`. What the
run does not show is whether it works on a TV — see "Not verified yet" at the
end.

## What it is

The same Flutter app, built for webOS with LG's own
[flutter-webOS SDK](https://github.com/lg-flutter-webos/flutter-webos), and
installed on the TV as an `.ipk` (Developer Mode; not the LG Content Store).

Same look by construction: the TV runs the **Android TV stack**
(`PlaybackService` + `video_player_hdr`, `TvCanvas`'s 960x540 canvas scaled to
the screen, the TV home, the remote-key focus navigation), not the media_kit
desktop one. The webOS SDK bakes no target OS into the kernel, so
`Platform.isLinux` and `defaultTargetPlatform == TargetPlatform.linux` are both
true on a TV — every "Linux computer" branch therefore asks `isLinuxDesktop`
(`utils/desktop_platform.dart`) instead.

**Which TVs:** the SDK needs **webOS TV 26 Re:New or newer**. Older LG TVs
cannot run a Flutter app at all; they get the separate plain HTML app in
`webos_html/` (`dev-notes/webos-html.md`).

**Not on releases since 2026-12-05 (owner).** The owner's 2018–2019 LG TV
cannot run this build, so `VesperTV-webos.ipk` on new releases is the HTML
app (`webos-html-build.yml`, called by `release.yml`). This workflow stays for
a manual build (`gh workflow run webos-build.yml -f release_tag=<ver>`) and no
release workflow calls it.

## Build

```
tools/webos/build.sh --release      # Linux host; needs flutter-webos, its NDK
                                    # environment and the webOS CLI (ares)
```

It works on a **private copy** of the repository (the working tree is not
touched) and writes `build/webos-dist/VesperTV-webos.ipk`.

- `.github/workflows/webos-build.yml` — the CI job (Ubuntu, the SDK's apt
  list, Node 20 + `@webos-tools/cli`, the SDK, the starfish NDK).
- `.github/workflows/release.yml` — the all-platform release run calls it and
  puts `VesperTV-webos.ipk` on the release.

What the script changes in its copy:

| What | Why |
|---|---|
| `pubspec.yaml` via `tools/webos/make_pubspec.py` | the SDK pins Flutter 3.38.10 / Dart 3.10.9; the app's own set needs 3.47.9 |
| `video_player_hdr` → `third_party/video_player_hdr_webos` | upstream 1.2.0 asks for Dart ^3.12 / Flutter ≥3.44 and has no webOS platform; same `lib/`, webOS pubspec |
| `video_player_android` override → `third_party/video_player_android_webos` | a Dart-only stand-in with the two symbols the shared code imports (the real one needs Flutter ≥3.44) |
| `package_info_plus` stays on the app's `^10.2.1` | with the vendored `package_info_plus_webos` (interface `>=3.0.0 <5.0.0`). LG's copy needs interface ^2.0.1, which only `package_info_plus` 6.x uses, and 6.x depends on `web <=0.6.0` — unresolvable next to `media_kit_video` 2.x (`web ^1.1.0`). 10.2.1 needs Dart ≥3.10.0 / Flutter ≥3.38.1, which the SDK's 3.38.10 / 3.10.9 meet |
| adds `video_player_webos` (vendored), `sqflite_webos`, `path_provider_webos`, `shared_preferences_webos`, `package_info_plus_webos` (vendored), `url_launcher_webos` | the webOS halves of packages the app already uses (LG's plugin set, one pinned commit) |
| drops `media_kit_libs_*` and the `*_tvos` plugins | implementations for other platforms; the app never imports them |
| `wakelock_plus` → `^1.6.1` | the app's `^1.8.0` needs Dart ≥3.11.0 (1.7.0 and later); the SDK carries 3.10.9. The app never calls it on a TV (every call is behind `!isWebOS`) |
| `lib/**` via `tools/webos/patch_old_sdk.py` | the app is written against Flutter 3.47 and the SDK pins 3.38.10: `TickerMode.valuesOf(context).enabled` → `TickerMode.of(context)`, `scrollCacheExtent: ScrollCacheExtent.pixels(x)` → `cacheExtent: x` (and `ScrollCacheExtent` out of the `show` lists), `SizeTransition(alignment: …)` → `axisAlignment` (the number the alignment's y / x was). Each is the old API's documented equivalent; anything else it meets stops the build |
| `lib/utils/webos_flag.dart`: `isWebOS = true` | the TV build flag (`final`, not `const`: a const false would make every `if (isWebOS)` a dead-code warning in the other builds' `flutter analyze`) |
| `webos/meta/appinfo.json` version, `webos/meta/icon.png` | from `pubspec.yaml` / `assets/icon/icon_flat.png` |

`webos/` is the app scaffold the SDK expects: `CMakeLists.txt` (project
`nox_iptv`, matching `appinfo.json`'s `main`), `meta/appinfo.json`
(`com.vespertv.app`, `"transparent": true` — the video plane shows through a
hole in the Flutter surface), `meta/flutter-conf.json`, `runner/main.cc`,
`runner/user_build.cmake`. Everything under `webos/flutter/` is generated.

## Where `isWebOS` changes the app

- `utils/desktop_platform.dart`: `isLinuxDesktop`, `isDesktop` /
  `isDesktopTarget` false on a TV (so no media_kit, no window_manager, no
  desktop player).
- `main.dart`: `TvCanvas`; `DesktopBackKey` installed for the remote's Back;
  sqflite stays on the plugin (`sqflite_webos`), not FFI; `PlayerUserAgent.init()`.
- `DeviceTypeService.isTelevision()`: true without asking Android's channel.
- `PlaybackService` / Multiview / trailers: no `setVolume`, no
  `mixWithOthers`, no `WakelockPlus` (see the limits below).
- `services/webos_stream_headers.dart`: a stream's request headers go to the
  TV's media pipeline as its load options (below).
- `SubtitleTracks`: no embedded text tracks (`list` empty, `select` a no-op),
  so a downloaded / online subtitle still shows.
- `BackupService`: supported (files in the app's own folder); "Restore from a
  file", "Export" and "Import from storage" stay hidden (no picker, no drive).
- `AppExit`: Back > Exit and "Exit VesperTV" end the process; `restartApp`
  only closes.
- Settings that would do nothing on a TV are hidden: Audio delay / Audio sync,
  Surround passthrough, Check for Updates.
- Cloud sync names the device "LG TV"; YouTube opens outside (no web view).

## What is not the same on a TV (the plugins', not the app's, limits)

From `third_party/video_player_webos/API_REFERENCE.md`:

- **No per-player volume.** `setVolume` answers `unsupported`; the TV's own
  volume keys are the volume. In Multiview every tile is therefore audible.
- **No audio / subtitle track selection** inside a stream. Downloaded and
  online subtitles work.
- **At most 5 players** at once (a 6th evicts the oldest with error `-1`).
  Multiview's 4 tiles fit; a trailer on top of a full Multiview may not.
- **No web view** (`flutter_inappwebview`): YouTube trailers open in the TV's
  browser.
- Android-native features do not exist there: pause/rewind live TV (timeshift),
  dual source, audio delay, the native video surface, usenet, DRM streams.
- **No in-app update**: a new version is a new `.ipk` (Developer Mode).

### Request headers (unverified)

`video_player_webos` ignores `httpHeaders` except an entry named `payload`,
which it hands to the TV's media pipeline as JSON load options.
`webosPlayerHeaders` therefore sends a playlist's headers as

```
{"option":{"transmission":{
   "httpHeader":{"referer":"…","userAgent":"…","cookies":"…"},
   "extraHttpHeader":{"X-Token":"…"}}}}
```

(the shape webOS's `com.webos.media` `load` takes). Only channels that have
headers are affected; a wrong guess can cost those channels and nothing else.
A `Cookie` / `Authorization` on an **https** link is not sent: the TV's
pipeline is said not to check the certificate, and Android's player does — the
line to flip after a test on a real TV is in `webos_stream_headers.dart`.

## Not verified yet

1. **It runs on a TV.** The `.ipk` is built and installs with `ares-install`,
   that is all CI can show. Every item below is about the running app.
2. **The video hole under `TvCanvas`.** The vendored plugin reports the
   video widget's rect through the render tree's transform
   (`third_party/video_player_webos/VESPERTV.md`); the engine side
   (`webos/exported_windows`, `resize`) is a prebuilt artifact whose units
   could not be read. Check on the first TV that the picture fills its place.
3. **The header payload** (above) and **which key the remote's Back sends** —
   the embedder may call it Escape, Go Back or something else. Every new key
   is logged once as `webOS key: …` (Send log); if Back is not `escape` /
   `goBack` / `browserBack`, add it in `services/desktop_back_key.dart`.
4. 32-bit ARM is what the NDK's environment selects (`OECORE_TARGET_ARCH=arm`);
   if a TV needs `arm64`, pass `--target-arch arm64` in `build.sh`.

## Installing on a TV (Developer Mode)

1. TV: Apps > Settings > General > About this TV > tap the version 5 times to
   get Developer Mode, sign in with an LG account, turn Developer Mode on,
   reboot. Note the IP and passphrase.
2. Host: `ares-setup-device` (name `tv`, host, port 9922, user `prisoner`,
   passphrase), then
   `ares-install -d tv build/webos-dist/VesperTV-webos.ipk` and
   `ares-launch -d tv com.vespertv.app`.
3. Logs: `ares-shell -d tv` and read the app's own log
   (`FLUTTER_APP_LOG_PATH` in `flutter-conf.json`).
