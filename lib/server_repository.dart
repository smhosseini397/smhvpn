import 'dart:convert';

import 'package:http/http.dart' as http;

/// Fetches community-published share links. These endpoints are third-party,
/// can change without notice, and their nodes are not operated by SMH VPN.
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
  };

  static const feeds = <String>[
    'https://raw.githubusercontent.com/mahdibland/V2RayAggregator/master/sub/sub_merge.txt',
    'https://raw.githubusercontent.com/peasoft/NoMoreWalls/master/list.txt',
  ];

  Future<List<String>> fetchLinks({int limit = 80}) async {
    final unique = <String>{};
    for (final source in feeds) {
      try {
        final response = await _client
            .get(Uri.parse(source), headers: const {'User-Agent': 'SMH-VPN/1.0'})
            .timeout(const Duration(seconds: 15));
        if (response.statusCode < 200 || response.statusCode >= 300) continue;
        final decoded = decodeFeed(response.body);
        for (final line in decoded.split(RegExp(r'\r?\n'))) {
          final link = line.trim();
          if (isSupportedLink(link)) unique.add(link);
          if (unique.length >= limit) return unique.take(limit).toList();
        }
      } catch (_) {
        // A failed feed must not prevent trying the next source.
      }
    }
    return unique.take(limit).toList();
  }

  static String decodeFeed(String body) {
    final trimmed = body.trim();
    if (trimmed.isEmpty) return '';

    // Most feeds are plain text. Decode only when no supported URI appears and
    // the whole payload looks like a base64 subscription.
    if (RegExp(
      r'^(vless|vmess|trojan|ss|shadowsocks|hysteria2?|hy2|tuic|anytls|wireguard|wg)://',
      caseSensitive: false,
      multiLine: true,
    ).hasMatch(trimmed)) {
      return trimmed;
    }

    final compact = trimmed.replaceAll(RegExp(r'\s+'), '');
    if (compact.length < 16 || !RegExp(r'^[A-Za-z0-9_+/=-]+$').hasMatch(compact)) {
      return trimmed;
    }
    try {
      final normalized = base64.normalize(compact.replaceAll('-', '+').replaceAll('_', '/'));
      final result = utf8.decode(base64.decode(normalized));
      if (result.contains('://')) return result;
    } catch (_) {
      // Keep original body if it is not valid base64.
    }
    return trimmed;
  }

  static bool isSupportedLink(String line) {
    final separator = line.indexOf('://');
    if (separator <= 0) return false;
    final scheme = line.substring(0, separator).toLowerCase();
    if (!supportedSchemes.contains(scheme)) return false;
    // Reject malformed/placeholder entries before handing them to libbox.
    final rest = line.substring(separator + 3).trim();
    return rest.isNotEmpty &&
        !rest.contains('example.com') &&
        !rest.contains('0.0.0.0') &&
        !rest.contains('203.0.113.');
  }

  void close() => _client.close();
}
