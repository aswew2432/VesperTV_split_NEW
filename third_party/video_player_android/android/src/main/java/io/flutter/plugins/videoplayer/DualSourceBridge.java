// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// VesperTV's own file: GNU GPL v3 with the App Store exception, not BSD (see
// LICENSE-VESPERTV.md in the video_player_android folder).
// VesperTV patch: Dual source inside the player (MethodChannel "vespertv/dual_source"). The
// picture can come from another link and the sound from a second stream, next to whatever the
// main player plays — see ExternalAudio. The player id is the controller's textureId, like
// every other VesperTV bridge.
package io.flutter.plugins.videoplayer;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.util.LongSparseArray;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import io.flutter.plugin.common.BinaryMessenger;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.util.HashMap;
import java.util.Iterator;
import java.util.Map;

final class DualSourceBridge implements MethodChannel.MethodCallHandler {
  /** How long a sound waits for the picture player that replaces the one it followed. */
  private static final long ORPHAN_MS = 20_000;

  private final LongSparseArray<VideoPlayer> players;
  private final Context context;
  private final MethodChannel methods;
  private final Map<Long, ExternalAudio> sounds = new HashMap<>();
  /**
   * The sound whose picture player was replaced (another source of the same channel, a reload):
   * the next player that asks for the same link takes it over, so it does not start again.
   */
  @Nullable private ExternalAudio orphan;
  private final Handler handler = new Handler(Looper.getMainLooper());
  private final Runnable dropOrphan =
      new Runnable() {
        @Override
        public void run() {
          ExternalAudio sound = orphan;
          orphan = null;
          if (sound != null) sound.release();
        }
      };

  DualSourceBridge(
      @NonNull BinaryMessenger messenger,
      @NonNull Context context,
      @NonNull LongSparseArray<VideoPlayer> players) {
    this.players = players;
    this.context = context;
    methods = new MethodChannel(messenger, "vespertv/dual_source");
    methods.setMethodCallHandler(this);
  }

  void dispose() {
    releaseAll();
    methods.setMethodCallHandler(null);
  }

  /** The engine or the activity is going away. */
  void releaseAll() {
    handler.removeCallbacks(dropOrphan);
    for (ExternalAudio sound : sounds.values()) {
      sound.release();
    }
    sounds.clear();
    ExternalAudio sound = orphan;
    orphan = null;
    if (sound != null) sound.release();
  }

  /** The main player is disposed: its second sound stays for the player that replaces it. */
  void onPlayerDisposed(long playerId) {
    ExternalAudio sound = sounds.remove(playerId);
    if (sound == null) return;
    ExternalAudio old = orphan;
    if (old != null && old != sound) old.release();
    orphan = sound;
    sound.detach();
    handler.removeCallbacks(dropOrphan);
    handler.postDelayed(dropOrphan, ORPHAN_MS);
  }

  @Nullable
  private ExternalAudio takeOrphan() {
    handler.removeCallbacks(dropOrphan);
    ExternalAudio sound = orphan;
    orphan = null;
    return sound;
  }

  @Override
  public void onMethodCall(@NonNull MethodCall call, @NonNull MethodChannel.Result result) {
    String method = call.method;
    if (!"setExternalAudio".equals(method)
        && !"clearExternalAudio".equals(method)
        && !"state".equals(method)) {
      result.notImplemented();
      return;
    }
    Number id = call.argument("playerId");
    VideoPlayer player = id == null ? null : players.get(id.longValue());
    if (player == null) {
      result.error("no_player", "No player " + id, null);
      return;
    }
    long playerId = id.longValue();
    ExternalAudio sound = sounds.get(playerId);
    if ("state".equals(method)) {
      result.success(sound == null ? null : sound.state());
      return;
    }
    if ("clearExternalAudio".equals(method)) {
      // Only the main player has a second sound: "off" means off everywhere.
      releaseAll();
      result.success(null);
      return;
    }
    // setExternalAudio
    String url = call.argument("url");
    if (url == null || url.isEmpty()) {
      result.error("bad_url", "No url", null);
      return;
    }
    Map<String, String> headers = new HashMap<>();
    Map<?, ?> given = call.argument("headers");
    if (given != null) {
      for (Map.Entry<?, ?> e : given.entrySet()) {
        if (e.getKey() != null && e.getValue() != null) {
          headers.put(String.valueOf(e.getKey()), String.valueOf(e.getValue()));
        }
      }
    }
    String userAgent = call.argument("userAgent");
    boolean hls = Boolean.TRUE.equals(call.argument("hls"));
    Number minutes = call.argument("timeshiftMinutes");
    if (sound == null) {
      // One sound at a time: what an earlier picture player had is taken over (same link) or
      // dropped, and so is the one waiting for this player.
      for (Iterator<Map.Entry<Long, ExternalAudio>> it = sounds.entrySet().iterator();
          it.hasNext(); ) {
        Map.Entry<Long, ExternalAudio> e = it.next();
        if (e.getKey() == playerId) continue;
        it.remove();
        if (e.getValue().wants(url)) {
          sound = e.getValue();
        } else {
          e.getValue().release();
        }
      }
      if (sound == null) {
        ExternalAudio kept = takeOrphan();
        if (kept != null) {
          if (kept.wants(url)) {
            sound = kept;
          } else {
            kept.release();
          }
        }
      }
      if (sound == null) {
        sound = new ExternalAudio(context, player);
      } else {
        sound.detach();
        sound.rebind(player);
      }
      sounds.put(playerId, sound);
    }
    player.setTimeshiftMirror(sound);
    sound.setSource(url, headers, userAgent, hls, minutes == null ? 0 : minutes.intValue());
    result.success(sound.state());
  }
}
