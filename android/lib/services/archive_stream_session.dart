import 'dart:async';
import 'package:flutter/foundation.dart';
import 'archive_service.dart';

enum ArchiveSourceStatus { loading, ready, empty, failed }

/// A metadata search, never a video connection. Rows retain their identity as
/// providers finish; completed sessions can be reused briefly by their owner.
class ArchiveStreamSession extends ChangeNotifier {
  ArchiveStreamSession({required this.isCurrent});
  final bool Function() isCurrent;
  final Map<String, ArchiveSourceStatus> statuses = {};
  final Map<String, String> names = {};

  /// Sources that answered with torrent links only (no debrid service set up
  /// in the add-on): VesperTV plays direct links, so none of them is listed.
  final Set<String> torrentsOnly = {};

  /// Nothing to play and at least one source had torrents only: the picker
  /// explains debrid instead of a bare "No playable stream".
  bool get onlyTorrentsFound =>
      !loading &&
      torrentsOnly.isNotEmpty &&
      statuses.values.every((s) => s != ArchiveSourceStatus.ready);

  /// Sources that answered with usenet streams only on a device that can't
  /// play them (`UsenetStreams.supported`: Apple, computers).
  final Set<String> usenetOnly = {};

  /// Nothing to play and at least one source had usenet only.
  bool get onlyUsenetFound =>
      !loading &&
      usenetOnly.isNotEmpty &&
      statuses.values.every((s) => s != ArchiveSourceStatus.ready);
  final Map<String, List<ArchiveStreamOption>> _results = {};
  final Set<String> _excluded = {};
  String _id(ArchiveStreamOption o) => '${o.source.key}|${o.stream.identity}';
  Completer<void> _done = Completer<void>();
  Future<void> get done => _done.future;
  Future<void> Function(String)? retrySource;
  DateTime? completedAt;
  bool _disposed = false;
  bool get active => !_disposed && isCurrent();
  bool get loading => statuses.values.contains(ArchiveSourceStatus.loading);
  bool get complete => completedAt != null;
  List<ArchiveStreamOption> get options {
    if (!active) return const [];
    final seen = <String>{};
    return [
      for (final key in statuses.keys)
        for (final option in _results[key] ?? const <ArchiveStreamOption>[])
          if (!_excluded.contains(_id(option)) && seen.add(_id(option))) option,
    ];
  }

  void addSource(String key, String name) {
    statuses[key] = ArchiveSourceStatus.loading;
    names[key] = name;
  }

  void exclude(ArchiveStreamOption option) {
    if (!active || !_excluded.add(_id(option))) return;
    final key = option.source.key;
    if ((_results[key] ?? const []).every((o) => _excluded.contains(_id(o)))) {
      statuses[key] = ArchiveSourceStatus.failed;
    }
    notifyListeners();
  }

  /// Done, and some source failed or found nothing: Search again can ask
  /// those once more.
  bool get canSearchAgain =>
      retrySource != null &&
      active &&
      !loading &&
      statuses.values.any((s) =>
          s == ArchiveSourceStatus.failed || s == ArchiveSourceStatus.empty);

  /// Search again (Discord, Kal-el23, 2026-11-27: "no stream available"
  /// often, and the source's Retry couldn't be reached with the remote):
  /// every source that failed or found nothing asks again. An add-on that
  /// ran past its own time limit (AIOStreams: 7 s by default) answers with
  /// nothing; asked again, it often has the streams from its cache. False
  /// when there's nothing to ask.
  bool searchAgain() {
    final retry = retrySource;
    if (retry == null || !canSearchAgain) return false;
    final keys = [
      for (final e in statuses.entries)
        if (e.value == ArchiveSourceStatus.failed ||
            e.value == ArchiveSourceStatus.empty)
          e.key
    ];
    debugPrint('ArchiveStreams: search again sources=${keys.length}');
    for (final key in keys) {
      unawaited(retry(key));
    }
    return true;
  }

  void startRetry(String key) {
    if (!active) return;
    completedAt = null;
    if (_done.isCompleted) _done = Completer<void>();
    statuses[key] = ArchiveSourceStatus.loading;
    torrentsOnly.remove(key);
    usenetOnly.remove(key);
    _results.remove(key);
    _excluded.removeWhere((id) => id.startsWith('$key|'));
    notifyListeners();
  }

  void finish(String key, List<ArchiveStreamOption> result,
      {bool failed = false, int skippedTorrents = 0, int skippedUsenet = 0}) {
    if (!active) {
      if (!_done.isCompleted) _done.complete();
      if (!_disposed) {
        completedAt = DateTime.now();
        for (final key in statuses.keys.toList()) {
          if (statuses[key] == ArchiveSourceStatus.loading) {
            statuses[key] = ArchiveSourceStatus.failed;
          }
        }
        notifyListeners();
      }
      return;
    }
    _results[key] = result;
    if (!failed && result.isEmpty && skippedTorrents > 0) {
      torrentsOnly.add(key);
    } else {
      torrentsOnly.remove(key);
    }
    if (!failed && result.isEmpty && skippedUsenet > 0) {
      usenetOnly.add(key);
    } else {
      usenetOnly.remove(key);
    }
    statuses[key] = failed
        ? ArchiveSourceStatus.failed
        : result.isEmpty
            ? ArchiveSourceStatus.empty
            : ArchiveSourceStatus.ready;
    if (!loading) {
      completedAt = DateTime.now();
      if (!_done.isCompleted) _done.complete();
    }
    notifyListeners();
  }

  void finishEmpty() {
    completedAt = DateTime.now();
    if (!_done.isCompleted) _done.complete();
  }

  @override
  void dispose() {
    _disposed = true;
    if (!_done.isCompleted) _done.complete();
    super.dispose();
  }
}
