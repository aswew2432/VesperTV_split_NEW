# video_player_android (webOS build stand-in)

Not a copy of anything: a hand-written, Dart-only package that carries the
name `video_player_android` and the symbols the app imports from the real one:
`AndroidVideoPlayer` (with VesperTV's own `setAudioTrackTypeDisabled` and
`isAudioPassthroughEnabled`, which only throw there) and
`AndroidVideoPlayerOptions`.

Why: the LG TV build uses LG's flutter-webOS SDK, which pins an older Flutter
(3.38.10 / Dart 3.10.9) than the real `third_party/video_player_android`
asks for (`sdk: ^3.12.0`, `flutter: >=3.44.0`). `tools/webos/build.sh` points
the `video_player_android` override here for that build only; every other
platform keeps the real vendored plugin.

On a TV `VideoPlayerPlatform.instance` is `VideoPlayerWebOs`, so this class is
never the platform: `platform is AndroidVideoPlayer` is false and the
Android-only paths stay off. `AndroidVideoPlayerOptions` is only constructed
under `Platform.isAndroid`.
