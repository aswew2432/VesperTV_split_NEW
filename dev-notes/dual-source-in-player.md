# Dual source inside the player (owner, 2026-12-03)

> "i want it in the orginal player the dual screen feture and audio thing and delay not it own player"

The standalone **Dual source / Timeshift** player (`dual_source_player_screen.dart` +
`dual_source_launch.dart`) is gone. Its features are in every original player now:

* **Picture** — the channel's own stream, or an external one: a link typed in (a stream, or an
  M3U to pick a channel from), or a channel of one of the viewer's own playlists.
* **Sound** — the picture's own sound, the channel's own sound (with an external picture), an
  external link, or none.
* **Mute the original sound** — the `mute_original` tile, now the same state on both players.
* **Audio delay** — the player's own **Audio sync** control (already there on both players).
* **Live pause & rewind** — the players' own timeshift keeps working; nothing new to learn.

External subtitles (the standalone screen's SRT + offset) were **not** carried over: they were
not part of the request. The Subtitles button still lists the stream's own tracks.

## Where it lives

| Piece | File |
|---|---|
| State (one for every player) | `android/lib/services/dual_source.dart` |
| The sheet + the link / playlist picker | `android/lib/widgets/dual_source_sheet.dart` |
| Android player applies it | `services/playback_service.dart` (`_applyDualSource`, `setMuted`) |
| media_kit players apply it | `screens/desktop_player_screen.dart` (`_applyDualAudio`, tiles, pill) |
| Android native bridge | `third_party/video_player_android/.../DualSourceBridge.java` (`vespertv/dual_source`) |
| Android second sound | `third_party/video_player_android/.../ExternalAudio.java` |

Tiles: `dual_source` and `mute_original` in the TV options row and the touch bar of the Android
player, the TV options row of the Apple TV / computer player, and a **Dual source** pill on
iPhone / iPad. Tile ids are unchanged (a saved tile order still means the same thing).

The state never survives a channel change: another channel starts with its own picture and
sound (Android `PlaybackService._playChannel`, media_kit `_switchTo`, `DesktopMiniPlayer.play`).
It is also dropped when the Android player goes to Multiview (`releaseLive`).

## How the sound is added

### media_kit (Windows, macOS, Linux, iPhone, Apple TV)

mpv's own external audio: `AudioTrack.uri(url)` (`audio-add … select …`), `AudioTrack.no()` for
"no sound", `AudioTrack.auto()` to go back. Applied again after every open (mpv keeps the
track per file). `audio-delay` (Audio sync) is mpv's own, so it moves an external sound against
the picture like any other. Headers the link needs can't be passed to `audio-add`.

### Android (ExoPlayer)

ExoPlayer has no external-audio API. Two ways were considered:

1. **`MergingMediaSource`** — one player, two sources. Rejected: the merged period waits for
   *both* children to be prepared (a slow or dead sound link holds the picture), a starved
   sound renderer stalls the picture (the audio renderer is the clock), and
   `MergingMediaPeriod` throws `IllegalStateException` when the two live timelines return
   different positions (`selectTracks`, `seekToUs`).
2. **A second, audio-only ExoPlayer that follows the first** — what ships (`ExternalAudio`).

`ExternalAudio`:

* no video renderer at all (a channel's stream given as the sound is not decoded twice), video
  and text track types disabled, no Context on the sink (never passthrough, volume works); the
  main player's decoder setup (box first, FFmpeg for what it can't do, DTS always);
* every 500 ms: the picture pauses / buffers → the sound pauses. Both playing → the sound's
  speed is nudged (≤ 20 %, pitch kept) until `sound position − main sound position` is the
  offset both had when they started (25 ms dead band);
* the picture's timeline **restarts** (a live reconnect: its position falls from far to near
  zero) → the sound goes on where it is and the offset is taken again;
* the picture **moves** (a seek, a jump of more than 3 s in one tick) → a seekable sound file
  seeks by the same amount; a live sound stream is reopened at its own live edge, which is where
  the picture is after a jump to live;
* a failed sound is opened again after 5 s;
* **Live pause & rewind**: an MPEG-TS sound keeps its own `Timeshift` copy, armed and jumped
  exactly like the picture's (`VideoPlayer.TimeshiftMirror`, called from `setTimeshift` /
  `timeshiftJump`), capped at 512 MB of storage (`Timeshift.setMaxDisk`) so two copies share the
  disk. A sound without a copy (a file, HLS) moves by the jump's own amount when it can seek;
* **the picture's player replaced** (another source of the same channel, a reload, the
  passthrough reopen below): the sound is kept for 20 s and follows the next player
  (`DualSourceBridge`'s orphan), so it does not start again from the beginning;
* **Audio sync** needs nothing new: the main player's `AudioDelay` shifts the clock the picture
  follows; this sound follows the main *sound* (`main position − AudioDelay.delayUs()`), so the
  same control moves the picture against it too. With the main audio renderer left out
  (passthrough, below) nothing moves by itself, so the sound is held back for the change (or
  seeks ahead in a file).

### Android + HDMI passthrough (Settings > Interface > Audio)

Encoded sound ignores the app's volume, and switching a playing player's audio renderer off or
on destabilizes it (the Multiview audio swap history in `multiview_screen.dart`). So while
passthrough is on, a main player that must be silent is **made again** without its audio
renderer (`setAudioTrackTypeDisabled(true)` right after `initialize()` — the player id only
exists from then — and before `play()`), and made again with its audio when the sound comes
back (`PlaybackService._applyDualSource` → `play(..., fresh: true)`). Ordinary sound: the
volume, as before — no reopen. Every player that replaces the main one (a channel, Reload's
side-by-side player, a backup server) goes through `PlaybackService._prepareDualSource` /
`_attachDualSource`, so a reconnect never loses the state.

## Known limits

* Two live streams are never sample-aligned: the viewer lines the sound up with **Audio sync**
  (±5 s). The sync loop only holds the offset both started with.
* An external sound started while the picture is already behind live starts at its own live
  edge (its copy has no past yet); it re-aligns when the picture goes back to live.
* With passthrough on, muting / unmuting the original reconnects the channel (1–3 s).
* Android: the second player is another decoder + connection; a provider with one connection
  cannot serve the channel and an external link from the same account at once.
* Apple TV without libmpv keeps Apple's own player: the sheet offers the picture and the mute
  there, not an external sound (`DualSource.soundSupported`).
* Not run on hardware in this environment (no Flutter / Dart / JDK / Gradle in the sandbox):
  syntax-checked only (tree-sitter for Dart, javalang for Java), plus `test/dual_source_test.dart`
  for the state and the sheet. Worth a real box before release — especially the follow loop
  against a live reconnect and the passthrough reopen.
