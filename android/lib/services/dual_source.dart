import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:video_player_hdr/video_player_hdr.dart';

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../utils/desktop_platform.dart';
import 'live_timeshift.dart';
import 'player_user_agent.dart';
import 'subtitle_tracks.dart';

/// Dual source, inside the player (owner, 2026-12-03: "i want it in the
/// orginal player the dual screen feture and audio thing and delay not it
/// own player").
///
/// The picture and the sound can each come from the channel's own stream or
/// from another link, the stream's own sound can be muted, and Live pause &
/// rewind keeps working — on every player: Android (ExoPlayer, a second
/// audio-only player that follows the picture, native `ExternalAudio.java`)
/// and Windows / macOS / Linux / iPhone / Apple TV (media_kit: a second
/// sound-only player that follows the picture, `desktop_dual_sound.dart`).
/// Audio delay is the player's own Audio sync control, which
/// moves the picture against the sound — the second sound follows the main
/// sound, so that control lines it up too.
///
/// This is the state both players read; [widgets/dual_source_sheet.dart] is
/// the one sheet that changes it, and each player applies it to what is
/// playing (Android: [PlaybackService], media_kit: `DesktopPlayerScreen`).
/// It never survives a channel change: another channel starts clean.
class DualSource extends ChangeNotifier {
  DualSource._();

  static final DualSource instance = DualSource._();

  /// The vendored Android player's bridge (`DualSourceBridge.java`).
  static const _channel = MethodChannel('vespertv/dual_source');

  String? _audioUrl;
  String? _audioName;
  Map<String, String> _audioHeaders = const {};
  String? _videoUrl;
  String? _videoName;
  Channel? _ownChannel;
  bool _muteOriginal = false;

  /// The link the sound comes from instead of the picture's own sound; null
  /// = the picture's own sound.
  String? get audioUrl => _audioUrl;
  String? get audioName => _audioName;
  Map<String, String> get audioHeaders => _audioHeaders;

  /// The link the picture comes from instead of the channel's stream; null =
  /// the channel's own stream.
  String? get videoUrl => _videoUrl;
  String? get videoName => _videoName;

  /// The channel's own stream while an external picture plays (to go back to).
  Channel? get ownChannel => _ownChannel;

  /// The viewer's "no sound" choice (without an external sound).
  bool get muteOriginal => _muteOriginal;

  /// The picture's own sound is off: muted, or replaced by the external one.
  bool get originalMuted => _muteOriginal || _audioUrl != null;

  /// Anything is on.
  bool get active => originalMuted || _videoUrl != null;

  /// What the player's Dual source tile shows under its label.
  String? get detail {
    if (!active) return null;
    return [
      if (_videoUrl != null) tr('External picture'),
      if (_audioUrl != null) tr('External sound') else if (_muteOriginal) tr('No sound'),
    ].join(' · ');
  }

  /// The sound comes from [url] (null = the picture's own sound again).
  void setAudio(String? url, {String? name, Map<String, String> headers = const {}}) {
    final next = (url == null || url.isEmpty) ? null : url;
    if (next == _audioUrl && name == _audioName && headers == _audioHeaders) return;
    _audioUrl = next;
    _audioName = next == null ? null : name;
    _audioHeaders = next == null ? const {} : headers;
    notifyListeners();
  }

  /// The picture's own sound off ([muted]) or on. With an external sound on
  /// the picture's own sound is off anyway.
  void setMuteOriginal(bool muted) {
    if (_muteOriginal == muted) return;
    _muteOriginal = muted;
    notifyListeners();
  }

  /// The player's Mute tile: the picture's own sound off — or, with an
  /// external sound on, back on (which turns that sound off).
  void toggleOriginalMuted() {
    if (_audioUrl != null) {
      setAudio(null);
      setMuteOriginal(false);
    } else {
      setMuteOriginal(!_muteOriginal);
    }
  }

  /// The picture comes from [url] (null = the channel's own stream again).
  /// [own] is the channel playing when the first external picture was picked.
  void setVideo(String? url, {String? name, Channel? own}) {
    final next = (url == null || url.isEmpty) ? null : url;
    if (next == _videoUrl) return;
    if (next == null) {
      _videoUrl = null;
      _videoName = null;
      _ownChannel = null;
    } else {
      _videoUrl = next;
      _videoName = name;
      _ownChannel ??= own;
    }
    notifyListeners();
  }

  /// Everything off: the channel's own picture and sound.
  void clear() {
    if (!active) return;
    _audioUrl = null;
    _audioName = null;
    _audioHeaders = const {};
    _videoUrl = null;
    _videoName = null;
    _ownChannel = null;
    _muteOriginal = false;
    notifyListeners();
  }

  // ---------------------------------------------------------------- Android

  static bool get _android =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// A second sound can play next to the picture: the vendored Android
  /// player's bridge, or its own media_kit player. (Apple TV without libmpv keeps
  /// Apple's own player: there the sheet offers the mute only.)
  static bool get soundSupported => _android || (!kIsWeb && usesMediaKit);

  /// Android: tells the native player which sound plays next to [c] (null =
  /// none). The picture's own sound is turned down by the caller
  /// ([PlaybackService.setMuted]).
  Future<void> applyTo(VideoPlayerHdrController c) async {
    if (!_android || !c.value.isInitialized) return;
    final id = SubtitleTracks.playerIdOf(c);
    try {
      final url = _audioUrl;
      if (url != null) {
        await _channel.invokeMapMethod<Object?, Object?>('setExternalAudio', {
          'playerId': id,
          'url': url,
          'headers': _audioHeaders,
          'userAgent': PlayerUserAgent.value,
          'hls': _looksHls(url),
          'timeshiftMinutes': LiveTimeshift.minutes,
        });
      } else {
        await _channel.invokeMethod<void>('clearExternalAudio', {'playerId': id});
      }
    } on MissingPluginException {
      // Not the vendored player.
    } on PlatformException catch (e) {
      debugPrint('DualSource: ${e.code} ${e.message}');
    }
  }

  static bool _looksHls(String url) => url.toLowerCase().contains('.m3u8');
}
