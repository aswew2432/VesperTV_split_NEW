# media_kit_video 2.0.1, with the Linux graphics-card path repaired

A copy of media_kit_video **2.0.1** (pub.dev; upstream commit
`5a50cb2fc92d8d53cbfb78f46d705c92fccce5c9`) used through
`dependency_overrides` in the app's pubspec.yaml. Every file is upstream's
except `linux/`, which carries two upstream fixes that no release contains yet:

- `linux/isolated_egl.cc`, `linux/include/media_kit_video/isolated_egl.h`,
  `linux/video_output.cc`, `linux/texture_gl.cc`, `linux/CMakeLists.txt` —
  media-kit pull request #1466 ("Linux: hardware rendering on Flutter 3.38
  and later, X11 included", fixes issue #1404), taken from its head commit
  `5c533691f0f1d75747b5cdad2456cc09de91ec9b`. Since Flutter 3.38 the engine's
  EGL context is not current on the platform thread any more, so 2.0.1 found
  no EGL display, printed `EGL display or context is invalid.` and drew every
  video on the CPU at 1920x1080 — the lag on a PC with a graphics card (owner,
  2026-12-04). The patch takes the display from GDK's native display, puts
  GDK's own GL context aside while mpv's context is current (X11 / GLX), and
  checks that a texture can be shared through an EGLImage before it chooses
  the graphics-card path.
- `linux/texture_gl.cc` — upstream commit `f702a6433` (#1440): mpv no longer
  blocks Flutter's raster thread on its present-sync wait, which made every
  video under 60 fps stutter (issue #1439). It is inside the pull request's
  file.

The upstream pull request is open. Its author tested it under Xvfb, WSLg and
in CI containers, not on a real graphics card; VesperTV's Linux build is the
test on real hardware. If the graphics-card path misbehaves on a machine,
Settings > Device fixes > Software video forces the CPU path. The plugin's
own log line says which path was taken and why:

    media_kit: VideoOutput: H/W rendering with isolated EGL context (X11, …).
    media_kit: VideoOutput: S/W rendering (no EGL display).

If media_kit_video is bumped, re-copy it here and re-apply the two changes
(or take them from upstream once they are released).
