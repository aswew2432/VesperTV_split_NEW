import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/services/desktop_dual_sound.dart';

/// Dual source's second sound on the media_kit players ([DesktopDualSound]):
/// it follows the picture and must never turn into a loop (owner, 2026-12-04:
/// "it work but it just loop after few second").
void main() {
  late _Picture picture;
  late _Sound sound;
  late DateTime now;
  late List<String> log;
  late DesktopDualSound dual;

  setUp(() {
    picture = _Picture();
    sound = _Sound();
    now = DateTime(2026, 12, 4, 12);
    log = [];
    dual = DesktopDualSound(
      picture: picture,
      open: (url, headers) async => sound,
      clock: () => now,
      log: log.add,
      delayMs: () => 0,
      autoTick: false,
    );
  });

  /// [n] ticks, [stepMs] apart.
  Future<void> run({int n = 1, int stepMs = 500}) async {
    for (var i = 0; i < n; i++) {
      now = now.add(Duration(milliseconds: stepMs));
      await dual.tick();
    }
  }

  /// Both play, [pictureAt] / [soundAt] seconds in; aligned after the settle.
  Future<void> aligned({double pictureAt = 100, double soundAt = 5}) async {
    picture.at(pictureAt);
    sound.at(soundAt, playing: false, buffering: true);
    await run();
    sound.at(soundAt);
    await run(n: 3);
    expect(log.join('\n'), contains('aligned'));
  }

  test('the picture\'s own sound goes off and the second one follows it', () async {
    await dual.start('http://radio/stream', headers: {'X': 'y'});
    expect(dual.on, isTrue);
    expect(picture.off, 1);
    expect(sound.volumes, [80]);
    picture.setVolume(30);
    await Future<void>.delayed(Duration.zero);
    expect(sound.volumes.last, 30);

    await dual.stop();
    expect(dual.on, isFalse);
    expect(sound.closes, 1);
    expect(picture.on, 1);
  });

  test('the same link again changes nothing', () async {
    await dual.start('http://radio/stream');
    await dual.start('http://radio/stream');
    expect(sound.closes, 0);
    expect(picture.on, 0);
  });

  test('both play: the offset is kept, the speed stays 1', () async {
    await dual.start('http://radio/stream');
    await aligned();
    picture.at(100.5);
    sound.at(5.5);
    await run();
    expect(sound.speeds, isEmpty);
    expect(sound.reopens, 0);
    expect(sound.seeks, isEmpty);
  });

  test('a drift is corrected with the speed', () async {
    await dual.start('http://radio/stream');
    await aligned();
    picture.at(100.5);
    sound.at(5.6); // 100 ms ahead
    await run();
    expect(sound.speeds.last, closeTo(0.8, 0.001));
    sound.at(5.4); // 100 ms behind
    await run();
    expect(sound.speeds.last, closeTo(1.2, 0.001));
  });

  test('far out of sync: opened again once, then the speed does the work', () async {
    await dual.start('http://radio/stream');
    await aligned();
    // Six seconds of ordinary playback.
    for (var i = 1; i <= 12; i++) {
      picture.at(100 + i * 0.5);
      sound.at(5 + i * 0.5);
      await run();
    }
    picture.at(106.5);
    sound.at(14.5); // 3 s ahead of the picture
    await run();
    expect(sound.reopens, 1);

    // Right after: no second reopen, the speed alone.
    sound.at(0.5, playing: false, buffering: true);
    await run();
    sound.at(0.5);
    await run(n: 3);
    picture.at(108.5);
    sound.at(5.5);
    await run();
    expect(sound.reopens, 1);
    expect(sound.speeds.last, closeTo(0.8, 0.001));

    // Still off 15 s later: one more start — and never two within 5 s.
    await run(n: 28);
    expect(sound.reopens, 2);
    await run(n: 2);
    expect(sound.reopens, 2);
  });

  test('the picture was opened again: the sound goes on', () async {
    await dual.start('http://radio/stream');
    await aligned();
    await run();
    picture.at(0.5); // the picture's stream reconnected
    sound.at(20);
    await run();
    expect(sound.reopens, 0);
    expect(sound.seeks, isEmpty);
    expect(sound.pauses, 0);
    await run(n: 3);
    expect(log.join('\n'), contains('the picture was opened again'));
  });

  test('the picture went back: the sound waits that long', () async {
    await dual.start('http://radio/stream');
    await aligned();
    await run();
    picture.at(95.5); // Live pause & rewind, 5 s back
    sound.at(6);
    await run();
    expect(sound.pauses, 1);
    expect(sound.reopens, 0);
    expect(sound.seeks, isEmpty);

    // While it waits the picture keeps moving: that is not a new jump.
    for (var i = 0; i < 9; i++) {
      picture.at(96 + i * 0.5);
      await run();
    }
    expect(sound.reopens, 0);
    expect(sound.seeks, isEmpty);

    // After the 5 s: it plays again, aligned with the picture.
    picture.at(100.5);
    sound.at(6);
    await run(n: 4);
    expect(sound.pauses, 1);
    expect(sound.reopens, 0);
    expect(log.join('\n'), contains('aligned'));
  });

  test('the picture went back far: a live sound opens again', () async {
    await dual.start('http://radio/stream');
    await aligned();
    await run(n: 12);
    picture.at(40.5); // a minute back
    sound.at(11);
    await run();
    expect(sound.reopens, 1);
    expect(sound.pauses, 0);
  });

  test('a seekable sound seeks with the picture', () async {
    sound.seekable = true;
    await dual.start('http://file/sound.mp3');
    await aligned();
    await run();
    picture.at(110.5); // 10 s forward
    sound.at(6);
    await run();
    expect(sound.seeks, [16500]);
    expect(sound.reopens, 0);
  });

  test('an ended sound is opened again after a wait, never at once', () async {
    await dual.start('http://radio/stream');
    await aligned();
    await run();
    final plays = sound.plays;
    sound.ended();
    await run();
    expect(sound.reopens, 0);
    // Never play() an ended stream: that replays its first seconds.
    expect(sound.plays, plays);
    await run(n: 9); // 4.5 s
    expect(sound.reopens, 0);
    await run(n: 2); // 5.5 s
    expect(sound.reopens, 1);

    // Again: a longer wait.
    sound.ended();
    await run();
    await run(n: 19); // 10 s
    expect(sound.reopens, 1);
    await run(n: 2);
    expect(sound.reopens, 2);
  });

  test('a sound that never starts is opened again, not in a loop', () async {
    await dual.start('http://radio/stream');
    picture.at(100);
    sound.at(0, playing: false, buffering: true);
    await run(n: 120); // a minute
    expect(sound.plays, greaterThan(10));
    expect(sound.reopens, inInclusiveRange(2, 4));
  });

  test('a failed open waits too', () async {
    await dual.start('http://radio/stream');
    sound._errors.add('Failed to open http://radio/stream');
    await Future<void>.delayed(Duration.zero);
    await run(n: 9);
    expect(sound.reopens, 0);
    await run(n: 2);
    expect(sound.reopens, 1);
  });

  test('the sound pauses with the picture', () async {
    await dual.start('http://radio/stream');
    await aligned();
    picture.at(101, playing: false);
    await run();
    expect(sound.pauses, 1);
    picture.at(101);
    await run();
    expect(sound.plays, greaterThan(1));
  });

  test('the waits grow', () {
    expect(
        [1, 2, 3, 4, 5, 6].map(DesktopDualSound.retryDelay).map((d) => d.inSeconds),
        [5, 10, 20, 40, 60, 60]);
  });
}

class _Picture implements DualSoundPicture {
  DualSoundReading _reading = const DualSoundReading(
      playing: true, buffering: false, completed: false, seconds: 0);
  final _volume = StreamController<double>.broadcast();
  double _vol = 80;
  int off = 0;
  int on = 0;

  void at(double seconds, {bool playing = true, bool buffering = false}) {
    _reading = DualSoundReading(
        playing: playing, buffering: buffering, completed: false, seconds: seconds);
  }

  void setVolume(double v) {
    _vol = v;
    _volume.add(v);
  }

  @override
  Future<DualSoundReading> read() async => _reading;

  @override
  double get volume => _vol;

  @override
  Stream<double> get volumeStream => _volume.stream;

  @override
  Future<void> ownSoundOff() async => off++;

  @override
  Future<void> ownSoundOn() async => on++;
}

class _Sound implements DualSoundPlayer {
  DualSoundReading _reading = const DualSoundReading(
      playing: false, buffering: true, completed: false, seconds: 0);
  final _errors = StreamController<String>.broadcast();
  bool seekable = false;
  int plays = 0;
  int pauses = 0;
  int reopens = 0;
  int closes = 0;
  final seeks = <int>[];
  final speeds = <double>[];
  final volumes = <double>[];

  void at(double seconds, {bool playing = true, bool buffering = false}) {
    _reading = DualSoundReading(
        playing: playing, buffering: buffering, completed: false, seconds: seconds);
  }

  void ended() {
    _reading = const DualSoundReading(
        playing: false, buffering: false, completed: true, seconds: 3);
  }

  @override
  Future<DualSoundReading> read() async => _reading;

  @override
  Stream<String> get errors => _errors.stream;

  @override
  Future<void> play() async => plays++;

  @override
  Future<void> pause() async {
    pauses++;
    _reading = DualSoundReading(
        playing: false,
        buffering: _reading.buffering,
        completed: false,
        seconds: _reading.seconds);
  }

  @override
  Future<void> seek(Duration to) async => seeks.add(to.inMilliseconds);

  @override
  Future<void> setSpeed(double speed) async => speeds.add(speed);

  @override
  Future<void> setVolume(double volume) async => volumes.add(volume);

  @override
  Future<void> reopen() async {
    reopens++;
    _reading = const DualSoundReading(
        playing: false, buffering: true, completed: false, seconds: 0);
  }

  @override
  Future<void> close() async => closes++;
}
