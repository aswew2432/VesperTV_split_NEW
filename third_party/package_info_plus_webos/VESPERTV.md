# package_info_plus_webos (vendored)

Copy of `packages/package_info_plus` from https://github.com/lg-flutter-webos/plugins
at commit `3a742bb86b04e261044f0864f9b1f71acf0bbad3` (LG Electronics' own
licence, `LICENSE`).

Two changes:

- `pubspec.yaml`: `package_info_plus_platform_interface` is `>=3.0.0 <5.0.0`
  instead of `^2.0.1`. LG's copy pins the interface version that
  `package_info_plus` 6.x uses, so the webOS build had to pin
  `package_info_plus` to 6.0.0 — and that version depends on `web <=0.6.0`,
  which `media_kit_video` 2.x (`web ^1.1.0`) cannot resolve with. The app
  itself uses `package_info_plus ^10.2.1` (interface `^4.1.0`, `web ^1.1.1`),
  which resolves under the webOS SDK's Flutter 3.38.10 / Dart 3.10.9.
- `getAll()` takes the `{String? baseUrl}` parameter the interface has had
  since 3.0.0.

The `dev_dependencies` of LG's copy (`flutter_lints`) are left out: this is a
path dependency of the app's webOS build, never published.

What it does: `PackageInfo.fromPlatform()` reads `version.json` from the app's
assets (the webOS SDK writes it into the bundle) and returns empty strings
when it is missing. Not run on a TV yet.
