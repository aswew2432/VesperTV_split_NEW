import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/models/xtream_series.dart';
import 'package:nox_iptv/screens/tv_home_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Evilmaggot (Discord, 2026-11-30, Fire Stick + Fire Stick 4K Max): with
/// Main tabs = Top pill and Settings > Tabs > What's New on, going between
/// Live TV / Movies / TV Shows from the pill "eventually gets stuck": Down
/// from the pill no longer goes into the section. Not with What's New off.
final _live = Channel(
    id: 'p::live.ca',
    rawId: 'live.ca',
    playlistId: 'p',
    name: 'Live channel',
    group: 'Sports',
    url: 'http://host:80/live/u/pw/21.ts');
final _movie = Channel(
    id: 'p::xt_vod_1',
    rawId: 'xt_vod_1',
    playlistId: 'p',
    name: 'A movie',
    group: 'Action',
    onDemand: true,
    url: 'http://host:80/movie/u/pw/1.mkv');
final _show =
    XtreamSeries(seriesId: 7, playlistId: 'p', name: 'A show', categoryId: '3');

class _Playlist extends PlaylistManager {
  _Playlist(StorageService storage, {this.newShows = true})
      : super(storage, CatalogDatabase());
  final bool newShows;
  @override
  List<Channel> get channels => [_live];
  @override
  List<M3uGroup> get tvGroups => [
        M3uGroup(title: 'Sports', playlistId: 'p', channels: [_live])
      ];
  @override
  List<M3uGroup> get vodGroups => [
        M3uGroup(title: 'Action', playlistId: 'p', channels: [_movie])
      ];
  @override
  List<M3uGroup> get seriesGroups =>
      [M3uGroup(title: 'Drama', playlistId: 'p', channels: const [])];
  @override
  List<XtreamSeries> visibleSeries(
          {String? playlistId, String? categoryName}) =>
      [_show];
  @override
  Future<void> ensureCategoriesLoaded(
      String playlistId, Iterable<String> categoryNames, String tabCategory,
      {bool gentle = false}) async {}
  @override
  Future<List<Channel>> whatsNewVod({int limit = 5}) async => [_movie];
  @override
  Future<List<XtreamSeries>> whatsNewSeries({int limit = 5}) async =>
      newShows ? [_show] : const [];
  @override
  List<Channel> visibleChannels(
          {String? playlistId, String? groupTitle, required String category}) =>
      category == 'vod' ? [_movie] : [_live];
  @override
  bool isPlaylistEnabled(String playlistId) => true;
  @override
  List<Channel> catchupLiveChannels() => const [];
}

class _Platform extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}
  @override
  Widget buildView(int id) => const SizedBox();
  @override
  Future<void> dispose(int id) async {}
}

void main() {
  setUp(() {
    final previousPlatform = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _Platform();
    addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    messenger.setMockMethodCallHandler(
        const MethodChannel('vespertv/stats'), (_) async => null);
  });

  Future<void> pumpHome(WidgetTester tester,
      {required bool whatsNew, bool newShows = true}) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      AppConstants.keyShowClock: false,
    });
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    prefs.guideViewMode = 'list';
    prefs.guideFullVideo = false;
    prefs.setMainTabs('pill');
    prefs.setHideWhatsNew(!whatsNew);
    final playlist = _Playlist(storage, newShows: newShows);
    final playback = PlaybackService(storage, playlist);
    final epg = EpgService(storage);
    final viewers = ViewerProfileService(storage, playlist, playback);
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider.value(value: storage),
          ChangeNotifierProvider.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
          ChangeNotifierProvider.value(value: playback),
          ChangeNotifierProvider<EpgService>.value(value: epg),
          ChangeNotifierProvider.value(value: viewers),
          ChangeNotifierProvider(create: (_) => ArchiveService(storage)),
        ],
        child: MaterialApp(
            navigatorObservers: [appRouteObserver],
            home: const TvHomeScreen())));
    await tester.pumpAndSettle();
    Focus.of(tester.element(find.text('TV'))).requestFocus();
    await tester.pumpAndSettle();
    addTearDown(() async {
      await playback.stop();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 20));
      playback.dispose();
      viewers.dispose();
      playlist.dispose();
      prefs.dispose();
      epg.dispose();
      await tester.pump();
    });
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey k) async {
    await tester.sendKeyEvent(k);
    await tester.pumpAndSettle();
  }

  String focusedScope() {
    final primary = FocusManager.instance.primaryFocus!;
    if (primary is FocusScopeNode) return 'scope:${primary.debugLabel}';
    return FocusScope.of(primary.context!).debugLabel ?? '';
  }

  bool inPill() => focusedScope() == 'tv-tabs';

  /// OK on a pill slot, picked with Left / Right like the remote.
  Future<void> pickTab(WidgetTester tester, String tab) async {
    expect(inPill(), isTrue);
    final target = Focus.of(tester.element(find.text(tab).first));
    for (var i = 0; i < 12 && !target.hasFocus; i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    for (var i = 0; i < 12 && !target.hasFocus; i++) {
      await key(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(target.hasFocus, isTrue, reason: 'pill slot $tab');
    await key(tester, LogicalKeyboardKey.select);
    expect(inPill(), isTrue);
  }

  /// Up until the pill (the content / groups' top edge).
  Future<void> upToPill(WidgetTester tester) async {
    for (var i = 0; i < 6 && !inPill(); i++) {
      await key(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(inPill(), isTrue);
  }

  for (final whatsNew in [true, false]) {
    testWidgets(
        'top pill, What\'s New ${whatsNew ? 'on' : 'off'}: Down from the '
        'pill always enters the section', (tester) async {
      await pumpHome(tester, whatsNew: whatsNew);
      // Live TV: the groups, then Back = the pill.
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focusedScope(), 'tv-col1');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(inPill(), isTrue);

      for (final tab in ['Movies', 'TV Shows', 'TV', 'TV Shows', 'Movies']) {
        await pickTab(tester, tab);
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(focusedScope(), isNot('tv-tabs'),
            reason: 'Down from the pill on $tab');
        expect(focusedScope(), isNot(startsWith('scope:')),
            reason: 'Down from the pill on $tab landed on a scope');
        // Into the content (Right), then Up to the pill from there: the
        // next Down remembers the content.
        if (tab != 'TV') {
          await key(tester, LogicalKeyboardKey.arrowRight);
          expect(focusedScope(), 'tv-col2', reason: 'Right on $tab');
        }
        await upToPill(tester);
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(focusedScope(), startsWith('tv-col'),
            reason: 'Down again on $tab');
        await upToPill(tester);
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('top pill + What\'s New with no new shows: Down still enters',
      (tester) async {
    await pumpHome(tester, whatsNew: true, newShows: false);
    await pickTab(tester, 'Movies');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focusedScope(), 'tv-col2');
    await upToPill(tester);
    await pickTab(tester, 'TV Shows');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focusedScope(), startsWith('tv-col'));
    expect(tester.takeException(), isNull);
  });
}
