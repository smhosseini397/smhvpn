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
        final normalized = normalizeManualJson(value);
        if (normalized.isNotEmpty) unique.add(normalized);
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
      final normalized = normalizeManualJson(trimmed);
      if (normalized.isNotEmpty) unique.add(normalized);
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
    // VLESS outbounds to native sing-box outbound JSON for the importer.
    if (trimmed.startsWith('{')) {
      return normalizeManualJson(trimmed);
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


  /// Converts a pasted Xray JSON profile to the sing-box outbound format
  /// accepted by SingBox.importServerConfigs. Already-native sing-box JSON is
  /// passed through unchanged. Returning an empty string means the JSON does
  /// not contain a supported proxy profile.
  static String normalizeManualJson(String source) {
    try {
      final decoded = jsonDecode(source);
      if (decoded is! Map) return '';
      final root = Map<String, dynamic>.from(decoded);
      final outbounds = root['outbounds'];
      if (outbounds is! List || outbounds.isEmpty) return '';

      final hasXrayOutbounds = outbounds.any((item) =>
          item is Map && (item['protocol']?.toString().isNotEmpty ?? false));
      if (hasXrayOutbounds) return _xrayJsonToSingBoxJson(source);

      // sing-box JSON uses `type` and `server`; preserve the complete object
      // so importServerConfigs can extract its proxy outbounds/endpoints.
      final hasSingBoxProxy = outbounds.any((item) =>
          item is Map &&
          (item['type']?.toString().isNotEmpty ?? false) &&
          (item['server']?.toString().isNotEmpty ?? false));
      if (hasSingBoxProxy) return jsonEncode(root);
      return '';
    } catch (_) {
      return '';
    }
  }

  static String _xrayJsonToSingBoxJson(String source) {
    try {
      final decodedRoot = jsonDecode(source);
      if (decodedRoot is! Map) return '';
      final root = Map<String, dynamic>.from(decodedRoot);
      final rawOutbounds = root['outbounds'];
      if (rawOutbounds is! List) return '';

      final converted = <Map<String, dynamic>>[];
      for (final raw in rawOutbounds) {
        if (raw is! Map) continue;
        final outbound = Map<String, dynamic>.from(raw);
        if ((outbound['protocol'] ?? '').toString().toLowerCase() != 'vless') {
          continue;
        }

        final settings = outbound['settings'];
        if (settings is! Map) continue;
        final vnext = settings['vnext'];
        if (vnext is! List || vnext.isEmpty || vnext.first is! Map) continue;

        final server = Map<String, dynamic>.from(vnext.first as Map);
        final users = server['users'];
        if (users is! List || users.isEmpty || users.first is! Map) continue;

        final user = Map<String, dynamic>.from(users.first as Map);
        final uuid = (user['id'] ?? '').toString().trim();
        final address = (server['address'] ?? '').toString().trim();
        final port = int.tryParse((server['port'] ?? '').toString());
        if (uuid.isEmpty || address.isEmpty || port == null || port < 1 || port > 65535) {
          continue;
        }

        // The root remarks are the human-facing profile name in Xray exports.
        // Prefer it to the usually generic outbound tag (often just "proxy").
        final result = <String, dynamic>{
          'type': 'vless',
          'tag': (root['remarks'] ?? outbound['tag'] ?? 'Xray VLESS').toString(),
          'server': address,
          'server_port': port,
          'uuid': uuid,
        };
        final flow = user['flow']?.toString().trim() ?? '';
        if (flow.isNotEmpty) result['flow'] = flow;
        final encryption = user['encryption']?.toString().trim() ?? '';
        if (encryption.isNotEmpty && encryption.toLowerCase() != 'none') {
          result['encryption'] = encryption;
        }

        final stream = outbound['streamSettings'] ?? outbound['stream_settings'];
        if (stream is Map) {
          final network = (stream['network'] ?? 'tcp').toString().toLowerCase();
          final security = (stream['security'] ?? 'none').toString().toLowerCase();

          if (security == 'tls') {
            final rawTls = stream['tlsSettings'] ?? stream['tls_settings'];
            final tls = <String, dynamic>{'enabled': true};
            if (rawTls is Map) {
              final tlsSettings = Map<String, dynamic>.from(rawTls);
              final serverName = tlsSettings['serverName'] ?? tlsSettings['server_name'];
              if (serverName != null && serverName.toString().trim().isNotEmpty) {
                tls['server_name'] = serverName.toString().trim();
              }

              // Preserve Xray's certificate pin in the normalized profile.
              // The app removes this field only at the native import boundary
              // when the bundled sing-box core does not recognize it.
              final pin = tlsSettings['pinnedPeerCertSha256'] ??
                  tlsSettings['pinned_peer_cert_sha256'];
              if (pin is String && pin.trim().isNotEmpty) {
                tls['certificate_pin_sha256'] = pin.trim();
              }
              if (tlsSettings['alpn'] is List) {
                tls['alpn'] = (tlsSettings['alpn'] as List)
                    .map((item) => item.toString())
                    .toList(growable: false);
              }
              final allowInsecure = tlsSettings['allowInsecure'] ?? tlsSettings['allow_insecure'];
              if (allowInsecure == true) tls['insecure'] = true;
            }
            result['tls'] = tls;
          } else if (security == 'reality') {
            final rawReality = stream['realitySettings'] ?? stream['reality_settings'];
            final reality = <String, dynamic>{'enabled': true};
            if (rawReality is Map) {
              final realitySettings = Map<String, dynamic>.from(rawReality);
              final serverName = realitySettings['serverName'] ?? realitySettings['server_name'];
              final publicKey = realitySettings['publicKey'] ?? realitySettings['public_key'];
              final shortId = realitySettings['shortId'] ?? realitySettings['short_id'];
              if (serverName != null) reality['server_name'] = serverName.toString();
              if (publicKey != null) reality['public_key'] = publicKey.toString();
              if (shortId != null) reality['short_id'] = shortId.toString();
            }
            result['tls'] = reality;
          }

          if (network == 'ws') {
            final rawWs = stream['wsSettings'] ?? stream['ws_settings'];
            final transport = <String, dynamic>{'type': 'ws'};
            if (rawWs is Map) {
              final wsSettings = Map<String, dynamic>.from(rawWs);
              final path = wsSettings['path'];
              if (path != null && path.toString().isNotEmpty) {
                transport['path'] = path.toString();
              }

              // Keep every supplied WebSocket header, not just Host. Some
              // gateways validate User-Agent or other custom request headers.
              final rawHeaders = wsSettings['headers'];
              if (rawHeaders is Map) {
                final headers = <String, String>{};
                rawHeaders.forEach((key, value) {
                  if (key != null && value != null) {
                    headers[key.toString()] = value.toString();
                  }
                });
                if (headers.isNotEmpty) transport['headers'] = headers;
              }

              final maxEarlyData = wsSettings['maxEarlyData'] ?? wsSettings['max_early_data'];
              if (maxEarlyData is num && maxEarlyData > 0) {
                transport['max_early_data'] = maxEarlyData;
              }
              final earlyDataHeader = wsSettings['earlyDataHeaderName'] ??
                  wsSettings['early_data_header_name'];
              if (earlyDataHeader != null && earlyDataHeader.toString().isNotEmpty) {
                transport['early_data_header_name'] = earlyDataHeader.toString();
              }
            }
            result['transport'] = transport;
          } else if (network == 'grpc') {
            final rawGrpc = stream['grpcSettings'] ?? stream['grpc_settings'];
            final transport = <String, dynamic>{'type': 'grpc'};
            if (rawGrpc is Map) {
              final grpc = Map<String, dynamic>.from(rawGrpc);
              final serviceName = grpc['serviceName'] ?? grpc['service_name'];
              if (serviceName != null) transport['service_name'] = serviceName.toString();
            }
            result['transport'] = transport;
          }
        }

        converted.add(result);
      }

      if (converted.isEmpty) return '';
      // importServerConfigs accepts a sing-box config containing outbounds;
      // inbound, DNS and Xray routing policy are app-level concerns and are
      // intentionally not copied into an individual server profile.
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
