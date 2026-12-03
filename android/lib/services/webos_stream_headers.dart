import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../models/stream_drm.dart';
import '../utils/desktop_platform.dart';

/// What an LG TV's player is given as a stream's request headers.
///
/// `video_player_webos` ignores `httpHeaders` except one entry named
/// `payload`: that one is handed to the TV's own media pipeline as its load
/// options (JSON). Those options are where the pipeline's request headers
/// go, in the shape webOS's `com.webos.media` `load` takes:
///
///     {"option":{"transmission":{
///        "httpHeader":{"referer":"…","userAgent":"…","cookies":"…"},
///        "extraHttpHeader":{"X-Token":"…"}}}}
///
/// Without this a playlist's User-Agent / Referer / Cookie never reached the
/// server and such a channel answered 403 on the TV while playing on every
/// other platform. **Not tried on a TV yet** (dev-notes/webos.md); a channel
/// without headers is untouched, so a wrong guess can only cost the channels
/// that need headers.
///
/// Everywhere else this is the identity.
Map<String, String> webosPlayerHeaders(Uri uri, Map<String, String> headers) {
  if (!isWebOS || headers.isEmpty) return headers;
  // The DRM and lineage tags are for the Android player alone and are never
  // sent to a server; a TV can't use them.
  final real = StreamDrm.withoutDrm(headers);
  final secure = uri.scheme.toLowerCase() == 'https';
  final http = <String, String>{};
  final extra = <String, String>{};
  var dropped = false;
  for (final e in real.entries) {
    final name = e.key;
    final value = e.value;
    if (value.isEmpty ||
        !_token.hasMatch(name) ||
        value.contains('\r') ||
        value.contains('\n') ||
        value.contains('\u0000')) {
      continue;
    }
    final lower = name.toLowerCase();
    if (_framing.contains(lower)) continue;
    // The TV's media pipeline does not check a TLS certificate, so a Cookie
    // or an Authorization would go to whoever answers the name. Android's
    // player checks. Keep them off https here too — flip this after a test
    // on a real TV if such a channel really needs them.
    if (secure && (lower == 'cookie' || lower == 'authorization')) {
      dropped = true;
      continue;
    }
    switch (lower) {
      case 'referer':
      case 'referrer':
        http['referer'] = value;
      case 'user-agent':
        http['userAgent'] = value;
      case 'cookie':
        http['cookies'] = value;
      default:
        extra[name] = value;
    }
  }
  if (http.isEmpty && extra.isEmpty) {
    if (dropped) _logOnce('credentials on an https link were not sent');
    return real;
  }
  final names = <String>[
    if (http.containsKey('referer')) 'referer',
    if (http.containsKey('userAgent')) 'user-agent',
    if (http.containsKey('cookies')) 'cookie',
    if (extra.isNotEmpty) '${extra.length} other',
    if (dropped) 'credentials on https dropped',
  ];
  _logOnce('sent with the stream: ${names.join(', ')}');
  return {
    ...real,
    'payload': jsonEncode({
      'option': {
        'transmission': {
          if (http.isNotEmpty) 'httpHeader': http,
          if (extra.isNotEmpty) 'extraHttpHeader': extra,
        },
      },
    }),
  };
}

/// RFC 7230 token: a header name a server will accept.
final _token = RegExp(r"^[!#$%&'*+\-.^_`|~0-9A-Za-z]+$");

/// Hop-by-hop and framing headers: the pipeline sets its own.
const _framing = {
  'host',
  'connection',
  'content-length',
  'transfer-encoding',
  'keep-alive',
  'proxy-connection',
  'te',
  'trailer',
  'upgrade',
};

/// Header names only, never values (they can carry a token or a cookie).
bool _logged = false;
void _logOnce(String what) {
  if (_logged) return;
  _logged = true;
  debugPrint('webOS stream headers: $what');
}
