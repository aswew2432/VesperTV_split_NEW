// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only
// VesperTV's own file: GNU GPL v3 with the App Store exception, not BSD (see
// LICENSE-VESPERTV.md in the video_player_android folder).
// VesperTV patch: the second sound of Dual source (player > Dual source; owner, 2026-12-03:
// "i want it in the orginal player the dual screen feture and audio thing and delay not it own
// player"). ExoPlayer has no way to add an external audio track to a playing stream, and
// merging one into the main MediaSource (MergingMediaSource) makes the whole player wait for
// that second stream and throws when the two live timelines disagree. So the external sound is
// its own audio-only ExoPlayer, which follows the main player's position:
//  * both start at their own live edge; the offset between the two timelines is then kept
//    (drift is corrected with a small speed change, like mpv does for --audio-file);
//  * the main player pauses / buffers -> the sound pauses; a seekable sound file seeks with the
//    picture; a live sound stream is reopened at its live edge when it has fallen far behind;
//  * Live pause & rewind (Timeshift): an MPEG-TS sound keeps its own rolling copy, armed and
//    jumped exactly like the picture's (VideoPlayer.TimeshiftMirror);
//  * the main player's Audio sync (AudioDelay) moves the picture against the main sound; this
//    sound follows the main sound, so the same control moves the picture against it too;
//  * the picture's player replaced (another source of the same channel, a reload): the sound
//    goes on and follows the next player (DualSourceBridge keeps it for a moment).
package io.flutter.plugins.videoplayer;

import android.content.Context;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import androidx.annotation.OptIn;
import androidx.media3.common.C;
import androidx.media3.common.MediaItem;
import androidx.media3.common.MimeTypes;
import androidx.media3.common.PlaybackException;
import androidx.media3.common.PlaybackParameters;
import androidx.media3.common.Player;
import androidx.media3.common.util.UnstableApi;
import androidx.media3.datasource.DataSource;
import androidx.media3.datasource.DefaultDataSource;
import androidx.media3.datasource.DefaultHttpDataSource;
import androidx.media3.exoplayer.DefaultLoadControl;
import androidx.media3.exoplayer.DefaultRenderersFactory;
import androidx.media3.exoplayer.ExoPlayer;
import androidx.media3.exoplayer.Renderer;
import androidx.media3.exoplayer.audio.AudioSink;
import androidx.media3.exoplayer.audio.DefaultAudioSink;
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector;
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory;
import androidx.media3.exoplayer.source.MediaSource;
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector;
import androidx.media3.exoplayer.video.VideoRendererEventListener;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Map;

@OptIn(markerClass = UnstableApi.class)
final class ExternalAudio implements VideoPlayer.TimeshiftMirror {
  private static final String TAG = "VesperExternalAudio";

  /** How often the sound's position is compared with the picture's. */
  private static final long TICK_MS = 500;

  /** The picture moved by more than this in one tick: a new timeline (a reconnect, a seek), not playback. */
  private static final long JUMP_MS = 3_000;

  /** This far apart: the sound starts again at its live edge (or seeks, when it is a file). */
  private static final long HARD_RESYNC_MS = 1_500;

  /** Closer than this: leave the speed alone. */
  private static final long DEADBAND_MS = 25;

  /** Both players are read after a (re)start, so the offset is taken once the positions are real. */
  private static final long SETTLE_MS = 700;

  /** Never more than 20 % faster or slower while catching up. */
  private static final float MAX_SPEED_DELTA = 0.2f;

  /** A live picture's position fell back to here from far: its timeline started again. */
  private static final long RESTART_MS = 3_000;

  /** A failed sound is opened again after this long. */
  private static final long RETRY_MS = 5_000;

  /** The sound's rolling copy never takes more of the storage than this. */
  private static final long MAX_COPY_BYTES = 512L * 1024 * 1024;

  private static final long UNSET = Long.MIN_VALUE;

  private final Context context;
  /** The picture's player; null while that one is being replaced ([detach] … [rebind]). */
  @Nullable private VideoPlayer main;
  private final Handler handler = new Handler(Looper.getMainLooper());

  @Nullable private ExoPlayer player;
  @Nullable private MediaSource.Factory sourceFactory;
  @Nullable private MediaItem mediaItem;
  @Nullable private Timeshift timeshift;
  @Nullable private String url;

  /** The sound's position minus the main sound's, when both are at the same moment (ms). */
  private long base = UNSET;
  private long bothReadySince;
  private long lastAnchor = UNSET;
  /** The main player's Audio sync (µs) when the last tick read it. */
  private long lastDelay;
  /** The sound is held back until then (Audio sync moved it later and nothing else moved). */
  private long holdUntil;
  /** Until then a position jump is the mirrored Live pause & rewind jump, not a resync. */
  private long mirroredUntil;
  private float speed = 1f;
  private long lastDiff;
  @Nullable private String error;
  private long errorAt;
  private boolean released;

  ExternalAudio(@NonNull Context context, @NonNull VideoPlayer main) {
    this.context = context;
    this.main = main;
  }

  /** Whether an external sound is playing next to the main player. */
  boolean isOn() {
    return player != null;
  }

  /** Whether this is still the sound of [url] (the next picture player can take it over). */
  boolean wants(@NonNull String url) {
    return !released && player != null && url.equals(this.url);
  }

  /**
   * Plays [url] as the sound of the main player. [timeshiftMinutes] &gt; 0 arms its own rolling
   * copy (Live pause &amp; rewind), as the picture's.
   */
  void setSource(@NonNull String url, @NonNull Map<String, String> headers,
      @Nullable String userAgent, boolean hls, int timeshiftMinutes) {
    if (released) return;
    if (url.equals(this.url) && player != null) return;
    close();
    this.url = url;
    error = null;
    errorAt = 0;
    resetFollow();
    try {
      DefaultHttpDataSource.Factory http = new DefaultHttpDataSource.Factory()
          .setUserAgent(userAgent)
          .setAllowCrossProtocolRedirects(true)
          .setReadTimeoutMs(HttpVideoAsset.LIVE_READ_TIMEOUT_MS);
      if (!headers.isEmpty()) http.setDefaultRequestProperties(headers);
      Timeshift t = new Timeshift(context.getCacheDir(), http, new StreamStats(null));
      // The picture's copy has the storage; this one is a guest.
      t.setMaxDisk(MAX_COPY_BYTES);
      timeshift = t;
      DataSource.Factory chain = () -> new TimeshiftDataSource(http, t);
      sourceFactory = new DefaultMediaSourceFactory(new DefaultDataSource.Factory(context, chain));
      MediaItem.Builder item = new MediaItem.Builder().setUri(url);
      if (hls) item.setMimeType(MimeTypes.APPLICATION_M3U8);
      mediaItem = item.build();
      ExoPlayer p = buildPlayer(sourceFactory);
      player = p;
      p.addListener(new Player.Listener() {
        @Override
        public void onPlayerError(@NonNull PlaybackException e) {
          error = e.getErrorCodeName() + ": " + e.getMessage();
          errorAt = SystemClock.elapsedRealtime();
          Log.w(TAG, "external sound failed: " + error);
        }
      });
      p.setMediaSource(sourceFactory.createMediaSource(mediaItem));
      p.prepare();
      p.setPlayWhenReady(false);
      if (timeshiftMinutes > 0) armCopy(timeshiftMinutes);
      handler.removeCallbacks(tick);
      handler.postDelayed(tick, TICK_MS);
      Log.i(TAG, "external sound set");
    } catch (RuntimeException e) {
      error = String.valueOf(e);
      errorAt = SystemClock.elapsedRealtime();
      Log.w(TAG, "external sound could not start: " + e);
      close();
    }
  }

  /** The picture's own sound plays again. */
  void clear() {
    if (released) return;
    close();
    resetFollow();
    error = null;
  }

  /** The main player is gone. */
  void release() {
    if (released) return;
    released = true;
    close();
  }

  /**
   * The picture's player is going away and another one is coming ([DualSourceBridge]): stop
   * following it and wait for [rebind].
   */
  void detach() {
    VideoPlayer mv = main;
    main = null;
    if (mv != null) mv.setTimeshiftMirror(null);
    handler.removeCallbacks(tick);
    ExoPlayer p = player;
    if (p != null) p.pause();
    resetFollow();
  }

  /** Follows [main], the picture player that replaced the one this sound started with. */
  void rebind(@NonNull VideoPlayer main) {
    if (released) return;
    this.main = main;
    main.setTimeshiftMirror(this);
    resetFollow();
    handler.removeCallbacks(tick);
    handler.postDelayed(tick, TICK_MS);
    Log.i(TAG, "the sound follows the new picture player");
  }

  /** For the Send log and the Dart side: what the external sound is doing. */
  Map<String, Object> state() {
    Map<String, Object> m = new HashMap<>();
    ExoPlayer p = player;
    m.put("on", p != null);
    if (url != null) m.put("url", url);
    if (p != null) m.put("ready", p.getPlaybackState() == Player.STATE_READY);
    if (base != UNSET) m.put("offsetMs", base);
    m.put("diffMs", lastDiff);
    Timeshift t = timeshift;
    m.put("copy", t != null && t.isActive());
    if (error != null) m.put("error", error);
    return m;
  }

  // ------------------------------------------------------------------ following the picture

  private final Runnable tick = new Runnable() {
    @Override
    public void run() {
      if (released) return;
      long next = TICK_MS;
      try {
        next = step();
      } catch (RuntimeException e) {
        Log.w(TAG, "sync: " + e);
      }
      handler.postDelayed(this, next);
    }
  };

  /** One comparison; returns how long until the next one (ms). */
  private long step() {
    ExoPlayer p = player;
    VideoPlayer mv = main;
    if (p == null || mv == null) return TICK_MS;
    ExoPlayer m = mv.getExoPlayer();
    long now = SystemClock.elapsedRealtime();
    if (!m.getPlayWhenReady() || m.getPlaybackState() != Player.STATE_READY) {
      // Paused or buffering: hold the sound where the picture is.
      if (p.getPlayWhenReady()) p.pause();
      lastAnchor = UNSET;
      return TICK_MS;
    }
    int state = p.getPlaybackState();
    if (state == Player.STATE_IDLE) {
      if (error == null) {
        p.prepare();
        return TICK_MS;
      }
      // It failed: try again after a while, until the viewer picks another sound.
      if (now - errorAt < RETRY_MS) return TICK_MS;
      Log.i(TAG, "external sound: trying again");
      error = null;
      reopen();
      return TICK_MS;
    }
    if (state != Player.STATE_READY) {
      // Still opening: the sound joins when it is ready, not before the picture.
      p.play();
      return TICK_MS;
    }
    // The main player's Audio sync (AudioDelay): its position is the picture's, its sound
    // [delay] behind that. This sound follows the main sound, so that control moves the picture
    // against this sound as well.
    long delay = AudioDelay.delayUs();
    long anchor = m.getCurrentPosition() - delay;
    long moved = delay - lastDelay;
    lastDelay = delay;
    if (moved != 0 && base != UNSET
        && !m.getCurrentTracks().isTypeSelected(C.TRACK_TYPE_AUDIO)) {
      // The main player has no audio renderer (switched off for HDMI passthrough): the setting
      // moved nothing, so the sound itself has to.
      if (moved > 0) {
        // Later: hold it back for that long (its buffer keeps a live stream coming).
        holdUntil = Math.max(holdUntil, now + moved / 1000);
      } else if (p.isCurrentMediaItemSeekable()) {
        // Earlier: skip ahead. A live stream can't — the speed below does it.
        p.seekTo(Math.max(0, p.getCurrentPosition() - moved));
      }
    }
    if (now < holdUntil) {
      if (p.getPlayWhenReady()) p.pause();
      // Keep reading the picture while it is held back, so the hold's own
      // seconds never look like a jump of the picture.
      lastAnchor = anchor;
      return Math.max(1, Math.min(TICK_MS, holdUntil - now));
    }
    p.play();
    long audioPos = p.getCurrentPosition();
    long previous = lastAnchor;
    boolean jumped = previous != UNSET && Math.abs(anchor - previous) > JUMP_MS;
    lastAnchor = anchor;
    if (jumped && now >= mirroredUntil) {
      resync(anchor, audioPos, previous, m);
      return TICK_MS;
    }
    if (base == UNSET) {
      if (bothReadySince == 0) bothReadySince = now;
      if (now - bothReadySince < SETTLE_MS) return TICK_MS;
      base = audioPos - anchor;
      Log.i(TAG, "aligned: the sound's timeline is " + base + " ms from the picture's");
      return TICK_MS;
    }
    // Positive: the sound is ahead of where the picture is.
    long diff = (audioPos - anchor) - base;
    lastDiff = diff;
    if (Math.abs(diff) > HARD_RESYNC_MS) {
      resync(anchor, audioPos, UNSET, m);
      return TICK_MS;
    }
    float want = 1f;
    if (Math.abs(diff) > DEADBAND_MS) {
      float delta = Math.max(-MAX_SPEED_DELTA, Math.min(MAX_SPEED_DELTA, diff / 400f));
      want = 1f - delta;
    }
    if (Math.abs(want - speed) > 0.005f) {
      speed = want;
      p.setPlaybackParameters(new PlaybackParameters(speed));
    }
    return TICK_MS;
  }

  /**
   * The picture's position changed under the sound. [previous] is where the picture was at the
   * last tick (UNSET: the sound itself fell behind).
   */
  private void resync(long anchor, long audioPos, long previous, ExoPlayer m) {
    ExoPlayer p = player;
    if (p == null) return;
    speed = 1f;
    p.setPlaybackParameters(PlaybackParameters.DEFAULT);
    if (previous != UNSET && pictureRestarted(m, previous, anchor)) {
      // A live picture reconnected: its timeline starts again from zero, this sound's does not.
      // It goes on where it is, and the offset between the two is taken again.
      base = UNSET;
      bothReadySince = 0;
      Log.i(TAG, "the picture's timeline restarted: the sound goes on");
      return;
    }
    if (p.isCurrentMediaItemSeekable()) {
      long target = previous == UNSET ? anchor + base : audioPos + (anchor - previous);
      p.seekTo(Math.max(0, target));
      Log.i(TAG, "sound seeked to the picture (" + target + " ms)");
      return;
    }
    // A live stream has no past to seek to: open it again at its live edge, which is where the
    // picture is too after its own reconnect.
    reopen();
  }

  private static boolean pictureRestarted(ExoPlayer m, long previous, long anchor) {
    return anchor < RESTART_MS && previous > JUMP_MS && pictureIsLive(m);
  }

  /** A live stream: an HLS/DASH live window, or a progressive stream with no length to seek in. */
  private static boolean pictureIsLive(ExoPlayer m) {
    return m.isCurrentMediaItemLive()
        || (!m.isCurrentMediaItemSeekable() && m.getDuration() == C.TIME_UNSET);
  }

  private void reopen() {
    ExoPlayer p = player;
    MediaSource.Factory factory = sourceFactory;
    MediaItem item = mediaItem;
    if (p == null || factory == null || item == null) return;
    p.stop();
    p.setMediaSource(factory.createMediaSource(item));
    p.prepare();
    p.setPlayWhenReady(false);
    base = UNSET;
    bothReadySince = 0;
    lastAnchor = UNSET;
    holdUntil = 0;
    Log.i(TAG, "sound reopened at its live edge");
  }

  private void resetFollow() {
    base = UNSET;
    bothReadySince = 0;
    lastAnchor = UNSET;
    lastDelay = AudioDelay.delayUs();
    holdUntil = 0;
    mirroredUntil = 0;
    speed = 1f;
    lastDiff = 0;
  }

  // ------------------------------------------------------------------ Live pause & rewind

  @Override
  public void onTimeshift(boolean on, int minutes) {
    Timeshift t = timeshift;
    if (t == null || released || main == null) return;
    if (!on || minutes <= 0) {
      t.switchOff();
      return;
    }
    armCopy(minutes);
  }

  private void armCopy(int minutes) {
    Timeshift t = timeshift;
    if (t == null) return;
    String why = t.arm(minutes);
    Log.i(TAG, "sound copy " + (why == null ? "on" : "off (" + why + ")"));
  }

  @Override
  public void onTimeshiftJump(long deltaMs) {
    Timeshift t = timeshift;
    ExoPlayer p = player;
    if (p == null || released || main == null) return;
    long behind = t == null ? -1 : t.jump(deltaMs, p.getTotalBufferedDuration());
    if (behind >= 0) {
      // Like the picture: a live progressive stream can't seek, any seek resets its load, which
      // reopens the copy at the jump's offset. At position 0 the seek would be dropped as
      // "already there" (just after another jump): a re-prepare does the same reset.
      if (p.getCurrentPosition() == 0) {
        p.stop();
        p.prepare();
      } else {
        p.seekTo(0);
      }
      Log.i(TAG, "sound jumped with the picture: " + behind + " ms behind its live edge");
    } else if (p.isCurrentMediaItemSeekable()) {
      // No copy (a file, HLS): the sound moves by the same amount.
      p.seekTo(Math.max(0, p.getCurrentPosition() + deltaMs));
      Log.i(TAG, "sound moved with the picture: " + deltaMs + " ms");
    } else {
      // A live stream with no copy: only its live edge is there to go to.
      reopen();
    }
    base = UNSET;
    bothReadySince = 0;
    lastAnchor = UNSET;
    holdUntil = 0;
    mirroredUntil = SystemClock.elapsedRealtime() + 5_000;
  }

  // ------------------------------------------------------------------ plumbing

  private void close() {
    handler.removeCallbacks(tick);
    ExoPlayer p = player;
    player = null;
    sourceFactory = null;
    mediaItem = null;
    url = null;
    if (p != null) p.release();
    Timeshift t = timeshift;
    timeshift = null;
    if (t != null) t.release();
  }

  private ExoPlayer buildPlayer(MediaSource.Factory factory) {
    DefaultTrackSelector selector = new DefaultTrackSelector(context);
    selector.setParameters(selector.buildUponParameters()
        .setTrackTypeDisabled(C.TRACK_TYPE_VIDEO, true)
        .setTrackTypeDisabled(C.TRACK_TYPE_TEXT, true)
        .build());
    DefaultRenderersFactory renderers = new DefaultRenderersFactory(context) {
      @Override
      protected void buildVideoRenderers(
          Context rendererContext, int extensionMode, MediaCodecSelector mediaCodecSelector,
          boolean fallback, Handler eventHandler, VideoRendererEventListener listener,
          long joiningMs, ArrayList<Renderer> out) {
        // Sound only: no video decoder and no surface. A channel's stream given as the
        // external sound must not be decoded twice.
      }

      @Nullable
      @Override
      protected AudioSink buildAudioSink(
          Context rendererContext, boolean enableFloatOutput,
          boolean enableAudioOutputPlaybackParams) {
        // No Context: never passthrough (see PlatformViewVideoPlayer.create()).
        //noinspection deprecation
        return new DefaultAudioSink.Builder()
            .setEnableFloatOutput(enableFloatOutput)
            .setEnableAudioOutputPlaybackParameters(enableAudioOutputPlaybackParams)
            .build();
      }
    };
    // The main player's decoders: the box's first, FFmpeg for what it can't do (DTS always —
    // see DtsSoftwareDecoders), and the next one when a decoder fails to start.
    renderers.setExtensionRendererMode(DefaultRenderersFactory.EXTENSION_RENDERER_MODE_ON);
    renderers.setMediaCodecSelector(DtsSoftwareDecoders.INSTANCE);
    renderers.setEnableDecoderFallback(true);
    return new ExoPlayer.Builder(context)
        .setTrackSelector(selector)
        .setLoadControl(new DefaultLoadControl.Builder()
            .setBufferDurationsMs(/* minBufferMs= */ 30_000, /* maxBufferMs= */ 60_000,
                /* bufferForPlaybackMs= */ 500, /* bufferForPlaybackAfterRebufferMs= */ 1_000)
            .build())
        .setRenderersFactory(renderers)
        .setMediaSourceFactory(factory)
        .build();
  }
}
