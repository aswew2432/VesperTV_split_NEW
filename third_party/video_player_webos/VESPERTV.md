# video_player_webos (vendored)

Copy of `packages/video_player` from https://github.com/lg-flutter-webos/plugins
at commit `3a742bb86b04e261044f0864f9b1f71acf0bbad3` (LG Electronics' own
licence), without `example/`, `test/` and `pigeons/`.

One change, in `lib/video_player_webos.dart` (`_VideoWidgetState
._afterFrameLayout`): the rect sent to the video window is now the widget's
rect **through the render tree's transform** (`MatrixUtils.transformRect`)
instead of its global origin plus its own unscaled size. The app's TV layout
scales a 960x540 canvas up to the screen (`TvCanvas`), so the unscaled size
would have put the picture in the top-left corner at the wrong size. Not run
on a TV yet.

Why vendored rather than a git dependency: the app's player is
`video_player_hdr`, which has no webOS platform, so the build pins one exact
copy of LG's plugin instead of following its `main` branch. Update by copying
the folder again from a newer commit and noting it here.

What it does and does not do on a TV (its `API_REFERENCE.md`, and
dev-notes/webos.md): video is drawn by the platform's video plane through a
transparent hole in the Flutter surface (`appinfo.json` has
`"transparent": true`); at most 5 players at once; `setVolume` and
`mixWithOthers` are not supported; no track selection. Request headers are
passed only as the `payload` entry (the media pipeline's load options), see
`services/webos_stream_headers.dart`.
