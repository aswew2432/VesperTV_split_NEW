import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:provider/provider.dart';

import '../l10n/l10n.dart';
import '../models/channel.dart';
import '../models/playlist_profile.dart';
import '../services/app_preferences.dart';
import '../services/audio_delay.dart';
import '../services/dual_source.dart';
import '../services/m3u_parser.dart';
import '../services/playback_service.dart';
import '../services/playlist_manager.dart';
import 'audio_delay_adjuster.dart';
import 'top_notice_overlay.dart';
import 'tv_menu_tile.dart';
import 'tv_text_field_gate.dart';

/// One picked external stream: its link, a name to show and the headers it
/// needs.
typedef ExternalStream = ({String url, String name, Map<String, String> headers});

/// Dual source, inside the player (owner, 2026-12-03: "i want it in the
/// orginal player the dual screen feture and audio thing and delay not it
/// own player"): the picture and the sound can each come from the channel's
/// own stream or from another link, and the stream's own sound can be
/// turned off. The same sheet on every player; [DualSource] holds the state
/// and each player applies it ([applyVideoUrl] switches the picture, the
/// sound follows the playing stream).
///
/// Audio delay is the player's own Audio sync control ([showAudioDelayAdjuster]),
/// one row below: it moves the picture against the clock the second sound
/// follows, so it lines an external sound up too.
Future<void> showDualSourceSheet(
  BuildContext context, {
  required Channel channel,
  required Future<void> Function(
          String? url, Map<String, String> headers, Channel own)
      applyVideoUrl,
}) {
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: const Color(0xFF1A1A1A),
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (sheet) => SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(sheet).size.height * 0.85),
        child: SingleChildScrollView(
          child: _DualSourceSheet(
              channel: channel, applyVideoUrl: applyVideoUrl),
        ),
      ),
    ),
  );
}

/// Android: [url] becomes the playing channel's stream (null = [own], the
/// channel's own stream again), exactly like a Sources pick — same channel,
/// same guide, only the stream changes.
Future<void> applyDualVideoUrl(PlaybackService playback, Channel channel,
    String? url, Map<String, String> headers, Channel own) async {
  if (url == null) {
    await playback.playLiveSource(own);
    return;
  }
  await playback.playLiveSource(channel.copyWith(url: url, httpHeaders: headers));
}

class _DualSourceSheet extends StatelessWidget {
  const _DualSourceSheet({required this.channel, required this.applyVideoUrl});

  /// The channel playing when the sheet opened (with an external picture on,
  /// the copy that carries the external link).
  final Channel channel;
  final Future<void> Function(
          String? url, Map<String, String> headers, Channel own)
      applyVideoUrl;

  @override
  Widget build(BuildContext context) {
    final delay = context.watch<AppPreferences>().audioDelayMs;
    return AnimatedBuilder(
      animation: DualSource.instance,
      builder: (context, _) {
        final d = DualSource.instance;
        final own = d.ownChannel ?? channel;
        // The channel's own sound next to an external picture.
        final ownSound = d.videoUrl != null && d.audioUrl == own.url;
        final externalSound = d.audioUrl != null && !ownSound;
        Widget check(bool on) => Icon(
            on ? Icons.check_circle : Icons.circle_outlined,
            color: on ? Colors.amber : Colors.white54);
        Widget head(String text) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
              child: Text(text,
                  style: const TextStyle(
                      color: Colors.white54,
                      fontSize: 12,
                      fontWeight: FontWeight.bold)),
            );
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
              child: Text(tr('Dual source'),
                  style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16)),
            ),
            head(tr('Picture')),
            TvMenuTile(
              autofocus: true,
              leading: check(d.videoUrl == null),
              title: tr("This channel's stream"),
              subtitle: d.videoUrl == null ? channel.name : own.name,
              onTap: () async {
                if (d.videoUrl == null) return;
                // Read before the state forgets it.
                final back = own;
                d.setVideo(null);
                await applyVideoUrl(null, const {}, back);
              },
            ),
            TvMenuTile(
              leading: check(d.videoUrl != null),
              title: tr('External picture…'),
              subtitle: d.videoUrl == null ? null : _hostOf(d.videoUrl!),
              onTap: () async {
                final picked = await pickExternalStream(context,
                    title: tr('External picture…'),
                    hint: tr('Enter a stream link or an M3U playlist'),
                    initial: d.videoUrl);
                if (picked == null) return;
                d.setVideo(picked.url, name: picked.name, own: channel);
                await applyVideoUrl(picked.url, picked.headers, own);
              },
            ),
            head(tr('Sound')),
            TvMenuTile(
              leading: check(d.audioUrl == null && !d.muteOriginal),
              title: tr("The picture's own sound"),
              onTap: () {
                d.setAudio(null);
                d.setMuteOriginal(false);
              },
            ),
            if (DualSource.soundSupported && d.videoUrl != null)
              TvMenuTile(
                leading: check(ownSound),
                title: tr("The channel's sound"),
                subtitle: own.name,
                onTap: () => d.setAudio(own.url,
                    name: own.name, headers: own.httpHeaders),
              ),
            if (DualSource.soundSupported)
              TvMenuTile(
                leading: check(externalSound),
                title: tr('External sound…'),
                subtitle: externalSound ? _hostOf(d.audioUrl!) : null,
                onTap: () async {
                  final picked = await pickExternalStream(context,
                      title: tr('External sound…'),
                      hint: tr('Enter a sound link or an M3U playlist'),
                      initial: externalSound ? d.audioUrl : null);
                  if (picked == null) return;
                  d.setAudio(picked.url,
                      name: picked.name, headers: picked.headers);
                  d.setMuteOriginal(false);
                },
              ),
            TvMenuTile(
              leading: check(d.audioUrl == null && d.muteOriginal),
              title: tr('No sound'),
              onTap: () {
                d.setAudio(null);
                d.setMuteOriginal(true);
              },
            ),
            head(tr('Sync')),
            TvMenuTile(
              icon: Icons.av_timer,
              title: tr('Audio sync'),
              subtitle: AudioDelay.label(delay),
              onTap: () => showAudioDelayAdjuster(context),
            ),
            if (d.active)
              TvMenuTile(
                icon: Icons.power_settings_new,
                title: tr('Turn everything off'),
                onTap: () async {
                  final back = own;
                  final hadVideo = d.videoUrl != null;
                  d.clear();
                  if (hadVideo) await applyVideoUrl(null, const {}, back);
                },
              ),
          ],
        );
      },
    );
  }
}

String _hostOf(String url) {
  final host = Uri.tryParse(url)?.host ?? '';
  return host.isEmpty ? url : host;
}

/// A list of channels, not one stream: an `.m3u` file or an Xtream `get.php`
/// link. (`.m3u8` is an HLS *stream* — it stays a link.)
bool _looksLikePlaylist(String url) {
  final lower = url.toLowerCase();
  return lower.split('?').first.endsWith('.m3u') || lower.contains('get.php?');
}

/// Asks for an external stream: a link typed in (a stream, or an M3U playlist
/// to pick a channel from), or a channel of one of the viewer's own playlists.
/// Null when cancelled.
Future<ExternalStream?> pickExternalStream(BuildContext context,
    {required String title, required String hint, String? initial}) async {
  final playlist = context.read<PlaylistManager>();
  final profiles = playlist.profiles;
  final choice = await showModalBottomSheet<String>(
    context: context,
    backgroundColor: const Color(0xFF1A1A1A),
    isScrollControlled: true,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (sheet) => SafeArea(
      child: ConstrainedBox(
        constraints:
            BoxConstraints(maxHeight: MediaQuery.of(sheet).size.height * 0.8),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                child: Text(title,
                    style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 16)),
              ),
              TvMenuTile(
                autofocus: true,
                icon: Icons.link,
                title: tr('Enter a link'),
                onTap: () => Navigator.of(sheet).pop('manual'),
              ),
              if (profiles.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: Text(tr('Playlists'),
                      style: const TextStyle(
                          color: Colors.white54, fontSize: 12)),
                ),
              for (final p in profiles)
                TvMenuTile(
                  icon: Icons.playlist_play,
                  title: p.name,
                  subtitle: p.mode == 'xtream'
                      ? (p.xtreamServer ?? '')
                      : (p.m3uUrl ?? ''),
                  onTap: () => Navigator.of(sheet).pop('playlist:${p.id}'),
                ),
            ],
          ),
        ),
      ),
    ),
  );
  if (choice == null || !context.mounted) return null;
  if (choice == 'manual') {
    final value = await askStreamLink(context, hint: hint, initial: initial ?? '');
    if (value == null || value.isEmpty || !context.mounted) return null;
    if (_looksLikePlaylist(value)) return _pickFromPlaylist(context, value);
    return (url: value, name: _hostOf(value), headers: const <String, String>{});
  }
  PlaylistProfile? profile;
  for (final p in profiles) {
    if (p.id == choice.substring(9)) {
      profile = p;
      break;
    }
  }
  if (profile == null) return null;
  // The channels the app already has for this playlist (its live ones).
  final channels = playlist.visibleChannels(playlistId: profile.id, category: 'tv');
  if (channels.isNotEmpty) return _toStream(await _pickChannel(context, channels));
  // Not loaded on this device: its M3U, downloaded.
  final url =
      profile.mode == 'xtream' ? _xtreamM3u(profile) : profile.m3uUrl?.trim();
  if (url == null || url.isEmpty) {
    TopNotice.show(tr('No channels found in this link'));
    return null;
  }
  return _pickFromPlaylist(context, url);
}

/// An Xtream playlist's own M3U link (`get.php`).
String? _xtreamM3u(PlaylistProfile p) {
  final server = p.xtreamServer?.trim() ?? '';
  final user = p.xtreamUsername?.trim() ?? '';
  final pass = p.xtreamPassword?.trim() ?? '';
  if (server.isEmpty || user.isEmpty || pass.isEmpty) return null;
  final base = server.endsWith('/') ? server.substring(0, server.length - 1) : server;
  return '$base/get.php?username=$user&password=$pass&type=m3u_plus';
}

/// Downloads an M3U playlist and lets the viewer pick one of its channels.
Future<ExternalStream?> _pickFromPlaylist(BuildContext context, String url) async {
  List<Channel> channels;
  try {
    final res = await http.get(Uri.parse(url));
    if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
    channels = M3uParser.parse(
        utf8.decode(res.bodyBytes, allowMalformed: true),
        playlistId: 'dual_source');
    if (channels.isEmpty) {
      throw Exception(tr('No channels found in this link'));
    }
  } catch (e) {
    TopNotice.show(
        tr('Could not load the playlist: {error}', {'error': '$e'}));
    return null;
  }
  if (!context.mounted) return null;
  return _toStream(await _pickChannel(context, channels));
}

ExternalStream? _toStream(Channel? picked) => picked == null
    ? null
    : (url: picked.url, name: picked.name, headers: picked.httpHeaders);

/// Lets the viewer pick one of [channels] (name or group search).
Future<Channel?> _pickChannel(BuildContext context, List<Channel> channels) {
  return showDialog<Channel>(
    context: context,
    builder: (ctx) => _ChannelPickerDialog(channels: channels),
  );
}

class _ChannelPickerDialog extends StatefulWidget {
  const _ChannelPickerDialog({required this.channels});

  final List<Channel> channels;

  @override
  State<_ChannelPickerDialog> createState() => _ChannelPickerDialogState();
}

class _ChannelPickerDialogState extends State<_ChannelPickerDialog> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final q = _query;
    final shown = q.isEmpty
        ? widget.channels
        : widget.channels
            .where((c) =>
                c.name.toLowerCase().contains(q) ||
                c.group.toLowerCase().contains(q))
            .toList();
    return AlertDialog(
      backgroundColor: const Color(0xFF1A1A1A),
      title: Text(tr('Pick a channel'),
          style: const TextStyle(color: Colors.white)),
      content: SizedBox(
        width: 520,
        height: 420,
        child: Column(
          children: [
            // Gated like the link field: a plain TextField would raise the TV
            // keyboard at once and take the remote's arrows with it.
            FocusNodeOwner(
              builder: (context, node) => TvTextFieldGate(
                focusNode: node,
                builder: (context, readOnly) => TextField(
                  focusNode: node,
                  readOnly: readOnly,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    hintText: tr('Search'),
                    prefixIcon: const Icon(Icons.search, color: Colors.white54),
                  ),
                  onChanged: (v) =>
                      setState(() => _query = v.trim().toLowerCase()),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Expanded(
              child: shown.isEmpty
                  ? Center(
                      child: Text(tr('No channels found in this link'),
                          style: const TextStyle(color: Colors.white70)))
                  : ListView.builder(
                      itemCount: shown.length,
                      itemBuilder: (context, index) {
                        final ch = shown[index];
                        return TvMenuTile(
                          icon: Icons.live_tv,
                          autofocus: index == 0 && q.isEmpty,
                          title: ch.name,
                          subtitle: ch.group,
                          onTap: () => Navigator.of(context).pop(ch),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(tr('Cancel')),
        ),
      ],
    );
  }
}

/// A plain `TextField` with `autofocus: true` raises the system keyboard
/// the moment it gains focus, so on Android TV / Fire TV the dialog opens
/// straight into the IME: the remote's arrows belong to the keyboard,
/// nothing else on the dialog can be focused or pressed ("white screen,
/// nothing I can press"), and Back leaves Flutter with no focus at all.
/// [TvTextFieldGate] keeps the field `readOnly` (no input connection, no
/// keyboard) until OK/Select is pressed on it — the same pattern as the
/// playlist dialogs. The clipboard button still works without opening the
/// keyboard.
Future<String?> askStreamLink(BuildContext context,
    {required String hint, String initial = ''}) async {
  final ctrl = TextEditingController(text: initial);
  // The gate's keyboard handling can pop the dialog (Back during editing);
  // guard every button/submit pop so a second one never escapes past the
  // route's own barrier.
  var closed = false;
  final value = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: const Color(0xFF1A1A1A),
      title: Text(tr('Link')),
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
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(hintText: hint),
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
