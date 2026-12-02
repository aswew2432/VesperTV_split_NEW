import '../models/archive_library.dart';
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/archive_models.dart';
import '../models/channel.dart';
import '../models/xtream_series.dart';
import '../services/app_preferences.dart';
import '../services/archive_ready_watch.dart';
import '../services/archive_service.dart';
import '../services/catalog_database.dart';
import '../services/desktop_mini_player.dart';
import '../services/playback_service.dart';
import '../services/playlist_manager.dart';
import '../services/search_title_groups.dart';
import '../services/storage_service.dart';
import '../utils/tv_theme.dart';
import '../utils/title_search.dart';
import '../widgets/title_hold_menu.dart';
import '../widgets/poster_card.dart';
import '../widgets/search_source_menu.dart';
import '../widgets/settings_scaffold.dart';
import '../widgets/tv_text_field_gate.dart';
import 'archive_detail_screen.dart';
import 'archive_playback.dart';
import 'movie_detail_screen.dart';
import 'desktop_player_screen.dart';
import 'player_screen.dart';
import 'series_detail_screen.dart';
import '../l10n/l10n.dart';
import '../services/vesper_ai/vesper_ai.dart';
import '../utils/desktop_platform.dart';
import '../utils/hub_title_order.dart';

/// Full-screen search — a search bar plus every matching result grouped
/// into its own horizontally-scrolling poster row (Live TV, Movies, TV
/// Shows — in that order, each shown only when it actually has matches —
/// then the Media Hub's Movies and TV Shows under their own heading),
/// instead of the old single flat list gated behind a scope switch. Every
/// content type is visible at once now, the same way a modern TV app's
/// search results page reads.
class SearchScreen extends StatefulWidget {
  const SearchScreen(
      {super.key, required this.initialScope, this.initialQuery});

  /// Searched at once (Vesper AI's "search for ...").
  final String? initialQuery;

  /// Kept for call-site compatibility (callers still pass the tab the user
  /// was on) but no longer used to gate results — every type now shows
  /// together regardless of where search was opened from.
  final String initialScope;

  @override
  State<SearchScreen> createState() => _SearchScreenState();
}

/// One row's worth of built poster cards plus its first card's focus node
/// — the latter is what [_SearchScreenState._moveRowFocus] jumps to
/// explicitly, the same "never rely on default directional search across
/// an arbitrary number of posters" principle `tv_home_screen.dart`'s own
/// browse rows already established (see that file's `_browseRowKeys` doc
/// comment) — this screen builds the same shape of problem (an unknown,
/// potentially large number of focusable tiles across several rows) and
/// gets the same fix.
class _ResultRow {
  _ResultRow(this.label, this.rowKey, this.firstFocusNode, this.children,
      {this.section, this.hasSource = false, required this.posterHeight});
  final String label;

  /// Its cards' artwork height (logos are shorter than posters).
  final double posterHeight;

  /// A heading drawn above this row ("Media Hub"), starting a group.
  final String? section;

  /// Its cards carry a source line (taller row).
  final bool hasSource;

  /// Wraps this row's header + horizontal list — see
  /// [_SearchScreenState._ensureRowVisible]'s doc comment for why this
  /// needs to be the whole row, not just whichever card is focused. Built
  /// before the row's children (not inside this constructor) since the
  /// children's own `onFocusGained` closures need to reference it too.
  final GlobalKey rowKey;
  final FocusNode firstFocusNode;
  final List<Widget> children;
}

class _SearchScreenState extends State<SearchScreen> {
  /// Result cards (and their titles) at the TV home's browse size: bigger
  /// on a computer, and 1.2x more with Interface size Large. They were the
  /// TV-tuned size everywhere, and channel names a small 8 pt (Windows
  /// user, 2026-11-14). Set each build.
  double _scale = 1;
  double get _cardWidth => PosterCard.width * _scale;
  double get _posterHeight => PosterCard.posterHeight * _scale;

  final _controller = TextEditingController();
  final _searchFieldFocus = FocusNode();

  /// The first "Recent searches" chip — Down from the empty search field.
  final _recentFirstFocus = FocusNode(debugLabel: 'recent-search-0');

  /// Holds focus (not a text field) while a picked recent search loads.
  /// The picked chip leaves the tree with the results, and focus then went
  /// back to the search field, reopening the keyboard (owner, 2026-10-18).
  final _resultsHolder =
      FocusNode(debugLabel: 'search-results-holder', skipTraversal: true);

  /// Set by a picked recent search: focus the first result row once built.
  bool _focusResultsWhenReady = false;
  String _query = '';
  List<String> _recentSearches = [];

  /// Xtream Movies/TV Shows results, queried from [CatalogDatabase]
  /// directly rather than `PlaylistManager.allCachedVod`/`allCachedSeries`
  /// — those only ever reflect whatever's paged into memory this session,
  /// capped at 300 items per category even then, so a title anywhere past
  /// that cap in a large category was invisible to search even though it
  /// was fully synced to disk. Null means "no query run yet for the
  /// current text" (shows a brief loading spinner), distinct from an
  /// empty list (a real "nothing found").
  List<Channel>? _dbVodResults;
  List<XtreamSeries>? _dbSeriesResults;
  Timer? _searchDebounce;

  /// Media Hub matches (its sources' search + loaded rows, Other left out),
  /// by type; asked over the network, so on their own, slower debounce.
  List<(ArchiveSource, ArchiveMeta)> _hubMovies = const [];
  List<(ArchiveSource, ArchiveMeta)> _hubShows = const [];
  bool _hubSearching = false;
  Timer? _hubDebounce;

  /// Media Hub sources answer one by one; their rows are applied at most
  /// every [_hubPublishGap] so a dozen replies don't each rebuild the page.
  static const _hubPublishGap = Duration(milliseconds: 350);
  Timer? _hubPublish;
  void Function()? _pendingHubUpdate;

  /// A row's results are capped: a big cached catalog matched hundreds of
  /// titles per keystroke.
  static const _hubRowMax = 100;

  /// One key + first-card node per row for the screen's lifetime. New ones
  /// on every build remounted every row (all posters) per rebuild.
  final Map<String, GlobalKey> _rowKeys = {};
  final Map<String, FocusNode> _rowNodes = {};
  GlobalKey _rowKey(String id) => _rowKeys.putIfAbsent(id, GlobalKey.new);
  FocusNode _rowNode(String id) => _rowNodes.putIfAbsent(id, FocusNode.new);

  /// Channel names folded once while this page is open
  /// ([TitleSearch.prepare]), kept with each channel object: a rebuilt
  /// visible list keeps the same channels. The name is kept beside it (an
  /// editor rename shows a new one). Gone with the page: 350k channels'
  /// names would be ~35 MB kept for nothing.
  final _foldedNames = Expando<(String, FoldedTitle)>('search names');

  FoldedTitle _foldedName(Channel c) {
    final name = c.name;
    final hit = _foldedNames[c];
    if (hit != null && identical(hit.$1, name)) return hit.$2;
    final folded = TitleSearch.prepare(name);
    _foldedNames[c] = (name, folded);
    return folded;
  }

  /// Local matches of the last query per category, reused while neither the
  /// query nor the channel list changed (Media Hub replies rebuild the page).
  final Map<String, (Object, List<Channel>)> _localMatches = {};
  List<Channel> _matching(
      PlaylistManager playlist, String category, TitleSearch search) {
    final all = playlist.visibleChannels(category: category);
    final signature = (
      search.folded,
      all.length,
      all.isEmpty ? 0 : identityHashCode(all.first),
      all.isEmpty ? 0 : identityHashCode(all.last),
    );
    final cached = _localMatches[category];
    if (cached != null && cached.$1 == signature) return cached.$2;
    // Best matches first, playlist order within each: "TSN" lists the TSN
    // channels before "Sportsnet", which only holds the letters (Vesper
    // voice search report, 2026-11-06).
    final ranked = <(int, int, Channel)>[
      for (final (i, c) in all.indexed)
        if (search.rankFolded(_foldedName(c)) case final r?) (r, i, c)
    ]..sort((a, b) => a.$1 != b.$1 ? a.$1 - b.$1 : a.$2 - b.$2);
    final found = [for (final r in ranked) r.$3];
    _localMatches[category] = (signature, found);
    return found;
  }

  /// One row's results as one group per title ([groupSearchTitles]), kept
  /// while that row's result list is the same object (Media Hub replies
  /// rebuild the page; the grouping runs once per query).
  final Map<String, (Object, Object)> _titleGroups = {};
  List<SearchTitleGroup<T>> _grouped<T>(String row, List<T> items,
      String Function(T) nameOf, int? Function(T) yearOf) {
    final hit = _titleGroups[row];
    if (hit != null && identical(hit.$1, items)) {
      return hit.$2 as List<SearchTitleGroup<T>>;
    }
    final groups = groupSearchTitles(items, nameOf: nameOf, yearOf: yearOf);
    _titleGroups[row] = (items, groups);
    return groups;
  }

  List<SearchTitleGroup<Channel>> _channelGroups(
          String row, List<Channel> items) =>
      _grouped(row, items, (c) => c.name, (c) => c.releaseDate?.year);

  /// -1 means the search field/suggestion pills, otherwise an index into
  /// whichever `_ResultRow` list [build] most recently produced — see
  /// [_moveRowFocus].
  int _focusedZone = -1;

  /// playlistId → playlist name, set by [_buildRows] only while two or
  /// more playlists are enabled (null = no source line on the cards).
  Map<String, String>? _sourceNames;

  @override
  void initState() {
    super.initState();
    _recentSearches = context.read<StorageService>().getRecentSearches();
    // Needed for a live-channel search to find anything at all — see
    // PlaylistManager.ensureLiveChannelsLoaded's doc comment.
    final playlist = context.read<PlaylistManager>();
    unawaited(playlist
        .ensureLiveChannelsLoaded()
        .then((_) => _foldLiveNames(playlist)));
    final initial = widget.initialQuery?.trim() ?? '';
    if (initial.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _runSearch(initial);
      });
    }
  }

  /// Folds the live channel names while the keyboard opens, a slice per
  /// event-loop turn so frames keep drawing; a letter typed sooner folds
  /// the rest itself ([_foldedName]). 68k names: ~150 ms on a PC.
  Future<void> _foldLiveNames(PlaylistManager playlist) async {
    if (!mounted) return;
    final all = playlist.visibleChannels(category: 'tv');
    for (var i = 0; i < all.length; i++) {
      _foldedName(all[i]);
      if (i % 2000 == 1999) {
        await Future<void>.delayed(Duration.zero);
        if (!mounted) return;
      }
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _hubDebounce?.cancel();
    _hubPublish?.cancel();
    for (final node in _rowNodes.values) {
      node.dispose();
    }
    _controller.dispose();
    _searchFieldFocus.dispose();
    _recentFirstFocus.dispose();
    _resultsHolder.dispose();
    super.dispose();
  }

  /// Debounced so a real database query (SQL `LIKE` scan over a
  /// potentially 100k+ row table) doesn't fire on every single keystroke
  /// — only once typing actually pauses. Selecting a recent search
  /// ([_runSearch]) is a deliberate one-shot action instead, so that path
  /// searches immediately with no debounce.
  void _onQueryChanged(String value) {
    setState(() => _query = value);
    _searchDebounce?.cancel();
    final trimmed = value.trim();
    _hubDebounce?.cancel();
    _clearHub();
    if (trimmed.isNotEmpty) {
      _hubDebounce = Timer(
          const Duration(milliseconds: 500), () => _runHubSearch(trimmed));
    }
    if (trimmed.isEmpty || !context.read<PlaylistManager>().hasCatalogDb) {
      setState(() {
        _dbVodResults = null;
        _dbSeriesResults = null;
      });
      return;
    }
    _searchDebounce =
        Timer(const Duration(milliseconds: 250), () => _runDbSearch(trimmed));
  }

  Future<void> _runDbSearch(String query) async {
    // Settings > General hides Movies/TV Shows: no catalog scan either.
    if (context.read<AppPreferences>().hideMoviesShows) return;
    final playlist = context.read<PlaylistManager>();
    // Restricted to enabled playlists — a disabled playlist's stale
    // cached rows shouldn't surface in search results.
    // Xtream and stored M3U playlists alike (M3uImport).
    final playlistIds =
        playlist.profiles.where((p) => p.enabled).map((p) => p.id).toList();
    // Goes through PlaylistManager, not CatalogDatabase directly — see
    // PlaylistManager.searchVisibleVod's doc comment for why a direct DB
    // search has no hidden-group awareness at all.
    final vod = await playlist.searchVisibleVod(query, playlistIds);
    final series = await playlist.searchVisibleSeries(query, playlistIds);
    // The query field may have moved on to something else (or been
    // cleared) by the time this actually returns — a stale result
    // overwriting a newer/empty one would flash wrong results on screen.
    if (!mounted || _query.trim() != query) return;
    setState(() {
      _dbVodResults = vod;
      _dbSeriesResults = series;
    });
  }

  int _hubSearchGeneration = 0;
  void _clearHub() {
    _hubSearchGeneration++;
    _hubPublish?.cancel();
    _hubPublish = null;
    _pendingHubUpdate = null;
    _hubMovies = const [];
    _hubShows = const [];
    _hubSearching = false;
  }

  Future<void> _runHubSearch(String query) async {
    if (context.read<AppPreferences>().hideArchive) return;
    final service = context.read<ArchiveService>();
    if (service.enabledSources.isEmpty) return;
    final generation = ++_hubSearchGeneration;
    setState(() {
      _hubSearching = true;
      _hubMovies = [];
      _hubShows = [];
    });
    final viewer = context.read<StorageService>().viewerGeneration;
    bool current() =>
        mounted &&
        _query.trim() == query &&
        generation == _hubSearchGeneration &&
        context.read<StorageService>().viewerGeneration == viewer;
    List<(ArchiveSource, ArchiveMeta)> flatten(List<ArchiveRow> rows) {
      final seen = <String>{};
      return [
        for (final row in rows)
          for (final meta in row.items)
            if (seen.add(archiveTitleIdentity(row.source, meta)))
              (row.source, meta)
      ];
    }

    List<(ArchiveSource, ArchiveMeta)> merge(
        List<(ArchiveSource, ArchiveMeta)> previous,
        List<(ArchiveSource, ArchiveMeta)> incoming) {
      final byId = {
        for (final item in previous)
          archiveTitleIdentity(item.$1, item.$2): item
      };
      for (final item in incoming) {
        final id = archiveTitleIdentity(item.$1, item.$2);
        if (byId[id] == null ||
            byId[id]!.$1.manifestUrl == item.$1.manifestUrl) {
          byId[id] = item;
        }
      }
      return byId.values.toList();
    }

    Future<List<(ArchiveSource, ArchiveMeta)>> find(ArchiveType type) async {
      final seen = <String>{};
      return [
        for (final row in await service.searchRows(type, query,
            underOther: false, isCurrent: current, onRows: (rows) {
          if (!current()) return;
          final incoming = flatten(rows);
          final previous = _pendingHubUpdate;
          _pendingHubUpdate = () {
            previous?.call();
            if (type == ArchiveType.movie) {
              _hubMovies = merge(_hubMovies, incoming);
            } else {
              _hubShows = merge(_hubShows, incoming);
            }
          };
          _hubPublish ??= Timer(_hubPublishGap, () {
            _hubPublish = null;
            final update = _pendingHubUpdate;
            _pendingHubUpdate = null;
            if (update != null && current()) setState(update);
          });
        }))
          for (final m in row.items)
            if (seen.add(archiveTitleIdentity(row.source, m))) (row.source, m),
      ];
    }

    final List<(ArchiveSource, ArchiveMeta)> movies, shows;
    try {
      (movies, shows) =
          await (find(ArchiveType.movie), find(ArchiveType.series)).wait;
    } catch (e) {
      debugPrint('SearchScreen: Media Hub search failed=${e.runtimeType}');
      if (current()) {
        setState(() => _hubSearching = false);
      }
      return;
    }
    // Typing moved on meanwhile: a stale answer must not show.
    if (!current()) return;
    _hubPublish?.cancel();
    _hubPublish = null;
    final pending = _pendingHubUpdate;
    _pendingHubUpdate = null;
    setState(() {
      pending?.call();
      _hubMovies = merge(_hubMovies, movies);
      _hubShows = merge(_hubShows, shows);
      _hubSearching = false;
    });
  }

  void _openHubTitle(ArchiveSource source, ArchiveMeta meta) {
    _recordSearch(_query);
    if (meta.type == ArchiveType.series) {
      openArchiveSeries(context, source, meta);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => ArchiveDetailScreen(source: source, preview: meta)));
  }

  /// Records a completed search (explicit submit, or picking a result) for
  /// the quick-access pills shown while the field is empty — not on every
  /// keystroke, which would just fill history with partial fragments.
  void _recordSearch(String query) {
    if (query.trim().isEmpty) return;
    context.read<StorageService>().addRecentSearch(query).then((_) {
      if (mounted)
        setState(() => _recentSearches =
            context.read<StorageService>().getRecentSearches());
    });
  }

  void _runSearch(String query) {
    _controller.text = query;
    _controller.selection = TextSelection.collapsed(offset: query.length);
    setState(() {
      _query = query;
      _clearHub();
    });
    _searchDebounce?.cancel();
    _hubDebounce?.cancel();
    if (context.read<PlaylistManager>().hasCatalogDb) {
      unawaited(_runDbSearch(query.trim()));
    }
    unawaited(_runHubSearch(query.trim()));
  }

  Future<void> _openChannel(Channel channel) async {
    _recordSearch(_query);
    // See TvHomeScreen._selectChannel's matching comment — Windows has no
    // PlaybackService-compatible player at all (video_player_hdr has no
    // Windows implementation), so PlayerScreen below fails outright there.
    // Every other entry point (TvHomeScreen, movie/series detail) already
    // branches here; this one was missed, reported directly as "picking a
    // channel from search gives a playback error" on Windows specifically.
    if (usesMediaKit) {
      DesktopMiniPlayer.instance.clear();
      Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => DesktopPlayerScreen(channel: channel)));
      return;
    }
    // Awaited so PlayerScreen's own initState (which also calls play(),
    // guarded to no-op once this channel is already current) doesn't
    // race this call — see TvHomeScreen._selectChannel for the full
    // explanation of the bug this avoids.
    await context.read<PlaybackService>().play(channel);
    if (!mounted) return;
    Navigator.of(context)
        .push(PlayerPageRoute(builder: (_) => PlayerScreen(channel: channel)));
  }

  void _openSeries(XtreamSeries series) {
    _recordSearch(_query);
    Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => SeriesDetailScreen(series: series)));
  }

  void _toggleSeriesFavorite(XtreamSeries series) {
    context.read<PlaylistManager>().toggleSeriesFavorite(series);
    _favoriteFeedback(
        context.read<PlaylistManager>().isSeriesFavorited(series.id));
  }

  /// Hold OK on a channel or movie result (user report: hold played the
  /// title instead of adding it to Favourites).
  Future<void> _toggleChannelFavorite(Channel channel) async {
    final playlist = context.read<PlaylistManager>();
    await playlist.toggleFavorite(channel);
    _favoriteFeedback(playlist.isChannelFavorited(channel.id));
  }

  /// Hold OK on a movie / show / Media Hub result: favourite or watched
  /// (title_hold_menu).
  Future<void> _holdMovie(Channel movie) async {
    final playlist = context.read<PlaylistManager>();
    final action = await showTitleHoldMenu(context,
        title: movie.name,
        isFavorite: playlist.isChannelFavorited(movie.id),
        watched: context.read<StorageService>().isFullyWatched(movie.id));
    if (!mounted || action == null) return;
    if (action == TitleHoldAction.favorite) {
      await _toggleChannelFavorite(movie);
      return;
    }
    await setMovieWatched(context, movie,
        watched: action == TitleHoldAction.watched);
    if (mounted) setState(() {});
  }

  Future<void> _holdSeries(XtreamSeries series) async {
    final action = await showTitleHoldMenu(context,
        title: series.name,
        isFavorite:
            context.read<PlaylistManager>().isSeriesFavorited(series.id));
    if (!mounted || action == null) return;
    if (action == TitleHoldAction.favorite) {
      _toggleSeriesFavorite(series);
      return;
    }
    await setSeriesWatched(context, series,
        watched: action == TitleHoldAction.watched);
  }

  Future<void> _holdHub(ArchiveSource source, ArchiveMeta meta) async {
    await holdHubTitleMenu(context, source, meta);
    if (mounted) setState(() {});
  }

  void _favoriteFeedback(bool added) {
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content:
          Text(added ? tr('Added to Favorites') : tr('Removed from Favorites')),
      duration: const Duration(seconds: 2),
    ));
  }

  /// A movie (or an M3U show item) opens its page — Play, Trailer and the
  /// description — like everywhere else; only live channels play at once.
  void _openTitle(Channel channel) {
    _recordSearch(_query);
    Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => MovieDetailScreen(channel: channel)));
  }

  /// A movie (or M3U show) result: one copy opens as before, two or more
  /// ask which ("Choose a source"), the copy played last first.
  Future<void> _openTitleGroup(SearchTitleGroup<Channel> group) async {
    if (!group.hasCopies) return _openTitle(group.first);
    final recent = _recentlyPlayed();
    final ranks = {for (final (i, c) in recent.indexed) c.id: i};
    final pick = await _chooseSource(group.lastPlayedFirst((c) => ranks[c.id]),
        (c) => c.name, (c) => c.playlistId);
    if (pick != null && mounted) _openTitle(pick);
  }

  Future<void> _openSeriesGroup(SearchTitleGroup<XtreamSeries> group) async {
    if (!group.hasCopies) return _openSeries(group.first);
    // History keeps episodes; each knows its show.
    final recent = _recentlyPlayed();
    int? rankOf(XtreamSeries s) {
      for (final (i, c) in recent.indexed) {
        if (c.seriesId == s.seriesId && c.playlistId == s.playlistId) return i;
      }
      return null;
    }

    final pick = await _chooseSource(
        group.lastPlayedFirst(rankOf), (s) => s.name, (s) => s.playlistId);
    if (pick != null && mounted) _openSeries(pick);
  }

  /// The viewer's history, newest first (both players record it); none in
  /// a page without playback (tests).
  List<Channel> _recentlyPlayed() =>
      context.read<PlaybackService?>()?.recentlyPlayed ?? const [];

  /// "Choose a source" for [group]'s copies in their order: a playlist name
  /// per row when the copies come from two or more playlists, else "IPTV".
  Future<T?> _chooseSource<T>(SearchTitleGroup<T> group,
      String Function(T) nameOf, String Function(T) playlistOf) async {
    final playlists = {
      for (final p in context.read<PlaylistManager>().profiles) p.id: p.name
    };
    final many = group.copies.map(playlistOf).toSet().length > 1;
    final index = await showSearchSourceMenu(context,
        title: group.displayTitle,
        options: [
          for (final (i, copy) in group.copies.indexed)
            SearchSourceOption(
              source: many ? playlists[playlistOf(copy)] ?? 'IPTV' : 'IPTV',
              title: nameOf(copy),
              quality: group.qualities[i].label,
            ),
        ]);
    if (index == null || !mounted) return null;
    return group.copies[index];
  }

  /// Explicit Up/Down between the search field and each result row — see
  /// [_ResultRow]'s doc comment for why this can't be left to default
  /// traversal. `-1` (the search field) is one end of the range, the last
  /// built row is the other; a plain `setState`-free field assignment
  /// (`_focusedZone`) tracks whichever currently has focus, updated by
  /// every row's first poster *and* the search field's own focus change.
  void _moveRowFocus(int delta, List<_ResultRow> rows) {
    final target = _focusedZone + delta;
    // Nothing typed: the recent-search chips are the one row below the
    // field (owner: after Back closed the keyboard, Down went nowhere).
    if (rows.isEmpty && _query.trim().isEmpty && _recentSearches.isNotEmpty) {
      if (target < -1 || target > 0) return;
      _focusedZone = target;
      (target == -1 ? _searchFieldFocus : _recentFirstFocus).requestFocus();
      return;
    }
    if (target < -1 || target >= rows.length) return;
    // Set directly rather than relying on a focus-change callback to do
    // it as a side effect — `TextField` only exposes `onTap`, which never
    // fires for a `requestFocus()` triggered programmatically from here,
    // so without this the search field's zone would never actually
    // update and the very next Down press would skip row 0 entirely.
    _focusedZone = target;
    if (target == -1) {
      _searchFieldFocus.requestFocus();
    } else {
      rows[target].firstFocusNode.requestFocus();
    }
  }

  /// Keeps a whole row's header visible when D-pad focus lands on (or
  /// moves within) one of its cards — Flutter's own default "scroll the
  /// focused widget into view" only guarantees the *card* is visible,
  /// which for a row near the bottom of the viewport means it can scroll
  /// just far enough to reveal that one card while pushing an earlier
  /// row's header out of frame above. Reported directly: reaching TV
  /// Shows didn't "roll up" to show it properly, and moving right within
  /// a row made Live TV disappear. Same fix `tv_home_screen.dart`'s own
  /// browse rows already use for this exact problem — `addPostFrameCallback`
  /// so this runs *after* Flutter's own minimal scroll, overriding it
  /// rather than racing it.
  void _ensureRowVisible(GlobalKey rowKey) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = rowKey.currentContext;
      if (ctx != null) {
        // A jump (CLAUDE.md §10): a 200 ms glide per step restarted on
        // every held Up / Down.
        Scrollable.ensureVisible(ctx, alignment: 0);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    // Results follow the catalog as it loads; with no query the page reads
    // nothing from it (the warm-up line has its own listener), so a catalog
    // warm-up notify every 400 ms no longer rebuilds it (frame-cost audit,
    // 2026-11-13).
    context.select<PlaylistManager, int>(
        (p) => _query.trim().isEmpty ? 0 : p.notifyCount);
    final playlist = context.read<PlaylistManager>();
    _scale = (isDesktop ? 1.26 : 1.0) *
        (context.select<AppPreferences, bool>((p) => p.largeUi) ? 1.2 : 1.0);
    final scheme = Theme.of(context).colorScheme;
    final q = _query.trim().toLowerCase();
    final rows = q.isEmpty ? const <_ResultRow>[] : _buildRows(playlist, q);
    if (_focusResultsWhenReady && rows.isNotEmpty) {
      _focusResultsWhenReady = false;
      final first = rows.first.firstFocusNode;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_resultsHolder.hasFocus) return;
        _focusedZone = 0;
        first.requestFocus();
      });
    }

    // Missed in the original Settings-family gradient redesign — Search
    // isn't a Settings screen, it's reached straight from the main tabs,
    // so it wasn't in that pass at all. Same Stack-behind-a-transparent-
    // Scaffold approach as SettingsScaffold itself (not that widget
    // directly: this AppBar's title is a live TextField, not a plain
    // string, which SettingsScaffold's API doesn't have a slot for).
    return withTvThemeIfNeeded(
        context,
        (context) => Stack(
              children: [
                const Positioned.fill(child: SettingsGradientBackground()),
                // A subtle purple wash distinct from whichever palette is
                // active elsewhere — this screen gets its own quiet
                // identity (per direct feedback wanting it to look more
                // like a modern TV search page) without touching the
                // app-wide theme system every other screen relies on.
                // Low alpha + a soft radial falloff keeps it a hint, not
                // a takeover.
                Positioned.fill(
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          center: Alignment.topRight,
                          radius: 1.4,
                          colors: [
                            Colors.deepPurple.withValues(alpha: 0.16),
                            Colors.transparent,
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                // Around the whole Scaffold, not just the body: the search
                // field lives in the AppBar, and Up/Down from it must be
                // caught here too (closer than the app-level text-editing
                // shortcuts, so it wins over the field's own arrow keys).
                CallbackShortcuts(
                  bindings: {
                    const TvNavigationActivator(LogicalKeyboardKey.arrowUp):
                        () => _moveRowFocus(-1, rows),
                    const TvNavigationActivator(LogicalKeyboardKey.arrowDown):
                        () => _moveRowFocus(1, rows),
                  },
                  child: Scaffold(
                    backgroundColor: Colors.transparent,
                    appBar: AppBar(
                      backgroundColor: Colors.transparent,
                      elevation: 0,
                      // TV: focused on open, keyboard on OK (a TCL Android TV
                      // keyboard opened with the screen came up unusable).
                      title: TvTextFieldGate(
                        focusNode: _searchFieldFocus,
                        builder: (context, readOnly) => TextField(
                          controller: _controller,
                          focusNode: _searchFieldFocus,
                          readOnly: readOnly,
                          autofocus: true,
                          textInputAction: TextInputAction.search,
                          decoration: InputDecoration(
                            // readOnly = a TV box until OK is pressed.
                            hintText: readOnly
                                ? tr('Search everything... (press OK to type)')
                                : tr('Search everything...'),
                            border: InputBorder.none,
                            hintStyle: TextStyle(
                                color: Theme.of(context)
                                    .appBarTheme
                                    .foregroundColor
                                    ?.withValues(alpha: 0.6)),
                          ),
                          style: TextStyle(
                            color:
                                Theme.of(context).appBarTheme.foregroundColor,
                            fontSize: 18,
                          ),
                          onChanged: _onQueryChanged,
                          onSubmitted: _recordSearch,
                          onTap: () => _focusedZone = -1,
                        ),
                      ),
                      actions: [
                        // Vesper AI: say it instead ("play TSN 1"...).
                        IconButton(
                          tooltip: 'Vesper AI',
                          icon: const Icon(Icons.mic_none),
                          onPressed: () => VesperAi.instance.openPanel(),
                        ),
                        if (_query.isNotEmpty)
                          IconButton(
                            tooltip: tr('Clear'),
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _searchDebounce?.cancel();
                              _hubDebounce?.cancel();
                              setState(() {
                                _controller.clear();
                                _query = '';
                                _dbVodResults = null;
                                _dbSeriesResults = null;
                                _clearHub();
                              });
                            },
                          ),
                      ],
                    ),
                    body: Focus(
                      focusNode: _resultsHolder,
                      child: Column(
                        children: [
                          if (q.isEmpty) _buildSuggestionPills(scheme),
                          const _WarmupLine(),
                          Expanded(
                            child: q.isEmpty
                                ? (_recentSearches.isEmpty
                                    ? Center(
                                        child: Text(tr(
                                            'Search Live TV, Movies, TV Shows & the Media Hub')))
                                    : const SizedBox())
                                : _buildResultRows(rows),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ));
  }

  Widget _buildSuggestionPills(ColorScheme scheme) {
    if (_recentSearches.isEmpty) return const SizedBox();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(tr('Recent searches'),
                    style: Theme.of(context).textTheme.labelLarge),
              ),
              TextButton(
                onPressed: () {
                  context.read<StorageService>().clearRecentSearches();
                  setState(() => _recentSearches = []);
                },
                child: Text(tr('Clear')),
              ),
            ],
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 40,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: _recentSearches.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, i) {
                final term = _recentSearches[i];
                return ActionChip(
                  focusNode: i == 0 ? _recentFirstFocus : null,
                  avatar: const Icon(Icons.history, size: 16),
                  label: Text(term),
                  onPressed: () {
                    _resultsHolder.requestFocus();
                    // Up from here goes back to the field (zone -1).
                    _focusedZone = 0;
                    _focusResultsWhenReady = true;
                    _runSearch(term);
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Builds every non-empty result row, Live TV first then Movies then TV
  /// Shows — per direct feedback: channels read better smaller than a
  /// movie/show poster, and should lead since that's most often what's
  /// being looked for.
  List<_ResultRow> _buildRows(PlaylistManager playlist, String q) {
    final rows = <_ResultRow>[];
    final search = TitleSearch(q);
    // With two or more playlists on, every card names its playlist.
    final enabled = playlist.profiles.where((p) => p.enabled).toList();
    _sourceNames =
        enabled.length > 1 ? {for (final p in enabled) p.id: p.name} : null;

    // visibleChannels, not the raw `channels` getter — that one bypasses
    // hidden-group/hidden-channel filtering entirely, which would otherwise
    // let a restricted viewer search their way straight to a hidden
    // channel without ever un-hiding its group.
    final channelMatches = _matching(playlist, 'tv', search);
    if (channelMatches.isNotEmpty) {
      rows.add(_buildChannelRow(rows.length, tr('Live TV'), channelMatches));
    }
    final prefs = context.read<AppPreferences>();
    if (prefs.hideMoviesShows) return rows..addAll(_buildHubRows(rows.length));

    final vodMatches = playlist.hasCatalogDb
        ? _dbVodResults
        : _matching(playlist, 'vod', search);
    if (!prefs.hideMovies && vodMatches != null && vodMatches.isNotEmpty) {
      rows.add(_buildTitleRow(
          rows.length, tr('Movies'), _channelGroups('vod', vodMatches)));
    }

    if (prefs.hideShows) {
      // Settings > General hides TV Shows: no series row.
    } else if (playlist.hasCatalogDb) {
      final seriesMatches = _dbSeriesResults;
      if (seriesMatches != null && seriesMatches.isNotEmpty) {
        rows.add(_buildSeriesRow(
            rows.length,
            tr('TV Shows'),
            _grouped('series', seriesMatches, (s) => s.name,
                (s) => s.releaseDate?.year)));
      }
    } else {
      final seriesMatches = _matching(playlist, 'series', search);
      if (seriesMatches.isNotEmpty) {
        rows.add(_buildTitleRow(rows.length, tr('TV Shows'),
            _channelGroups('m3u_series', seriesMatches)));
      }
    }

    return rows..addAll(_buildHubRows(rows.length));
  }

  /// The Media Hub's Movies and TV Shows, after the playlists' rows, under
  /// a "Media Hub" heading so the two never read as one catalog.
  List<_ResultRow> _buildHubRows(int firstIndex) {
    final rows = <_ResultRow>[];
    final watch = ArchiveReadyWatch.instance;
    final hub = context.read<ArchiveService>();
    for (final (id, label, all) in [
      ('hub_movies', tr('Movies'), _hubMovies),
      ('hub_shows', tr('TV Shows'), _hubShows),
    ]) {
      if (all.isEmpty) continue;
      final items = all.length > _hubRowMax ? all.sublist(0, _hubRowMax) : all;
      final rowIndex = firstIndex + rows.length;
      final rowKey = _rowKey(id);
      final firstFocusNode = _rowNode(id);
      rows.add(_ResultRow(
        label,
        rowKey,
        firstFocusNode,
        [
          for (var i = 0; i < items.length; i++)
            PosterCard(
              key:
                  ValueKey('hub_${label}_${items[i].$1.key}_${items[i].$2.id}'),
              focusNode: i == 0 ? firstFocusNode : null,
              title: items[i].$2.name,
              sourceLabel: items[i].$1.name,
              imageUrl: items[i].$2.posterUrl,
              cardWidth: _cardWidth,
              cardPosterHeight: _posterHeight,
              rating: items[i].$2.year,
              tag: items[i].$2.releaseTag?.label,
              tagStrong: items[i].$2.releaseTag == HubReleaseTag.isNew,
              ready: watch.isReady(items[i].$2.id),
              fetching: watch.fetching.value.contains(items[i].$2.id),
              isFavorite: hub.isFavorite(items[i].$1, items[i].$2),
              onToggleFavorite: () => _holdHub(items[i].$1, items[i].$2),
              onTap: () => _openHubTitle(items[i].$1, items[i].$2),
              onFocusGained: () {
                _focusedZone = rowIndex;
                _ensureRowVisible(rowKey);
              },
            ),
        ],
        section: rows.isEmpty ? tr('Media Hub') : null,
        hasSource: true,
        posterHeight: _posterHeight,
      ));
    }
    return rows;
  }

  /// [rowIndex] is this row's final position in the list [_buildRows] is
  /// assembling — known at build time (`rows.length` right before this
  /// row is appended), so every poster's `onFocusGained` can close over
  /// the correct, stable index directly instead of inferring it from
  /// whatever `ListView.builder` happened to lay out most recently (which
  /// doesn't reliably match the focused widget's actual row once lazy
  /// building and scrolling are involved).
  /// Live channels: every match its own card (copies of a channel stay
  /// apart here; movies and shows group, [_buildTitleRow]).
  _ResultRow _buildChannelRow(int rowIndex, String label, List<Channel> items) {
    final rowKey = _rowKey('local_$label');
    final firstFocusNode = _rowNode('local_$label');
    final children = <Widget>[
      for (var i = 0; i < items.length; i++)
        PosterCard(
          key: ValueKey('${label}_${items[i].id}'),
          focusNode: i == 0 ? firstFocusNode : null,
          title: items[i].name,
          sourceLabel: _sourceNames?[items[i].playlistId],
          imageUrl: items[i].logoUrl,
          // Logos: as wide as a poster (so the name gets the same size),
          // a short box.
          cardWidth: _cardWidth,
          cardPosterHeight: 64 * _scale,
          fit: BoxFit.contain,
          isFavorite:
              context.read<PlaylistManager>().isChannelFavorited(items[i].id),
          onToggleFavorite: () => _toggleChannelFavorite(items[i]),
          onTap: () => _openChannel(items[i]),
          onFocusGained: () {
            _focusedZone = rowIndex;
            _ensureRowVisible(rowKey);
          },
        ),
    ];
    return _ResultRow(label, rowKey, firstFocusNode, children,
        posterHeight: 64 * _scale);
  }

  /// A movie / show result's card. One copy: the card as before (its own
  /// name and playlist). Two or more: the clean title + year, "N sources"
  /// and the best copy's quality tag; poster and rating from the first copy
  /// (best picture first) that has one.
  PosterCard _titleCard<T>(
    SearchTitleGroup<T> group, {
    required Key key,
    required FocusNode? focusNode,
    required String Function(T) nameOf,
    required String playlistId,
    required String? Function(T) imageOf,
    String? Function(T)? ratingOf,
    required bool Function(T) isStarred,
    required void Function(T) onHold,
    required VoidCallback onTap,
    required int rowIndex,
    required GlobalKey rowKey,
  }) {
    final many = group.hasCopies;
    String? firstOf(String? Function(T) of) {
      for (final copy in group.copies) {
        final value = of(copy);
        if (value != null && value.isNotEmpty) return value;
      }
      return null;
    }

    // Hold OK acts on a starred copy when there is one, so the hold menu's
    // Add / Remove matches the card's star.
    final starred = group.copies.where(isStarred).firstOrNull;
    return PosterCard(
      key: key,
      focusNode: focusNode,
      title: many ? group.displayTitle : nameOf(group.first),
      sourceLabel: many
          ? tr('{n} sources', {'n': group.copies.length})
          : _sourceNames?[playlistId],
      imageUrl: many ? firstOf(imageOf) : imageOf(group.first),
      rating: ratingOf == null
          ? null
          : (many ? firstOf(ratingOf) : ratingOf(group.first)),
      tag: many ? group.best.label : null,
      cardWidth: _cardWidth,
      cardPosterHeight: _posterHeight,
      isFavorite: starred != null,
      onToggleFavorite: () => onHold(starred ?? group.first),
      onTap: onTap,
      onFocusGained: () {
        _focusedZone = rowIndex;
        _ensureRowVisible(rowKey);
      },
    );
  }

  /// Movies (and M3U shows): one card per title, its copies behind
  /// "Choose a source" (services/search_title_groups.dart).
  _ResultRow _buildTitleRow(
      int rowIndex, String label, List<SearchTitleGroup<Channel>> groups) {
    final rowKey = _rowKey('local_$label');
    final firstFocusNode = _rowNode('local_$label');
    final playlist = context.read<PlaylistManager>();
    final children = <Widget>[
      for (final (i, group) in groups.indexed)
        _titleCard<Channel>(
          group,
          key: ValueKey('${label}_${group.first.id}'),
          focusNode: i == 0 ? firstFocusNode : null,
          nameOf: (c) => c.name,
          playlistId: group.first.playlistId,
          imageOf: (c) => c.logoUrl,
          ratingOf: (c) => c.rating,
          isStarred: (c) => playlist.isChannelFavorited(c.id),
          onHold: _holdMovie,
          onTap: () => _openTitleGroup(group),
          rowIndex: rowIndex,
          rowKey: rowKey,
        ),
    ];
    return _ResultRow(label, rowKey, firstFocusNode, children,
        hasSource: groups.any((g) => g.hasCopies), posterHeight: _posterHeight);
  }

  _ResultRow _buildSeriesRow(
      int rowIndex, String label, List<SearchTitleGroup<XtreamSeries>> groups) {
    final rowKey = _rowKey('series_$label');
    final firstFocusNode = _rowNode('series_$label');
    final playlist = context.read<PlaylistManager>();
    final children = <Widget>[
      for (final (i, group) in groups.indexed)
        _titleCard<XtreamSeries>(
          group,
          key: ValueKey('series_${group.first.id}'),
          focusNode: i == 0 ? firstFocusNode : null,
          nameOf: (s) => s.name,
          playlistId: group.first.playlistId,
          imageOf: (s) => s.coverUrl,
          isStarred: (s) => playlist.isSeriesFavorited(s.id),
          onHold: _holdSeries,
          onTap: () => _openSeriesGroup(group),
          rowIndex: rowIndex,
          rowKey: rowKey,
        ),
    ];
    return _ResultRow(label, rowKey, firstFocusNode, children,
        hasSource: groups.any((g) => g.hasCopies), posterHeight: _posterHeight);
  }

  /// Row titles grow with the cards (not past them).
  TextScaler _labelScaler(BuildContext context) {
    final base = MediaQuery.textScalerOf(context);
    return _scale == 1 ? base : TextScaler.linear(base.scale(1) * _scale);
  }

  /// Left / Right stay in their row: at a row's end Flutter's own arrow
  /// handling picked a card of another row built just off screen, and the
  /// remote then felt stuck there (owner, Apple TV 1116: "Going to the end of
  /// one row brings the focus to the next row but it get stuck"). Up / Down
  /// change rows ([_moveRowFocus]).
  KeyEventResult _keepInRow(FocusNode row, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final right = key == LogicalKeyboardKey.arrowRight;
    if (!right && key != LogicalKeyboardKey.arrowLeft) {
      return KeyEventResult.ignored;
    }
    final focused = FocusManager.instance.primaryFocus;
    if (focused == null || focused.context == null) {
      return KeyEventResult.ignored;
    }
    final here = focused.rect;
    final more = row.traversalDescendants.any((n) =>
        n != focused &&
        n.context != null &&
        (right
            ? n.rect.left >= here.right - 1
            : n.rect.right <= here.left + 1));
    return more ? KeyEventResult.ignored : KeyEventResult.handled;
  }

  Widget _buildResultRows(List<_ResultRow> rows) {
    if (rows.isEmpty && _hubSearching) {
      return const Center(child: CircularProgressIndicator());
    }
    if (rows.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.search_off,
                  size: 48, color: Theme.of(context).disabledColor),
              const SizedBox(height: 12),
              Text(tr('Nothing found')),
            ],
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.only(top: 8, bottom: 24),
      itemCount: rows.length,
      itemBuilder: (context, rowIndex) {
        final row = rows[rowIndex];
        return Padding(
          key: row.rowKey,
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (row.section != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 10),
                  child: Row(
                    children: [
                      Text(row.section!,
                          textScaler: _labelScaler(context),
                          style: Theme.of(context)
                              .textTheme
                              .titleLarge
                              ?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  color:
                                      Theme.of(context).colorScheme.primary)),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Divider(
                            color: Theme.of(context)
                                .colorScheme
                                .primary
                                .withValues(alpha: 0.4)),
                      ),
                    ],
                  ),
                ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(row.label,
                    textScaler: _labelScaler(context),
                    style: Theme.of(context)
                        .textTheme
                        .titleMedium
                        ?.copyWith(fontWeight: FontWeight.bold)),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: row.posterHeight +
                    PosterCard.titleHeight * _scale +
                    12 +
                    (_sourceNames == null && !row.hasSource
                        ? 0
                        : PosterCard.sourceHeight * _scale),
                child: Focus(
                  canRequestFocus: false,
                  skipTraversal: true,
                  onKeyEvent: _keepInRow,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    // The next card is always built, so [_keepInRow] sees it.
                    scrollCacheExtent: ScrollCacheExtent.pixels(_cardWidth * 2),
                    children: row.children,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// "Still loading the full catalog…" under the search field: the one part
/// of Search that follows every warm-up step.
class _WarmupLine extends StatelessWidget {
  const _WarmupLine();

  @override
  Widget build(BuildContext context) {
    final (warming, done, total) =
        context.select<PlaylistManager, (bool, int, int)>((p) => (
              p.isXtream && p.isWarmingCatalog,
              p.warmCatalogDone,
              p.warmCatalogTotal
            ));
    if (!warming) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Row(
        children: [
          const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2)),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              tr('Still loading the full catalog in the background ({warmCatalogDone}/{warmCatalogTotal} categories) — some results may not show up yet.',
                  {'warmCatalogDone': done, 'warmCatalogTotal': total}),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}
