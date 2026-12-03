# video_player_hdr (webOS build copy)

`lib/` is `video_player_hdr` 1.2.0 from pub.dev
(https://github.com/rubengmlp/video_player_hdr, tag `v1.2.0`), unchanged, with
its BSD licence. Only the `pubspec.yaml` is VesperTV's: no platform
declarations and no Android / Apple / web implementation packages, and SDK
bounds the flutter-webOS SDK's Flutter 3.38.10 satisfies (upstream asks for
Dart ^3.12.0 / Flutter >=3.44.0, which the webOS SDK cannot resolve).

Why: `tools/webos/build.sh` points the `video_player_hdr` dependency here for
the LG TV build. On a TV the platform behind it is
`third_party/video_player_webos`; every other platform keeps the pub.dev
package.

Re-sync when the app moves to a newer `video_player_hdr`: copy `lib/` from the
new tag and keep this pubspec.
