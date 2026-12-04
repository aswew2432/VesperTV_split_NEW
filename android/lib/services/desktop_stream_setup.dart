import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../models/channel.dart';
import '../models/stream_drm.dart';
import '../utils/desktop_platform.dart' show isAppleTv, isLinuxDesktop;
import 'apple_tv_render_size.dart';
import 'apple_tv_video_plane.dart';
import 'desktop_audio.dart';
import 'desktop_dual_sound.dart';
import 'recording_service.dart';
import 'stream_open_check.dart';
import 'live_stream_format.dart';
import 'mpv_live_cushion.dart';
import 'vod_buffering.dart';

/// mpv's forward cache (`demuxer-max-bytes`) for the full-screen and mini
/// players. See [newDesktopPlayer].
const kDesktopMainCacheBytes = 256 * 1024 * 1024;

/// Apple TV's full-screen / preview read-ahead: half a computer's, since
/// tvOS ends apps that take too much memory (try 64 MiB if testers see the
/// app restart during big movies).
const kAppleTvMainCacheBytes = 128 * 1024 * 1024;

/// Every media_kit player open in this process: full screen, the mini
/// player, Multiview tiles, automatic trailers.
final Set<Player> _openPlayers = {};

/// A new media_kit [Player] that [disposeAllDesktopPlayers] closes when the
/// app quits. Release it with [disposeDesktopPlayer], never `dispose()`.
///
/// [bigCache] (full screen and the mini player, never Multiview tiles or
/// trailers) lifts mpv's read-ahead from media_kit's 32 MiB to
/// [kDesktopMainCacheBytes]: 32 MiB is 3-6 s of a 40-80 Mbps 4K stream, so a
/// Wi-Fi dip stalled it (Steam Deck user, "lots of buffering", 2026-11-12).
/// Computers: [kDesktopMainCacheBytes]. Apple TV: [kAppleTvMainCacheBytes]
/// (dev-notes/apple-tv-parity-plan.md point 3: media_kit's 32 MiB stalled
/// 4K remuxes, and an Apple TV 4K has 3-4 GB of memory). An iPhone could
/// not spare it.
Player newDesktopPlayer({bool bigCache = false}) {
  final appleTv = bigCache && isAppleTv;
  final big = bigCache && !Platform.isIOS && !Platform.isAndroid;
  final player = big
      ? Player(
          configuration:
              const PlayerConfiguration(bufferSize: kDesktopMainCacheBytes))
      // iPhone / Apple TV: mpv's warnings too, for the HLS lines
      // ([isHlsTroubleLog]); media_kit's default is errors only.
      : Platform.isIOS
          ? Player(
              configuration: PlayerConfiguration(
                  logLevel: MPVLogLevel.warn,
                  bufferSize:
                      appleTv ? kAppleTvMainCacheBytes : 32 * 1024 * 1024))
          : Player();
  if (big || appleTv) {
    // media_kit gives the rewind cache the same size; nothing here rewinds
    // far, so keep it at the old 32 MiB.
    unawaited((player.platform as NativePlayer)
        .setProperty('demuxer-max-back-bytes', '${32 * 1024 * 1024}'));
  }
  _openPlayers.add(player);
  _IosBackgroundVideo.ensure();
  return player;
}

/// iPhone / iPad: media_kit draws video with OpenGL ES, which iOS forbids
/// in the background. Home or the lock screen froze the video output, the
/// sound stopped with it (mpv waits for video), and back in the app a 4K
/// remux stuttered until restarted: the hardware decoder had been dropped
/// (owner's iPhone 8, 2026-11-09). Off screen, every open player turns its
/// video track off and keeps the sound going (UIBackgroundModes audio);
/// back on screen the same track comes back with a fresh decoder (mpv
/// refreshes the picture at the current position).
class _IosBackgroundVideo with WidgetsBindingObserver {
  static _IosBackgroundVideo? _instance;

  static void ensure() {
    if (!Platform.isIOS || _instance != null) return;
    WidgetsBinding.instance.addObserver(_instance = _IosBackgroundVideo());
  }

  /// Players whose video is off for the background, with the track to
  /// give back.
  final Map<Player, VideoTrack> _parked = {};

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        _park();
      case AppLifecycleState.resumed:
        _restore();
      default:
        break;
    }
  }

  void _park() {
    for (final player in _openPlayers) {
      if (_parked.containsKey(player)) continue;
      final track = player.state.track.video;
      if (track.id == 'no') continue;
      _parked[player] = track;
      unawaited(player
          .setVideoTrack(VideoTrack.no())
          .catchError((Object e) => debugPrint('IosBackground: park $e')));
    }
    if (_parked.isNotEmpty) {
      debugPrint('IosBackground: video off for ${_parked.length} player(s)');
    }
  }

  void _restore() {
    if (_parked.isEmpty) return;
    final parked = Map.of(_parked);
    _parked.clear();
    final back = DateTime.now();
    for (final MapEntry(key: player, value: track) in parked.entries) {
      // Closed while the app was away.
      if (!_openPlayers.contains(player)) continue;
      // Apple TV, native video plane: tvOS switches the TV back to the
      // app's mode now, and presenting meanwhile crashes MoltenVK.
      final safe = AppleTvVideoPlane.isOn(player)
          ? AppleTvVideoPlane.whenDisplaySafe(back)
          : Future<void>.value();
      unawaited(safe.then((_) {
        if (!_openPlayers.contains(player)) return null;
        return player.setVideoTrack(track);
      }).catchError((Object e) => debugPrint('IosBackground: restore $e')));
    }
    debugPrint('IosBackground: video back for ${parked.length} player(s)');
  }
}

/// Every player streaming from the network, by provider account: a
/// download waits while the app uses its account's last connection and
/// slows down while anything plays ([RecordingService.multiviewChanged]
/// takes the whole list on Windows).
final Map<Player, String> _streamAccounts = {};

void _reportStreams() {
  if (!RecordingService.downloadsSupported) return;
  RecordingService.instance.multiviewChanged(_streamAccounts.values.toList());
}

/// Disposes [player] once: a screen closing after quitting already
/// disposed it does nothing (media_kit throws on a second dispose).
Future<void> disposeDesktopPlayer(Player player) async {
  if (_streamAccounts.remove(player) != null) _reportStreams();
  if (!_openPlayers.remove(player)) return;
  // Apple TV: mpv lets go of the native video plane first.
  if (AppleTvVideoPlane.isOn(player)) {
    await AppleTvVideoPlane.playerClosing(player)
        .timeout(const Duration(seconds: 2), onTimeout: () {});
  }
  return player.dispose();
}

/// Quitting (AppExit.beforeQuit): stops and disposes every open player
/// before the window goes away. mpv's event thread wakes the Dart side
/// through a callback that lives in the Dart VM; closing the window with
/// players still open shut the VM down under it, and mpv's next wakeup
/// jumped into freed memory: a segfault in libmpv on every close (Steam
/// Machine, Linux, 2026-11-08). Disposing a player clears that callback
/// and frees its video output first. Each player gets 2 s, so a stuck one
/// never keeps the window open.
Future<void> disposeAllDesktopPlayers() async {
  final players = _openPlayers.toList();
  if (players.isEmpty) return;
  debugPrint('AppExit: closing ${players.length} player(s)');
  await Future.wait([
    for (final player in players)
      disposeDesktopPlayer(player)
          .timeout(const Duration(seconds: 2))
          .catchError((Object e) {
        debugPrint('AppExit: player close failed (${e.runtimeType})');
      }),
  ]);
}

/// What the Windows player says it is. mpv's own "libmpv" is on many IPTV
/// panels' blocked list for live streams: a Windows user had black live TV
/// (no picture, no sound, no error) while VOD, Media Hub and the same
/// playlist on their phone all worked (LOG-HCLSJZ, 2026-11-02). Android's
/// player identifies as Dalvik, which panels accept. The last word names
/// the device (Tuliprox's player column called every Apple TV, iPhone and
/// Mac "VesperTV Windows").
String get kDesktopStreamUserAgent =>
    'Dalvik/2.1.0 (Linux; U; Android 11; VesperTV $desktopDeviceName)';

/// Windows, Mac, Linux, iPhone (iPad too) or Apple TV.
String get desktopDeviceName => isAppleTv
    ? 'Apple TV'
    : Platform.isIOS
        ? 'iPhone'
        : Platform.isMacOS
            ? 'Mac'
            : isLinuxDesktop
                ? 'Linux'
                : 'Windows';

/// The shared mpv setup for every Windows stream player (full screen, mini
/// player, Multiview): reconnect tuning, the User-Agent above, mpv errors
/// into Send log (a refused stream used to fail silently), and Settings >
/// Playback > Audio ([DesktopAudio]; never passthrough in Multiview).
///
/// [audio] false: a player that is not one of the app's own sounds (Dual
/// source's second sound drives its own: [desktop_dual_sound.dart]).
void configureDesktopStreamPlayer(Player player, String tag,
    {bool audio = true}) {
  final native = player.platform as NativePlayer;
  if (audio) DesktopAudio.track(player, multiview: tag == 'multiview');
  // Software video: no GPU surfaces ([desktopSoftwareHwdec]).
  final hwdec = desktopSoftwareHwdec;
  if (hwdec != null) native.setProperty('hwdec', hwdec);
  // Apple TV / iPhone: VideoToolbox gives 10-bit HDR (4K HEVC Main10)
  // frames in a 10-bit format that the OpenGL ES output can't map, so the
  // picture sampled zeros: every UHD channel was solid blue while the
  // Data pool showed it decoding (Apple TV tester, 2026-11-20). 8-bit
  // frames map; mpv still knows the stream is HDR10 and tone-maps it.
  if (Platform.isIOS) native.setProperty('hwdec-image-format', 'nv12');
  // Apple TV: mpv's `fast` drawing from the start ([appleTvFastDrawing];
  // 4K at 60 fps dropped 85 % of its frames with the default, LOG-B7D5U7).
  if (isAppleTv) unawaited(_appleTvFastDrawing(native));
  native.setProperty(
      'demuxer-lavf-o', desktopLavfOptions(apple: Platform.isIOS));
  // mpv's network-timeout (media_kit sets 5 s) becomes ffmpeg's tcp
  // `timeout`, which overrides rw_timeout above: those bursty servers timed
  // out after 5 s ("tcp: ffurl_read returned" -60 on macOS, -138 on
  // Windows), then reconnected or ended every 30-40 s. Same 30 s.
  native.setProperty('network-timeout', '30');
  // media_kit turns on cache-on-disk; inside the macOS sandbox mpv can't
  // create its cache folder ("Failed to create file cache"). iPhone apps are
  // sandboxed the same way. The demuxer cache stays in memory
  // (demuxer-max-bytes). Live pause & rewind ([DesktopTimeshift]) turns it
  // on for the full-screen live player only, with a folder in the app's
  // temporary directory, and turns it off again when it stops.
  if (Platform.isMacOS || Platform.isIOS) {
    native.setProperty('cache-on-disk', 'no');
  }
  native.setProperty('user-agent', kDesktopStreamUserAgent);
  // Broadcast closed captions (EIA-608 inside the video, like Android's CC
  // track): listed in the Subtitles menu from the start. mpv marks the
  // track default and would show it by itself; it stays off until the
  // viewer picks it ([desktopCaptionsWanted]), then follows them on zaps.
  native.setProperty('sub-create-cc-track', 'yes');
  // Checked again when the track list changes: mpv can pick the captions
  // track before the list naming its codec arrives (the selection alone
  // then reads as an unknown codec), and an Apple TV viewer had captions
  // on (Discord, 2026-11-20).
  //
  // Apple TV, build 1050 (owner's photo, ESPN 4K): a row of "H@H@H@" over
  // the picture with nobody picking captions. When mpv picks a track by
  // itself media_kit can report it as `auto` (no codec), so the check above
  // never matched: mpv is asked which track it really shows, and on Apple
  // TV / iPhone every track list and choice goes to Send log (`Captions:`).
  final logTracks = isAppleTv || Platform.isIOS;
  String? lastTracks;
  String? lastChoice;
  var autoLooks = 0;
  Timer? lookAgain;
  Future<void> captionsOff() async {
    if (native.disposed) return;
    if (logTracks) {
      final list = [
        for (final t in player.state.tracks.subtitle)
          if (t.id != 'auto' && t.id != 'no')
            '${t.id}:${t.codec ?? '?'}'
                '${t.title == null ? '' : ' "${t.title}"'}'
                '${t.language == null ? '' : ' ${t.language}'}'
      ].join(', ');
      if (list != lastTracks) {
        lastTracks = list;
        debugPrint('Captions[$tag]: tracks [${list.isEmpty ? 'none' : list}]');
      }
    }
    final current = player.state.track.subtitle;
    if (logTracks && current.id != lastChoice) {
      lastChoice = current.id;
      debugPrint('Captions[$tag]: showing ${current.id}'
          '${current.codec == null ? '' : ' (${current.codec})'}'
          '${desktopCaptionsWanted[player] == true ? ', picked by the viewer' : ''}');
    }
    if (desktopCaptionsWanted[player] == true) return;
    if (current.id == 'no') return;
    final listed =
        player.state.tracks.subtitle.where((t) => t.id == current.id);
    var captions =
        isClosedCaptionTrack(current) || listed.any(isClosedCaptionTrack);
    var codec = current.codec;
    if (!captions && (current.codec == null || current.id == 'auto')) {
      try {
        codec = (await native.getProperty('current-tracks/sub/codec')).trim();
      } catch (_) {
        codec = null;
      }
      captions = isClosedCaptionCodec(codec);
      // mpv picks its default track (the captions, often) a moment after
      // the list arrives and media_kit still says `auto`: look again, up
      // to 5 s (1069, owner: captions on the first channel until the
      // Subtitles menu was opened).
      if (!captions &&
          current.id == 'auto' &&
          (codec == null || codec.isEmpty) &&
          autoLooks < 10) {
        autoLooks++;
        lookAgain?.cancel();
        lookAgain = Timer(
            const Duration(milliseconds: 500), () => unawaited(captionsOff()));
      }
    }
    if (!captions) return;
    if (logTracks) {
      debugPrint('Captions[$tag]: turned off ${current.id} (${codec ?? '?'}): '
          'not picked by the viewer');
    }
    unawaited(player.setSubtitleTrack(SubtitleTrack.no()));
  }

  player.stream.track.listen((_) => unawaited(captionsOff()));
  player.stream.tracks.listen((_) {
    autoLooks = 0;
    unawaited(captionsOff());
  });
  player.stream.error.listen((e) {
    debugPrint('DesktopPlayer[$tag]: $e');
    // mpv names no HTTP status: ask the provider what it answered
    // (LOG-NSNXPY, StreamOpenCheck).
    if (e.startsWith('Failed to open')) {
      unawaited(StreamOpenCheck.afterFailedOpen(player, tag));
    }
  });
  String? lastWarning;
  var lastWarningAt = DateTime(0);
  String? lastError;
  var lastErrorAt = DateTime(0);
  player.stream.log.listen((log) {
    if (log.level == 'error' || log.level == 'fatal') {
      // The same line again within 1 s once is enough (a copy file that
      // can't be written fails on every packet).
      final text = log.text.trim();
      final now = DateTime.now();
      if (text == lastError &&
          now.difference(lastErrorAt) < const Duration(seconds: 1)) {
        return;
      }
      lastError = text;
      lastErrorAt = now;
      debugPrint('DesktopPlayer[$tag] mpv ${log.prefix}: $text');
    } else if (log.level == 'warn' &&
        (isHlsTroubleLog(log.prefix, log.text) ||
            (isAppleTv && isVideoOutputLog(log.prefix)))) {
      // The same line again within 5 s (each segment retry) once is enough.
      final text = log.text.trim();
      final now = DateTime.now();
      if (text == lastWarning &&
          now.difference(lastWarningAt) < const Duration(seconds: 5)) {
        return;
      }
      lastWarning = text;
      lastWarningAt = now;
      debugPrint('DesktopPlayer[$tag] mpv ${log.prefix}: $text');
    }
  });
}

/// ffmpeg options for every desktop / iPhone stream (mpv's
/// `demuxer-lavf-o`). See DesktopPlayerScreen.initState for the reconnect
/// story. rw_timeout 30 s (was 15): some IPTV servers send live .ts in
/// bursts with 3-9.5 s gaps on a healthy line; Android's 8 s timeout
/// reconnected on them and replayed the start burst (8125351).
///
/// [apple] (iPhone): `http_multiple=0`. A provider whose live channels come
/// as HLS over https cut out every 20-30 s on an iPhone, 3.4 s each time,
/// Wi-Fi and cellular, while Apple's own player was fine in other apps
/// (Discord, LOG-SKRVK2 / LOG-B2ES7H, 2026-11-20). Its server closed
/// connections mid-handshake (`tls: mbedtls_ssl_handshake returned
/// -0x7280`), and ffmpeg's HLS reader opens the next segment on a second
/// connection while the current one downloads; one connection at a time is
/// what most one-connection IPTV accounts expect. (The reconnect options
/// above don't reach HLS segment and playlist requests: ffmpeg's HLS reader
/// passes only headers, user agent, cookies and rw_timeout to them, and one
/// failed playlist reload ends the stream; [DesktopLiveRecovery] reopens it.)
String desktopLavfOptions({required bool apple}) => [
      'reconnect=1',
      'reconnect_at_eof=1',
      'reconnect_streamed=1',
      'reconnect_delay_max=5',
      'rw_timeout=30000000',
      if (apple) 'http_multiple=0',
    ].join(',');

/// An mpv warning from the video output (Apple TV's native video plane:
/// `vo/gpu-next`, its Vulkan / libplacebo parts, the hardware decoder).
bool isVideoOutputLog(String prefix) {
  final p = prefix.toLowerCase();
  return p.startsWith('vo') ||
      p.contains('vulkan') ||
      p.contains('placebo') ||
      p.contains('moltenvk') ||
      p.contains('hwdec');
}

/// An mpv warning worth Send log on the iPhone: the HLS reader giving up on
/// a playlist reload or a segment, which ends or skips a live channel. The
/// decoder's many warnings stay out.
bool isHlsTroubleLog(String prefix, String text) {
  if (!prefix.contains('demuxer') && !prefix.contains('lavf')) return false;
  final t = text.toLowerCase();
  return t.contains('playlist') ||
      t.contains('segment') ||
      t.contains('keepalive') ||
      t.contains('eof');
}

bool _drawingLogged = false;

Future<void> _appleTvFastDrawing(NativePlayer native) async {
  final before = <String>[];
  if (!_drawingLogged) {
    for (final k in ['mpv-version', ...appleTvFastDrawing.keys]) {
      try {
        before.add('$k=${(await native.getProperty(k)).trim()}');
      } catch (_) {}
    }
  }
  for (final e in appleTvFastDrawing.entries) {
    try {
      await native.setProperty(e.key, e.value);
    } catch (_) {}
  }
  if (_drawingLogged) return;
  _drawingLogged = true;
  debugPrint("RenderSize: Apple TV players draw with mpv's fast settings "
      '(was ${before.join(' ')})');
}

/// The viewer picked the closed captions track on this player (set by the
/// Subtitles menu and Vesper's subtitle command).
final desktopCaptionsWanted = Expando<bool>('desktopCaptionsWanted');

/// mpv's closed captions track ([configureDesktopStreamPlayer]).
bool isClosedCaptionTrack(SubtitleTrack? t) => isClosedCaptionCodec(t?.codec);

/// mpv / ffmpeg's names for broadcast captions (EIA-608 / CEA-708).
bool isClosedCaptionCodec(String? codec) {
  final c = codec?.toLowerCase() ?? '';
  return c.contains('608') || c.contains('708') || c == 'cc_dec';
}

/// Shows [track] (null = off) and remembers whether captions were wanted.
Future<void> setDesktopSubtitle(Player player, SubtitleTrack? track) {
  desktopCaptionsWanted[player] = isClosedCaptionTrack(track);
  return player.setSubtitleTrack(track ?? SubtitleTrack.no());
}

/// Opens [channel] on [player] the way every Windows player does: the
/// playlist's HLS stream format ([LiveStreamFormat]), and for live TV the
/// Settings > Playback > Live buffer (mpv waits until that much is cached
/// before it starts; Gradual: [MpvLiveCushion], 96 % speed while the
/// reserve is low, as on Android).
Future<void> openDesktopStream(Player player, Channel channel,
    {Duration? start, bool play = true}) async {
  final native = player.platform as NativePlayer;
  // DRM (StreamDrm): only the Android player decrypts it. The bundled
  // libmpv (FFmpeg 6.0) crashed in its DASH reader on these live manifests,
  // with or without the key (2026-11-22, RTP / SIC from m3upt.com), so the
  // stream is not opened at all.
  if (StreamDrm.of(channel.httpHeaders) != null) {
    debugPrint('DesktopPlayer: ${channel.name} is DRM-protected '
        '(not opened: Android only)');
    await player.stop();
    return;
  }
  // A download plays from its file (the network folder's through
  // Windows' own share path); anything else from the network first asks
  // a download on the same account to give its connection back.
  final downloaded = Channel.isRecordingId(channel.rawId);
  var url = channel.url;
  if (downloaded) {
    url = await RecordingService.instance.playbackUrl(channel) ?? url;
    if (_streamAccounts.remove(player) != null) _reportStreams();
  } else {
    await RecordingService.instance.yieldConnection(channel);
    _streamAccounts[player] = channel.playlistId;
    _reportStreams();
  }
  final live = channel.isLive && !channel.transientPlayback;
  final ms = live ? VodBuffering.liveBufferMs : 0;
  await native.setProperty('cache-pause-initial', ms > 0 ? 'yes' : 'no');
  if (ms > 0) {
    await native.setProperty(
        'cache-pause-wait', (ms / 1000).toStringAsFixed(1));
  }
  final openUrl = live ? LiveStreamFormat.urlFor(url) : url;
  StreamOpenCheck.noteOpened(
      player, openUrl, channel.httpHeaders, kDesktopStreamUserAgent);
  await player.open(
      Media(openUrl,
          start: start,
          httpHeaders:
              channel.httpHeaders.isEmpty ? null : channel.httpHeaders),
      play: play);
  // Dual source: a new file selects the picture's own sound again.
  await DesktopDualSound.afterOpen(player);
  MpvLiveCushion.opened(player,
      live: live, gradual: VodBuffering.liveBufferMs < 0, name: channel.name);
}

/// Settings > Device fixes > Software video (StorageService
/// getDesktopSoftwareVideo, set at startup and on change). For PCs where the
/// GPU video path stays black while the stream plays (decoder reports the
/// picture, screen shows nothing): some HDR / two-GPU / driver setups.
/// Applies to players created after the change.
///
/// Off by default everywhere, Linux included. Linux used to default to on:
/// media_kit_video 1.3.1 set mpv up for desktop OpenGL while the app window
/// draws with OpenGL ES, so mpv's shaders did not compile ("GLSL 4.40 is not
/// supported. Supported versions are: 1.00 ES ...") and every channel showed
/// blue / wrong colours (Steam Machine, SteamOS, AMD, LOG-CUBM2E,
/// 2026-11-08). media_kit_video 2.0.1 gives mpv its own OpenGL ES context,
/// and the vendored copy makes that path start on Flutter 3.38 and later
/// (third_party/media_kit_video/VESPERTV.md). Left on, the software path
/// draws every frame on the CPU at 1920x1080: the lag on a PC with a
/// graphics card (owner, 2026-12-04).
bool desktopSoftwareVideo = false;

/// mpv's `hwdec` with Software video on, null = media_kit's default
/// (`auto`). Windows decodes on the CPU too (its black-picture cases were
/// GPU surfaces). Linux keeps GPU decoding, copied back to memory
/// (`auto-copy`: VA-API on AMD / Intel), so a 4K HEVC channel isn't decoded
/// by the CPU as well; the drawing alone moves there.
String? get desktopSoftwareHwdec =>
    !desktopSoftwareVideo ? null : (isLinuxDesktop ? 'auto-copy' : 'no');

/// Every computer player's [VideoController] (full screen, mini player,
/// Multiview, trailers). media_kit_video sets `hwdec` itself when the
/// controller is created, so the software choice goes in here too.
VideoController desktopVideoController(Player player, {String tag = 'player'}) {
  final controller = VideoController(player,
      configuration: VideoControllerConfiguration(
          enableHardwareAcceleration: !desktopSoftwareVideo,
          hwdec: desktopSoftwareHwdec));
  // Apple TV / iPhone: a 4K picture the box can't draw in time goes to 1080p.
  AppleTvRenderSize.attach(player, controller, tag);
  return controller;
}
