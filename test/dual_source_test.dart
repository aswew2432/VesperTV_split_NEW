import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/dual_source.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/widgets/dual_source_sheet.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Dual source inside the player (owner, 2026-12-03): the state every
/// player reads, and the one sheet that changes it.
void main() {
  setUp(DualSource.instance.clear);
  tearDown(DualSource.instance.clear);

  Channel live() => Channel(
      id: 'p::1',
      rawId: '1',
      playlistId: 'p',
      name: 'One',
      group: 'Sports',
      url: 'http://provider/live/1.ts');

  test('nothing is on by default', () {
    final d = DualSource.instance;
    expect(d.active, isFalse);
    expect(d.originalMuted, isFalse);
    expect(d.detail, isNull);
  });

  test('an external sound replaces the picture\'s own', () {
    final d = DualSource.instance;
    d.setAudio('http://radio/stream', name: 'Radio');
    expect(d.audioUrl, 'http://radio/stream');
    expect(d.audioName, 'Radio');
    expect(d.originalMuted, isTrue);
    expect(d.muteOriginal, isFalse);
    expect(d.active, isTrue);
    expect(d.detail, 'External sound');
    // Off again: the picture's own sound is back unless it was muted.
    d.setAudio(null);
    expect(d.audioUrl, isNull);
    expect(d.audioHeaders, isEmpty);
    expect(d.originalMuted, isFalse);
  });

  test('no sound mutes the picture\'s own', () {
    final d = DualSource.instance;
    d.setMuteOriginal(true);
    expect(d.originalMuted, isTrue);
    expect(d.active, isTrue);
    expect(d.detail, 'No sound');
    d.setMuteOriginal(false);
    expect(d.originalMuted, isFalse);
  });

  test('the Mute tile brings the original sound back', () {
    final d = DualSource.instance;
    d.setMuteOriginal(true);
    d.toggleOriginalMuted();
    expect(d.muteOriginal, isFalse);
    // With an external sound on, the tile means "the picture's own sound".
    d.setAudio('http://radio/stream');
    d.toggleOriginalMuted();
    expect(d.audioUrl, isNull);
    expect(d.originalMuted, isFalse);
  });

  test('an external picture remembers the channel\'s own stream', () {
    final d = DualSource.instance;
    final own = live();
    d.setVideo('http://other/feed.m3u8', name: 'Other', own: own);
    expect(d.videoUrl, 'http://other/feed.m3u8');
    expect(d.ownChannel, same(own));
    expect(d.active, isTrue);
    expect(d.detail, 'External picture');
    // A second external picture keeps the first "own" stream to go back to.
    d.setVideo('http://third/feed.ts', own: live());
    expect(d.ownChannel, same(own));
    d.setVideo(null);
    expect(d.videoUrl, isNull);
    expect(d.ownChannel, isNull);
    expect(d.active, isFalse);
  });

  test('clear turns everything off', () {
    final d = DualSource.instance;
    var heard = 0;
    void listener() => heard++;
    d.addListener(listener);
    d.setVideo('http://other/feed.ts', own: live());
    d.setAudio('http://radio/stream');
    d.setMuteOriginal(true);
    d.clear();
    d.removeListener(listener);
    expect(heard, 4);
    expect(d.active, isFalse);
    expect(d.audioUrl, isNull);
    expect(d.videoUrl, isNull);
    expect(d.muteOriginal, isFalse);
    // Already off: nothing to tell anyone.
    d.addListener(listener);
    d.clear();
    d.removeListener(listener);
    expect(heard, 4);
  });

  testWidgets('the sheet picks the sound and the mute', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    addTearDown(prefs.dispose);
    // Tall enough for the whole sheet.
    tester.view.physicalSize = const Size(1000, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(ChangeNotifierProvider.value(
      value: prefs,
      child: MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDualSourceSheet(context,
                channel: live(),
                applyVideoUrl: (url, headers, own) async {}),
            child: const Text('open'),
          ),
        ),
      ),
    ));
    Future<void> tapText(String text) async {
      final finder = find.text(text);
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    await tapText('open');
    expect(find.text('Dual source'), findsWidgets);
    expect(find.text('No sound'), findsOneWidget);
    expect(find.text('Turn everything off'), findsNothing);

    await tapText('No sound');
    expect(DualSource.instance.muteOriginal, isTrue);
    expect(DualSource.instance.originalMuted, isTrue);
    expect(find.text('Turn everything off'), findsOneWidget);

    // Back to the picture's own sound: nothing is on any more, so the row
    // that turns everything off goes away with it.
    await tapText("The picture's own sound");
    expect(DualSource.instance.originalMuted, isFalse);
    expect(DualSource.instance.active, isFalse);
    expect(find.text('Turn everything off'), findsNothing);

    // On again, then everything off from that row.
    await tapText('No sound');
    expect(find.text('Turn everything off'), findsOneWidget);
    await tapText('Turn everything off');
    expect(DualSource.instance.active, isFalse);
    expect(DualSource.instance.muteOriginal, isFalse);
    expect(find.text('Turn everything off'), findsNothing);
  });
}
