// VesperTV's webOS build stand-in for the Android ExoPlayer backend.
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// The Android (ExoPlayer) backend, reduced to the names the shared code
/// needs to compile.
///
/// In the LG TV build `VideoPlayerPlatform.instance` is `VideoPlayerWebOs`, so
/// this type is never the platform and never registered: `platform is
/// AndroidVideoPlayer` is false on a TV and every Android-only path
/// (dual source's audio renderer, Multiview's native tiles) is skipped. The
/// interface's own defaults throw `UnimplementedError` for everything else.
class AndroidVideoPlayer extends VideoPlayerPlatform {
  AndroidVideoPlayer();

  /// What ExoPlayer sends as its user agent unless the app sets its own
  /// (third_party/video_player_android). Only read on Android; webOS's player
  /// takes no request headers at all.
  static String defaultUserAgent = 'ExoPlayer';

  /// VesperTV's addition to the vendored Android plugin: leaves the audio
  /// renderer out of a player (dual source). Android only.
  Future<void> setAudioTrackTypeDisabled(int playerId, bool disabled) =>
      throw UnimplementedError(
          'setAudioTrackTypeDisabled is Android only (player $playerId)');

  /// VesperTV's addition to the vendored Android plugin: whether this
  /// player's sink permits encoded output, so it cannot be muted per tile
  /// (Multiview reopens such a player as PCM). Android only.
  Future<bool> isAudioPassthroughEnabled(int playerId) =>
      throw UnimplementedError(
          'isAudioPassthroughEnabled is Android only (player $playerId)');
}
