import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../services/desktop_stream_setup.dart';
import '../services/live_stream_format.dart';
import '../services/m3u_parser.dart';
import '../services/playlist_manager.dart';
import '../services/storage_service.dart';
import '../services/srt_shifter.dart';
import '../widgets/tv_text_field_gate.dart';

/// A standalone player that plays a channel's *video* and lets the viewer
/// supply a *separate audio* source (e.g. the same news channel dubbed in
/// another language, or a radio simulcast) plus an *external subtitle* file.
///
/// The two sources are independent streams, so they drift: the picture and
/// the audio each arrive on their own network path with their own latency.
/// The "Timeshift" controls here are the manual sync tools for that:
///
///  * **Audio delay** (`audio-delay` on mpv) nudges the audio forward or
///    back in 0.1 s steps to line it up with the picture.
///  * **Subtitle offset** rewrites the SRT's timings by N milliseconds so an
///    external subtitle matches the (possibly delayed) audio.
///  * **Seek ±** and **Go Live** give live pause/rewind within whatever DVR
///    window the source exposes.
///
/// Everything runs on `media_kit` (mpv), which is the only engine here that
/// can add an external audio track and an external SRT at the same time.
class DualSourcePlayerScreen extends StatefulWidget {
  const DualSourcePlayerScreen({
    super.key,
    required this.videoUrl,
    required this.title,
    this.initialAudioUrl,
    this.subtitleUrl,
    this.httpHeaders = const {},
  });

  /// The channel's own stream (the picture).
  final String videoUrl;
  final String title;

  /// Optional external audio the viewer wants instead of the channel's audio.
  final String? initialAudioUrl;

  /// Optional external SRT/WebVTT subtitle the viewer wants shown.
  final String? subtitleUrl;

  /// Headers the video stream needs (playlist headers, DRM-less auth, …).
  final Map<String, String> httpHeaders;

  @override
  State<DualSourcePlayerScreen> createState() => _DualSourcePlayerScreenState();
}

class _DualSourcePlayerScreenState extends State<DualSourcePlayerScreen> {
  // Registered with `disposeAllDesktopPlayers` too, so a crash or a leak
  // still closes mpv when the app quits. [dispose] releases it first.
  final Player _player = newDesktopPlayer(bigCache: true);
  // Plain `VideoController` renders a white hole through media_kit_video's
  // default Material controls on Android TV; this factory is what every
  // other media_kit surface in the app uses (no Material controls, Apple
  // TV render-size fallback).
  late final VideoController _controller =
      desktopVideoController(_player, tag: 'dual source');

  late String _currentVideoUrl;
  String? _audioUrl;
  String? _subtitleUrl;

  // Raw SRT text as downloaded — kept so subtitle offsets can be re-applied
  // without re-fetching the file.
  String? _rawSubtitle;
  String? _subtitlePath;
  int _subtitleOffsetMs = 0;

  // Audio sync: positive = audio is delayed (plays later) relative to video.
  double _audioDelaySec = 0;

  bool _busy = false;
  bool _errored = false;
  bool _isMuted = false;

  Future<void> _applyAudioTrack() async {
    try {
      if (_isMuted) {
        if (_audioUrl != null && _audioUrl!.isNotEmpty) {
          await _player.setAudioTrack(AudioTrack.uri(_audioUrl!));
        } else {
          await _player.setAudioTrack(AudioTrack.no());
        }
      } else {
        await _player.setAudioTrack(AudioTrack.auto());
      }
      await _player.setVolume(100);
    } catch (_) {}
  }

  Future<void> _toggleMute() async {
    setState(() => _isMuted = !_isMuted);
    await _applyAudioTrack();
  }

  @override
  void initState() {
    super.initState();
    _currentVideoUrl = widget.videoUrl;
    _audioUrl = widget.initialAudioUrl;
    _subtitleUrl = widget.subtitleUrl;
    _open();
  }

  @override
  void dispose() {
    // Paired with newDesktopPlayer: unregisters from the app-quit sweep.
    disposeDesktopPlayer(_player);
    super.dispose();
  }

  bool get _isLive => _player.state.duration <= Duration.zero;

  NativePlayer get _native => _player.platform as NativePlayer;

  // ----------------------------------------------------------- open / sync

  Future<void> _open({Duration? startAt}) async {
    setState(() {
      _busy = true;
      _errored = false;
    });
    try {
      final headers = Map<String, String>.from(widget.httpHeaders);
      if (!headers.containsKey('User-Agent') && !headers.containsKey('user-agent')) {
        headers['User-Agent'] = kDesktopStreamUserAgent;
      }
      final isLiveUrl = _currentVideoUrl.contains('.m3u8') ||
          _currentVideoUrl.contains('.ts') ||
          _currentVideoUrl.contains('live') ||
          _currentVideoUrl.contains('get.php');
      final openUrl = isLiveUrl ? LiveStreamFormat.urlFor(_currentVideoUrl) : _currentVideoUrl;

      await _player.open(
        Media(openUrl,
            start: startAt, httpHeaders: headers.isEmpty ? null : headers),
        play: false,
      );
      await _applyAudioTrack();
      await _applyAudioDelay();
      if (_subtitlePath != null) {
        await _applySubtitleTrack();
      } else if (_subtitleUrl != null && _rawSubtitle == null) {
        await _loadSubtitle(_subtitleUrl!);
      }
      if (startAt != null) await _player.seek(startAt);
      await _player.play();
    } catch (e) {
      if (mounted) {
        setState(() => _errored = true);
        _snack('تعذّر فتح البث: $e');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _askVideoUrl() async {
    final profiles = context.read<PlaylistManager>().profiles;

    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF1A1A1A),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'اختر مصدر البث (IPTV Source)',
                style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              if (profiles.isNotEmpty) ...[
                const Text('قوائم التشغيل المسجلة (Playlists):', style: TextStyle(color: Colors.cyanAccent, fontSize: 14)),
                const SizedBox(height: 8),
                SizedBox(
                  height: math.min(profiles.length * 60.0, 200.0),
                  child: ListView.builder(
                    itemCount: profiles.length,
                    itemBuilder: (context, index) {
                      final p = profiles[index];
                      return ListTile(
                        leading: const Icon(Icons.playlist_play, color: Colors.white),
                        title: Text(p.name, style: const TextStyle(color: Colors.white)),
                        subtitle: Text(p.mode == 'xtream' ? (p.xtreamServer ?? '') : (p.m3uUrl ?? ''),
                            style: const TextStyle(color: Colors.white54, fontSize: 12),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                        onTap: () => Navigator.of(ctx).pop('playlist:${p.id}'),
                      );
                    },
                  ),
                ),
                const Divider(color: Colors.white24),
              ],
              ElevatedButton.icon(
                onPressed: () => Navigator.of(ctx).pop('manual'),
                icon: const Icon(Icons.link),
                label: const Text('إدخال رابط مباشر أو ملف M3U جديد'),
              ),
            ],
          ),
        ),
      ),
    );

    if (choice == null) return;

    if (choice.startsWith('playlist:')) {
      final playlistId = choice.substring(9);
      final p = profiles.firstWhere((profile) => profile.id == playlistId);
      if (p.mode == 'm3u' && p.m3uUrl != null && p.m3uUrl!.isNotEmpty) {
        await _loadAndPickFromM3u(p.m3uUrl!);
      } else if (p.mode == 'xtream') {
        final server = p.xtreamServer?.trim() ?? '';
        final user = p.xtreamUsername?.trim() ?? '';
        final pass = p.xtreamPassword?.trim() ?? '';
        if (server.isNotEmpty && user.isNotEmpty && pass.isNotEmpty) {
          final sampleUrl = '$server/live/$user/$pass/stream_id.ts';
          final val = await _askText('رابط البث (Xtream)', sampleUrl);
          if (val != null && val.isNotEmpty) {
            setState(() => _currentVideoUrl = val);
            final pos = _player.state.position;
            await _open(startAt: _isLive ? null : pos);
          }
        }
      }
    } else if (choice == 'manual') {
      final value = await _askText('رابط البث المباشر أو ملف M3U', _currentVideoUrl);
      if (value == null || value.isEmpty) return;
      if (value.endsWith('.m3u') || value.endsWith('.m3u8') || value.contains('playlist') || value.contains('get.php?')) {
        await _loadAndPickFromM3u(value);
      } else {
        setState(() => _currentVideoUrl = value);
        final pos = _player.state.position;
        await _open(startAt: _isLive ? null : pos);
      }
    }
  }

  Future<void> _loadAndPickFromM3u(String m3uUrl) async {
    setState(() => _busy = true);
    try {
      final res = await http.get(Uri.parse(m3uUrl));
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      final body = utf8.decode(res.bodyBytes, allowMalformed: true);
      final channels = M3uParser.parse(body, playlistId: 'dual_source');
      if (channels.isEmpty) throw Exception('لم يتم العثور على قنوات في هذا الرابط');

      if (!mounted) return;
      final selectedChannel = await showDialog<Channel>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1A1A1A),
          title: Text('قنوات القائمة (${channels.length})', style: const TextStyle(color: Colors.white)),
          content: SizedBox(
            width: 500,
            height: 400,
            child: ListView.builder(
              itemCount: channels.length,
              itemBuilder: (context, index) {
                final ch = channels[index];
                return ListTile(
                  title: Text(ch.name, style: const TextStyle(color: Colors.white)),
                  subtitle: Text(ch.group, style: const TextStyle(color: Colors.white54, fontSize: 12)),
                  onTap: () => Navigator.of(ctx).pop(ch),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('إلغاء'),
            ),
          ],
        ),
      );

      if (selectedChannel != null) {
        setState(() => _currentVideoUrl = selectedChannel.url);
        final pos = _player.state.position;
        await _open(startAt: _isLive ? null : pos);
      }
    } catch (e) {
      _snack('تعذّر تحميل القنوات: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyAudioDelay() async {
    try {
      await _native.setProperty('audio-delay', _audioDelaySec.toStringAsFixed(3));
    } catch (_) {
      // Property unavailable on this build; sync still works via reopen.
    }
  }

  Future<void> _applySubtitleTrack() async {
    if (_subtitlePath == null) return;
    try {
      await _player.setSubtitleTrack(
        SubtitleTrack.uri(_subtitlePath!, title: 'External', language: 'ar'),
      );
    } catch (e) {
      _snack('تعذّر تطبيق الترجمة: $e');
    }
  }

  // ------------------------------------------------------- external audio

  Future<void> _nudgeAudio(double deltaSec) async {
    if (!mounted) return;
    setState(() {
      _audioDelaySec = double.parse((_audioDelaySec + deltaSec).toStringAsFixed(1));
    });
    await _applyAudioDelay();
  }

  Future<void> _askAudioUrl() async {
    final profiles = context.read<PlaylistManager>().profiles;

    final choice = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: const Color(0xFF1A1A1A),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'اختر مصدر الصوت الخارجي (External Audio)',
                style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 16),
              if (profiles.isNotEmpty) ...[
                const Text('قوائم التشغيل المسجلة (Playlists):', style: TextStyle(color: Colors.cyanAccent, fontSize: 14)),
                const SizedBox(height: 8),
                SizedBox(
                  height: math.min(profiles.length * 60.0, 180.0),
                  child: ListView.builder(
                    itemCount: profiles.length,
                    itemBuilder: (context, index) {
                      final p = profiles[index];
                      return ListTile(
                        leading: const Icon(Icons.audiotrack, color: Colors.cyanAccent),
                        title: Text(p.name, style: const TextStyle(color: Colors.white)),
                        subtitle: Text(p.mode == 'xtream' ? (p.xtreamServer ?? '') : (p.m3uUrl ?? ''),
                            style: const TextStyle(color: Colors.white54, fontSize: 12),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis),
                        onTap: () => Navigator.of(ctx).pop('playlist:${p.id}'),
                      );
                    },
                  ),
                ),
                const Divider(color: Colors.white24),
              ],
              ElevatedButton.icon(
                onPressed: () => Navigator.of(ctx).pop('manual'),
                icon: const Icon(Icons.link),
                label: const Text('إدخال رابط صوت مباشر أو ملف M3U'),
              ),
              if (_audioUrl != null && _audioUrl!.isNotEmpty) ...[
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: () => Navigator.of(ctx).pop('clear'),
                  icon: const Icon(Icons.clear, color: Colors.redAccent),
                  label: const Text('إزالة الصوت الخارجي (استعادة الصوت الأصلي)', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            ],
          ),
        ),
      ),
    );

    if (choice == null) return;

    if (choice == 'clear') {
      setState(() => _audioUrl = null);
      final pos = _player.state.position;
      await _open(startAt: _isLive ? null : pos);
      return;
    }

    if (choice.startsWith('playlist:')) {
      final playlistId = choice.substring(9);
      final p = profiles.firstWhere((profile) => profile.id == playlistId);
      if (p.mode == 'm3u' && p.m3uUrl != null && p.m3uUrl!.isNotEmpty) {
        await _pickAudioFromM3u(p.m3uUrl!);
      } else if (p.mode == 'xtream') {
        final server = p.xtreamServer?.trim() ?? '';
        final user = p.xtreamUsername?.trim() ?? '';
        final pass = p.xtreamPassword?.trim() ?? '';
        if (server.isNotEmpty && user.isNotEmpty && pass.isNotEmpty) {
          final sampleUrl = '$server/live/$user/$pass/stream_id.ts';
          final val = await _askText('رابط صوت قناة Xtream', sampleUrl);
          if (val != null && val.isNotEmpty) {
            setState(() => _audioUrl = val);
            final pos = _player.state.position;
            await _open(startAt: _isLive ? null : pos);
          }
        }
      }
    } else if (choice == 'manual') {
      final value = await _askText('رابط الصوت الخارجي أو ملف M3U', _audioUrl ?? '');
      if (value == null) return;
      if (value.isEmpty) {
        setState(() => _audioUrl = null);
        final pos = _player.state.position;
        await _open(startAt: _isLive ? null : pos);
        return;
      }
      if (value.endsWith('.m3u') || value.endsWith('.m3u8') || value.contains('playlist') || value.contains('get.php?')) {
        await _pickAudioFromM3u(value);
      } else {
        setState(() => _audioUrl = value);
        final pos = _player.state.position;
        await _open(startAt: _isLive ? null : pos);
      }
    }
  }

  Future<void> _pickAudioFromM3u(String m3uUrl) async {
    setState(() => _busy = true);
    try {
      final res = await http.get(Uri.parse(m3uUrl));
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      final body = utf8.decode(res.bodyBytes, allowMalformed: true);
      final channels = M3uParser.parse(body, playlistId: 'dual_source_audio');
      if (channels.isEmpty) throw Exception('لم يتم العثور على قنوات صوتية في هذا الرابط');

      if (!mounted) return;
      final selectedChannel = await showDialog<Channel>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1A1A1A),
          title: Text('اختر قناة الصوت (${channels.length})', style: const TextStyle(color: Colors.white)),
          content: SizedBox(
            width: 500,
            height: 400,
            child: ListView.builder(
              itemCount: channels.length,
              itemBuilder: (context, index) {
                final ch = channels[index];
                return ListTile(
                  leading: const Icon(Icons.audiotrack, color: Colors.cyanAccent),
                  title: Text(ch.name, style: const TextStyle(color: Colors.white)),
                  subtitle: Text(ch.group, style: const TextStyle(color: Colors.white54, fontSize: 12)),
                  onTap: () => Navigator.of(ctx).pop(ch),
                );
              },
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('إلغاء'),
            ),
          ],
        ),
      );

      if (selectedChannel != null) {
        setState(() => _audioUrl = selectedChannel.url);
        final pos = _player.state.position;
        await _open(startAt: _isLive ? null : pos);
      }
    } catch (e) {
      _snack('تعذّر تحميل قنوات الصوت: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // ------------------------------------------------------ external subtitles

  Future<void> _loadSubtitle(String url) async {
    if (!mounted) return;
    setState(() => _busy = true);
    try {
      final res = await http.get(Uri.parse(url));
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      _rawSubtitle = utf8.decode(res.bodyBytes, allowMalformed: true);
      _subtitleOffsetMs = 0;
      await _writeSubtitle();
    } catch (e) {
      if (mounted) _snack('تعذّر تحميل الترجمة: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Writes the currently-shifted SRT to a temp file and points mpv at it.
  Future<void> _writeSubtitle() async {
    final raw = _rawSubtitle;
    if (raw == null) return;
    final dir = await getTemporaryDirectory();
    final file = File(
      '${dir.path}/vesper_sub_${DateTime.now().microsecondsSinceEpoch}.srt',
    );
    await file.writeAsString(SrtShifter.shift(raw, _subtitleOffsetMs));
    final old = _subtitlePath;
    _subtitlePath = file.path;
    await _applySubtitleTrack();
    if (old != null) {
      try {
        await File(old).delete();
      } catch (_) {
        // Best-effort cleanup of the previous temp file.
      }
    }
  }

  Future<void> _shiftSubtitle(int deltaMs) async {
    if (_rawSubtitle == null) return;
    if (!mounted) return;
    setState(() => _subtitleOffsetMs += deltaMs);
    await _writeSubtitle();
  }

  Future<void> _askSubtitleUrl() async {
    final value = await _askText('رابط ملف الترجمة (SRT)', _subtitleUrl ?? '');
    if (value == null) return;
    if (value.isEmpty) {
      if (!mounted) return;
      setState(() => _subtitleUrl = null);
      await _player.setSubtitleTrack(SubtitleTrack.no());
      return;
    }
    if (!mounted) return;
    setState(() => _subtitleUrl = value);
    await _loadSubtitle(value);
  }

  // ------------------------------------------------------------- transport

  Future<void> _seekBy(int seconds) async {
    final target = _player.state.position + Duration(seconds: seconds);
    await _player.seek(target.isNegative ? Duration.zero : target);
  }

  Future<void> _goLive() async => _open();

  // ----------------------------------------------------------------- UI

  /// A plain `TextField` with `autofocus: true` raises the system keyboard
  /// the moment it gains focus, so on Android TV / Fire TV the dialog opens
  /// straight into the IME: the remote's arrows belong to the keyboard,
  /// nothing else on the dialog can be focused or pressed ("white screen,
  /// nothing I can press"), and Back leaves Flutter with no focus at all.
  /// [TvTextFieldGate] keeps the field `readOnly` (no input connection, no
  /// keyboard) until OK/Select is pressed on it — the same pattern as the
  /// playlist dialogs (`askGroupName`). The clipboard button still works
  /// without opening the keyboard.
  Future<String?> _askText(String label, String initial) async {
    final ctrl = TextEditingController(text: initial);
    // The gate's keyboard handling can pop the dialog (Back during editing);
    // guard every button/submit pop so a second one never escapes past the
    // route's own PoppedFuture barrier.
    var closed = false;

    final value = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(label),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              FocusNodeOwner(
                builder: (context, node) => TvTextFieldGate(
                  focusNode: node,
                  builder: (context, readOnly) => TextField(
                    controller: ctrl,
                    focusNode: node,
                    readOnly: readOnly,
                    autofocus: true,
                    keyboardType: TextInputType.url,
                    decoration: InputDecoration(hintText: label),
                    onSubmitted: (v) {
                      if (closed) return;
                      closed = true;
                      Navigator.of(ctx).pop(v);
                    },
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: OutlinedButton.icon(
                  autofocus: true,
                  onPressed: () async {
                    final data = await Clipboard.getData(Clipboard.kTextPlain);
                    final text = data?.text?.trim();
                    if (text != null && text.isNotEmpty) ctrl.text = text;
                  },
                  icon: const Icon(Icons.content_paste, size: 18),
                  label: Text(tr('Paste from clipboard')),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              if (closed) return;
              closed = true;
              Navigator.of(ctx).pop();
            },
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () {
              if (closed) return;
              closed = true;
              Navigator.of(ctx).pop(ctrl.text.trim());
            },
            child: Text(tr('Save')),
          ),
        ],
      ),
    );
    ctrl.dispose();
    return value;
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final subSec = (_subtitleOffsetMs / 1000).toStringAsFixed(1);
    final audioSec = _audioDelaySec.toStringAsFixed(1);
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            // Video surface
            Positioned.fill(
              child: Container(
                color: Colors.black,
                child: Video(controller: _controller, controls: NoVideoControls),
              ),
            ),
            // Loading overlay
            if (_busy)
              Positioned.fill(
                child: Container(
                  color: Colors.black54,
                  child: const Center(child: CircularProgressIndicator()),
                ),
              ),
            // Error overlay
            if (_errored && !_busy)
              Positioned.fill(
                child: Container(
                  color: Colors.black87,
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.error_outline, color: Colors.redAccent, size: 48),
                        const SizedBox(height: 12),
                        const Text(
                          'تعذّر تشغيل البث أو الرابط غير صالح',
                          style: TextStyle(color: Colors.white, fontSize: 16),
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          onPressed: () => _open(),
                          icon: const Icon(Icons.refresh),
                          label: const Text('إعادة المحاولة'),
                        ),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: _askVideoUrl,
                          child: const Text('تغيير الرابط / المصدر', style: TextStyle(color: Colors.cyanAccent)),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            // Integrated Top Bar
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Colors.black87, Colors.transparent],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                  ),
                ),
                child: Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.arrow_back, color: Colors.white),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.title,
                        style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        _isMuted ? Icons.volume_off : Icons.volume_up,
                        color: _isMuted ? Colors.redAccent : Colors.cyanAccent,
                      ),
                      tooltip: _isMuted ? 'إلغاء كتم صوت الفيديو الأصلي' : 'كتم صوت الفيديو الأصلي',
                      onPressed: _toggleMute,
                    ),
                  ],
                ),
              ),
            ),
            // Integrated Bottom Player Overlay Controls
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Colors.transparent, Colors.black87],
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Status Badge
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black54,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        'صوت الأصلي: ${_isMuted ? "مكتوم 🔇" : "مفعل 🔊"}  |  تأخير الصوت: ${audioSec}s  |  إزاحة الترجمة: ${subSec}s',
                        style: const TextStyle(color: Colors.white70, fontSize: 11),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: 10),
                    // Controls Wrap
                    Wrap(
                      alignment: WrapAlignment.center,
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        IconButton.filledTonal(
                          onPressed: () => _seekBy(-30),
                          icon: const Icon(Icons.replay_30, size: 20),
                          tooltip: '-30s',
                        ),
                        IconButton.filledTonal(
                          onPressed: () => _seekBy(-10),
                          icon: const Icon(Icons.replay_10, size: 20),
                          tooltip: '-10s',
                        ),
                        IconButton.filled(
                          onPressed: () => _player.playOrPause(),
                          icon: Icon(_player.state.playing ? Icons.pause : Icons.play_arrow),
                          iconSize: 28,
                        ),
                        IconButton.filledTonal(
                          onPressed: () => _seekBy(10),
                          icon: const Icon(Icons.forward_10, size: 20),
                          tooltip: '+10s',
                        ),
                        IconButton.filledTonal(
                          onPressed: () => _seekBy(30),
                          icon: const Icon(Icons.forward_30, size: 20),
                          tooltip: '+30s',
                        ),
                        FilledButton.icon(
                          onPressed: _isLive ? null : _goLive,
                          icon: const Icon(Icons.live_tv, size: 16),
                          label: const Text('مباشر'),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: _toggleMute,
                          icon: Icon(_isMuted ? Icons.volume_off : Icons.volume_up,
                              size: 18, color: _isMuted ? Colors.redAccent : Colors.cyanAccent),
                          label: Text(_isMuted ? 'صوت مكتوم' : 'كتم الصوت الأصلي'),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: _askVideoUrl,
                          icon: const Icon(Icons.tv, size: 18),
                          label: const Text('المصدر'),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: _askAudioUrl,
                          icon: const Icon(Icons.audiotrack, size: 18),
                          label: const Text('صوت خارجي'),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: _askSubtitleUrl,
                          icon: const Icon(Icons.subtitles, size: 18),
                          label: const Text('الترجمة'),
                        ),
                        OutlinedButton(
                          onPressed: () => _nudgeAudio(-0.1),
                          child: const Text('الصوت -0.1s'),
                        ),
                        OutlinedButton(
                          onPressed: () => _nudgeAudio(0.1),
                          child: const Text('الصوت +0.1s'),
                        ),
                        OutlinedButton(
                          onPressed: () => _shiftSubtitle(-500),
                          child: const Text('الترجمة -0.5s'),
                        ),
                        OutlinedButton(
                          onPressed: () => _shiftSubtitle(500),
                          child: const Text('الترجمة +0.5s'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
