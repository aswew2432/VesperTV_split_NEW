#!/usr/bin/env python3
"""Rewrites a copy of the app's pubspec.yaml into the LG TV (webOS) set.

    python3 tools/webos/make_pubspec.py <pubspec.yaml in the build copy>

The webOS build uses LG's flutter-webOS SDK, which pins an older Flutter
(3.38.10 / Dart 3.10.9) than the app's own pubspec resolves against, and a TV
needs the webOS halves of the plugins instead of the Android / desktop ones.
tools/webos/build.sh calls this on its private copy of the repository.

Line-based on purpose (no YAML parser needed on the runner): every edit checks
that the line it expects is there exactly once, so a pubspec change this
script does not understand stops the build instead of producing a half-edited
file. Run it again on an already rewritten file and it says so.
"""

import re
import sys

# LG's plugin set, pinned to one commit. third_party/video_player_webos is the
# vendored copy of the same commit's video player.
LG_PLUGINS = "https://github.com/lg-flutter-webos/plugins.git"
LG_REF = "3a742bb86b04e261044f0864f9b1f71acf0bbad3"

# Plugin implementations for other platforms that the app never imports: they
# cannot resolve under the webOS SDK's Flutter, or would only slow the solve
# down. Everything the Dart code imports stays.
DROP = {
    "media_kit_libs_windows_video",
    "media_kit_libs_macos_video",
    "media_kit_libs_ios_video",
    "media_kit_libs_linux",
    "media_kit_libs_android_video",
    "shared_preferences_tvos",
    "path_provider_tvos",
    "sqflite_tvos",
    "wakelock_plus_tvos",
    "package_info_plus_tvos",
    "url_launcher_tvos",
    "video_player_tvos",
}

# Same package, another source: the app's own vendored copies need a newer
# Flutter than the webOS SDK carries, so the build uses the webOS copies
# (third_party/video_player_hdr_webos/VESPERTV.md, .../video_player_android_webos/VESPERTV.md).
REPLACE_DEPENDENCY = {
    "video_player_hdr": [
        "  video_player_hdr:",
        "    path: third_party/video_player_hdr_webos",
    ],
}

# Versions pinned for this build only.
#
# wakelock_plus: the app asks for ^1.8.0, but 1.7.0 and later need Dart
# >=3.11.0 and the SDK carries 3.10.9 — the first webos-build.yml run stopped
# there ("Because nox_iptv depends on wakelock_plus >=1.7.0 which requires SDK
# version >=3.11.0 <4.0.0, version solving failed", 2026-12-04). 1.6.x is the
# last line that resolves under the SDK, and the app never calls it on a TV
# (every call is behind `!isWebOS`).
#
# package_info_plus stays on the app's ^10.2.1, because the build uses the
# vendored package_info_plus_webos (third_party/package_info_plus_webos/VESPERTV.md),
# which works with the platform interface 10.x is on. LG's own copy asks for
# interface ^2.0.1, which forced package_info_plus 6.0.0 and its `web <=0.6.0`
# — unresolvable next to media_kit_video 2.x.
PIN = {
    "wakelock_plus": "^1.6.1",
}

# In dependency_overrides: the path of a vendored package this build swaps.
REPLACE_OVERRIDE_PATH = {
    "video_player_android": (
        "path: third_party/video_player_android",
        "path: third_party/video_player_android_webos",
    ),
}

ADDED = """\
  # --- LG TV (webOS), added by tools/webos/make_pubspec.py ------------------
  # The webOS implementations of the packages the app already uses.
  video_player_webos:
    path: third_party/video_player_webos
  sqflite_webos:
    git:
      url: {url}
      path: packages/sqflite
      ref: {ref}
  path_provider_webos:
    git:
      url: {url}
      path: packages/path_provider
      ref: {ref}
  shared_preferences_webos:
    git:
      url: {url}
      path: packages/shared_preferences
      ref: {ref}
  package_info_plus_webos:
    path: third_party/package_info_plus_webos
  url_launcher_webos:
    git:
      url: {url}
      path: packages/url_launcher
      ref: {ref}
""".format(url=LG_PLUGINS, ref=LG_REF)

TOP_LEVEL = re.compile(r"^([A-Za-z_][\w-]*):\s*(#.*)?$")
ENTRY = re.compile(r"^  ([A-Za-z_][\w-]*):")
COMMENT = re.compile(r"^  #")


def fail(message):
    print("make_pubspec: " + message, file=sys.stderr)
    sys.exit(1)


def main():
    if len(sys.argv) != 2:
        fail("usage: make_pubspec.py <pubspec.yaml>")
    path = sys.argv[1]
    with open(path, encoding="utf-8") as handle:
        lines = handle.read().split("\n")

    out = []
    block = None
    dropped = set()  # (block, name): a package can be in both blocks
    replaced = set()
    pinned = set()
    override_swapped = set()
    added = False
    i = 0
    while i < len(lines):
        line = lines[i]
        top = TOP_LEVEL.match(line)
        if top:
            block = top.group(1)
            out.append(line)
            i += 1
            if block == "dependencies" and not added:
                out.extend(ADDED.rstrip("\n").split("\n"))
                added = True
            continue
        entry = ENTRY.match(line)
        if entry and block in ("dependencies", "dependency_overrides"):
            name = entry.group(1)
            # The entry is its first line plus every deeper-indented line; blank
            # lines that follow belong to the spacing after it.
            end = i + 1
            while end < len(lines) and (
                lines[end].startswith("    ") or not lines[end].strip()
            ):
                end += 1
            body_end = end
            while body_end > i + 1 and not lines[body_end - 1].strip():
                body_end -= 1
            body = lines[i:body_end]
            trailing = lines[body_end:end]

            if name in DROP:
                if (block, name) in dropped:
                    fail(f"{name} listed twice in {block}")
                # Its own comment lines go with it.
                while out and COMMENT.match(out[-1]):
                    out.pop()
                dropped.add((block, name))
            else:
                if block == "dependencies" and name in REPLACE_DEPENDENCY:
                    if name in replaced:
                        fail(f"{name} listed twice")
                    body = REPLACE_DEPENDENCY[name]
                    replaced.add(name)
                if block == "dependencies" and name in PIN:
                    if name in pinned:
                        fail(f"{name} listed twice")
                    body = [f"  {name}: {PIN[name]}"]
                    pinned.add(name)
                if block == "dependency_overrides" and name in REPLACE_OVERRIDE_PATH:
                    old, new = REPLACE_OVERRIDE_PATH[name]
                    if name in override_swapped:
                        fail(f"{name} listed twice")
                    if sum(old in l for l in body) != 1:
                        fail(f"dependency_overrides: {name} has no '{old}' line")
                    body = [l.replace(old, new) for l in body]
                    override_swapped.add(name)
                out.extend(body)
            out.extend(trailing)
            i = end
            continue
        out.append(line)
        i += 1

    if not added:
        fail("no dependencies: block")
    missing = (DROP | set(REPLACE_DEPENDENCY) | set(PIN) | set(REPLACE_OVERRIDE_PATH)) - (
        {name for _, name in dropped} | replaced | pinned | override_swapped
    )
    if missing:
        fail("not found in pubspec.yaml: " + ", ".join(sorted(missing)))
    text = "\n".join(out)
    if "third_party/video_player_android\n" in text:
        fail("the video_player_android override still points at the Android copy")

    with open(path, "w", encoding="utf-8") as handle:
        handle.write(text)
    report = "make_pubspec: dropped {}, swapped {} + {}".format(
        len(dropped),
        ", ".join(sorted(replaced)),
        ", ".join(sorted(override_swapped)),
    )
    if PIN:
        report += ", pinned " + ", ".join(f"{k} {v}" for k, v in sorted(PIN.items()))
    print(report)


if __name__ == "__main__":
    main()
