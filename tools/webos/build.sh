#!/usr/bin/env bash
# Builds VesperTV for LG TVs (webOS) as an installable .ipk.
#
#   tools/webos/build.sh [--release|--profile|--debug]
#
# Needs, on Linux: LG's flutter-webOS SDK on PATH (`flutter-webos`), its NDK
# environment (WEBOS_FLUTTER_NDK_ENV — .github/workflows/webos-build.yml sets
# both up) and the webOS CLI (`ares`). See dev-notes/webos.md.
#
# The app's own pubspec cannot resolve under the SDK's Flutter (3.38.10), and
# a TV must not carry the Android / desktop plugin halves, so the build runs on
# a private copy of the repository with the webOS dependency set
# (tools/webos/make_pubspec.py) and the handful of newer framework APIs the
# app uses translated to the SDK's (tools/webos/patch_old_sdk.py). Nothing in
# the working tree changes. The result is copied to
# build/webos-dist/VesperTV-webos.ipk.
set -euo pipefail

mode=release
for arg in "$@"; do
  case "$arg" in
    --release | --profile | --debug) mode="${arg#--}" ;;
    *)
      echo "usage: $0 [--release|--profile|--debug]" >&2
      exit 2
      ;;
  esac
done

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
work="${WEBOS_BUILD_DIR:-${RUNNER_TEMP:-/tmp}/vespertv-webos}"
dist="$repo/build/webos-dist"

command -v flutter-webos >/dev/null 2>&1 || {
  echo "flutter-webos is not on PATH (see dev-notes/webos.md)" >&2
  exit 1
}
command -v python3 >/dev/null 2>&1 || {
  echo "python3 is needed to write the webOS pubspec" >&2
  exit 1
}

echo "webOS build: mode=$mode work=$work"
rm -rf "$work"
mkdir -p "$work"

# The repository without VCS data or build output. `lib` is a symlink to
# android/lib here; the SDK wants a real directory, so it is copied out.
tar -C "$repo" \
  --exclude='./.git' --exclude='./build' --exclude='./.dart_tool' \
  --exclude='./.pub' --exclude='./coverage' --exclude='./node_modules' \
  -cf - . | tar -C "$work" -xf -
rm -f "$work/lib"
cp -a "$work/android/lib" "$work/lib"

# The lock file pins versions that need a newer Flutter than the SDK carries:
# let pub resolve for the SDK's Dart instead.
rm -f "$work/pubspec.lock"

python3 "$repo/tools/webos/make_pubspec.py" "$work/pubspec.yaml"

# The app is written against Flutter 3.47; the SDK's 3.38.10 lacks a few of
# the framework APIs it uses. Translated in this copy only.
python3 "$repo/tools/webos/patch_old_sdk.py" "$work/lib"

# The TV build flag: true in this copy only (android/lib/utils/webos_flag.dart).
python3 - "$work/lib/utils/webos_flag.dart" <<'PY'
import sys

path = sys.argv[1]
with open(path, encoding="utf-8") as handle:
    source = handle.read()
old = "final bool isWebOS = false;"
if source.count(old) != 1:
    sys.exit("webos_flag.dart changed: expected exactly one '%s' in %s" % (old, path))
with open(path, "w", encoding="utf-8") as handle:
    handle.write(source.replace(old, "final bool isWebOS = true;"))
PY

# appinfo.json: the version the TV shows. The launcher icon lives next to it
# (everything in webos/meta goes into the bundle as is).
version="$(sed -n 's/^version: *\([0-9][0-9.]*\).*/\1/p' "$work/pubspec.yaml" | head -1)"
[ -n "$version" ] || {
  echo "no version in pubspec.yaml" >&2
  exit 1
}
python3 - "$work/webos/meta/appinfo.json" "$version" <<'PY'
import json
import sys

path, version = sys.argv[1], sys.argv[2]
with open(path, encoding="utf-8") as handle:
    info = json.load(handle)
info["version"] = version
with open(path, "w", encoding="utf-8") as handle:
    json.dump(info, handle, indent=4)
    handle.write("\n")
PY
cp "$work/assets/icon/icon_flat.png" "$work/webos/meta/icon.png"

cd "$work"
flutter-webos pub get
# --parallel is the SDK's own switch for the native (CMake) build.
flutter-webos build webos "--$mode" --parallel 4

ipk="$(find "$work/build/webos" -type f -name '*.ipk' | sort | tail -1)"
[ -n "$ipk" ] || {
  echo "the SDK built no .ipk under $work/build/webos" >&2
  exit 1
}
mkdir -p "$dist"
rm -f "$dist"/*.ipk
cp "$ipk" "$dist/VesperTV-webos.ipk"
ls -l "$dist/VesperTV-webos.ipk"
echo "webOS build: $dist/VesperTV-webos.ipk"
