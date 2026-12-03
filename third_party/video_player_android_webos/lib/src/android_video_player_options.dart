// VesperTV's webOS build stand-in — same constructor as
// third_party/video_player_android's file of this name (only built on
// Android, see VESPERTV.md).
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Per-player encoded audio permission, independent of video composition.
class AndroidVideoPlayerOptions extends VideoPlayerOptions {
  AndroidVideoPlayerOptions({
    required this.allowEncodedAudio,
    VideoPlayerOptions? options,
  }) : super(
         mixWithOthers: options?.mixWithOthers ?? false,
         allowBackgroundPlayback: options?.allowBackgroundPlayback ?? false,
         preventsDisplaySleepDuringVideoPlayback:
             options?.preventsDisplaySleepDuringVideoPlayback ?? true,
         webOptions: options?.webOptions,
         backBufferDurationMs: options?.backBufferDurationMs,
       );

  final bool allowEncodedAudio;
}
