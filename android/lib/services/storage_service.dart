import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/channel.dart';
import '../models/playlist_profile.dart';
import '../models/viewer_profile.dart';
import '../models/profile_copy.dart';
import 'profile_photos.dart';
import 'local_playlist_files.dart';
import 'sync_profile_match.dart' show syncProfileNameKey;
import '../utils/adult_groups.dart';
import '../utils/app_store.dart';
import '../utils/constants.dart';
import 'auto_start.dart';

/// Wraps [SharedPreferences] for small settings values, and the OS temp
/// directory for larger cached payloads (parsed playlist/catalog JSON) —
/// multi-MB strings don't belong in SharedPreferences' XML-backed store,
/// and living under the temp dir means the OS can reclaim them under
/// storage pressure with no worse outcome than "re-fetch from network".
class StorageService {
  StorageService({ProfilePhotos? photos, LocalPlaylistFiles? localPlaylists})
      : profilePhotos = photos ?? ProfilePhotos(),
        localPlaylists = localPlaylists ?? LocalPlaylistFiles();
  late SharedPreferences _prefs;
  void Function()? onSportsNotificationsChanged;
  Future<void> Function(String viewer, String data)? persistGameReminders;
  Future<void> _sportsChanged(Future<Object?> write) async {
    await write;
    onSportsNotificationsChanged?.call();
  }

  bool getPhoneGameReminders() =>
      _prefs.getBool(_vk('vesper_phone_game_reminders')) ?? true;
  bool getPhoneGoalAlerts() =>
      _prefs.getBool(_vk('vesper_phone_goal_alerts')) ?? true;
  Future<void> setPhoneGameReminders(bool value) =>
      _sportsChanged(_prefs.setBool(_vk('vesper_phone_game_reminders'), value));
  Future<void> setPhoneGoalAlerts(bool value) =>
      _sportsChanged(_prefs.setBool(_vk('vesper_phone_goal_alerts'), value));
  String? getGoalPhoneCheckpoint() =>
      _prefs.getString(_vk(_goalPhoneCheckpoint));
  Future<void> setGoalPhoneCheckpoint(String data) async {
    await _prefs.setString(_vk(_goalPhoneCheckpoint), data);
  }

  String sportsViewerKey(String base, String viewer) =>
      _vk(base, viewerId: viewer);
  Directory? _cacheDir;
  final ProfilePhotos profilePhotos;
  final LocalPlaylistFiles localPlaylists;

  /// Include associated private files alongside the preference payload.
  Future<Map<String, Object>> withProfilePhotos(
    Map<String, Object> values,
  ) async {
    final snapshots = await localPlaylists.export(getPlaylists());
    return {
      ...values,
      'vesper_profile_photos': await profilePhotos.export(
        getViewerProfiles().where((p) => p.photoVersion > 0).map((p) => p.id),
      ),
      if (snapshots.isNotEmpty) 'vesper_imported_playlists': snapshots,
      // Every viewer's Continue Watching / channel history: cache files, not
      // prefs, so a transfer used to arrive with empty History rows (owner,
      // Formuler -> Homatics, 2026-11-12). Cloud sync already carried them.
      _historyFilesKey: await recentlyPlayedFiles(),
      if (await _recordingSettings() case final Map<String, dynamic> r)
        _recordingSettingsKey: r,
    };
  }

  static const _historyFilesKey = 'vesper_history_files';

  /// Settings > Recordings (network folder + its login, download speed and
  /// start time, margins, size cap): saved with the recordings list in
  /// `recordings.json` (RecordingService), which never travels, so the SMB
  /// share was missing after a transfer (owner, 2026-11-12). Only the
  /// settings go; the recordings and their files stay on their device.
  static const _recordingSettingsKey = 'vesper_recording_settings';

  Future<File> _recordingsFile() async =>
      File('${(await getApplicationSupportDirectory()).path}/recordings.json');

  Future<Map<String, dynamic>?> _recordingSettings() async {
    try {
      final f = await _recordingsFile();
      if (!await f.exists()) return null;
      final m = jsonDecode(await f.readAsString());
      final settings = m is Map ? m['settings'] : null;
      if (settings is! Map) return null;
      return Map<String, dynamic>.from(settings);
    } catch (_) {
      return null;
    }
  }

  /// Writes [incoming] into this device's `recordings.json`, keeping its
  /// recordings. A device folder (USB / SD path) means nothing on another
  /// box: this device's own choice is kept unless the folder is the
  /// network share.
  Future<void> _restoreRecordingSettings(Map incoming) async {
    try {
      final f = await _recordingsFile();
      Map<String, dynamic> file = {};
      if (await f.exists()) {
        final m = jsonDecode(await f.readAsString());
        if (m is Map) file = Map<String, dynamic>.from(m);
      }
      final mine = file['settings'] is Map
          ? Map<String, dynamic>.from(file['settings'] as Map)
          : <String, dynamic>{};
      final next = Map<String, dynamic>.from(incoming)..remove('folder');
      final folder = incoming['folder'];
      if (folder is String && folder.startsWith('smb://')) {
        next['folder'] = folder;
      } else if (mine['folder'] is String) {
        next['folder'] = mine['folder'];
      }
      file['settings'] = next;
      file['items'] ??= <Object>[];
      await f.parent.create(recursive: true);
      await f.writeAsString(jsonEncode(file));
    } catch (_) {
      // Recording isn't available here (no support folder): nothing to keep.
    }
  }

  /// Only a newly created viewer is a valid destination. Main is read-only.
  Future<void> copyMainToViewer(
    String id,
    Set<ProfileCopy> options, {
    required bool restricted,
  }) async {
    if (id == AppConstants.mainViewerId ||
        !ProfilePhotos.validId(id) ||
        getViewerProfiles().any((p) => p.id == id)) {
      throw ArgumentError('Invalid destination');
    }
    final selected = {...options};
    if (restricted) selected.remove(ProfileCopy.visibility);
    for (final key
        in _prefs.getKeys().where((k) => copyMainKey(k, selected)).toList()) {
      final target = _vk(key, viewerId: id);
      final value = _prefs.get(key);
      switch (value) {
        case String s:
          await _prefs.setString(target, s);
        case bool b:
          await _prefs.setBool(target, b);
        case int n:
          await _prefs.setInt(target, n);
        case double n:
          await _prefs.setDouble(target, n);
        case List<String> l:
          await _prefs.setStringList(target, [...l]);
      }
    }
    if (selected.contains(ProfileCopy.history)) {
      final history = await readCacheFile('recently_played');
      if (history != null) {
        await writeCacheFile('recently_played_vp_$id', history);
      }
    }
  }

  /// [allowed]: a kids profile's allowlist, without adult-named groups
  /// (always hidden there, `isAdultGroupName`).
  int viewerGroupCount(
    String playlistId,
    String viewerId, {
    bool allowed = false,
  }) =>
      (_prefs.getStringList(
                _vk(
                  '${allowed ? AppConstants.keyShownGroups : AppConstants.keyHiddenGroups}_$playlistId',
                  viewerId: viewerId,
                ),
              ) ??
              [])
          .where((g) => !allowed || !isAdultGroupName(g))
          .length;
  int viewerHiddenChannelCount(String playlistId, String viewerId) =>
      (_prefs.getStringList(
                _vk(
                  '${AppConstants.keyHiddenChannels}_$playlistId',
                  viewerId: viewerId,
                ),
              ) ??
              [])
          .length;

  /// See the "Viewer-profile scoping" section below for what this drives.
  /// Loaded once at [init] and kept in memory rather than read from
  /// [_prefs] on every single per-viewer getter/setter — `ViewerProfileService
  /// .switchTo` updates this (via [setActiveViewerId]) and the persisted
  /// value together, in that order, before anything else reads a
  /// per-viewer key again, so there's never a window where the two disagree.
  int viewerGeneration = 0;
  String _activeViewerId = AppConstants.mainViewerId;

  Future<void> init({String? viewerId, bool migrate = true}) async {
    _prefs = await SharedPreferences.getInstance();
    _activeViewerId = viewerId ??
        _prefs.getString(AppConstants.keyActiveViewerId) ??
        AppConstants.mainViewerId;
    if (migrate) {
      await _migrateViewerPalettes();
      await _migrateViewerTabs();
    }
  }

  /// Another Flutter engine may have committed episode checkpoints while this
  /// engine was suspended. Never write the cached snapshot back over them.
  Future<void> reloadPreferences() => _prefs.reload();

  String episodeAlertsKey(String viewerId) =>
      _vk(AppConstants.keyEpisodeAlerts, viewerId: viewerId);

  String getLanguage() => _prefs.getString(AppConstants.keyLanguage) ?? 'auto';

  /// Snapshot the old shared colour for existing viewers once. Main's
  /// original key is read only; future profiles start with the default.
  Future<void> _migrateViewerPalettes() async {
    if (_prefs.getBool(AppConstants.keyViewerPalettesMigrated) == true) return;
    final legacy = _prefs.getString(AppConstants.keyPaletteId);
    if (legacy != null) {
      for (final viewer in getViewerProfiles()) {
        if (viewer.id == AppConstants.mainViewerId) continue;
        final key = _vk(AppConstants.keyPaletteId, viewerId: viewer.id);
        if (!_prefs.containsKey(key)) await _prefs.setString(key, legacy);
      }
    }
    await _prefs.setBool(AppConstants.keyViewerPalettesMigrated, true);
  }

  /// The Tabs switches and Minimalist are per viewer since 2026-11-25 (owner:
  /// his wife's profile turned Minimalist on, hid Movies / TV Shows, showed
  /// the Media Hub, and his own profile had it all too). They were one
  /// device-wide setting before: copy it once to every existing viewer so
  /// nobody's tabs change with the update. Main keeps the bare keys; a
  /// profile made later starts with every tab shown.
  static const _viewerTabKeys = [
    AppConstants.keyHideMoviesShows,
    AppConstants.keyHideMovies,
    AppConstants.keyHideShows,
    AppConstants.keyHideLiveTv,
    AppConstants.keyHideSportsTrak,
    AppConstants.keyHideWhatsNew,
    AppConstants.keyHideArchive,
    AppConstants.keyHideRecordings,
    AppConstants.keyHideMultiview,
    AppConstants.keyHideHome,
    AppConstants.keyMinimalist,
    AppConstants.keyMinimalistBefore,
  ];

  Future<void> _migrateViewerTabs() async {
    if (_prefs.getBool(AppConstants.keyViewerTabsMigrated) == true) return;
    for (final viewer in getViewerProfiles()) {
      if (viewer.id == AppConstants.mainViewerId) continue;
      for (final base in _viewerTabKeys) {
        final value = _prefs.get(base);
        final key = _vk(base, viewerId: viewer.id);
        if (value == null || _prefs.containsKey(key)) continue;
        if (value is bool) await _prefs.setBool(key, value);
        if (value is String) await _prefs.setString(key, value);
      }
    }
    await _prefs.setBool(AppConstants.keyViewerTabsMigrated, true);
  }

  Future<Directory> _ensureCacheDir() async {
    final existing = _cacheDir;
    if (existing != null) return existing;
    final base = await getTemporaryDirectory();
    final dir = Directory('${base.path}/nox_cache');
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    _cacheDir = dir;
    return dir;
  }

  // --- Generic on-disk JSON cache -----------------------------------------

  Future<void> writeCacheFile(String name, String content) async {
    final dir = await _ensureCacheDir();
    final file = File('${dir.path}/$name.json');
    try {
      await file.writeAsString(content);
    } on PathNotFoundException {
      // Android can clear the cache folder while the app runs (MIBOX4,
      // LOG-V5ET8S: every recently_played write failed until restart).
      await dir.create(recursive: true);
      await file.writeAsString(content);
    }
  }

  /// Path of a cache file if it exists, for callers that read *and*
  /// decode it on a background isolate. [readCacheFile] reads on the
  /// calling isolate, and `File.readAsString` does its whole UTF-8 decode
  /// there as one uninterrupted task — measured on real hardware as ~43%
  /// of the main thread's time across a cold start, because the big cache
  /// files (live channels, EPG) are tens of MB and channel names full of
  /// non-ASCII (superscript "ᴴᴰ", "ᴿᴬᵂ"...) force the slow two-byte decode
  /// path. With Dart now sharing Android's main thread, a remote key press
  /// that lands during one of those decodes can wait past Android's 5s
  /// input timeout and get the app killed as not responding. Handing the
  /// isolate a path instead also avoids copying the whole decoded string
  /// into it, which `compute(decode, rawString)` did on the main thread too.
  Future<String?> cacheFilePath(String name) async {
    final dir = await _ensureCacheDir();
    final file = File('${dir.path}/$name.json');
    return await file.exists() ? file.path : null;
  }

  /// Where a raw (non-JSON) cache file `<name>.<ext>` lives, next to the
  /// JSON caches, whether it exists yet or not.
  Future<String> rawCachePath(String name, String ext) async =>
      '${(await _ensureCacheDir()).path}/$name.$ext';

  /// Every viewer's Continue Watching history file (`recently_played`,
  /// `recently_played_vp_<id>`, see PlaybackService) by cache name, for
  /// cloud sync.
  Future<Map<String, String>> recentlyPlayedFiles() async {
    final out = <String, String>{};
    try {
      final dir = await _ensureCacheDir();
      await for (final f in dir.list()) {
        final name = f.uri.pathSegments.last;
        if (f is! File || !isRecentlyPlayedFile(name.replaceAll('.json', ''))) {
          continue;
        }
        try {
          out[name.substring(0, name.length - 5)] = await f.readAsString();
        } catch (_) {}
      }
    } catch (_) {
      // No cache folder (cleared meanwhile, or tests): nothing to report;
      // cloud sync reads a missing history as unchanged.
    }
    return out;
  }

  static bool isRecentlyPlayedFile(String name) =>
      RegExp(r'^recently_played(_vp_[A-Za-z0-9_-]+)?$').hasMatch(name);

  Future<String?> readCacheFile(String name) async {
    final dir = await _ensureCacheDir();
    final file = File('${dir.path}/$name.json');
    if (!await file.exists()) return null;
    try {
      return await file.readAsString();
    } catch (_) {
      return null;
    }
  }

  Future<void> deleteCacheFile(String name) async {
    final dir = await _ensureCacheDir();
    final file = File('${dir.path}/$name.json');
    if (await file.exists()) {
      await file.delete();
    }
  }

  // --- Multi-playlist list --------------------------------------------------

  List<PlaylistProfile> getPlaylists() {
    final raw = _prefs.getString(AppConstants.keyPlaylists);
    if (raw == null || raw.isEmpty) return [];
    final decoded = jsonDecode(raw) as List<dynamic>;
    return decoded
        .map((e) => PlaylistProfile.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> setPlaylists(List<PlaylistProfile> playlists) =>
      _prefs.setString(
        AppConstants.keyPlaylists,
        jsonEncode(playlists.map((p) => p.toJson()).toList()),
      );

  bool getMigratedToMultiPlaylist() =>
      _prefs.getBool(AppConstants.keyMigratedToMultiPlaylist) ?? false;
  Future<void> setMigratedToMultiPlaylist(bool value) =>
      _prefs.setBool(AppConstants.keyMigratedToMultiPlaylist, value);

  // --- Legacy single-playlist scalars — read-only, migration use only ------
  // See AppConstants' doc comment on these keys: nothing writes any of these
  // anymore, they only feed PlaylistManager._migrateLegacySinglePlaylist.

  String? getLegacyM3uUrl() => _prefs.getString(AppConstants.keyM3uUrl);
  String? getLegacyEpgUrl() => _prefs.getString(AppConstants.keyEpgUrl);
  String getLegacyPlaylistMode() =>
      _prefs.getString(AppConstants.keyPlaylistMode) ?? 'm3u';
  String? getLegacyXtreamServer() =>
      _prefs.getString(AppConstants.keyXtreamServer);
  String? getLegacyXtreamUsername() =>
      _prefs.getString(AppConstants.keyXtreamUsername);
  String? getLegacyXtreamPassword() =>
      _prefs.getString(AppConstants.keyXtreamPassword);
  bool getLegacyPlaylistEnabled() =>
      _prefs.getBool(AppConstants.keyPlaylistEnabled) ?? true;
  Set<String> getLegacyHiddenGroups() =>
      (_prefs.getStringList(AppConstants.keyHiddenGroups) ?? []).toSet();
  Set<String> getLegacyFavoritedGroups() =>
      (_prefs.getStringList(AppConstants.keyFavoritedGroups) ?? []).toSet();
  int getLegacySyncFrequencyDays() =>
      _prefs.getInt(AppConstants.keySyncFrequencyDays) ??
      AppConstants.defaultSyncFrequencyDays;
  DateTime? getLegacyLastFullSyncAt() {
    final raw = _prefs.getString(AppConstants.keyLastFullSyncAt);
    return raw == null ? null : DateTime.tryParse(raw);
  }

  int getRefreshInterval() {
    final stored = _prefs.getInt(AppConstants.keyRefreshInterval);
    // A pre-database install stored 15-120 min — not an option any more.
    return AppConstants.refreshIntervalOptions.contains(stored)
        ? stored!
        : AppConstants.defaultRefreshIntervalMinutes;
  }

  Future<void> setRefreshInterval(int minutes) =>
      _prefs.setInt(AppConstants.keyRefreshInterval, minutes);

  /// Null/empty means "release-date sorting is off" — `TmdbEnrichmentService`
  /// treats a missing key as a no-op rather than erroring, so a user who
  /// never sets one just never sees that sort option do anything, instead
  /// of a hard failure.
  String? getTmdbApiKey() => _prefs.getString(AppConstants.keyTmdbApiKey);
  Future<void> setTmdbApiKey(String key) =>
      _prefs.setString(AppConstants.keyTmdbApiKey, key);

  /// Settings > Media Hub > Custom posters — see `ArchivePosters`.
  String getArchivePosterPattern() =>
      _prefs.getString(AppConstants.keyArchivePosterPattern) ?? '';
  Future<void> setArchivePosterPattern(String pattern) =>
      _prefs.setString(AppConstants.keyArchivePosterPattern, pattern);

  /// Settings > Playlists & sources > Dispatcharr: the server and its API
  /// key as JSON (`DispatcharrLogin`), '' = not connected. Goes with a
  /// transfer, sync and backups; one without it keeps this device's.
  String getDispatcharr() =>
      _prefs.getString(AppConstants.keyDispatcharr) ?? '';
  Future<void> setDispatcharr(String json) => json.isEmpty
      ? _prefs.remove(AppConstants.keyDispatcharr)
      : _prefs.setString(AppConstants.keyDispatcharr, json);

  /// Settings > Dispatcharr > Sources in the player ([DispatcharrSources]
  /// name), '' = the default. Transfers and syncs, like the sign-in.
  String getDispatcharrSources() =>
      _prefs.getString(AppConstants.keyDispatcharrSources) ?? '';
  Future<void> setDispatcharrSources(String name) =>
      _prefs.setString(AppConstants.keyDispatcharrSources, name);

  /// Settings > Playlists & sources > Tuliprox: the Web UI address, user
  /// name and token as JSON (`TuliproxLogin`), '' = not connected. Goes
  /// with a transfer, sync and backups; one without it keeps this
  /// device's. Each
  /// device refreshes the token itself (hourly while used, `Tuliprox
  /// ._fresh`); a synced newer one arrives at that device's next launch.
  String getTuliprox() => _prefs.getString(AppConstants.keyTuliprox) ?? '';
  Future<void> setTuliprox(String json) => json.isEmpty
      ? _prefs.remove(AppConstants.keyTuliprox)
      : _prefs.setString(AppConstants.keyTuliprox, json);

  /// Tuliprox servers whose Player API a playlist's own login reaches,
  /// found in `player_api.php` (`server_info.player_api_path`): JSON
  /// `{host: base URL}`. Holds no login. Device-only.
  String getTuliproxFound() =>
      _prefs.getString(AppConstants.keyTuliproxFound) ?? '';

  /// Cloud sync's note of where the sync lives (`SyncEngine.homeNote`).
  Future<void> setSyncHome(String note) =>
      _prefs.setString(AppConstants.keySyncHome, note);
  Future<void> setTuliproxFound(String json) => json.isEmpty
      ? _prefs.remove(AppConstants.keyTuliproxFound)
      : _prefs.setString(AppConstants.keyTuliproxFound, json);

  /// The day (YYYY-MM-DD) the "subscription ends soon" card last showed
  /// (`ProviderExpiryOverlay`): once a day at most. Device-only.
  String getProviderExpiryNoticeDay() =>
      _prefs.getString(AppConstants.keyProviderExpiryNoticeDay) ?? '';
  Future<void> setProviderExpiryNoticeDay(String day) =>
      _prefs.setString(AppConstants.keyProviderExpiryNoticeDay, day);

  /// Settings > Playback > Stream badges — see `StreamBadges`.
  /// See [AppConstants.keyMyLiveStyles] (`MyLiveStyles`).
  String getMyLiveStyles() =>
      _prefs.getString(AppConstants.keyMyLiveStyles) ?? '';
  Future<void> setMyLiveStyles(String json) => json.isEmpty
      ? _prefs.remove(AppConstants.keyMyLiveStyles)
      : _prefs.setString(AppConstants.keyMyLiveStyles, json);

  String getStreamBadgesUrl() =>
      _prefs.getString(AppConstants.keyStreamBadgesUrl) ?? '';
  Future<void> setStreamBadgesUrl(String url) =>
      _prefs.setString(AppConstants.keyStreamBadgesUrl, url);
  int getStreamBadgesFetched() =>
      _prefs.getInt(AppConstants.keyStreamBadgesFetched) ?? 0;
  Future<void> setStreamBadgesFetched(int ms) =>
      _prefs.setInt(AppConstants.keyStreamBadgesFetched, ms);
  bool getStreamBadgesOn() =>
      _prefs.getBool(AppConstants.keyStreamBadgesOn) ?? true;
  Future<void> setStreamBadgesOn(bool on) =>
      _prefs.setBool(AppConstants.keyStreamBadgesOn, on);

  /// Settings > Media Hub > Debrid accounts — see `DebridApi`.
  String? getRealDebridToken() =>
      _prefs.getString(AppConstants.keyRealDebridToken);
  Future<void> setRealDebridToken(String token) =>
      _prefs.setString(AppConstants.keyRealDebridToken, token);
  String? getTorBoxKey() => _prefs.getString(AppConstants.keyTorBoxKey);
  Future<void> setTorBoxKey(String key) =>
      _prefs.setString(AppConstants.keyTorBoxKey, key);

  /// Subtitle add-ons, see AddonService. Null = never saved (defaults).
  String? getAddonsJson() => _prefs.getString(AppConstants.keyAddons);
  Future<void> setAddonsJson(String json) =>
      _prefs.setString(AppConstants.keyAddons, json);

  /// Archive tab sources (ArchiveService). Null = never saved (none).
  double getDesktopVolume() =>
      _prefs.getDouble(AppConstants.keyDesktopVolume) ?? 100;
  Future<void> setDesktopVolume(double value) =>
      _prefs.setDouble(AppConstants.keyDesktopVolume, value);

  /// A computer: draw video without the GPU path (Settings > Device fixes >
  /// Software video). Device-only. Off on every platform: the GPU path draws
  /// each frame on the graphics card, the software one on the CPU at
  /// 1920x1080 (see `desktopSoftwareVideo`).
  bool getDesktopSoftwareVideo() =>
      _prefs.getBool('vesper_desktop_software_video') ?? false;
  Future<void> setDesktopSoftwareVideo(bool value) =>
      _prefs.setBool('vesper_desktop_software_video', value);

  bool getDesktopMuted() =>
      _prefs.getBool(AppConstants.keyDesktopMuted) ?? false;
  Future<void> setDesktopMuted(bool value) =>
      _prefs.setBool(AppConstants.keyDesktopMuted, value);

  String? getArchiveFavoritesJson() =>
      _prefs.getString(_vk(AppConstants.keyArchiveFavorites));
  Future<void> setArchiveFavoritesJson(String? json) => json == null
      ? _prefs.remove(_vk(AppConstants.keyArchiveFavorites))
      : _prefs.setString(_vk(AppConstants.keyArchiveFavorites), json);

  String? getArchiveHistoryJson() =>
      _prefs.getString(_vk(AppConstants.keyArchiveHistory));
  Future<void> setArchiveHistoryJson(String? json) => json == null
      ? _prefs.remove(_vk(AppConstants.keyArchiveHistory))
      : _prefs.setString(_vk(AppConstants.keyArchiveHistory), json);

  /// Profile-scoped Media Hub presentation and playback preferences.
  String? getArchiveOptionsJson(String section) =>
      _prefs.getString(_vk('vesper_archive_$section'));
  Future<void> setArchiveOptionsJson(String section, String json) =>
      _prefs.setString(_vk('vesper_archive_$section'), json);

  String? getArchiveRecentSearchesJson() =>
      _prefs.getString(_vk(AppConstants.keyArchiveRecentSearches));
  Future<void> setArchiveRecentSearchesJson(String json) =>
      _prefs.setString(_vk(AppConstants.keyArchiveRecentSearches), json);

  String? getArchiveSourcesJson() =>
      _prefs.getString(AppConstants.keyArchiveSources);
  bool getArchiveCinemetaCatalog() =>
      _prefs.getBool(AppConstants.keyArchiveCinemetaCatalog) ?? true;
  Future<void> setArchiveCinemetaCatalog(bool on) =>
      _prefs.setBool(AppConstants.keyArchiveCinemetaCatalog, on);
  Future<void> setArchiveSourcesJson(String json) =>
      _prefs.setString(AppConstants.keyArchiveSources, json);

  /// Per viewer (see [AppConstants.keyArchiveSourcePrefs]); [viewerId] =
  /// another profile's (a source's Profiles picker), else the one in use.
  String? getArchiveSourcePrefsJson({String? viewerId}) => _prefs.getString(
        _vk(AppConstants.keyArchiveSourcePrefs, viewerId: viewerId),
      );
  Future<void> setArchiveSourcePrefsJson(String json, {String? viewerId}) =>
      _prefs.setString(
        _vk(AppConstants.keyArchiveSourcePrefs, viewerId: viewerId),
        json,
      );

  /// Languages picked from online subtitles (add-on codes like "fre"),
  /// most recent first — the player's Subtitles list offers them directly.
  String? getSeriesSubtitlesJson() =>
      _prefs.getString(_vk(AppConstants.keySeriesSubtitles));
  Future<void> setSeriesSubtitlesJson(String json) =>
      _prefs.setString(_vk(AppConstants.keySeriesSubtitles), json);

  String getPreferredAudioLanguage() =>
      _prefs.getString(_vk(AppConstants.keyPreferredAudioLanguage)) ?? '';
  Future<void> setPreferredAudioLanguage(String value) =>
      _prefs.setString(_vk(AppConstants.keyPreferredAudioLanguage), value);
  String getPreferredSubtitleLanguage() =>
      _prefs.getString(_vk(AppConstants.keyPreferredSubtitleLanguage)) ?? 'off';
  Future<void> setPreferredSubtitleLanguage(String value) =>
      _prefs.setString(_vk(AppConstants.keyPreferredSubtitleLanguage), value);
  String? getAudioTrackChoicesJson() =>
      _prefs.getString(_vk(AppConstants.keyAudioTrackChoices));
  Future<void> setAudioTrackChoicesJson(String value) =>
      _prefs.setString(_vk(AppConstants.keyAudioTrackChoices), value);

  List<String> getOnlineSubtitleLangs() =>
      _prefs.getStringList(AppConstants.keyOnlineSubtitleLangs) ?? const [];
  Future<void> addOnlineSubtitleLang(String lang) {
    final list = [lang, ...getOnlineSubtitleLangs().where((l) => l != lang)];
    return _prefs.setStringList(
      AppConstants.keyOnlineSubtitleLangs,
      list.take(3).toList(),
    );
  }

  /// When "What's New" was last TMDB-enriched — see
  /// `PlaylistManager.refreshWhatsNewTmdbIfDue`'s doc comment. Null means
  /// never (a freshly-added key, or TMDB sorting never used at all).
  DateTime? getWhatsNewTmdbLastRefreshed() {
    final raw = _prefs.getString(AppConstants.keyWhatsNewTmdbLastRefreshed);
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> setWhatsNewTmdbLastRefreshed(DateTime time) => _prefs.setString(
        AppConstants.keyWhatsNewTmdbLastRefreshed,
        time.toIso8601String(),
      );

  /// See `AppConstants.keyWhatsNewVodIds`'s doc comment. Empty (not null)
  /// when never refreshed yet — callers treat that as "nothing curated
  /// yet", same as any other empty list.
  List<String> getWhatsNewVodIds() =>
      _prefs.getStringList(AppConstants.keyWhatsNewVodIds) ?? [];
  Future<void> setWhatsNewVodIds(List<String> ids) =>
      _prefs.setStringList(AppConstants.keyWhatsNewVodIds, ids);

  List<String> getWhatsNewSeriesIds() =>
      _prefs.getStringList(AppConstants.keyWhatsNewSeriesIds) ?? [];
  Future<void> setWhatsNewSeriesIds(List<String> ids) =>
      _prefs.setStringList(AppConstants.keyWhatsNewSeriesIds, ids);

  bool getTime24h() => _prefs.getBool(AppConstants.keyTime24h) ?? true;
  Future<void> setTime24h(bool value) =>
      _prefs.setBool(AppConstants.keyTime24h, value);

  String? getSkippedUpdateVersion() =>
      _prefs.getString(AppConstants.keySkippedUpdateVersion);
  Future<void> setSkippedUpdateVersion(String version) =>
      _prefs.setString(AppConstants.keySkippedUpdateVersion, version);

  /// Check for Updates' Update channel ([AppConstants.keyUpdateChannel]).
  String? getUpdateChannel() => _prefs.getString(AppConstants.keyUpdateChannel);
  Future<void> setUpdateChannel(String channel) =>
      _prefs.setString(AppConstants.keyUpdateChannel, channel);

  /// Apple TV touch surface ([AppConstants.keyAppleTvTouch]).
  String? getAppleTvTouch() => _prefs.getString(AppConstants.keyAppleTvTouch);
  Future<void> setAppleTvTouch(String level) =>
      _prefs.setString(AppConstants.keyAppleTvTouch, level);

  bool getShowClock() => _prefs.getBool(AppConstants.keyShowClock) ?? true;
  Future<void> setShowClock(bool value) =>
      _prefs.setBool(AppConstants.keyShowClock, value);

  bool getPlayerClock() => _prefs.getBool(AppConstants.keyPlayerClock) ?? false;
  Future<void> setPlayerClock(bool value) =>
      _prefs.setBool(AppConstants.keyPlayerClock, value);

  /// "Don't show this again" on the Multiview connections tip.
  bool getMultiviewHideTips() =>
      _prefs.getBool(AppConstants.keyMultiviewHideTips) ?? false;
  Future<void> setMultiviewHideTips(bool value) =>
      _prefs.setBool(AppConstants.keyMultiviewHideTips, value);

  /// Multiview's frame saver (device-only): 'auto' = only when the box can't
  /// decode every screen, 'always', 'off'.
  String getMultiviewFrameSaver() =>
      _prefs.getString(AppConstants.keyMultiviewFrameSaver) ?? 'auto';
  Future<void> setMultiviewFrameSaver(String value) =>
      _prefs.setString(AppConstants.keyMultiviewFrameSaver, value);

  /// Settings > General: open the last live channel fullscreen right after
  /// the splash (Android; Windows always does). Off = the "Hold > to resume"
  /// pill only.
  bool getResumeLastChannelAtStartup() =>
      _prefs.getBool(AppConstants.keyResumeLastChannelAtStartup) ?? true;
  Future<void> setResumeLastChannelAtStartup(bool value) =>
      _prefs.setBool(AppConstants.keyResumeLastChannelAtStartup, value);
  bool getResumeLastChannelInGuide() =>
      _prefs.getBool(AppConstants.keyResumeLastChannelInGuide) ?? false;
  Future<void> setResumeLastChannelInGuide(bool value) =>
      _prefs.setBool(AppConstants.keyResumeLastChannelInGuide, value);
  bool getHideMoviesShows() =>
      _prefs.getBool(_vk(AppConstants.keyHideMoviesShows)) ?? false;
  Future<void> setHideMoviesShows(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideMoviesShows), value);

  /// Navigation switches (per viewer since 2026-11-25), visible by default.
  bool getHideLiveTv() =>
      _prefs.getBool(_vk(AppConstants.keyHideLiveTv)) ?? false;
  Future<void> setHideLiveTv(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideLiveTv), value);
  bool getHideSportsTrak() =>
      _prefs.getBool(_vk(AppConstants.keyHideSportsTrak)) ?? false;
  Future<void> setHideSportsTrak(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideSportsTrak), value);
  bool getSportsOff() => _prefs.getBool(AppConstants.keySportsOff) ?? false;
  Future<void> setSportsOff(bool value) async {
    await _prefs.setBool(AppConstants.keySportsOff, value);
    onSportsNotificationsChanged?.call();
  }

  bool getHideWhatsNew() =>
      _prefs.getBool(_vk(AppConstants.keyHideWhatsNew)) ?? false;
  Future<void> setHideWhatsNew(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideWhatsNew), value);

  /// Separate Movies / TV Shows switches; unset = the old combined one.
  bool getHideMovies() =>
      _prefs.getBool(_vk(AppConstants.keyHideMovies)) ?? getHideMoviesShows();
  Future<void> setHideMovies(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideMovies), value);
  bool getHideShows() =>
      _prefs.getBool(_vk(AppConstants.keyHideShows)) ?? getHideMoviesShows();
  Future<void> setHideShows(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideShows), value);
  bool getVideoFill() => _prefs.getBool(AppConstants.keyVideoFill) ?? false;
  Future<void> setVideoFill(bool value) =>
      _prefs.setBool(AppConstants.keyVideoFill, value);

  /// The player's picture mode (`VideoFit.name`); before it existed, the
  /// Fill switch above (on = crop).
  String getVideoFit() =>
      _prefs.getString(AppConstants.keyVideoFit) ??
      (getVideoFill() ? 'crop' : 'fit');
  Future<void> setVideoFit(String value) async {
    await _prefs.setString(AppConstants.keyVideoFit, value);
    // Older builds (a downgrade) still read the switch.
    await setVideoFill(value != 'fit');
  }

  /// Null = never set by the user (AppPreferences uses the device default).
  bool? getHideVideoOnSports() =>
      _prefs.getBool(AppConstants.keyHideVideoOnSports);
  Future<void> setHideVideoOnSports(bool value) =>
      _prefs.setBool(AppConstants.keyHideVideoOnSports, value);

  Set<String> getReal4kChannels() =>
      (_prefs.getStringList(AppConstants.keyReal4kChannels) ?? const [])
          .toSet();
  Future<void> setReal4kChannels(Set<String> ids) =>
      _prefs.setStringList(AppConstants.keyReal4kChannels, ids.toList());

  /// Expand catalog's last sort for [category] ('vod'/'series'), by name.
  String? getCatalogSort(String category) =>
      _prefs.getString('${AppConstants.keyCatalogSortPrefix}$category');
  Future<void> setCatalogSort(String category, String sort) =>
      _prefs.setString('${AppConstants.keyCatalogSortPrefix}$category', sort);

  String? getArchiveReadyWatch() =>
      _prefs.getString(AppConstants.keyArchiveReadyWatch);
  Future<void> setArchiveReadyWatch(String json) =>
      _prefs.setString(AppConstants.keyArchiveReadyWatch, json);

  bool getLaunchWithProfiles() =>
      _prefs.getBool(AppConstants.keyLaunchWithProfiles) ?? false;
  Future<void> setLaunchWithProfiles(bool value) =>
      _prefs.setBool(AppConstants.keyLaunchWithProfiles, value);

  /// Minutes away before a locked profile asks its PIN again (0 = every
  /// time the app is left), 5 until chosen.
  int getProfileRelockMinutes() =>
      _prefs.getInt(AppConstants.keyProfileRelock) ?? 5;
  Future<void> setProfileRelockMinutes(int minutes) =>
      _prefs.setInt(AppConstants.keyProfileRelock, minutes);

  bool getFastStartup() => _prefs.getBool(AppConstants.keyFastStartup) ?? true;
  bool getAskBeforeExit() =>
      _prefs.getBool(AppConstants.keyAskBeforeExit) ?? false;

  bool getLauncherRows() =>
      _prefs.getBool(AppConstants.keyLauncherRows) ?? true;
  Future<void> setLauncherRows(bool value) =>
      _prefs.setBool(AppConstants.keyLauncherRows, value);
  bool getLauncherLive() =>
      _prefs.getBool(AppConstants.keyLauncherLive) ?? true;
  Future<void> setLauncherLive(bool value) =>
      _prefs.setBool(AppConstants.keyLauncherLive, value);
  String? getLauncherState() => _prefs.getString(AppConstants.keyLauncherState);
  Future<void> setLauncherState(String json) =>
      _prefs.setString(AppConstants.keyLauncherState, json);

  /// Show key (`playlistId:seriesId`) -> {after: episode id, next: the
  /// following episode's channel JSON}. See [AppConstants.keyNextEpisodes].
  Map<String, dynamic> getNextEpisodes() {
    final raw = _prefs.getString(_vk(AppConstants.keyNextEpisodes));
    if (raw == null) return {};
    try {
      final map = jsonDecode(raw);
      return map is Map<String, dynamic> ? map : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> setNextEpisodes(Map<String, dynamic> map) =>
      _prefs.setString(_vk(AppConstants.keyNextEpisodes), jsonEncode(map));

  /// Catch-up places (`CatchupResume`): `liveChannelId|programmeStart` ->
  /// [playhead, programme end, noted] in epoch seconds. Null removes them.
  String? getCatchupPlaces() =>
      _prefs.getString(_vk(AppConstants.keyCatchupPlaces));
  Future<void> setCatchupPlaces(String? json) => json == null
      ? _prefs.remove(_vk(AppConstants.keyCatchupPlaces))
      : _prefs.setString(_vk(AppConstants.keyCatchupPlaces), json);

  /// The key the viewer in use keeps them under (`CatchupResume` reads
  /// again after a profile switch).
  String catchupPlacesKey() => _vk(AppConstants.keyCatchupPlaces);

  /// The guide links the free guides by country made (`FreeGuideFill`).
  String? getFreeGuideLinks() =>
      _prefs.getString(AppConstants.keyFreeGuideLinks);
  Future<void> setFreeGuideLinks(String json) =>
      _prefs.setString(AppConstants.keyFreeGuideLinks, json);
  Future<void> setFastStartup(bool value) =>
      _prefs.setBool(AppConstants.keyFastStartup, value);
  Future<void> setAskBeforeExit(bool value) =>
      _prefs.setBool(AppConstants.keyAskBeforeExit, value);

  bool getBackgroundSync() =>
      _prefs.getBool(AppConstants.keyBackgroundSync) ?? false;
  Future<void> setBackgroundSync(bool value) =>
      _prefs.setBool(AppConstants.keyBackgroundSync, value);

  /// See [AppConstants.keyContentUpdates].
  bool getContentUpdates() =>
      _prefs.getBool(AppConstants.keyContentUpdates) ?? false;
  Future<void> setContentUpdates(bool value) =>
      _prefs.setBool(AppConstants.keyContentUpdates, value);

  /// See [AppConstants.keyAutoStart].
  String getAutoStart() =>
      AutoStart.normalize(_prefs.getString(AppConstants.keyAutoStart));
  Future<void> setAutoStart(String value) =>
      _prefs.setString(AppConstants.keyAutoStart, AutoStart.normalize(value));

  /// See [AppConstants.keyContentUpdatesNextDue]. 0 = check at the next run.
  Future<void> setContentUpdatesNextDue(DateTime? at) => _prefs.setInt(
        AppConstants.keyContentUpdatesNextDue,
        at?.millisecondsSinceEpoch ?? 0,
      );

  String? getLiveGroupSort() => _prefs.getString(AppConstants.keyLiveGroupSort);
  Future<void> setLiveGroupSort(String value) =>
      _prefs.setString(AppConstants.keyLiveGroupSort, value);

  String? getStartSection() => _prefs.getString(AppConstants.keyStartSection);
  bool getStartSectionPending() =>
      _prefs.getBool(AppConstants.keyStartSectionPending) ?? false;
  Future<void> setStartSectionPending(bool value) =>
      _prefs.setBool(AppConstants.keyStartSectionPending, value);
  Future<void> setStartSection(String value) =>
      _prefs.setString(AppConstants.keyStartSection, value);

  double getSubtitleScale() =>
      _prefs.getDouble(AppConstants.keySubtitleScale) ?? 1.0;
  Future<void> setSubtitleScale(double value) =>
      _prefs.setDouble(AppConstants.keySubtitleScale, value);

  String getSubtitleBackground() =>
      _prefs.getString(AppConstants.keySubtitleBackground) ?? 'box';
  Future<void> setSubtitleBackground(String value) =>
      _prefs.setString(AppConstants.keySubtitleBackground, value);
  String getSubtitleColour() =>
      _prefs.getString(AppConstants.keySubtitleColour) ?? 'white';
  Future<void> setSubtitleColour(String value) =>
      _prefs.setString(AppConstants.keySubtitleColour, value);
  String getSubtitleFont() =>
      _prefs.getString(AppConstants.keySubtitleFont) ?? '';
  Future<void> setSubtitleFont(String value) =>
      _prefs.setString(AppConstants.keySubtitleFont, value);

  bool getAudioPassthrough() =>
      _prefs.getBool(AppConstants.keyAudioPassthrough) ?? false;
  Future<void> setAudioPassthrough(bool value) =>
      _prefs.setBool(AppConstants.keyAudioPassthrough, value);

  int getAudioDelayMs() => _prefs.getInt(AppConstants.keyAudioDelayMs) ?? 0;
  Future<void> setAudioDelayMs(int value) =>
      _prefs.setInt(AppConstants.keyAudioDelayMs, value);

  // --- Vesper AI ----------------------------------------------------------

  String? getAiProvider() => _prefs.getString(AppConstants.keyAiProvider);
  String? getAiModel() => _prefs.getString(AppConstants.keyAiModel);
  String? getAiApiKey() => _prefs.getString(AppConstants.keyAiApiKey);
  String? getAiBaseUrl() => _prefs.getString(AppConstants.keyAiBaseUrl);

  /// Saves the Your AI form at once; an empty value removes that key.
  Future<void> setAiConfig({
    required String? provider,
    required String model,
    required String apiKey,
    required String baseUrl,
  }) async {
    Future<void> put(String key, String? v) => v == null || v.trim().isEmpty
        ? _prefs.remove(key)
        : _prefs.setString(key, v.trim());
    await put(AppConstants.keyAiProvider, provider);
    await put(AppConstants.keyAiModel, model);
    await put(AppConstants.keyAiApiKey, apiKey);
    await put(AppConstants.keyAiBaseUrl, baseUrl);
  }

  bool getAiVoiceButton() =>
      _prefs.getBool(AppConstants.keyAiVoiceButton) ?? false;
  Future<void> setAiVoiceButton(bool value) =>
      _prefs.setBool(AppConstants.keyAiVoiceButton, value);

  /// The remote key the user taught Settings > Vesper AI (a Flutter
  /// LogicalKeyboardKey id), or null.
  int? getAiLearnedKey() => _prefs.getInt(AppConstants.keyAiLearnedKey);
  Future<void> setAiLearnedKey(int? keyId) => keyId == null
      ? _prefs.remove(AppConstants.keyAiLearnedKey)
      : _prefs.setInt(AppConstants.keyAiLearnedKey, keyId);

  bool getAiSpeakReplies() =>
      _prefs.getBool(AppConstants.keyAiSpeakReplies) ?? false;
  Future<void> setAiSpeakReplies(bool value) =>
      _prefs.setBool(AppConstants.keyAiSpeakReplies, value);

  String? getAiLinkSecret() => _prefs.getString(AppConstants.keyAiLinkSecret);
  Future<void> setAiLinkSecret(String? secret) => secret == null
      ? _prefs.remove(AppConstants.keyAiLinkSecret)
      : _prefs.setString(AppConstants.keyAiLinkSecret, secret);

  bool getAiLinkEnabled() =>
      _prefs.getBool(AppConstants.keyAiLinkEnabled) ?? false;
  Future<void> setAiLinkEnabled(bool value) =>
      _prefs.setBool(AppConstants.keyAiLinkEnabled, value);

  /// See [AppConstants.keyAiEditorUndo].
  String? getAiEditorUndo() =>
      _prefs.getString(_vk(AppConstants.keyAiEditorUndo));
  Future<void> setAiEditorUndo(String json) =>
      _prefs.setString(_vk(AppConstants.keyAiEditorUndo), json);

  /// See [AppConstants.keyAiGuideUndo].
  String? getAiGuideUndo() => _prefs.getString(AppConstants.keyAiGuideUndo);
  Future<void> setAiGuideUndo(String json) =>
      _prefs.setString(AppConstants.keyAiGuideUndo, json);

  bool getAiConfirmRemotePlay() =>
      _prefs.getBool(AppConstants.keyAiConfirmRemotePlay) ?? true;
  Future<void> setAiConfirmRemotePlay(bool value) =>
      _prefs.setBool(AppConstants.keyAiConfirmRemotePlay, value);

  /// The ✨ Vesper 🎙️ row in the TV menu (and the phone header mic).
  bool getAiShortcut() => _prefs.getBool(AppConstants.keyAiShortcut) ?? true;
  Future<void> setAiShortcut(bool value) =>
      _prefs.setBool(AppConstants.keyAiShortcut, value);

  String? getVesperWatchList() =>
      _prefs.getString(_vk(AppConstants.keyVesperWatchList));
  Future<void> setVesperWatchList(String json) =>
      _prefs.setString(_vk(AppConstants.keyVesperWatchList), json);

  String? getAiPhoneToken() => _prefs.getString(AppConstants.keyAiPhoneToken);
  Future<void> setAiPhoneToken(String token) =>
      _prefs.setString(AppConstants.keyAiPhoneToken, token);

  bool getVideoMediaOverlay() =>
      _prefs.getBool(AppConstants.keyVideoMediaOverlay) ?? false;
  Future<void> setVideoMediaOverlay(bool value) =>
      _prefs.setBool(AppConstants.keyVideoMediaOverlay, value);

  bool getNativeVideoSurface() =>
      _prefs.getBool(AppConstants.keyNativeVideoSurface) ?? true;
  Future<void> setNativeVideoSurface(bool value) =>
      _prefs.setBool(AppConstants.keyNativeVideoSurface, value);

  bool getUiTexture() => _prefs.getBool(AppConstants.keyUiTexture) ?? true;
  Future<void> setUiTexture(bool value) =>
      _prefs.setBool(AppConstants.keyUiTexture, value);

  /// Off by default everywhere. Apple TV was on by default (TestFlight 968):
  /// with the Apple TV's own Match Frame Rate on, every movie closed the app
  /// (GitHub #20; off = they play), cause not found yet: off until a test box
  /// shows the switch works (dev-notes/apple-tv.md, "Match frame rate").
  bool getMatchFrameRate() =>
      _prefs.getBool(AppConstants.keyMatchFrameRate) ?? false;
  Future<void> setMatchFrameRate(bool value) =>
      _prefs.setBool(AppConstants.keyMatchFrameRate, value);
  bool getMatch5060Only() =>
      _prefs.getBool(AppConstants.keyMatch5060Only) ?? false;
  Future<void> setMatch5060Only(bool value) =>
      _prefs.setBool(AppConstants.keyMatch5060Only, value);
  bool getMatchResolution() =>
      _prefs.getBool(AppConstants.keyMatchResolution) ?? false;
  Future<void> setMatchResolution(bool value) =>
      _prefs.setBool(AppConstants.keyMatchResolution, value);

  /// Null = never chosen (auto, see AppPreferences.compatVideo).
  bool? getCompatVideo() => _prefs.getBool(AppConstants.keyCompatVideo);

  String? getDeviceDefaults() =>
      _prefs.getString(AppConstants.keyDeviceDefaults);
  Future<void> setDeviceDefaults(String json) =>
      _prefs.setString(AppConstants.keyDeviceDefaults, json);
  Future<void> setCompatVideo(bool value) =>
      _prefs.setBool(AppConstants.keyCompatVideo, value);

  /// Settings > General > Data pool display (off by default).
  /// On by default since 2026-11-05 (owner); on TV it only opens from the
  /// player's options row (Stream info), never on OK.
  bool getDataPool() => _prefs.getBool(AppConstants.keyDataPool) ?? true;
  Future<void> setDataPool(bool value) =>
      _prefs.setBool(AppConstants.keyDataPool, value);

  /// Settings > Advanced > Data pool overlay (off by default): the ticked
  /// lines (`DataOverlayOptions`) stay in a corner while a stream plays.
  bool getDataOverlay() => _prefs.getBool(AppConstants.keyDataOverlay) ?? false;
  Future<void> setDataOverlay(bool value) =>
      _prefs.setBool(AppConstants.keyDataOverlay, value);
  String? getDataOverlayItems() =>
      _prefs.getString(AppConstants.keyDataOverlayItems);
  Future<void> setDataOverlayItems(String value) =>
      _prefs.setString(AppConstants.keyDataOverlayItems, value);
  String? getDataOverlayCorner() =>
      _prefs.getString(AppConstants.keyDataOverlayCorner);
  Future<void> setDataOverlayCorner(String value) =>
      _prefs.setString(AppConstants.keyDataOverlayCorner, value);
  int? getDataOverlayTransparency() =>
      _prefs.getInt(AppConstants.keyDataOverlayTransparency);
  Future<void> setDataOverlayTransparency(int value) =>
      _prefs.setInt(AppConstants.keyDataOverlayTransparency, value);
  int? getDataOverlaySize() => _prefs.getInt(AppConstants.keyDataOverlaySize);
  Future<void> setDataOverlaySize(int value) =>
      _prefs.setInt(AppConstants.keyDataOverlaySize, value);
  bool getDataOverlayShown() =>
      _prefs.getBool(AppConstants.keyDataOverlayShown) ?? true;
  Future<void> setDataOverlayShown(bool value) =>
      _prefs.setBool(AppConstants.keyDataOverlayShown, value);

  /// Settings > Playback > Catch-up: keep playing past the programme it was
  /// started on (off by default: it stops at the programme's end).
  bool getCatchupKeepPlaying() =>
      _prefs.getBool(AppConstants.keyCatchupKeepPlaying) ?? false;
  Future<void> setCatchupKeepPlaying(bool value) =>
      _prefs.setBool(AppConstants.keyCatchupKeepPlaying, value);

  /// Playlist ids whose Xtream catch-up asks the `.ts` link
  /// (services/catchup_format.dart).
  Set<String> getCatchupTsPlaylists() =>
      (_prefs.getStringList(AppConstants.keyCatchupTsPlaylists) ?? const [])
          .toSet();
  Future<void> setCatchupTsPlaylists(Set<String> ids) => _prefs.setStringList(
        AppConstants.keyCatchupTsPlaylists,
        ids.toList()..sort(),
      );

  bool getSkipSegments() =>
      _prefs.getBool(AppConstants.keySkipSegments) ?? true;
  Future<void> setSkipSegments(bool value) =>
      _prefs.setBool(AppConstants.keySkipSegments, value);

  /// Settings > Playback > Up Next: when the next episode starts by itself.
  /// `early` = 30 s before the end (default, the original behaviour),
  /// `end` = when the episode ends, `off` = never (no countdown either).
  String getUpNextMode() {
    final v = _prefs.getString(AppConstants.keyUpNextMode);
    return v == 'end' || v == 'off' ? v! : 'early';
  }

  Future<void> setUpNextMode(String mode) =>
      _prefs.setString(AppConstants.keyUpNextMode, mode);

  bool getMixFavoritePlaylists() =>
      _prefs.getBool(AppConstants.keyMixFavoritePlaylists) ?? false;
  Future<void> setMixFavoritePlaylists(bool value) =>
      _prefs.setBool(AppConstants.keyMixFavoritePlaylists, value);

  bool getShowGroupCounts() =>
      _prefs.getBool(AppConstants.keyShowGroupCounts) ?? false;
  Future<void> setShowGroupCounts(bool value) =>
      _prefs.setBool(AppConstants.keyShowGroupCounts, value);

  bool getKeepGroupsOpen() =>
      _prefs.getBool(AppConstants.keyKeepGroupsOpen) ?? false;
  Future<void> setKeepGroupsOpen(bool value) =>
      _prefs.setBool(AppConstants.keyKeepGroupsOpen, value);
  bool getGroupsFollowFocus() =>
      _prefs.getBool(AppConstants.keyGroupsFollowFocus) ?? false;
  Future<void> setGroupsFollowFocus(bool value) =>
      _prefs.setBool(AppConstants.keyGroupsFollowFocus, value);
  bool getPreviewBadges() =>
      _prefs.getBool(AppConstants.keyPreviewBadges) ?? true;
  Future<void> setPreviewBadges(bool value) =>
      _prefs.setBool(AppConstants.keyPreviewBadges, value);
  bool getPanelKeepOpen() =>
      _prefs.getBool(AppConstants.keyPanelKeepOpen) ?? false;
  Future<void> setPanelKeepOpen(bool value) =>
      _prefs.setBool(AppConstants.keyPanelKeepOpen, value);
  bool getPanelZapOnMove() =>
      _prefs.getBool(AppConstants.keyPanelZapOnMove) ?? false;
  Future<void> setPanelZapOnMove(bool value) =>
      _prefs.setBool(AppConstants.keyPanelZapOnMove, value);
  bool getHideArchive() =>
      _prefs.getBool(_vk(AppConstants.keyHideArchive)) ?? false;
  Future<void> setHideArchive(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideArchive), value);
  bool getHideRecordings() =>
      _prefs.getBool(_vk(AppConstants.keyHideRecordings)) ?? false;
  Future<void> setHideRecordings(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideRecordings), value);
  bool getHideCatchupGroup() =>
      _prefs.getBool(AppConstants.keyHideCatchupGroup) ?? false;
  Future<void> setHideCatchupGroup(bool value) =>
      _prefs.setBool(AppConstants.keyHideCatchupGroup, value);
  bool getHideHistoryGroup() =>
      _prefs.getBool(_vk(AppConstants.keyHideHistoryGroup)) ?? false;
  Future<void> setHideHistoryGroup(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideHistoryGroup), value);
  bool getHideMultiview() =>
      _prefs.getBool(_vk(AppConstants.keyHideMultiview)) ?? false;
  Future<void> setHideMultiview(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideMultiview), value);
  bool getHideHome() => _prefs.getBool(_vk(AppConstants.keyHideHome)) ?? false;
  Future<void> setHideHome(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideHome), value);
  bool getMinimalist() =>
      _prefs.getBool(_vk(AppConstants.keyMinimalist)) ?? false;
  Future<void> setMinimalist(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyMinimalist), value);
  String? getMinimalistBefore() =>
      _prefs.getString(_vk(AppConstants.keyMinimalistBefore));
  Future<void> setMinimalistBefore(String? json) => json == null
      ? _prefs.remove(_vk(AppConstants.keyMinimalistBefore))
      : _prefs.setString(_vk(AppConstants.keyMinimalistBefore), json);
  Future<void> clearStartSection() =>
      _prefs.remove(AppConstants.keyStartSection);

  /// Settings > General: the "Hold > to resume" reminder pill (Android and
  /// Windows). Off hides only the pill; hold-Right still resumes.
  bool getShowResumePill() =>
      _prefs.getBool(AppConstants.keyShowResumePill) ?? false;
  Future<void> setShowResumePill(bool value) =>
      _prefs.setBool(AppConstants.keyShowResumePill, value);

  /// Hide only the active viewer's Home profiles strip.
  bool getHideProfiles() =>
      _prefs.getBool(_vk(AppConstants.keyHideProfiles)) ?? false;
  Future<void> setHideProfiles(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHideProfiles), value);

  bool getWallpaperOnProfiles({String? viewerId}) =>
      _prefs.getBool(
        _vk(AppConstants.keyWallpaperOnProfiles, viewerId: viewerId),
      ) ??
      false;
  Future<void> setWallpaperOnProfiles(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyWallpaperOnProfiles), value);

  /// Remote buttons ([RemoteButtons]): raw JSON, per viewer, device only.
  String? getRemoteButtons() =>
      _prefs.getString(_vk(AppConstants.keyRemoteButtons));
  Future<void> setRemoteButtons(String? json) => json == null
      ? _prefs.remove(_vk(AppConstants.keyRemoteButtons))
      : _prefs.setString(_vk(AppConstants.keyRemoteButtons), json);
  String? getPlayerArrows() =>
      _prefs.getString(_vk(AppConstants.keyPlayerArrows));
  Future<void> setPlayerArrows(String? json) => json == null
      ? _prefs.remove(_vk(AppConstants.keyPlayerArrows))
      : _prefs.setString(_vk(AppConstants.keyPlayerArrows), json);

  bool getHomeMiniPlayer() =>
      _prefs.getBool(_vk(AppConstants.keyHomeMiniPlayer)) ?? true;
  Future<void> setHomeMiniPlayer(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHomeMiniPlayer), value);

  /// Home's What's New spotlight (Media Hub's, `HubSpotlight`): per viewer,
  /// off by default.
  bool getHomeWhatsNew() =>
      _prefs.getBool(_vk(AppConstants.keyHomeWhatsNew)) ?? false;
  Future<void> setHomeWhatsNew(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHomeWhatsNew), value);

  /// Media Hub's What's New slideshow (`HubSpotlight` at the top of Movies /
  /// TV Shows): per viewer, on by default.
  bool getHubWhatsNew() =>
      _prefs.getBool(_vk(AppConstants.keyHubWhatsNew)) ?? true;
  Future<void> setHubWhatsNew(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyHubWhatsNew), value);

  /// Home page rows for the active viewer (see `HomeRows`).
  List<String>? getHomeRows() =>
      _prefs.getStringList(_vk(AppConstants.keyHomeRows));
  Future<void> setHomeRows(List<String> ids) =>
      _prefs.setStringList(_vk(AppConstants.keyHomeRows), ids);

  /// Settings > Playback > Player bar / Options row transparency, percent;
  /// 15 = the player's menus as they were before the settings.
  int _playerMenuPercent(String key) => (_prefs.getInt(_vk(key)) ??
          _prefs.getInt(_vk(AppConstants.keyPlayerMenuTransparency)) ??
          15)
      .clamp(0, 100);
  int getPlayerBarTransparency() =>
      _playerMenuPercent(AppConstants.keyPlayerBarTransparency);
  Future<void> setPlayerBarTransparency(int value) => _prefs.setInt(
        _vk(AppConstants.keyPlayerBarTransparency),
        value.clamp(0, 100).toInt(),
      );
  int getPlayerOptionsTransparency() =>
      _playerMenuPercent(AppConstants.keyPlayerOptionsTransparency);
  Future<void> setPlayerOptionsTransparency(int value) => _prefs.setInt(
        _vk(AppConstants.keyPlayerOptionsTransparency),
        value.clamp(0, 100).toInt(),
      );

  /// The TV player's options row order (tile ids, see
  /// `ReorderableOptionTiles`); empty = the default order.
  List<String> getPlayerOptionsOrder() =>
      _prefs.getStringList(_vk(AppConstants.keyPlayerOptionsOrder)) ?? const [];
  Future<void> setPlayerOptionsOrder(List<String> ids) =>
      _prefs.setStringList(_vk(AppConstants.keyPlayerOptionsOrder), ids);

  /// Sports tab league ids in display order; null = never chosen (the
  /// screen falls back to its own default set).
  List<String>? getSportsLeagues() =>
      _prefs.getStringList(_vk(AppConstants.keySportsLeagues));
  Future<void> setSportsLeagues(List<String> ids) =>
      _prefs.setStringList(_vk(AppConstants.keySportsLeagues), ids);

  /// Leagues the user added from the bank (League manager), in the order
  /// added. Removing one sends it back to the bank.
  List<String> getSportsAddedLeagues() =>
      _prefs.getStringList(_vk(AppConstants.keySportsAddedLeagues)) ?? const [];
  Future<void> setSportsAddedLeagues(List<String> ids) =>
      _prefs.setStringList(_vk(AppConstants.keySportsAddedLeagues), ids);

  /// The favourite league id (null = none). See
  /// [AppConstants.keySportsFavoriteLeague].
  String? getSportsFavoriteLeague() =>
      _prefs.getString(_vk(AppConstants.keySportsFavoriteLeague));
  Future<void> setSportsFavoriteLeague(String? id) => id == null
      ? _prefs.remove(_vk(AppConstants.keySportsFavoriteLeague))
      : _prefs.setString(_vk(AppConstants.keySportsFavoriteLeague), id);

  bool getSportsPreferQuality() =>
      _prefs.getBool(_vk('vesper_sports_prefer_quality')) ?? true;
  Future<void> setSportsPreferQuality(bool value) =>
      _prefs.setBool(_vk('vesper_sports_prefer_quality'), value);

  /// Settings > Sports Trak > Find games in hidden groups (owner,
  /// 2026-11-25): game matching also looks at the live groups the viewer
  /// hid (`PlaylistManager.sportsChannels`; never on a kids profile). Per
  /// viewer, off.
  bool getSportsSearchHiddenGroups() =>
      _prefs.getBool(_vk('vesper_sports_hidden_groups')) ?? false;
  Future<void> setSportsSearchHiddenGroups(bool value) =>
      _prefs.setBool(_vk('vesper_sports_hidden_groups'), value);

  /// Empty preserves the existing ranking. Per viewer; Backup/Transfer included.
  List<String> getSportsPreferredCountries() =>
      _prefs.getStringList(_vk(AppConstants.keySportsPreferredCountries)) ??
      const [];
  Future<void> setSportsPreferredCountries(List<String> countries) => _prefs
      .setStringList(_vk(AppConstants.keySportsPreferredCountries), countries);
  String? getSportsPreferredPlaylist() =>
      _prefs.getString(_vk(AppConstants.keySportsPreferredPlaylist));
  bool getSportsHideEmptyLeagues() =>
      _prefs.getBool(_vk(AppConstants.keySportsHideEmptyLeagues)) ?? false;
  Future<void> setSportsHideEmptyLeagues(bool value) =>
      _prefs.setBool(_vk(AppConstants.keySportsHideEmptyLeagues), value);

  /// Settings > Sports Trak > Game card size: 'large' (default, the
  /// original cards), 'medium' or 'small', per viewer.
  String getSportsCardSize() {
    final v = _prefs.getString(_vk(AppConstants.keySportsCardSize));
    return v == 'medium' || v == 'small' ? v! : 'large';
  }

  Future<void> setSportsCardSize(String value) =>
      _prefs.setString(_vk(AppConstants.keySportsCardSize), value);

  /// Settings > Sports Trak > Games layout: 'cards' (default) or 'guide'
  /// (opt-in TV guide-style list), per viewer.
  String getSportsLayout() =>
      _prefs.getString(_vk(AppConstants.keySportsLayout)) == 'guide'
          ? 'guide'
          : 'cards';

  Future<void> setSportsLayout(String value) =>
      _prefs.setString(_vk(AppConstants.keySportsLayout), value);

  /// Betting odds on Sports Trak game cards and stats (off by default, per
  /// viewer).
  bool getSportsShowOdds() =>
      !appStoreBuild &&
      (_prefs.getBool(_vk(AppConstants.keySportsShowOdds)) ?? false);
  Future<void> setSportsShowOdds(bool value) =>
      _prefs.setBool(_vk(AppConstants.keySportsShowOdds), value);
  bool getSportsHideRedZone() =>
      _prefs.getBool(_vk(AppConstants.keySportsHideRedZone)) ?? false;
  Future<void> setSportsHideRedZone(bool value) =>
      _prefs.setBool(_vk(AppConstants.keySportsHideRedZone), value);

  /// Play a reminded game on its channel when it starts (per viewer, off).
  bool getSportsAutoPlay() =>
      _prefs.getBool(_vk(AppConstants.keySportsAutoPlay)) ?? false;
  Future<void> setSportsAutoPlay(bool value) =>
      _prefs.setBool(_vk(AppConstants.keySportsAutoPlay), value);
  Future<void> setSportsPreferredPlaylist(String? playlistId) async {
    final key = _vk(AppConstants.keySportsPreferredPlaylist);
    if (playlistId == null) {
      await _prefs.remove(key);
    } else {
      await _prefs.setString(key, playlistId);
    }
  }

  bool getArchiveAutoLargest() =>
      _prefs.getBool(_vk('vesper_archive_auto_largest')) ?? false;
  Future<void> setArchiveAutoLargest(bool value) =>
      _prefs.setBool(_vk('vesper_archive_auto_largest'), value);

  /// Settings > Player > Movies & TV Shows > IPTV copies in Sources: Media
  /// Hub's Sources list also offers the same movie / episode from the
  /// viewer's IPTV playlists (`HubIptvSources`; off by default, per viewer).
  bool getHubIptvSources() =>
      _prefs.getBool(_vk('vesper_hub_iptv_sources')) ?? false;
  Future<void> setHubIptvSources(bool value) =>
      _prefs.setBool(_vk('vesper_hub_iptv_sources'), value);

  /// Sports Trak's league rail shows the names (device-only).
  bool getSportsRailExpanded() =>
      _prefs.getBool('vesper_sports_rail_expanded') ?? false;
  Future<void> setSportsRailExpanded(bool value) =>
      _prefs.setBool('vesper_sports_rail_expanded', value);

  bool getSportsHideScores() =>
      _prefs.getBool(_vk(AppConstants.keySportsHideScores)) ?? false;
  bool getSportsMode() =>
      _prefs.getBool(_vk(AppConstants.keySportsMode)) ?? false;
  Future<void> setSportsMode(bool value) =>
      _prefs.setBool(_vk(AppConstants.keySportsMode), value);
  Future<void> setSportsHideScores(bool value) => _sportsChanged(
        _prefs.setBool(_vk(AppConstants.keySportsHideScores), value),
      );

  /// Raw JSON of the user's game/team -> channel picks; parsed by
  /// `SportsChannelPicks` (null = none yet).
  String? getSportsChannelPicks() =>
      _prefs.getString(_vk(AppConstants.keySportsChannelPicks));
  Future<void> setSportsChannelPicks(String json) =>
      _prefs.setString(_vk(AppConstants.keySportsChannelPicks), json);

  /// Opt-in, per viewer; never persisted with transient score snapshots.
  bool getGoalsAlert() =>
      _prefs.getBool(_vk(AppConstants.keyGoalsAlert)) ?? false;
  Future<void> setGoalsAlert(bool value) =>
      _sportsChanged(_prefs.setBool(_vk(AppConstants.keyGoalsAlert), value));

  /// Seconds the in-app goal popup waits after the score feed reports the
  /// goal (0 = none): an HLS stream runs 20-30 s behind, so the popup
  /// spoiled the goal before it was seen (user report, 2026-11-12). Per viewer.
  int getGoalAlertDelay() =>
      _prefs.getInt(_vk(AppConstants.keyGoalAlertDelay)) ?? 0;
  Future<void> setGoalAlertDelay(int seconds) =>
      _prefs.setInt(_vk(AppConstants.keyGoalAlertDelay), seconds);

  /// Reminder and goal-alert popups without their fill (outline only).
  bool getTransparentPopups() =>
      _prefs.getBool(AppConstants.keyTransparentPopups) ?? false;
  Future<void> setTransparentPopups(bool value) =>
      _prefs.setBool(AppConstants.keyTransparentPopups, value);

  /// My Teams, in follow order, as `leagueId|teamId`.
  List<String> getSportsFollowedTeams() =>
      _prefs.getStringList(_vk(AppConstants.keySportsFollowedTeams)) ??
      const [];
  Future<void> setSportsFollowedTeams(List<String> teams) => _sportsChanged(
        _prefs.setStringList(_vk(AppConstants.keySportsFollowedTeams), teams),
      );

  /// Last Multiview layout: true = 4 screens (2x2), false = 2 stacked.
  bool getMultiviewQuad() =>
      _prefs.getBool(AppConstants.keyMultiviewQuad) ?? false;
  Future<void> setMultiviewQuad(bool value) =>
      _prefs.setBool(AppConstants.keyMultiviewQuad, value);

  /// Multiview's "1 + 3" layout (one big screen, three small); wins over
  /// [getMultiviewQuad] when on.
  bool getMultiviewMain() =>
      _prefs.getBool(AppConstants.keyMultiviewMain) ?? false;
  Future<void> setMultiviewMain(bool value) =>
      _prefs.setBool(AppConstants.keyMultiviewMain, value);

  /// Picture in picture (one full screen, small ones over it on the right).
  bool getMultiviewPip() =>
      _prefs.getBool(AppConstants.keyMultiviewPip) ?? false;
  Future<void> setMultiviewPip(bool value) =>
      _prefs.setBool(AppConstants.keyMultiviewPip, value);

  /// Multiview presets (per viewer): `MultiviewPresets.encode`'s JSON.
  String? getMultiviewPresets() =>
      _prefs.getString(_vk(AppConstants.keyMultiviewPresets));
  Future<void> setMultiviewPresets(String value) =>
      _prefs.setString(_vk(AppConstants.keyMultiviewPresets), value);

  /// Falls back to the first entry (Minimalist) when unset or when the
  /// stored id doesn't match a known palette — no migration attempted from
  /// the old single-seed-color storage, a fresh sensible default is simpler
  /// than trying to map an arbitrary old color onto the closest palette.
  bool getRefinedFinish() =>
      _prefs.getBool(_vk(AppConstants.keyRefinedFinish)) ?? false;
  Future<void> setRefinedFinish(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyRefinedFinish), value);

  String getPaletteId() =>
      _prefs.getString(_vk(AppConstants.keyPaletteId)) ??
      AppConstants.cyberpunkPalettes.first.id;
  Future<void> setPaletteId(String id) =>
      _prefs.setString(_vk(AppConstants.keyPaletteId), id);

  /// 'auto' or 'tv'. A saved 'phone' (the old phone-only home screen,
  /// removed) reads as 'auto'.
  String getLayoutMode() {
    final mode = _prefs.getString(AppConstants.keyLayoutMode) ??
        AppConstants.defaultLayoutMode;
    return mode == 'phone' ? 'auto' : mode;
  }

  Future<void> setLayoutMode(String mode) =>
      _prefs.setString(AppConstants.keyLayoutMode, mode);

  /// 'auto' or a language code ('en', 'fr', 'es', 'it', 'el'). main.dart reads the key directly before `runApp`
  /// (the splash text is already translated), this only writes it.
  Future<void> setLanguage(String value) =>
      _prefs.setString(AppConstants.keyLanguage, value);

  // Guide layout is per viewer (owner, 1.0.57: one profile on the
  // see-through full-screen guide, another on the solid one with the mini
  // player). A viewer that never changed it reads the shared value saved
  // before, so nothing moves until someone flips a setting.
  String? _guideString(String key) =>
      _prefs.getString(_vk(key)) ?? _prefs.getString(key);
  bool? _guideBool(String key) =>
      _prefs.getBool(_vk(key)) ?? _prefs.getBool(key);

  /// 'live' or 'timeline'.
  String getGuideViewMode() =>
      _guideString(AppConstants.keyGuideViewMode) ??
      AppConstants.defaultGuideViewMode;
  Future<void> setGuideViewMode(String mode) =>
      _prefs.setString(_vk(AppConstants.keyGuideViewMode), mode);

  bool getGuideFullVideo() =>
      _guideBool(AppConstants.keyGuideFullVideo) ?? false;
  Future<void> setGuideFullVideo(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyGuideFullVideo), value);

  /// Percentage: 45 preserves the original 55% dark background.
  int getGuideTransparency() =>
      (_prefs.getInt(_vk(AppConstants.keyGuideTransparency)) ??
              _prefs.getInt(AppConstants.keyGuideTransparency) ??
              45)
          .clamp(0, 100)
          .toInt();
  Future<void> setGuideTransparency(int value) => _prefs.setInt(
        _vk(AppConstants.keyGuideTransparency),
        value.clamp(0, 100).toInt(),
      );

  bool getAutoTrailers() =>
      _prefs.getBool(AppConstants.keyAutoTrailers) ?? false;
  Future<void> setAutoTrailers(bool value) =>
      _prefs.setBool(AppConstants.keyAutoTrailers, value);

  /// Media Hub's focused card plays its trailer (device, off by default).
  bool getCardTrailers() =>
      _prefs.getBool(AppConstants.keyCardTrailers) ?? false;
  Future<void> setCardTrailers(bool value) =>
      _prefs.setBool(AppConstants.keyCardTrailers, value);

  bool getGuideExpanded() => _guideBool(AppConstants.keyGuideExpanded) ?? false;
  bool getGuideRowDetails() =>
      _guideBool(AppConstants.keyGuideRowDetails) ?? true;
  Future<void> setGuideRowDetails(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyGuideRowDetails), value);
  bool getGuideChannelNumbers() =>
      _guideBool(AppConstants.keyGuideChannelNumbers) ?? true;
  Future<void> setGuideChannelNumbers(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyGuideChannelNumbers), value);
  bool getGuideTwoLineNames() =>
      _guideBool(AppConstants.keyGuideTwoLineNames) ?? false;
  Future<void> setGuideTwoLineNames(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyGuideTwoLineNames), value);
  Future<void> setGuideExpanded(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyGuideExpanded), value);
  bool getExpandedBrowse() =>
      _prefs.getBool(AppConstants.keyExpandedBrowse) ?? false;
  Future<void> setExpandedBrowse(bool value) =>
      _prefs.setBool(AppConstants.keyExpandedBrowse, value);
  bool getWideCards() => _prefs.getBool(AppConstants.keyWideCards) ?? false;
  Future<void> setWideCards(bool value) =>
      _prefs.setBool(AppConstants.keyWideCards, value);
  bool getGuideCompact() => _guideBool(AppConstants.keyGuideCompact) ?? false;
  Future<void> setGuideCompact(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyGuideCompact), value);
  // New with profiles in place: each viewer's own value only (no fallback
  // to Main's, unlike the guide settings that were shared before).
  bool getCompactUi() =>
      _prefs.getBool(_vk(AppConstants.keyCompactUi)) ?? false;
  Future<void> setCompactUi(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyCompactUi), value);

  /// 'compact', 'normal' or 'large'. Before it existed Compact UI was a
  /// switch: a viewer who turned it on reads 'compact'.
  String getUiSize() {
    final v = _prefs.getString(_vk(AppConstants.keyUiSize));
    if (v == 'compact' || v == 'normal' || v == 'large') return v!;
    return getCompactUi() ? 'compact' : 'normal';
  }

  Future<void> setUiSize(String value) => Future.wait([
        _prefs.setString(_vk(AppConstants.keyUiSize), value),
        // Kept in step so an older build still reads Compact.
        setCompactUi(value == 'compact'),
      ]);

  /// See [AppConstants.keyMainTabs].
  String getMainTabs() {
    final v = _prefs.getString(_vk(AppConstants.keyMainTabs));
    return v == 'pill' || v == 'pill_auto' ? v! : 'column';
  }

  Future<void> setMainTabs(String value) =>
      _prefs.setString(_vk(AppConstants.keyMainTabs), value);

  /// See [AppConstants.keyColumnLines]; '' = the theme's lines.
  String getColumnLines() =>
      _prefs.getString(_vk(AppConstants.keyColumnLines)) ?? '';
  Future<void> setColumnLines(String value) =>
      _prefs.setString(_vk(AppConstants.keyColumnLines), value);

  /// Media Hub rows hidden with their eye (row keys), per viewer.
  Set<String> getHubHiddenRows() =>
      (_prefs.getStringList(_vk(AppConstants.keyHubHiddenRows)) ?? const [])
          .toSet();
  Future<void> setHubHiddenRows(Set<String> keys) =>
      _prefs.setStringList(_vk(AppConstants.keyHubHiddenRows), keys.toList());

  bool getGuideFocusPreview() =>
      _guideBool(AppConstants.keyGuideFocusPreview) ?? false;
  Future<void> setGuideFocusPreview(bool value) =>
      _prefs.setBool(_vk(AppConstants.keyGuideFocusPreview), value);

  // --- Favorites (per viewer, shared across every playlist) -----------------
  // Favorites aren't namespaced by playlist (a favorited channel is just a
  // composite playlistId::rawId already, so there's no collision risk the
  // way group *names* have) but ARE namespaced per viewer — see
  // "Viewer-profile scoping" below.

  Set<String> getFavorites() =>
      (_prefs.getStringList(_vk(AppConstants.keyFavorites)) ?? []).toSet();
  Future<void> setFavorites(Set<String> ids) =>
      _prefs.setStringList(_vk(AppConstants.keyFavorites), ids.toList());

  Set<String> getFavoriteSeries() =>
      (_prefs.getStringList(_vk(AppConstants.keyFavoriteSeries)) ?? []).toSet();
  Future<void> setFavoriteSeries(Set<String> ids) =>
      _prefs.setStringList(_vk(AppConstants.keyFavoriteSeries), ids.toList());

  // --- Hidden / favorited groups (per playlist, per viewer) -----------------
  // Group identity is (playlistId, title), not just title — two different
  // providers can easily have a same-named category. Each playlist gets its
  // own namespaced key rather than one shared Set, so there's no collision;
  // each viewer gets its own copy of that on top, so a restricted viewer's
  // hidden groups are independent of what any other viewer hides.

  Set<String> getHiddenGroups(String playlistId) =>
      (_prefs.getStringList(_vkp(AppConstants.keyHiddenGroups, playlistId)) ??
              [])
          .toSet();
  Future<void> setHiddenGroups(String playlistId, Set<String> groups) =>
      _prefs.setStringList(
        _vkp(AppConstants.keyHiddenGroups, playlistId),
        groups.toList(),
      );

  /// Keyed by `Channel.rawId` (not the composite `id`) — this is already
  /// namespaced per playlist and per viewer via the key suffixes, same as
  /// [getHiddenGroups].
  Set<String> getHiddenChannels(String playlistId) =>
      (_prefs.getStringList(_vkp(AppConstants.keyHiddenChannels, playlistId)) ??
              [])
          .toSet();
  Future<void> setHiddenChannels(String playlistId, Set<String> rawIds) =>
      _prefs.setStringList(
        _vkp(AppConstants.keyHiddenChannels, playlistId),
        rawIds.toList(),
      );

  /// See [AppConstants.keyPlaylistEdits].
  String? getPlaylistEditsJson(String playlistId) =>
      _prefs.getString(_vkp(AppConstants.keyPlaylistEdits, playlistId));
  Future<void> setPlaylistEditsJson(String playlistId, String json) =>
      _prefs.setString(_vkp(AppConstants.keyPlaylistEdits, playlistId), json);

  /// See [AppConstants.keyCopyFallback]. On unless turned off.
  bool getCopyFallback() =>
      _prefs.getBool(AppConstants.keyCopyFallback) ?? true;
  Future<void> setCopyFallback(bool value) =>
      _prefs.setBool(AppConstants.keyCopyFallback, value);

  bool getCrossPlaylistFallback() =>
      _prefs.getBool(AppConstants.keyCrossPlaylistFallback) ?? true;
  Future<void> setCrossPlaylistFallback(bool value) =>
      _prefs.setBool(AppConstants.keyCrossPlaylistFallback, value);

  bool getRecentChannelsGroup() =>
      _prefs.getBool(AppConstants.keyRecentChannelsGroup) ?? false;
  Future<void> setRecentChannelsGroup(bool value) =>
      _prefs.setBool(AppConstants.keyRecentChannelsGroup, value);

  int getLiveBufferMs() => _prefs.getInt(AppConstants.keyLiveBufferMs) ?? 0;
  Future<void> setLiveBufferMs(int ms) =>
      _prefs.setInt(AppConstants.keyLiveBufferMs, ms);

  bool getReadAhead() => _prefs.getBool(AppConstants.keyReadAhead) ?? true;
  Future<void> setReadAhead(bool on) =>
      _prefs.setBool(AppConstants.keyReadAhead, on);

  int getLiveRewindMinutes() =>
      _prefs.getInt(AppConstants.keyLiveRewindMinutes) ?? 30;
  Future<void> setLiveRewindMinutes(int minutes) =>
      _prefs.setInt(AppConstants.keyLiveRewindMinutes, minutes);

  int getSkipSeconds() => _prefs.getInt(AppConstants.keySkipSeconds) ?? 10;
  Future<void> setSkipSeconds(int seconds) =>
      _prefs.setInt(AppConstants.keySkipSeconds, seconds);

  bool getMergePlaylists() =>
      _prefs.getBool(AppConstants.keyMergePlaylists) ?? false;
  Future<void> setMergePlaylists(bool value) =>
      _prefs.setBool(AppConstants.keyMergePlaylists, value);

  /// Keyed by `Channel.rawId` -> the assigned EPG feed's own channel id —
  /// see [AppConstants.keyEpgIdOverrides]'s doc comment. A malformed/
  /// pre-Map value (there isn't one pre-existing, but a corrupt prefs
  /// entry isn't unheard of elsewhere in this file) reads back as empty
  /// rather than throwing.
  Map<String, String> getEpgIdOverrides(String playlistId) {
    final raw = _prefs.getString(
      '${AppConstants.keyEpgIdOverrides}_$playlistId',
    );
    if (raw == null) return {};
    try {
      return (jsonDecode(raw) as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, v as String),
      );
    } catch (_) {
      return {};
    }
  }

  Future<void> setEpgIdOverrides(
    String playlistId,
    Map<String, String> overrides,
  ) =>
      _prefs.setString(
        '${AppConstants.keyEpgIdOverrides}_$playlistId',
        jsonEncode(overrides),
      );

  /// Keyed by `Channel.rawId` -> the linked channel's own (playlistId,
  /// rawId) — see [AppConstants.keyChannelLinks]'s doc comment. Same
  /// "corrupt/missing reads back empty" tolerance as [getEpgIdOverrides].
  Map<String, ChannelLink> getChannelLinks(String playlistId) {
    final raw = _prefs.getString('${AppConstants.keyChannelLinks}_$playlistId');
    if (raw == null) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return decoded.map((k, v) {
        final m = v as Map<String, dynamic>;
        return MapEntry(k, (
          playlistId: m['playlistId'] as String,
          rawId: m['rawId'] as String,
        ));
      });
    } catch (_) {
      return {};
    }
  }

  Future<void> setChannelLinks(
    String playlistId,
    Map<String, ChannelLink> links,
  ) =>
      _prefs.setString(
        '${AppConstants.keyChannelLinks}_$playlistId',
        jsonEncode(
          links.map(
            (k, v) =>
                MapEntry(k, {'playlistId': v.playlistId, 'rawId': v.rawId}),
          ),
        ),
      );

  /// See [AppConstants.keyAutoPairedChannelLinks]'s doc comment.
  Set<String> getAutoPairedChannelLinks(String playlistId) =>
      (_prefs.getStringList(
                '${AppConstants.keyAutoPairedChannelLinks}_$playlistId',
              ) ??
              [])
          .toSet();
  Future<void> setAutoPairedChannelLinks(
    String playlistId,
    Set<String> rawIds,
  ) =>
      _prefs.setStringList(
        '${AppConstants.keyAutoPairedChannelLinks}_$playlistId',
        rawIds.toList(),
      );

  /// See [AppConstants.keyAutoPairedEpgOverrides]'s doc comment.
  Set<String> getAutoPairedEpgOverrides(String playlistId) =>
      (_prefs.getStringList(
                '${AppConstants.keyAutoPairedEpgOverrides}_$playlistId',
              ) ??
              [])
          .toSet();
  Future<void> setAutoPairedEpgOverrides(
    String playlistId,
    Set<String> rawIds,
  ) =>
      _prefs.setStringList(
        '${AppConstants.keyAutoPairedEpgOverrides}_$playlistId',
        rawIds.toList(),
      );

  Set<String> getFavoritedGroups(String playlistId) => (_prefs.getStringList(
            _vkp(AppConstants.keyFavoritedGroups, playlistId),
          ) ??
          [])
      .toSet();
  Future<void> setFavoritedGroups(String playlistId, Set<String> groups) =>
      _prefs.setStringList(
        _vkp(AppConstants.keyFavoritedGroups, playlistId),
        groups.toList(),
      );

  /// See [AppConstants.keyGroupColors]: group title -> colour id, for a
  /// playlist's groups ([scope] = its id) or the viewer's own groups
  /// (`GroupColor.ownScope`).
  Map<String, String> getGroupColors(String scope) {
    final raw = _prefs.getString(_vkp(AppConstants.keyGroupColors, scope));
    if (raw == null || raw.isEmpty) return {};
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return {};
      return {
        for (final e in map.entries)
          if (e.value is String) '${e.key}': e.value as String,
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> setGroupColors(String scope, Map<String, String> colors) {
    final key = _vkp(AppConstants.keyGroupColors, scope);
    return colors.isEmpty
        ? _prefs.remove(key)
        : _prefs.setString(key, jsonEncode(colors));
  }

  /// [type] is 'tv'/'vod'/'series' — see [AppConstants.keyGroupOrder].
  /// Empty = provider order (nothing moved yet).
  List<String> getGroupOrder(String playlistId, String type) =>
      _prefs.getStringList(
        _vkp('${AppConstants.keyGroupOrder}_$type', playlistId),
      ) ??
      [];
  Future<void> setGroupOrder(
    String playlistId,
    String type,
    List<String> titles,
  ) =>
      _prefs.setStringList(
        _vkp('${AppConstants.keyGroupOrder}_$type', playlistId),
        titles,
      );

  /// See [AppConstants.keyHiddenPlaylistGroups]; [category] is
  /// 'tv'/'vod'/'series'.
  Set<String> getHiddenPlaylistGroups(String category) => (_prefs.getStringList(
            _vk('${AppConstants.keyHiddenPlaylistGroups}_$category'),
          ) ??
          const <String>[])
      .toSet();
  Future<void> setHiddenPlaylistGroups(String category, Set<String> ids) =>
      _prefs.setStringList(
        _vk('${AppConstants.keyHiddenPlaylistGroups}_$category'),
        ids.toList(),
      );

  /// Group title → ordered live channel rawIds — see
  /// [AppConstants.keyChannelOrder]. Empty = provider order everywhere.
  Map<String, List<String>> getChannelOrder(String playlistId) {
    final raw = _prefs.getString(
      _vkp(AppConstants.keyChannelOrder, playlistId),
    );
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      return {
        for (final e in decoded.entries)
          e.key: (e.value as List).map((v) => v as String).toList(),
      };
    } catch (_) {
      return {};
    }
  }

  Future<void> setChannelOrder(
    String playlistId,
    Map<String, List<String>> order,
  ) =>
      _prefs.setString(
        _vkp(AppConstants.keyChannelOrder, playlistId),
        jsonEncode(order),
      );

  /// [AppConstants.keyMyGroups]'s raw JSON (parsed by `UserGroups`).
  String? getMyGroups() => _prefs.getString(_vk(AppConstants.keyMyGroups));

  /// Pending game reminders stay on this device and belong to one viewer.
  String? getGameReminders({String? viewerId}) =>
      _prefs.getString(_vk(AppConstants.keyGameReminders, viewerId: viewerId));
  Future<void> setGameReminders(String json, {String? viewerId}) async {
    final viewer = viewerId ?? getActiveViewerId();
    if (persistGameReminders case final save?) {
      await save(viewer, json);
    } else {
      await _prefs.setString(
        _vk(AppConstants.keyGameReminders, viewerId: viewer),
        json,
      );
    }
    onSportsNotificationsChanged?.call();
  }

  /// Programme reminders belong to this viewer and stay on this device.
  String? getProgrammeReminders({String? viewerId}) => _prefs.getString(
        _vk(AppConstants.keyProgrammeReminders, viewerId: viewerId),
      );
  Future<void> setProgrammeReminders(String json, {String? viewerId}) =>
      _prefs.setString(
        _vk(AppConstants.keyProgrammeReminders, viewerId: viewerId),
        json,
      );

  String? getEpisodeAlerts({String? viewerId}) =>
      _prefs.getString(_vk(AppConstants.keyEpisodeAlerts, viewerId: viewerId));
  Future<void> setEpisodeAlerts(String json, {String? viewerId}) => _prefs
      .setString(_vk(AppConstants.keyEpisodeAlerts, viewerId: viewerId), json);

  /// Match score subscriptions belong to this viewer and device, like reminders.
  String? getMatchScoreAlerts({String? viewerId}) => _prefs.getString(
        _vk(AppConstants.keyMatchScoreAlerts, viewerId: viewerId),
      );
  Future<void> setMatchScoreAlerts(String json, {String? viewerId}) =>
      _sportsChanged(
        _prefs.setString(
          _vk(AppConstants.keyMatchScoreAlerts, viewerId: viewerId),
          json,
        ),
      );

  /// Leagues whose every goal alerts this viewer (league ids).
  List<String> getLeagueGoalAlerts({String? viewerId}) =>
      _prefs.getStringList(
        _vk(AppConstants.keyLeagueGoalAlerts, viewerId: viewerId),
      ) ??
      const [];
  Future<void> setLeagueGoalAlerts(List<String> ids, {String? viewerId}) =>
      _sportsChanged(
        _prefs.setStringList(
          _vk(AppConstants.keyLeagueGoalAlerts, viewerId: viewerId),
          ids,
        ),
      );

  String? getSportsChannelLists({String? viewerId}) => _prefs.getString(
        _vk(AppConstants.keySportsChannelLists, viewerId: viewerId),
      );
  Future<void> setSportsChannelLists(String json, {String? viewerId}) =>
      _prefs.setString(
        _vk(AppConstants.keySportsChannelLists, viewerId: viewerId),
        json,
      );
  Future<void> setMyGroups(String json) =>
      _prefs.setString(_vk(AppConstants.keyMyGroups), json);

  /// See [AppConstants.keySavedLiveKeys] (per viewer).
  String? getSavedLiveKeys(String viewerId) =>
      _prefs.getString(_vk(AppConstants.keySavedLiveKeys, viewerId: viewerId));
  Future<void> setSavedLiveKeys(String json, String viewerId) => _prefs
      .setString(_vk(AppConstants.keySavedLiveKeys, viewerId: viewerId), json);

  /// Live Favourites order across playlists (per viewer).
  List<String> getFavoriteLiveOrder() =>
      _prefs.getStringList(_vk(AppConstants.keyFavoriteLiveOrder)) ?? [];
  Future<void> setFavoriteLiveOrder(
    List<String> ids, {
    String? viewerId,
  }) async =>
      _prefs.setStringList(
        _vk(AppConstants.keyFavoriteLiveOrder, viewerId: viewerId),
        ids,
      );

  String? getFavoriteLiveSort() =>
      _prefs.getString(_vk(AppConstants.keyFavoriteLiveSort));
  Future<void> setFavoriteLiveSort(String value, {String? viewerId}) async =>
      _prefs.setString(
        _vk(AppConstants.keyFavoriteLiveSort, viewerId: viewerId),
        value,
      );

  // --- Search history (per viewer) ------------------------------------------

  static const _maxRecentSearches = 10;

  /// Most-recent-first. Shared across Live TV/Movies/TV Shows scopes rather
  /// than kept separate per scope — simpler, and a remembered search is
  /// useful regardless of which scope tab happens to be selected right now.
  List<String> getRecentSearches() =>
      _prefs.getStringList(_vk(AppConstants.keyRecentSearches)) ?? [];

  Future<void> addRecentSearch(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return Future.value();
    final list = getRecentSearches()
        .where((s) => s.toLowerCase() != trimmed.toLowerCase())
        .toList();
    list.insert(0, trimmed);
    if (list.length > _maxRecentSearches)
      list.removeRange(_maxRecentSearches, list.length);
    return _prefs.setStringList(_vk(AppConstants.keyRecentSearches), list);
  }

  Future<void> clearRecentSearches() =>
      _prefs.remove(_vk(AppConstants.keyRecentSearches));

  // --- EPG cache -------------------------------------------------------------
  // The programme data itself lives in `EpgDatabase`. Only the last-updated
  // timestamp stays here.

  DateTime? getEpgLastUpdated() {
    final raw = _prefs.getString(AppConstants.keyEpgLastUpdated);
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> setEpgLastUpdated(DateTime time) =>
      _prefs.setString(AppConstants.keyEpgLastUpdated, time.toIso8601String());

  // --- Full catalog sync (per playlist) -----------------------------------
  // Sync frequency itself lives directly on PlaylistProfile.syncFrequencyDays
  // now (see StorageService.setPlaylists) — only the "when did it last
  // actually run" timestamp needs its own namespaced key here.

  DateTime? getLastFullSyncAt(String playlistId) {
    final raw = _prefs.getString(
      '${AppConstants.keyLastFullSyncAt}_$playlistId',
    );
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> setLastFullSyncAt(String playlistId, DateTime time) =>
      _prefs.setString(
        '${AppConstants.keyLastFullSyncAt}_$playlistId',
        time.toIso8601String(),
      );

  /// When Update Content's one-request list last failed on this playlist's
  /// server: one request per category for a week after (no wasted wait at
  /// every update). Null = never, or it worked since.
  DateTime? getXtreamListFailedAt(String playlistId) {
    final raw = _prefs.getString(
      '${AppConstants.keyXtreamListFailed}_$playlistId',
    );
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> setXtreamListFailedAt(String playlistId, DateTime? time) {
    final key = '${AppConstants.keyXtreamListFailed}_$playlistId';
    return time == null
        ? _prefs.remove(key)
        : _prefs.setString(key, time.toIso8601String());
  }

  // --- Resume playback (per viewer) ---------------------------------------

  String? getLastChannelId() =>
      _prefs.getString(_vk(AppConstants.keyLastChannelId));
  Future<void> setLastChannelId(String id) =>
      _prefs.setString(_vk(AppConstants.keyLastChannelId), id);

  /// The viewer suffix goes at the *end*, after [channelId] — not
  /// immediately after the prefix — so every viewer's position/duration key
  /// still starts with [AppConstants.keyLastPositionPrefix]/
  /// [keyLastDurationPrefix] and [clearCache]'s existing `startsWith` sweep
  /// below keeps catching all of them, not just Main's.
  final Map<String, Map<String, String>> _archiveAliases = {};

  /// Bumped whenever an identity alias is added, so callers can cache
  /// mapped identities (Media Hub favourites) until it changes.
  int archiveIdentityRevision = 0;
  Map<String, String> _aliasesFor(String viewer) =>
      _archiveAliases.putIfAbsent(viewer, () {
        try {
          return Map<String, String>.from(
            jsonDecode(
              _prefs.getString(
                    _vk('vesper_archive_identities', viewerId: viewer),
                  ) ??
                  '{}',
            ) as Map,
          );
        } catch (_) {
          return <String, String>{};
        }
      });
  String _progressId(String id, {String? viewer}) {
    if (!id.startsWith('archive::')) return id;
    final aliases = _aliasesFor(viewer ?? _activeViewerId);
    final seen = <String>{};
    var current = id;
    while (
        aliases.containsKey(current) && seen.add(current) && seen.length < 8) {
      current = aliases[current]!;
    }
    return current;
  }

  String archiveMappedIdentity(String id) => _progressId(id);

  /// Install the alias synchronously so the next build reads the migrated value.
  /// Existing canonical progress wins; every asynchronous write keeps its viewer.
  Future<void> registerArchiveIdentity(String legacy, String canonical) =>
      registerArchiveIdentities({legacy: canonical});

  Future<void> registerArchiveIdentities(Map<String, String> identities) async {
    final viewer = _activeViewerId;
    final aliases = _aliasesFor(viewer);
    final writes = <Future<bool>>[];
    var changed = false;
    String key(String prefix, String id) => _vk('$prefix$id', viewerId: viewer);
    for (final entry in identities.entries) {
      final legacy = entry.key, canonical = entry.value;
      if (aliases[legacy] == canonical || legacy == canonical) continue;
      final previous = _progressId(legacy, viewer: viewer);
      final position = _prefs.getInt(
        key(AppConstants.keyLastPositionPrefix, previous),
      );
      final duration = _prefs.getInt(
        key(AppConstants.keyLastDurationPrefix, previous),
      );
      final fraction = _prefs.getBool(
        key(AppConstants.keyLastPositionPrefix, 'frac:$previous'),
      );
      aliases[legacy] = canonical;
      archiveIdentityRevision++;
      changed = true;
      if (position != null &&
          !_prefs.containsKey(
            key(AppConstants.keyLastPositionPrefix, canonical),
          )) {
        writes.add(
          _prefs.setInt(
            key(AppConstants.keyLastPositionPrefix, canonical),
            position,
          ),
        );
        if (duration != null) {
          writes.add(
            _prefs.setInt(
              key(AppConstants.keyLastDurationPrefix, canonical),
              duration,
            ),
          );
        }
        if (fraction == true) {
          writes.add(
            _prefs.setBool(
              key(AppConstants.keyLastPositionPrefix, 'frac:$canonical'),
              true,
            ),
          );
        }
      }
      final resumeKey = _vk(
        'vesper_archive_resume_source_$canonical',
        viewerId: viewer,
      );
      final choice = _prefs.getString(
        _vk('vesper_archive_resume_source_$previous', viewerId: viewer),
      );
      if (choice != null && !_prefs.containsKey(resumeKey)) {
        writes.add(_prefs.setString(resumeKey, choice));
      }
    }
    if (changed) {
      writes.add(
        _prefs.setString(
          _vk('vesper_archive_identities', viewerId: viewer),
          jsonEncode(aliases),
        ),
      );
    }
    await Future.wait(writes);
  }

  String _positionKey(String channelId) =>
      _vk('${AppConstants.keyLastPositionPrefix}${_progressId(channelId)}');
  String _durationKey(String channelId) =>
      _vk('${AppConstants.keyLastDurationPrefix}${_progressId(channelId)}');

  /// Fingerprints only: never persist expiring add-on/CDN links here.
  String? getArchiveResumeSource(
    String channelId, {
    String? viewerId,
  }) =>
      _prefs.getString(
        _vk(
          'vesper_archive_resume_source_${_progressId(channelId, viewer: viewerId)}',
          viewerId: viewerId,
        ),
      );
  Future<void> setArchiveResumeSource(
    String channelId,
    String json, {
    String? viewerId,
  }) =>
      _prefs.setString(
        _vk(
          'vesper_archive_resume_source_${_progressId(channelId, viewer: viewerId)}',
          viewerId: viewerId,
        ),
        json,
      );

  int getLastPosition(String channelId) =>
      _prefs.getInt(_positionKey(channelId)) ?? 0;
  Future<void> setLastPosition(String channelId, int milliseconds) =>
      _prefs.setInt(_positionKey(channelId), milliseconds);

  int getLastDuration(String channelId) =>
      _prefs.getInt(_durationKey(channelId)) ?? 0;

  /// A resume point known only as a fraction (Trakt/Simkl paused at 42 %,
  /// the title never played here so its length is unknown): saved as
  /// position/duration on a 1,000,000 scale, so progress bars and "resume"
  /// read it as is, plus a flag so the player converts it to a real time
  /// once the duration is known ([PlaybackService.play]). Its key starts
  /// with the position prefix, so clearing history sweeps it too.
  static const resumeFractionScale = 1000000;
  String _fractionKey(String channelId) => _vk(
        '${AppConstants.keyLastPositionPrefix}frac:${_progressId(channelId)}',
      );

  Future<void> setResumeFraction(String channelId, double fraction) async {
    await _prefs.setBool(_fractionKey(channelId), true);
    await setLastDuration(channelId, resumeFractionScale);
    await setLastPosition(
      channelId,
      (fraction.clamp(0.0, 1.0) * resumeFractionScale).round(),
    );
  }

  bool isResumeFraction(String channelId) =>
      _prefs.getBool(_fractionKey(channelId)) ?? false;

  Future<void> clearResumeFraction(String channelId) =>
      _prefs.remove(_fractionKey(channelId));
  Future<void> setLastDuration(String channelId, int milliseconds) =>
      _prefs.setInt(_durationKey(channelId), milliseconds);

  /// Fraction watched (0.0-1.0), or null when there's nothing to compute
  /// one from — no saved position, or duration was never recorded (e.g.
  /// playback never got far enough to report one).
  double? getWatchedFraction(String channelId) {
    final duration = getLastDuration(channelId);
    final position = getLastPosition(channelId);
    if (duration <= 0 || position <= 0) return null;
    return (position / duration).clamp(0.0, 1.0);
  }

  /// True once far enough into playback to call it done — not exactly 100%,
  /// since end credits/a few trailing seconds are routinely never watched.
  bool isFullyWatched(String channelId) {
    final fraction = getWatchedFraction(channelId);
    return fraction != null && fraction >= 0.95;
  }

  /// The active viewer's saved positions/durations — the movie/episode
  /// progress bars and Continue Watching resume points (Settings > General
  /// "Clear Movies & TV Shows history"). Other viewers' keys are untouched:
  /// Main's are the bare keys (no viewer suffix), everyone else's end with
  /// their own suffix (see [_vk]).
  Future<void> clearPlaybackPositions() async {
    final ownSuffix = '${AppConstants.viewerKeySuffix}$_activeViewerId';
    final isMain = _activeViewerId == AppConstants.mainViewerId;
    final keys = _prefs
        .getKeys()
        .where(
          (k) =>
              (k.startsWith(AppConstants.keyLastPositionPrefix) ||
                  k.startsWith(AppConstants.keyLastDurationPrefix)) &&
              (isMain
                  ? !k.contains(AppConstants.viewerKeySuffix)
                  : k.endsWith(ownSuffix)),
        )
        .toList();
    for (final key in keys) {
      await _prefs.remove(key);
    }
  }

  /// Clears EPG cache, the entire on-disk playlist/catalog cache (including
  /// the per-category files — there's one per VOD/series category, named
  /// dynamically by category id, so wiping the whole directory is simpler
  /// and more thorough than trying to enumerate them), and saved playback
  /// positions. Playlist/EPG source settings, favorites, and hidden-group
  /// choices are left untouched.
  // --- Device transfer (Settings > Transfer to another device) -----------

  /// The pending internet transfer's raw JSON (`AppConstants.keyCloudTransfer`).
  String? getCloudTransfer() => _prefs.getString(AppConstants.keyCloudTransfer);
  Future<void> setCloudTransfer(String? json) => json == null
      ? _prefs.remove(AppConstants.keyCloudTransfer)
      : _prefs.setString(AppConstants.keyCloudTransfer, json);

  /// Keys that describe *this device* or a cache, never the user's setup:
  /// left out of a transfer and kept as-is on the receiving device.
  static const _transferSkipExact = {
    AppConstants.keyEpgCache,
    AppConstants.keyEpgLastUpdated,
    AppConstants.keyLayoutMode,
    AppConstants.keyWindowsWindowed,
    AppConstants.keyWindowsBounds,
    AppConstants.keyDesktopVolume,
    AppConstants.keyDesktopMuted,
    AppConstants.keyHideVideoOnSports,
    AppConstants.keyCompatVideo,
    AppConstants.keyDeviceDefaults,
    AppConstants.keyAudioPassthrough,
    AppConstants.keyAudioDelayMs,
    AppConstants.keyVideoMediaOverlay,
    AppConstants.keyNativeVideoSurface,
    AppConstants.keyUiTexture,
    AppConstants.keyMatchFrameRate,
    AppConstants.keyMatch5060Only,
    AppConstants.keyMatchResolution,
    AppConstants.keyStartSectionPending,
    AppConstants.keyFastStartup,
    AppConstants.keyLauncherState,
    AppConstants.keyPlaylistEnabled,
    AppConstants.keyPinFailCount,
    AppConstants.keyPinLockedUntil,
    AppConstants.keyFavoritesDbReconciled,
    AppConstants.keyWhatsNewTmdbLastRefreshed,
    AppConstants.keyWhatsNewVodIds,
    AppConstants.keyWhatsNewSeriesIds,
    AppConstants.keyCloudTransfer,
    AppConstants.keySplashGreeting,
    AppConstants.keySkippedUpdateVersion,
    AppConstants.keyUpdateChannel,
    AppConstants.keyAppleTvTouch,
    AppConstants.keyArchiveReadyWatch,
    AppConstants.keyContentUpdates,
    AppConstants.keyContentUpdatesNextDue,
    // This box's own start (Open by itself).
    AppConstants.keyAutoStart,
    // Which links the free guides made here (their own device's record).
    AppConstants.keyFreeGuideLinks,
    // Not the Dispatcharr / Tuliprox sign-ins: Transfer and sync carry them,
    // encrypted like the playlists' passwords (owner, 2026-11-20).
  };

  /// Prefix-matched skips: the per-playlist full-sync timestamps (a copied
  /// one would tell the new, empty device its catalog is fresh), and transient
  /// device-local game reminders (restoring them could replay old alerts),
  /// and the goal-alert service's own checkpoint: rewritten every few
  /// minutes during games, it made every 5-minute cloud sync upload the
  /// whole 325 KB snapshot, and each upload froze the remote ~1 s (owner's
  /// Formuler, LOG-9CQQJ4).
  static const _transferSkipPrefixes = [
    AppConstants.keyLastFullSyncAt,
    AppConstants.keyXtreamListFailed,
    AppConstants.keyGameReminders,
    AppConstants.keyProgrammeReminders,
    AppConstants.keyMatchScoreAlerts,
    _goalPhoneCheckpoint,
    AppConstants.keyAiDevicePrefix,
    AppConstants.keySportsDbRounds,
    AppConstants.keyNextEpisodes,
    // Rewritten every 15 s while catch-up plays (CatchupResume).
    AppConstants.keyCatchupPlaces,
    // Every viewer's copy: the wallpaper file itself never transfers.
    AppConstants.keyWallpaperOnProfiles,
    // Synced only ([_syncable]): which server THIS sync lives on.
    AppConstants.keySyncHome,
  ];

  static const _goalPhoneCheckpoint = 'vesper_goal_phone_checkpoint';

  /// Device-only but kept by a backup (it goes back onto the same device):
  /// the remote's buttons differ from one device to the next, and so does
  /// the network the faster downloads were tried on.
  static const _transferOnlySkipPrefixes = [
    AppConstants.keyRemoteButtons,
    AppConstants.keyPlayerArrows,
    AppConstants.keyReadAhead,
    // The room for the copy differs from one device to the next.
    AppConstants.keyLiveRewindMinutes,
    // What this box's graphics can draw.
    AppConstants.keyAppleTvRender1080,
  ];

  static bool _transferable(String key) =>
      !_transferSkipExact.contains(key) &&
      !_transferSkipPrefixes.any(key.startsWith) &&
      !_transferOnlySkipPrefixes.any(key.startsWith);

  /// A backup goes back onto the same device, so unlike a transfer it keeps
  /// the device settings (layout, picture fit, enabled playlists, window
  /// size) — only caches and lock/sync state stay out.
  static const _backupSkipExact = {
    AppConstants.keyEpgCache,
    AppConstants.keyEpgLastUpdated,
    AppConstants.keyPinFailCount,
    AppConstants.keyPinLockedUntil,
    AppConstants.keyWhatsNewTmdbLastRefreshed,
    AppConstants.keyWhatsNewVodIds,
    AppConstants.keyWhatsNewSeriesIds,
    AppConstants.keyCloudTransfer,
    AppConstants.keyLastAutoBackup,
    AppConstants.keyContentUpdatesNextDue,
    // Not the Dispatcharr / Tuliprox sign-ins (owner, 2026-11-20: backups
    // already hold the playlists' passwords).
  };

  static bool _backupable(String key) =>
      !_backupSkipExact.contains(key) &&
      !_transferSkipPrefixes.any(key.startsWith);

  /// Server sign-ins a backup or transfer without one leaves as they are:
  /// backups made before 2026-11-20 and transfers from older versions
  /// never carried them, and restoring one shouldn't sign this device out.
  static const _signInKeys = {
    AppConstants.keyDispatcharr,
    AppConstants.keyTuliprox,
  };

  static bool Function(String key) _keepSignInsUnless(
    Map<String, Object?> values,
  ) =>
      (key) => _signInKeys.contains(key) && !values.containsKey(key);

  /// Everything [_backupable] in the same type-tagged form as
  /// [exportForTransfer] — see `BackupService`.
  Map<String, Object> exportForBackup() => _exportWhere(_backupable);

  /// Replaces the setup with a backup from [exportForBackup] (or an older
  /// one); the app must restart afterwards, as after a transfer.
  Future<void> importForBackup(Map<String, Object?> values) =>
      _importWhere(values, _backupable, keep: _keepSignInsUnless(values));

  Map<String, Object> _exportWhere(
    bool Function(String key) include, {
    bool Function(String key)? skip,
  }) {
    final out = <String, Object>{};
    for (final key in _prefs.getKeys()) {
      if (!include(key) || (skip?.call(key) ?? false)) continue;
      final v = _prefs.get(key);
      final tagged = switch (v) {
        String s => {'t': 's', 'v': s},
        bool b => {'t': 'b', 'v': b},
        int i => {'t': 'i', 'v': i},
        double x => {'t': 'd', 'v': x},
        // macOS / iOS / Windows / Linux hand a stored list back as
        // List<Object?> after a restart (only Android casts it): a
        // `List<String>` match dropped every list from sync, Transfer
        // and backups, and the Mac then synced "no favourites" to
        // every device (LOG-SHHSZH + LOG-2AJK8E, 2026-11-24).
        List l => {
            't': 'l',
            'v': [for (final x in l) '$x'],
          },
        _ => null,
      };
      if (tagged != null) out[key] = tagged;
    }
    return out;
  }

  /// Removes every [include] key not [keep]-protected, then writes
  /// [values]' [include] keys back with their tagged types.
  Future<void> _importWhere(
    Map<String, Object?> values,
    bool Function(String key) include, {
    bool Function(String key)? keep,
  }) async {
    final previous = getViewerProfiles();
    for (final key in _prefs.getKeys().toList()) {
      if (keep?.call(key) ?? false) continue;
      if (include(key)) await _prefs.remove(key);
    }
    for (final entry in values.entries) {
      if (entry.key == 'vesper_profile_photos' ||
          entry.key == 'vesper_imported_playlists' ||
          entry.key == _historyFilesKey ||
          entry.key == _recordingSettingsKey) {
        continue;
      }
      if (!include(entry.key)) continue;
      if (entry.key == _transferArchiveExcluded) continue;
      if (keep?.call(entry.key) ?? false) continue;
      final tagged = entry.value;
      if (tagged is! Map) continue;
      final v = tagged['v'];
      switch (tagged['t']) {
        case 's' when v is String:
          await _prefs.setString(entry.key, v);
        case 'b' when v is bool:
          await _prefs.setBool(entry.key, v);
        case 'i' when v is int:
          await _prefs.setInt(entry.key, v);
        case 'd' when v is num:
          await _prefs.setDouble(entry.key, v.toDouble());
        case 'l' when v is List:
          await _prefs.setStringList(entry.key, [
            for (final s in v)
              if (s is String) s,
          ]);
      }
    }
    final history = values[_historyFilesKey];
    if (history is Map) {
      for (final e in history.entries) {
        final name = e.key, text = e.value;
        if (name is String && text is String && isRecentlyPlayedFile(name)) {
          await writeCacheFile(name, text);
        }
      }
    }
    if (values[_recordingSettingsKey] case final Map r) {
      await _restoreRecordingSettings(r);
    }
    final snapshots = values['vesper_imported_playlists'];
    if (snapshots is Map && snapshots.isNotEmpty) {
      await setPlaylists(
        await localPlaylists.restore(getPlaylists(), snapshots),
      );
    }
    final photoIds = {
      ...previous.where((p) => p.photoVersion > 0).map((p) => p.id),
      ...getViewerProfiles().where((p) => p.photoVersion > 0).map((p) => p.id),
    };
    if (photoIds.isNotEmpty) {
      final photos = values['vesper_profile_photos'];
      await profilePhotos.restore(
        photos is Map ? photos : {},
        photoIds.where(ProfilePhotos.validId),
      );
    }
  }

  /// Settings > Backup & restore: automatic backup (off by default), how
  /// many days apart (weekly unless changed) and when the last one ran
  /// (device-only, never in a backup).
  bool getAutoBackup() => _prefs.getBool(AppConstants.keyAutoBackup) ?? false;
  Future<void> setAutoBackup(bool value) =>
      _prefs.setBool(AppConstants.keyAutoBackup, value);
  int getAutoBackupDays() {
    final d = _prefs.getInt(AppConstants.keyAutoBackupDays);
    return d == null || d < 1 || d > 90 ? 7 : d;
  }

  Future<void> setAutoBackupDays(int days) =>
      _prefs.setInt(AppConstants.keyAutoBackupDays, days);

  /// Also save to iCloud (Apple devices; off by default, never synced).
  bool getBackupToICloud() =>
      _prefs.getBool(AppConstants.keyBackupICloud) ?? false;
  Future<void> setBackupToICloud(bool value) =>
      _prefs.setBool(AppConstants.keyBackupICloud, value);
  DateTime? getLastAutoBackup() {
    final ms = _prefs.getInt(AppConstants.keyLastAutoBackup);
    return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
  }

  Future<void> setLastAutoBackup(DateTime when) => _prefs.setInt(
        AppConstants.keyLastAutoBackup,
        when.millisecondsSinceEpoch,
      );

  /// The Archive tab's data: its sources, plus the watch progress of its
  /// titles (position/duration keys of `archive::arc_…` channel ids — see
  /// `ArchiveService.channelId`). Its catalog cache is a separate database
  /// and never transfers.
  static bool _isArchiveKey(String key) =>
      key == AppConstants.keyArchiveCinemetaCatalog ||
      key == AppConstants.keyArchiveSources ||
      key.startsWith('vesper_archive_') ||
      key.startsWith(AppConstants.keyArchiveHistory) ||
      key.startsWith(AppConstants.keyArchiveFavorites) ||
      key.startsWith(AppConstants.keyArchiveRecentSearches) ||
      key.contains('archive::arc_');

  /// Present in a payload sent without the Archive tab's data: the
  /// receiving device then keeps its own instead of losing it.
  static const _transferArchiveExcluded = 'vesper_transfer_archive_excluded';

  /// Everything the user set up — playlists, every viewer's favorites,
  /// hidden groups, progress, history, Sports, settings — as a
  /// type-tagged map (`{"t": "s"|"b"|"i"|"d"|"l", "v": ...}` per key) that
  /// [importForTransfer] restores exactly. Catalog/EPG caches aren't in
  /// here: the receiving device downloads them from the provider.
  ///
  /// [includeArchive] false (Transfer > "Include Archive tab data" off)
  /// leaves out [_isArchiveKey] keys and marks the payload so the receiver
  /// keeps its own Archive data.
  Map<String, Object> exportForTransfer({bool includeArchive = true}) => {
        if (!includeArchive) _transferArchiveExcluded: {'t': 'b', 'v': true},
        ..._exportWhere(_transferable,
            skip: includeArchive ? null : _isArchiveKey),
      };

  /// Replaces this device's setup with [values] from [exportForTransfer].
  /// Device-only keys ([_transferable] = false) are kept; everything else
  /// is removed first so nothing from the old setup lingers. The app must
  /// restart afterwards — services hold the old state in memory.
  Future<void> importForTransfer(Map<String, Object?> values) {
    final keepSignIns = _keepSignInsUnless(values);
    final archive = values.containsKey(_transferArchiveExcluded);
    return _importWhere(
      values,
      _transferable,
      keep: (key) => keepSignIns(key) || (archive && _isArchiveKey(key)),
    );
  }

  /// Kept per device even when syncing, on top of what Transfer leaves
  /// out: each box has its own current viewer and its own backup timer.
  /// The viewer's own choices below go with a transfer / backup (a new box
  /// should start like the old one: owner, 2026-11-12, Open on Home and
  /// Who's watching were missing) but never sync, so two boxes in sync
  /// don't keep changing each other's start page or picture.
  static const _syncSkipExact = {
    AppConstants.keyActiveViewerId,
    AppConstants.keyAutoBackup,
    AppConstants.keyAutoBackupDays,
    AppConstants.keyLastAutoBackup,
    AppConstants.keyBackupICloud,
    AppConstants.keyVideoFill,
    AppConstants.keyVideoFit,
    AppConstants.keyAutoTrailers,
    AppConstants.keyCardTrailers,
    AppConstants.keySubtitleScale,
    AppConstants.keySubtitleBackground,
    AppConstants.keySubtitleColour,
    AppConstants.keySubtitleFont,
    AppConstants.keyLiveGroupSort,
    AppConstants.keyStartSection,
    AppConstants.keyLauncherRows,
    AppConstants.keyLauncherLive,
    AppConstants.keyBackgroundSync,
    AppConstants.keyLaunchWithProfiles,
    AppConstants.keyProfileRelock,
    // Each box's own diagnosis: two boxes in sync keep their own overlay.
    AppConstants.keyDataOverlay,
    AppConstants.keyDataOverlayItems,
    AppConstants.keyDataOverlayCorner,
    AppConstants.keyDataOverlayTransparency,
    AppConstants.keyDataOverlaySize,
    AppConstants.keyDataOverlayShown,
  };

  static bool _syncable(String key) =>
      key == AppConstants.keySyncHome ||
      (_transferable(key) && !_syncSkipExact.contains(key));

  /// Keys cloud sync may write while the app runs: the ones
  /// `PlaylistManager.applyActiveViewer` / `PlaybackService.reloadForViewer`
  /// / `AppPreferences.reloadPaletteForViewer` re-read (plus watch
  /// positions, read when a title starts). Everything else (playlists,
  /// Media Hub, settings) lives in services that keep their own copy and
  /// would save it back over a pulled change, so it waits for the sync
  /// before the services load (`SyncState.deferred`). Prefixes also match
  /// the per-viewer/per-playlist suffixed forms.
  static bool isLiveSyncKey(String key) =>
      _liveSyncPrefixes.any(key.startsWith);

  static const _liveSyncPrefixes = [
    AppConstants.keyFavorites,
    AppConstants.keyFavoriteSeries,
    AppConstants.keyFavoritedGroups,
    AppConstants.keyGroupColors,
    AppConstants.keyFavoriteLiveOrder,
    AppConstants.keyFavoriteLiveSort,
    AppConstants.keyMyGroups,
    AppConstants.keyHiddenGroups,
    AppConstants.keyShownGroups,
    AppConstants.keyHiddenChannels,
    AppConstants.keyHiddenPlaylistGroups,
    AppConstants.keyLastPositionPrefix,
    AppConstants.keyLastDurationPrefix,
    AppConstants.keyPaletteId,
    // Read from storage on every use (ArchiveService._historyEntries).
    AppConstants.keyArchiveHistory,
    // Read when Multiview's Presets menu opens.
    AppConstants.keyMultiviewPresets,
    // Read by the sync engine itself (SyncEngine.movedElsewhere).
    AppConstants.keySyncHome,
  ];

  /// Cloud sync's view of the setup (`SyncData`, cloud_sync.dart): the
  /// [exportForTransfer] form, minus [_syncSkipExact].
  Map<String, Object?> exportForSync() => _exportWhere(_syncable);

  /// Writes values merged in from other devices ([exportForSync] form) and
  /// removes [removed] keys; device-only keys are never touched.
  Future<void> applySyncChanges(
    Map<String, Object?> changed,
    Set<String> removed,
  ) async {
    final before = getViewerProfiles();
    // All at once: each write updates the in-memory copy at once and Android
    // saves the queued ones together. One at a time, each waited for its
    // own save of the whole settings file: 213 settings after a join took
    // 2 s of the phone's launch (Xiaomi 17 Pro Max, 2026-11-20).
    final writes = <Future<bool>>[
      for (final key in removed)
        if (_syncable(key)) _prefs.remove(key),
    ];
    for (final entry in changed.entries) {
      if (!_syncable(entry.key)) continue;
      final tagged = entry.value;
      if (tagged is! Map) continue;
      final v = tagged['v'];
      final write = switch (tagged['t']) {
        's' when v is String => _prefs.setString(entry.key, v),
        'b' when v is bool => _prefs.setBool(entry.key, v),
        'i' when v is int => _prefs.setInt(entry.key, v),
        'd' when v is num => _prefs.setDouble(entry.key, v.toDouble()),
        'l' when v is List => _prefs.setStringList(entry.key, [
            for (final s in v)
              if (s is String) s,
          ]),
        _ => null,
      };
      if (write != null) writes.add(write);
    }
    await Future.wait(writes);
    await _followActiveViewer(before);
  }

  /// The current viewer is device-only, so a join that gave its profile the
  /// synced id would leave it pointing at nothing (= Main at the next launch,
  /// even on a kids' box). Follow it to the one new profile with its name.
  Future<void> _followActiveViewer(List<ViewerProfile> before) async {
    final now = getViewerProfiles();
    if (now.any((p) => p.id == _activeViewerId)) return;
    final old = before.where((p) => p.id == _activeViewerId).firstOrNull;
    if (old == null) return;
    final known = {for (final p in before) p.id};
    final name = syncProfileNameKey(old.name);
    final target = now
        .where(
          (p) => !known.contains(p.id) && syncProfileNameKey(p.name) == name,
        )
        .toList();
    if (target.length == 1) await setActiveViewerId(target.single.id);
  }

  Future<void> clearCache() async {
    await _prefs.remove(AppConstants.keyEpgCache);
    await _prefs.remove(AppConstants.keyEpgLastUpdated);
    await _prefs.remove(AppConstants.keyLastFullSyncAt);
    final positionKeys = _prefs
        .getKeys()
        .where(
          (k) =>
              k.startsWith(AppConstants.keyLastPositionPrefix) ||
              k.startsWith(AppConstants.keyLastDurationPrefix) ||
              k.startsWith('${AppConstants.keyLastFullSyncAt}_'),
        )
        .toList();
    for (final key in positionKeys) {
      await _prefs.remove(key);
    }

    final dir = await _ensureCacheDir();
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
    await dir.create(recursive: true);
  }

  // --- Viewer-profile scoping ----------------------------------------------
  // See `AppConstants`' "Viewer profiles" section and `ViewerProfile`'s doc
  // comment for the feature. Every getter/setter above this point that's
  // marked "(per viewer)" below resolves its key through `_vk`/`_vkp`
  // instead of the bare constant — a no-op for `mainViewerId`, so an
  // upgrading install with no other viewer keeps reading/writing exactly
  // the key it always has.

  /// Appends the active viewer's suffix to [base] — a no-op for
  /// [AppConstants.mainViewerId]. Every per-viewer getter/setter is built
  /// from this (or [_vkp] for a key that's also namespaced per playlist).
  String _vk(String base, {String? viewerId}) {
    final id = viewerId ?? _activeViewerId;
    return id == AppConstants.mainViewerId
        ? base
        : '$base${AppConstants.viewerKeySuffix}$id';
  }

  /// Same as [_vk], for a key namespaced per playlist *and* per viewer —
  /// the playlist suffix always comes first, viewer suffix last, so
  /// `deleteViewerData`'s single "ends with the viewer suffix" sweep still
  /// finds it regardless of which playlist it belongs to.
  String _vkp(String base, String playlistId) => _vk('${base}_$playlistId');

  String getActiveViewerId() => _activeViewerId;

  Future<void> setActiveViewerId(String id) async {
    viewerGeneration++;
    _activeViewerId = id;
    await _prefs.setString(AppConstants.keyActiveViewerId, id);
  }

  /// Always at least one entry (Main) — an install that's never configured
  /// any other viewer simply hasn't written this key yet.
  List<ViewerProfile> getViewerProfiles() {
    final raw = _prefs.getString(AppConstants.keyViewerProfiles);
    if (raw == null || raw.isEmpty) return [ViewerProfile.main()];
    try {
      final decoded = jsonDecode(raw) as List<dynamic>;
      final profiles = decoded
          .map((e) => ViewerProfile.fromJson(e as Map<String, dynamic>))
          .toList();
      return profiles.isEmpty ? [ViewerProfile.main()] : profiles;
    } catch (_) {
      return [ViewerProfile.main()];
    }
  }

  Future<void> setViewerProfiles(List<ViewerProfile> profiles) =>
      _prefs.setString(
        AppConstants.keyViewerProfiles,
        jsonEncode(profiles.map((p) => p.toJson()).toList()),
      );

  /// `{v, salt, hash}` — see `ParentalPin` for how this is produced/checked.
  /// Null means no PIN has ever been set (no restricted profile exists yet).
  Map<String, dynamic>? getParentalPin() {
    final raw = _prefs.getString(AppConstants.keyParentalPin);
    if (raw == null) return null;
    try {
      return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<void> setParentalPin(Map<String, dynamic> record) =>
      _prefs.setString(AppConstants.keyParentalPin, jsonEncode(record));

  Future<void> clearParentalPin() => _prefs.remove(AppConstants.keyParentalPin);

  /// Consecutive wrong-PIN attempts — persisted (not just in memory) so
  /// restarting the app doesn't reset a lockout a kid could otherwise use
  /// to get unlimited guesses.
  int getPinFailCount() => _prefs.getInt(AppConstants.keyPinFailCount) ?? 0;
  Future<void> setPinFailCount(int count) =>
      _prefs.setInt(AppConstants.keyPinFailCount, count);

  DateTime? getPinLockedUntil() {
    final raw = _prefs.getString(AppConstants.keyPinLockedUntil);
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<void> setPinLockedUntil(DateTime? time) => time == null
      ? _prefs.remove(AppConstants.keyPinLockedUntil)
      : _prefs.setString(
          AppConstants.keyPinLockedUntil,
          time.toIso8601String(),
        );

  bool getFavoritesDbReconciled() =>
      _prefs.getBool(AppConstants.keyFavoritesDbReconciled) ?? false;
  Future<void> setFavoritesDbReconciled(bool value) =>
      _prefs.setBool(AppConstants.keyFavoritesDbReconciled, value);

  /// A restricted viewer's shown-groups allowlist — see
  /// [AppConstants.keyShownGroups]'s doc comment. (Per playlist, per viewer.)
  Set<String> getShownGroups(String playlistId) =>
      (_prefs.getStringList(_vkp(AppConstants.keyShownGroups, playlistId)) ??
              [])
          .toSet();
  Future<void> setShownGroups(String playlistId, Set<String> groups) =>
      _prefs.setStringList(
        _vkp(AppConstants.keyShownGroups, playlistId),
        groups.toList(),
      );

  /// [getShownGroups] of any viewer, active or not (Vesper AI edits a kids
  /// profile from a parent's).
  Set<String> getShownGroupsFor(String viewerId, String playlistId) =>
      (_prefs.getStringList(
                _vk(
                  '${AppConstants.keyShownGroups}_$playlistId',
                  viewerId: viewerId,
                ),
              ) ??
              [])
          .toSet();
  Future<void> setShownGroupsFor(
    String viewerId,
    String playlistId,
    Set<String> groups,
  ) =>
      _prefs.setStringList(
        _vk('${AppConstants.keyShownGroups}_$playlistId', viewerId: viewerId),
        groups.toList(),
      );

  /// Removes every one of [viewerId]'s own keys — favorites, hidden/shown/
  /// favorited groups and hidden channels for every playlist, positions/
  /// durations, recent searches, and its last-channel id — in one sweep,
  /// since every per-viewer key (see [_vk]/[_vkp]) ends with the same
  /// `__vp_<id>` suffix regardless of which feature or playlist it belongs
  /// to. Refuses [AppConstants.mainViewerId] outright: that id's data lives
  /// under the bare, unsuffixed keys every pre-profiles install already
  /// depends on, which this must never touch. The per-viewer
  /// recently-played cache *file* is a separate concern, deleted by
  /// whoever owns that file (`PlaybackService`), not here.
  Future<void> deleteViewerData(String viewerId) async {
    if (viewerId == AppConstants.mainViewerId) return;
    final suffix = '${AppConstants.viewerKeySuffix}$viewerId';
    final keys = _prefs.getKeys().where((k) => k.endsWith(suffix)).toList();
    for (final key in keys) {
      await _prefs.remove(key);
    }
  }
}
