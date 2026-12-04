// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

import '../utils/desktop_platform.dart' show isAppleTv;
import 'desktop_audio.dart';
import 'desktop_stream_setup.dart';
import 'vod_buffering.dart';

/// One reading of a player [DesktopDualSound] follows or drives.
@immutable
class DualSoundReading {
  const DualSoundReading({
    required this.playing,
    required this.buffering,
    required this.completed,
    this.seconds,
  });

  /// mpv is unpaused (`pause` = no).
  final bool playing;

  /// mpv waits for data or has nothing to play (`paused-for-cache` /
  /// `core-idle`).
  final bool buffering;

  /// The stream reached its end (`eof-reached`).
  final bool completed;

  /// Seconds into the stream (`time-pos`), null when mpv reports none.
  final double? seconds;

  /// [seconds] in milliseconds, -1 when unknown.
  int get ms =>
      seconds == null || !seconds!.isFinite ? -1 : (seconds! * 1000).round();
}

/// The picture's player, as [DesktopDualSound] sees it.
abstract class DualSoundPicture {
  Future<DualSoundReading> read();

  /// The volume the viewer set (0 - 100).
  double get volume;
  Stream<double> get volumeStream;

  /// The picture's own sound off ([AudioTrack.no]) — it is replaced by the
  /// second one. A track, not the volume: a passed-through (encoded) sound
  /// ignores the volume.
  Future<void> ownSoundOff();

  /// The picture's own sound back.
  Future<void> ownSoundOn();
}

/// The second sound's player, as [DesktopDualSound] drives it.
abstract class DualSoundPlayer {
  Future<DualSoundReading> read();

  /// Whether a position can be seeked to (a file, or what mpv still caches).
  bool get seekable;

  /// What mpv says went wrong (a failed open, a read error).
  Stream<String> get errors;

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);

  /// mpv's `speed`: the tempo of the sound, pitch kept.
  Future<void> setSpeed(double speed);
  Future<void> setVolume(double volume);

  /// Opens the stream again, from its live edge.
  Future<void> reopen();

  Future<void> close();
}

/// Opens the second sound's player on [url].
typedef DualSoundOpener = Future<DualSoundPlayer> Function(
    String url, Map<String, String> headers);

/// Dual source's second sound on the media_kit (mpv) players: computers,
/// iPhone, Apple TV. The same design as Android's `ExternalAudio.java`: the
/// external sound plays on **its own player**, which follows the picture's
/// position — both start at their own live edge, the offset between the two
/// timelines is then kept, drift is corrected with a small speed change.
///
/// It used to be mpv's `audio-add` (one player, the external sound as one of
/// its tracks). That cannot work for a live stream: mpv opens the added file
/// as its own demuxer, rebased to start at 0, while the picture is at however
/// long it has been playing — so mpv drops picture frames until the two
/// timelines meet (a freeze the app's freeze guard then "repaired" by
/// reopening the channel, again and again: "it work but it just loop after
/// few second", owner, 2026-12-04). With its own player the sound can never
/// stall, drop or restart the picture, and a picture reopen leaves it alone.
///
/// Never a loop either: the sound is reopened only when it is really out of
/// sync and not more often than every [resyncGap]; a stream that ends, fails
/// or never starts is opened again after a growing wait (5, 10, 20, 40, 60 s)
/// instead of at once — media_kit's `play()` on an ended stream starts it
/// again from the beginning, which replays the same few seconds, and every
/// restart is one more connection to the provider.
class DesktopDualSound {
  DesktopDualSound({
    required this.picture,
    required this.open,
    DateTime Function()? clock,
    void Function(String line)? log,
    int Function()? delayMs,
    this.interval = const Duration(milliseconds: 500),
    this.autoTick = true,
  })  : _clock = clock ?? DateTime.now,
        _log = log ?? ((line) => debugPrint(line)),
        _delayMs = delayMs ?? (() => DesktopAudio.delayMs);

  static final _byPlayer = Expando<DesktopDualSound>();

  /// The second sound of [player] (created on first use). [open] makes the
  /// player the sound plays on.
  static DesktopDualSound of(Player player, {required DualSoundOpener open}) =>
      _byPlayer[player] ??=
          DesktopDualSound(picture: MpvDualSoundPicture(player), open: open);

  /// The second sound of [player] goes off with the player itself (a
  /// player that never had one: nothing).
  static Future<void> dispose(Player player) async {
    await _byPlayer[player]?.stop();
  }

  /// Call after [player] opened a stream: a new file selects its own sound
  /// again, which must stay off while the second one is chosen.
  static Future<void> afterOpen(Player player) async {
    final dual = _byPlayer[player];
    if (dual == null || !dual.on) return;
    await dual.picture.ownSoundOff();
  }

  /// How often the sound's position is compared with the picture's.
  final Duration interval;

  /// Start the timer in [start] (off in tests, which call [tick] themselves).
  final bool autoTick;

  /// The picture moved by more than this in one tick: a new timeline (a
  /// reconnect, a seek), not playback.
  static const jumpMs = 3000;

  /// This far apart: the sound starts again at its live edge (or seeks, when
  /// it is a file).
  static const hardResyncMs = 1500;

  /// Closer than this: leave the speed alone.
  static const deadbandMs = 25;

  /// Both players are read after a (re)start, so the offset is taken once
  /// the positions are real.
  static const settle = Duration(milliseconds: 700);

  /// Never more than 20 % faster or slower while catching up.
  static const maxSpeedDelta = 0.2;

  /// The picture's position fell back to here from far: its stream was opened
  /// again and its timeline starts over.
  static const restartMs = 3000;

  /// The picture went back by no more than this: the sound waits that long
  /// (it then plays what the picture shows now).
  static const holdMaxMs = 20000;

  /// After a resync, this long before the next one: the speed alone closes
  /// 1.5 s in 7.5 s, so a sound that is still this far off after the gap gets
  /// a new start — one every [resyncGap] at most, never a loop.
  static const resyncGap = Duration(seconds: 15);

  /// Never two opens closer than this, whatever asked for them.
  static const minReopenGap = Duration(seconds: 5);

  /// A sound that ended, failed or never started is opened again after 5,
  /// 10, 20, 40, 60, 60 ... s.
  static const firstRetry = Duration(seconds: 5);
  static const maxRetry = Duration(seconds: 60);

  /// Playing this long without trouble: the failures before it are forgotten.
  static const playingForGood = Duration(seconds: 5);

  /// Asked to play (or opened) this long ago and still not playing: the
  /// stream never started or stalled.
  static const startTimeout = Duration(seconds: 20);

  /// 5, 10, 20, 40, 60, 60 ... s before the [n]th try.
  static Duration retryDelay(int n) => Duration(
      seconds: math.min(maxRetry.inSeconds,
          firstRetry.inSeconds * (1 << math.min(math.max(n, 1) - 1, 4))));

  final DualSoundPicture picture;
  final DualSoundOpener open;
  final DateTime Function() _clock;
  final void Function(String line) _log;
  final int Function() _delayMs;

  DualSoundPlayer? _sound;
  String? _url;
  Map<String, String> _headers = const {};
  StreamSubscription<double>? _volumeSub;
  StreamSubscription<String>? _errorSub;
  Timer? _timer;
  bool _busy = false;
  int _generation = 0;

  /// The sound's position minus the picture's, when both are at the same
  /// moment (ms); null = not taken yet.
  int? _base;
  DateTime? _bothReadySince;
  int? _lastAnchor;
  DateTime _holdUntil = DateTime.fromMillisecondsSinceEpoch(0);
  double _speed = 1;
  DateTime _lastResyncAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastOpenAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _askedAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime? _nextOpenAt;
  DateTime? _playingSince;
  int _failures = 0;

  /// A second sound is chosen.
  bool get on => _sound != null;

  /// The sound plays [url] next to the picture (the picture's own sound goes
  /// off). The same link again changes nothing.
  Future<void> start(String url, {Map<String, String> headers = const {}}) async {
    if (_sound != null && _url == url) return;
    await stop();
    _url = url;
    _headers = headers;
    final generation = ++_generation;
    final sound = await open(url, headers);
    if (generation != _generation) {
      // Stopped (or another link picked) while it was opening.
      await _closeQuietly(sound);
      return;
    }
    _sound = sound;
    final now = _clock();
    _resetFollow();
    _failures = 0;
    _nextOpenAt = null;
    _lastOpenAt = now;
    _askedAt = now;
    _lastResyncAt = DateTime.fromMillisecondsSinceEpoch(0);
    try {
      await picture.ownSoundOff();
      await sound.setVolume(picture.volume);
      // The volume slider belongs to the picture's player; the sound follows it.
      await _volumeSub?.cancel();
      _volumeSub = picture.volumeStream.listen((v) {
        final s = _sound;
        if (s != null) unawaited(_quiet(s.setVolume(v)));
      });
      await _errorSub?.cancel();
      _errorSub = sound.errors.listen((e) {
        _log('DualSound: mpv: $e');
        if (e.startsWith('Failed to open')) {
          _scheduleReopen('the sound could not be opened');
        }
      });
    } catch (_) {
      // The picture's player is gone: nothing to play next to.
      _sound = null;
      await _closeQuietly(sound);
      rethrow;
    }
    if (autoTick) {
      _timer ??= Timer.periodic(interval, (_) => unawaited(tick()));
    }
    _log('DualSound: the second sound is on');
  }

  /// The picture's own sound plays again.
  Future<void> stop() async {
    // Off at once (before any await), so nothing that follows — a new open,
    // the mini player taking the player — still sees a second sound.
    _generation++;
    _timer?.cancel();
    _timer = null;
    final sound = _sound;
    _sound = null;
    _url = null;
    _headers = const {};
    _nextOpenAt = null;
    _resetFollow();
    await _volumeSub?.cancel();
    _volumeSub = null;
    await _errorSub?.cancel();
    _errorSub = null;
    if (sound == null) return;
    await _closeQuietly(sound);
    // The picture's player may be going away with it ([DesktopDualSound.dispose]).
    await _quiet(picture.ownSoundOn());
    _log('DualSound: the second sound is off');
  }

  Future<void> _closeQuietly(DualSoundPlayer sound) async {
    try {
      await sound.close();
    } catch (e) {
      _log('DualSound: closing the sound: ${e.runtimeType}');
    }
  }

  /// A step that must not throw into a timer or a stream listener.
  Future<void> _quiet(Future<void> step) async {
    try {
      await step;
    } catch (e) {
      _log('DualSound: ${e.runtimeType}');
    }
  }

  @visibleForTesting
  Future<void> tick() async {
    if (_busy || _sound == null) return;
    _busy = true;
    try {
      await _step();
    } catch (e) {
      // The player is gone, or mpv answered nothing: the next tick tries again.
      _log('DualSound: ${e.runtimeType}');
    } finally {
      _busy = false;
    }
  }

  Future<void> _step() async {
    final sound = _sound!;
    final now = _clock();
    // A new file (a reconnect) selects the picture's own sound again.
    await picture.ownSoundOff();
    final p = await picture.read();
    final r = await sound.read();
    if (!p.playing || p.buffering) {
      // Paused or waiting for data: hold the sound where the picture is.
      if (r.playing) await sound.pause();
      _lastAnchor = null;
      _bothReadySince = null;
      _playingSince = null;
      _askedAt = now;
      return;
    }
    if (_nextOpenAt != null) {
      if (now.isBefore(_nextOpenAt!)) return;
      _nextOpenAt = null;
      await _reopen('the wait is over');
      return;
    }
    // The picture's Audio sync (mpv's audio-delay) moves the picture against
    // its own sound; this sound follows that sound, so the same control moves
    // the picture against it too.
    final anchor = p.ms - _delayMs();
    if (r.completed) {
      // Never play() an ended stream: that starts it again from the
      // beginning, the same few seconds over and over.
      _playingSince = null;
      _lastAnchor = null;
      _scheduleReopen('the sound ended');
      return;
    }
    if (now.isBefore(_holdUntil)) {
      if (r.playing) await sound.pause();
      _askedAt = now;
      // Keep reading the picture while the sound waits, so the wait's own
      // seconds never look like a jump of the picture.
      if (anchor >= 0) _lastAnchor = anchor;
      return;
    }
    if (!r.playing || r.buffering) {
      // Still opening: the sound joins when it is ready, not before the
      // picture. Not ready [startTimeout] after it was asked to play: it
      // never started or stalled.
      _bothReadySince = null;
      _playingSince = null;
      // The picture kept moving meanwhile: that is not a jump to follow.
      _lastAnchor = null;
      if (!r.playing) await sound.play();
      if (now.difference(_askedAt) > startTimeout) {
        _scheduleReopen('the sound did not start');
      }
      return;
    }
    _playingSince ??= now;
    if (_failures > 0 && now.difference(_playingSince!) >= playingForGood) {
      _failures = 0;
      _log('DualSound: the sound plays again');
    }
    final pos = r.ms;
    if (pos < 0 || anchor < 0) return; // mpv reports no position yet
    final previous = _lastAnchor;
    final jumped = previous != null && (anchor - previous).abs() > jumpMs;
    _lastAnchor = anchor;
    if (jumped) {
      await _pictureJumped(previous!, anchor, pos, sound);
      return;
    }
    final base = _base;
    if (base == null) {
      _bothReadySince ??= now;
      if (now.difference(_bothReadySince!) < settle) return;
      _base = pos - anchor;
      _log('DualSound: aligned (the sound is ${pos - anchor} ms from the picture)');
      return;
    }
    // Positive: the sound is ahead of where the picture is.
    final diff = (pos - anchor) - base;
    if (diff.abs() > hardResyncMs && now.difference(_lastResyncAt) >= resyncGap) {
      _lastResyncAt = now;
      await _resync(pos, anchor, sound, why: 'out of sync by $diff ms');
      return;
    }
    var want = 1.0;
    if (diff.abs() > deadbandMs) {
      want = 1 - (diff / 400).clamp(-maxSpeedDelta, maxSpeedDelta);
    }
    if ((want - _speed).abs() > 0.005) {
      _speed = want;
      await sound.setSpeed(want);
    }
  }

  /// The picture's position changed under the sound.
  Future<void> _pictureJumped(
      int previous, int anchor, int pos, DualSoundPlayer sound) async {
    final now = _clock();
    final delta = anchor - previous;
    if (anchor < restartMs && previous > jumpMs) {
      // The picture's stream was opened again (a reconnect): its timeline
      // starts over, the sound's does not. It goes on where it is, and the
      // offset between the two is taken again.
      await _settle(sound);
      _log('DualSound: the picture was opened again, the sound goes on');
      return;
    }
    if (delta < 0 && delta.abs() <= holdMaxMs) {
      // The picture went back (Live pause & rewind). A live sound has no past
      // to seek to: it waits as long as the picture went back, and then plays
      // again what the picture shows now.
      await sound.pause();
      await _settle(sound);
      _holdUntil = now.add(Duration(milliseconds: -delta));
      _log('DualSound: the picture went back ${-delta} ms, the sound waits '
          'that long');
      return;
    }
    _lastResyncAt = now;
    await _resync(pos, anchor, sound,
        delta: delta, why: 'the picture moved by $delta ms');
  }

  /// The sound is [delta] ms away from where the picture went (null: it fell
  /// behind by itself): a seekable sound seeks there, a live one opens again.
  Future<void> _resync(int pos, int anchor, DualSoundPlayer sound,
      {int? delta, required String why}) async {
    await _setSpeed(1, sound);
    if (sound.seekable) {
      final target = delta == null ? anchor + _base! : pos + delta;
      await sound.seek(Duration(milliseconds: math.max(0, target)));
      _log('DualSound: $why: the sound seeked to $target ms');
      return;
    }
    // A live stream has no past to seek to: open it again at its live edge,
    // which is where the picture is too after its own reconnect.
    await _reopen(why);
  }

  Future<void> _reopen(String why) async {
    final sound = _sound;
    if (sound == null) return;
    final now = _clock();
    final since = now.difference(_lastOpenAt);
    if (since < minReopenGap) {
      _log('DualSound: $why: left as it is (opened again '
          '${since.inMilliseconds} ms ago)');
      return;
    }
    _lastOpenAt = now;
    _askedAt = now;
    await _settle(sound);
    await sound.reopen();
    _log('DualSound: $why: the sound opened again at its live edge');
  }

  void _scheduleReopen(String why) {
    if (_nextOpenAt != null) return;
    _failures++;
    final wait = retryDelay(_failures);
    _nextOpenAt = _clock().add(wait);
    _log('DualSound: $why, opening the sound again in ${wait.inSeconds} s '
        '(try $_failures)');
  }

  Future<void> _setSpeed(double speed, DualSoundPlayer sound) async {
    if ((speed - _speed).abs() < 0.005) return;
    _speed = speed;
    await sound.setSpeed(speed);
  }

  /// The offset between the two timelines is taken again, at normal speed.
  Future<void> _settle(DualSoundPlayer sound) async {
    _resetFollow();
    await _setSpeed(1, sound);
  }

  void _resetFollow() {
    _base = null;
    _bothReadySince = null;
    _lastAnchor = null;
    _holdUntil = DateTime.fromMillisecondsSinceEpoch(0);
  }
}

/// [DualSoundPicture] over a media_kit [Player].
class MpvDualSoundPicture implements DualSoundPicture {
  MpvDualSoundPicture(this.player);

  final Player player;

  NativePlayer? get _native =>
      player.platform is NativePlayer ? player.platform as NativePlayer : null;

  Future<String> _get(String name) async {
    try {
      return (await _native?.getProperty(name))?.trim() ?? '';
    } catch (_) {
      return '';
    }
  }

  @override
  Future<DualSoundReading> read() async {
    final s = player.state;
    return DualSoundReading(
      playing: s.playing,
      buffering: s.buffering,
      completed: s.completed,
      seconds: double.tryParse(await _get('time-pos')),
    );
  }

  @override
  double get volume => player.state.volume;

  @override
  Stream<double> get volumeStream => player.stream.volume;

  @override
  Future<void> ownSoundOff() async {
    if ((await _get('aid')) == 'no') return;
    await player.setAudioTrack(AudioTrack.no());
  }

  @override
  Future<void> ownSoundOn() async {
    if ((await _get('aid')) != 'no') return;
    await player.setAudioTrack(AudioTrack.auto());
  }
}

/// [DualSoundPlayer] over a media_kit [Player] of its own: sound only.
class MpvDualSoundPlayer implements DualSoundPlayer {
  MpvDualSoundPlayer(this.player, this._url, this._headers);

  /// Opens [url] on a new player.
  static Future<MpvDualSoundPlayer> open(
      String url, Map<String, String> headers) async {
    final player = newDesktopPlayer();
    // Not DesktopAudio's: the Audio sync is applied by the follower (the
    // sound follows the picture's own sound), not by mpv's audio-delay on
    // this player, and passthrough is applied here ([_applyPassthrough]).
    configureDesktopStreamPlayer(player, 'dual sound', audio: false);
    final native = player.platform as NativePlayer;
    // Sound only: the link is a whole channel, its picture must not be
    // decoded or drawn, and none of it goes to storage.
    await native.setProperty('vid', 'no');
    await native.setProperty('cache-on-disk', 'no');
    await native.setProperty('demuxer-max-bytes', '${8 * 1024 * 1024}');
    await native.setProperty('audio-delay', '0');
    final ms = VodBuffering.liveBufferMs;
    await native.setProperty('cache-pause-initial', ms > 0 ? 'yes' : 'no');
    if (ms > 0) {
      await native.setProperty(
          'cache-pause-wait', (ms / 1000).toStringAsFixed(1));
    }
    final sound = MpvDualSoundPlayer(player, url, headers);
    await sound._applyPassthrough();
    await sound._load();
    return sound;
  }

  final Player player;
  final String _url;
  final Map<String, String> _headers;
  bool _seekable = false;
  bool? _passthrough;

  NativePlayer? get _native =>
      player.platform is NativePlayer ? player.platform as NativePlayer : null;

  Media get _media =>
      Media(_url, httpHeaders: _headers.isEmpty ? null : _headers);

  Future<String> _get(String name) async {
    try {
      return (await _native?.getProperty(name))?.trim() ?? '';
    } catch (_) {
      return '';
    }
  }

  Future<void> _applyPassthrough() async {
    final native = _native;
    // Like the picture (never Apple TV): encoded sound goes to the receiver
    // untouched.
    final spdif = DesktopAudio.passthrough && !isAppleTv;
    if (native == null || _passthrough == spdif) return;
    _passthrough = spdif;
    await native.setProperty(
        'audio-spdif', spdif ? 'ac3,eac3,dts,dts-hd,truehd' : '');
  }

  Future<void> _load() async {
    await player.open(_media, play: false);
    await player.setVideoTrack(VideoTrack.no());
    _seekable = (await _get('seekable')) == 'yes';
  }

  @override
  Future<DualSoundReading> read() async {
    await _applyPassthrough();
    final s = player.state;
    return DualSoundReading(
      playing: s.playing,
      buffering: s.buffering,
      completed: s.completed,
      seconds: double.tryParse(await _get('time-pos')),
    );
  }

  @override
  bool get seekable => _seekable;

  @override
  Stream<String> get errors => player.stream.error;

  @override
  Future<void> play() => player.play();

  @override
  Future<void> pause() => player.pause();

  @override
  Future<void> seek(Duration to) => player.seek(to);

  @override
  Future<void> setSpeed(double speed) async {
    await _native?.setProperty('speed', speed.toStringAsFixed(3));
  }

  @override
  Future<void> setVolume(double volume) => player.setVolume(volume);

  @override
  Future<void> reopen() => _load();

  @override
  Future<void> close() => disposeDesktopPlayer(player);
}
