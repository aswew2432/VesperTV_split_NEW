/// True in the LG TV (webOS) build; false on every other platform.
///
/// `tools/webos/build.sh` overwrites this one file in its private copy of the
/// repository with `final bool isWebOS = true;` before it builds, so a TV
/// build always takes the webOS code paths and no other platform can switch
/// them on by accident. Read it through `utils/desktop_platform.dart`, which
/// exports it next to [isDesktop] and friends.
///
/// `final`, not `const`: a const `false` would make every `if (isWebOS)` dead
/// code to the analyzer on the other platforms (a warning, which fails
/// `flutter analyze` in CI).
final bool isWebOS = false;
