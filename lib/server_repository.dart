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

  // Mix of plain-text and Base64 subscriptions. Multiple independent sources
  // are used because public repositories can be temporarily unavailable.
  static const feeds = <String>[
    'https://raw.githubusercontent.com/ermaozi/get_subscribe/main/subscribe/v2ray.txt',
    'https://raw.githubusercontent.com/mahdibland/V2RayAggregator/master/sub/sub_merge.txt',
    'https://raw.githubusercontent.com/Pawdroid/Free-servers/main/sub',
    'https://raw.githubusercontent.com/ripaojiedian/freenode/main/sub',
    'https://raw.githubusercontent.com/peasoft/NoMoreWalls/master/list.txt',
  ];

  Future<List<String>> fetchLinks({int limit = 120}) async {
    final unique = <String>{};
    // Fetch feeds in parallel so one slow/dead source cannot delay all others.
    final responses = await Future.wait(feeds.map(_fetchOne));
    for (final body in responses) {
      if (body == null || body.isEmpty) continue;
      for (final line in decodeFeed(body).split(RegExp(r'\r?\n'))) {
        final link = line.trim().replaceFirst('\uFEFF', '');
        if (isSupportedLink(link)) unique.add(link);
        if (unique.length >= limit) return unique.take(limit).toList();
      }
    }
    return unique.take(limit).toList();
  }

  Future<String?> _fetchOne(String source) async {
    try {
      final response = await _client
          .get(Uri.parse(source), headers: const {
            'User-Agent': 'SMH-VPN/1.1',
            'Accept': 'text/plain,*/*',
          })
          .timeout(const Duration(seconds: 12));
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      return response.body;
    } catch (_) {
      return null;
    }
  }

  static String decodeFeed(String body) {
    final trimmed = body.replaceFirst('\uFEFF', '').trim();
    if (trimmed.isEmpty) return '';

    final uriPattern = RegExp(
      r'^(vless|vmess|trojan|ss|shadowsocks|hysteria2?|hy2|tuic|anytls|wireguard|wg)://',
      caseSensitive: false,
    );
    if (trimmed.split(RegExp(r'\r?\n')).any((line) => uriPattern.hasMatch(line.trim()))) {
      return trimmed;
    }

    // First try the common whole-file Base64 subscription format.
    final whole = _tryBase64(trimmed.replaceAll(RegExp(r'\s+'), ''));
    if (whole != null && whole.contains('://')) return whole;

    // Some aggregators publish one Base64-encoded node per line.
    final decodedLines = <String>[];
    for (final rawLine in trimmed.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty) continue;
      final decoded = _tryBase64(line.replaceAll(RegExp(r'\s+'), ''));
      decodedLines.add(decoded != null && decoded.contains('://') ? decoded : line);
    }
    return decodedLines.join('\n');
  }

  static String? _tryBase64(String value) {
    if (value.length < 16 || !RegExp(r'^[A-Za-z0-9_+/=-]+$').hasMatch(value)) return null;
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
