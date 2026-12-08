import 'dart:convert';

import 'package:http/http.dart' as http;

/// Fetches public MahsaNet feeds, other public feeds, and user supplied
/// subscription/share links. It does not access MahsaNG's private backend.
class ServerRepository {
  ServerRepository({http.Client? client}) : _client = client ?? http.Client();

  final http.Client _client;

  static const supportedSchemes = <String>{
    'vless',
    'vmess',
    'trojan',
    'ss',
    'shadowsocks',
    'hysteria',
    'hysteria2',
    'hy2',
    'tuic',
    'anytls',
    'wireguard',
    'wg',
    'socks',
    'socks5',
    'socks5h',
    'socks4',
    'tt',
  };

  /// Public community feeds used by MahsaNG's free-config feature.
  static const mahsaFeeds = <String>[
    'https://raw.githubusercontent.com/mahsanet/MahsaFreeConfig/main/app/sub.txt',
    'https://raw.githubusercontent.com/mahsanet/MahsaFreeConfig/main/mci/sub_1.txt',
    'https://raw.githubusercontent.com/mahsanet/MahsaFreeConfig/main/mci/sub_2.txt',
    'https://raw.githubusercontent.com/mahsanet/MahsaFreeConfig/main/mci/sub_3.txt',
    'https://raw.githubusercontent.com/mahsanet/MahsaFreeConfig/main/mci/sub_4.txt',
    'https://raw.githubusercontent.com/mahsanet/MahsaFreeConfig/main/mtn/sub_1.txt',
    'https://raw.githubusercontent.com/mahsanet/MahsaFreeConfig/main/mtn/sub_2.txt',
    'https://raw.githubusercontent.com/mahsanet/MahsaFreeConfig/main/mtn/sub_3.txt',
    'https://raw.githubusercontent.com/mahsanet/MahsaFreeConfig/main/mtn/sub_4.txt',
  ];

  /// Iran bundle from morpheusadam. The raw GitHub URL is the primary
  /// source; jsDelivr is only a mirror fallback. Both are fetched on each
  /// automatic refresh (app launch / resume) and on manual refresh.
  static const iranBundleFeeds = <String>[
    'https://raw.githubusercontent.com/morpheusadam/v2ray-config/main/subs/bundles/iran.txt',
    'https://cdn.jsdelivr.net/gh/morpheusadam/v2ray-config@main/subs/bundles/iran.txt',
  ];

  /// Other independent public community feeds.
  static const otherFeeds = <String>[
    
    'https://raw.githubusercontent.com/0xRadikal/Free-v2ray-Configs/main/verified/configs_base64.txt',
    'https://cdn.jsdelivr.net/gh/0xRadikal/Free-v2ray-Configs@main/verified/configs_base64.txt',
    'https://raw.githubusercontent.com/3000S-HTTP/sNSub/main/output/best59_base64.txt',
    'https://cdn.jsdelivr.net/gh/3000S-HTTP/sNSub@main/output/best59_base64.txt',
    'https://raw.githubusercontent.com/morpheusadam/v2ray-config/main/subs/bundles/best.txt',
    'https://cdn.jsdelivr.net/gh/morpheusadam/v2ray-config@main/subs/bundles/best.txt',
    'https://raw.githubusercontent.com/chaishpish/free_server_v2ray/main/%40TFMTProto',
    'https://raw.githubusercontent.com/mahdibland/V2RayAggregator/master/sub/sub_merge.txt',
    'https://raw.githubusercontent.com/Pawdroid/Free-servers/main/sub',
    'https://raw.githubusercontent.com/ripaojiedian/freenode/main/sub',
    'https://raw.githubusercontent.com/peasoft/NoMoreWalls/master/list.txt',
  ];

  /// Backward-compatible aggregate list used by repository tests/tools.
  static const feeds = <String>[...iranBundleFeeds, ...otherFeeds];

  Future<List<String>> fetchLinks({
    int limit = 200,
    bool includeMahsa = true,
    bool includeOther = true,
    bool includeIran = false,
    List<String> customInputs = const <String>[],
  }) async {
    final unique = <String>{};

    // Import user-provided links first so a large public feed cannot push
    // the user's own servers out of the result limit.
    for (final input in customInputs) {
      final value = input.trim();
      if (value.isEmpty) continue;
      final uri = Uri.tryParse(value);
      if (uri != null &&
          (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.host.isNotEmpty) {
        final body = await _fetchOne(value);
        if (body != null) _addDecoded(unique, body, limit);
      } else if (value.startsWith('{')) {
        final converted = _xrayJsonToSingBoxJson(value);
        if (converted.isNotEmpty) {
          unique.add(converted);
        } else {
          _addDecoded(unique, value, limit);
        }
      } else {
        _addDecoded(unique, value, limit);
      }
      if (unique.length >= limit) {
        return unique.take(limit).toList(growable: false);
      }
    }

    final sources = <String>[
      if (includeMahsa) ...mahsaFeeds,
      if (includeOther) ...otherFeeds,
    ];
    final responses = await Future.wait(sources.map(_fetchOne));
    for (final body in responses) {
      if (body == null || body.isEmpty) continue;
      _addDecoded(unique, body, limit);
      if (unique.length >= limit) break;
    }

    // Keep the Iran bundle logically separate and use its mirror only when
    // the primary URL fails or contains no usable links.
    if (includeIran && unique.length < limit) {
      final iranLinks = await fetchIranLinks(limit: limit - unique.length);
      unique.addAll(iranLinks);
    }

    return unique.take(limit).toList(growable: false);
  }

  /// Fetches only the dedicated Morpheus Iran bundle. The CDN URL is a
  /// fallback, not a second feed: it is requested only if the raw URL fails
  /// or yields no supported links.
  ///
  /// IMPORTANT: preserve the order published by the source. Do not spread
  /// sample across the entire file: the source publishes a freshly rebuilt,
  /// measured bundle and its leading entries are its preferred candidates.
  /// Taking the first [limit] unique links lets the app try those candidates
  /// first instead of randomly mixing older/lower-ranked entries into them.
  Future<List<String>> fetchIranLinks({int limit = 120}) async {
    if (limit <= 0) return <String>[];

    for (final source in iranBundleFeeds) {
      final body = await _fetchOne(source);
      if (body == null || body.isEmpty) continue;

      final ordered = <String>[];
      final seen = <String>{};
      for (final rawLine in decodeFeed(body).split(RegExp(r'\r?\n'))) {
        final line = _cleanLine(rawLine);
        if (!isSupportedLink(line) || !seen.add(line)) continue;
        ordered.add(line);
        if (ordered.length >= limit) break;
      }
      if (ordered.isNotEmpty) return ordered;
    }
    return <String>[];
  }

  void _addDecoded(Set<String> unique, String body, int limit) {
    final trimmed = body.replaceFirst('\uFEFF', '').trim();
    if (trimmed.startsWith('{')) {
      final converted = _xrayJsonToSingBoxJson(trimmed);
      if (converted.isNotEmpty) unique.add(converted);
      return;
    }
    final decoded = decodeFeed(body);
    for (final rawLine in decoded.split(RegExp(r'\r?\n'))) {
      final line = _cleanLine(rawLine);
      if (isSupportedLink(line)) unique.add(line);
      if (unique.length >= limit) return;
    }
  }

  Future<String?> _fetchOne(String source) async {
    try {
      final response = await _client
          .get(
            Uri.parse(source),
            headers: const {
              'User-Agent': 'SMH-VPN/1.3 (Android)',
              'Accept': 'text/plain, application/octet-stream, */*',
              'Cache-Control': 'no-cache, no-store, max-age=0',
              'Pragma': 'no-cache',
              'Expires': '0',
            },
          )
          .timeout(const Duration(seconds: 18));
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      final body = response.body;
      final lower = body.trimLeft().toLowerCase();
      if (lower.startsWith('<!doctype html') || lower.startsWith('<html')) return null;
      if (lower.contains('api rate limit exceeded')) return null;
      return body;
    } catch (_) {
      return null;
    }
  }

  static String _cleanLine(String raw) {
    var line = raw.replaceFirst('\uFEFF', '').trim();
    if (line.startsWith('`') && line.endsWith('`') && line.length > 1) {
      line = line.substring(1, line.length - 1).trim();
    }
    return line;
  }

  static String decodeFeed(String body) {
    final trimmed = body.replaceFirst('\uFEFF', '').trim();
    if (trimmed.isEmpty) return '';

    // Accept a complete Xray JSON profile as a manual import. Convert supported
    // VLESS outbounds to standard share links understood by the sing-box importer.
    if (trimmed.startsWith('{')) {
      final converted = _xrayJsonToSingBoxJson(trimmed);
      if (converted.isNotEmpty) return converted;
    }

    final uriPattern = RegExp(
      r'^(vless|vmess|trojan|ss|shadowsocks|hysteria2?|hy2|tuic|anytls|wireguard|wg|socks|socks5h?|socks4|tt)://',
      caseSensitive: false,
    );
    final lines = trimmed.split(RegExp(r'\r?\n'));
    final hasPlainLinks = lines.any((line) => uriPattern.hasMatch(_cleanLine(line)));
    if (hasPlainLinks) {
      return lines
          .map(_cleanLine)
          .where((line) => line.isNotEmpty && !line.startsWith('#') && !line.startsWith('//'))
          .join('\n');
    }

    // Most subscription feeds are one Base64 document; some mirrors wrap the
    // Base64 at 64/76 columns or use URL-safe Base64 without padding.
    final compact = trimmed.replaceAll(RegExp(r'\s+'), '');
    final whole = _tryBase64(compact);
    if (whole != null && whole.contains('://')) {
      return whole
          .split(RegExp(r'\r?\n'))
          .map(_cleanLine)
          .where((line) => uriPattern.hasMatch(line))
          .join('\n');
    }

    // Also accept feeds that encode each link (or each line) separately.
    final decodedLines = <String>[];
    for (final rawLine in lines) {
      final line = _cleanLine(rawLine);
      if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) continue;
      if (uriPattern.hasMatch(line)) {
        decodedLines.add(line);
        continue;
      }
      final decoded = _tryBase64(line.replaceAll(RegExp(r'\s+'), ''));
      if (decoded == null) continue;
      for (final decodedLine in decoded.split(RegExp(r'\r?\n'))) {
        final candidate = _cleanLine(decodedLine);
        if (uriPattern.hasMatch(candidate)) decodedLines.add(candidate);
      }
    }
    return decodedLines.join('\n');
  }


  static String _xrayJsonToSingBoxJson(String source) {
    try {
      final root = jsonDecode(source);
      if (root is! Map<String, dynamic>) return '';
      final rawOutbounds = root['outbounds'];
      if (rawOutbounds is! List) return '';
      final converted = <Map<String, dynamic>>[];
      for (final raw in rawOutbounds) {
        if (raw is! Map) continue;
        final outbound = Map<String, dynamic>.from(raw);
        if ((outbound['protocol'] ?? '').toString().toLowerCase() != 'vless') continue;
        final settings = outbound['settings'];
        if (settings is! Map) continue;
        final vnext = settings['vnext'];
        if (vnext is! List || vnext.isEmpty || vnext.first is! Map) continue;
        final server = Map<String, dynamic>.from(vnext.first as Map);
        final users = server['users'];
        if (users is! List || users.isEmpty || users.first is! Map) continue;
        final user = Map<String, dynamic>.from(users.first as Map);
        final uuid = (user['id'] ?? '').toString();
        final address = (server['address'] ?? '').toString();
        final port = int.tryParse((server['port'] ?? '').toString());
        if (uuid.isEmpty || address.isEmpty || port == null) continue;

        final result = <String, dynamic>{
          'type': 'vless',
          'tag': (outbound['tag'] ?? root['remarks'] ?? 'Xray VLESS').toString(),
          'server': address,
          'server_port': port,
          'uuid': uuid,
          'packet_encoding': 'xudp',
        };
        if (user['flow'] != null && user['flow'].toString().isNotEmpty) {
          result['flow'] = user['flow'].toString();
        }

        final stream = outbound['streamSettings'];
        if (stream is Map) {
          final network = (stream['network'] ?? 'tcp').toString().toLowerCase();
          final security = (stream['security'] ?? 'none').toString().toLowerCase();
          if (security == 'tls') {
            final tlsSettings = stream['tlsSettings'];
            final tls = <String, dynamic>{'enabled': true};
            if (tlsSettings is Map) {
              if (tlsSettings['serverName'] != null) {
                tls['server_name'] = tlsSettings['serverName'].toString();
              }
              // Xray's pinnedPeerCertSha256 is a full-certificate SHA-256
              // hex pin. sing-box's certificate_pin_sha256 uses the same hash.
              final pin = tlsSettings['pinnedPeerCertSha256'];
              if (pin is String && pin.trim().isNotEmpty) {
                tls['certificate_pin_sha256'] = pin.trim();
              }
              if (tlsSettings['alpn'] is List) tls['alpn'] = tlsSettings['alpn'];
            }
            result['tls'] = tls;
          } else if (security == 'reality') {
            final realitySettings = stream['realitySettings'];
            final reality = <String, dynamic>{'enabled': true};
            if (realitySettings is Map) {
              if (realitySettings['serverName'] != null) reality['server_name'] = realitySettings['serverName'].toString();
              if (realitySettings['publicKey'] != null) reality['public_key'] = realitySettings['publicKey'].toString();
              if (realitySettings['shortId'] != null) reality['short_id'] = realitySettings['shortId'].toString();
            }
            result['tls'] = reality;
          }
          if (network == 'ws') {
            final wsSettings = stream['wsSettings'];
            final transport = <String, dynamic>{'type': 'ws'};
            if (wsSettings is Map) {
              if (wsSettings['path'] != null) transport['path'] = wsSettings['path'].toString();
              final headers = wsSettings['headers'];
              if (headers is Map && headers['Host'] != null) {
                transport['headers'] = <String, dynamic>{'Host': headers['Host'].toString()};
              }
            }
            result['transport'] = transport;
          } else if (network == 'grpc') {
            final grpc = stream['grpcSettings'];
            final transport = <String, dynamic>{'type': 'grpc'};
            if (grpc is Map && grpc['serviceName'] != null) {
              transport['service_name'] = grpc['serviceName'].toString();
            }
            result['transport'] = transport;
          }
        }
        converted.add(result);
      }
      if (converted.isEmpty) return '';
      return jsonEncode(<String, dynamic>{'outbounds': converted});
    } catch (_) {
      return '';
    }
  }

  static String? _tryBase64(String value) {
    if (value.length < 12 || !RegExp(r'^[A-Za-z0-9_+/=-]+$').hasMatch(value)) {
      return null;
    }
    try {
      final normalized = base64.normalize(value.replaceAll('-', '+').replaceAll('_', '/'));
      return utf8.decode(base64.decode(normalized));
    } catch (_) {
      return null;
    }
  }

  static bool isSupportedLink(String line) {
    final separator = line.indexOf('://');
    if (separator <= 0) return false;
    final scheme = line.substring(0, separator).toLowerCase();
    if (!supportedSchemes.contains(scheme)) return false;
    final rest = line.substring(separator + 3).trim();
    return rest.isNotEmpty &&
        !rest.contains('example.com') &&
        !rest.contains('0.0.0.0') &&
        !rest.contains('203.0.113.');
  }

  void close() => _client.close();
}
