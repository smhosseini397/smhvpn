import 'dart:convert';

import 'package:http/http.dart' as http;

/// Downloads public share links. Sources are third-party and may disappear.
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

  // Public MahsaFreeConfig feeds. The mci/mtn files are Base64-encoded
  // subscriptions; decodeFeed() converts them to individual share links.
  // These are public Mahsa project feeds, not the encrypted private
  // MahsaNG config_fetch API.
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

  // Other public sources are used after Mahsa feeds as fallback.
  static const feeds = <String>[
    ...mahsaFeeds,
    'https://raw.githubusercontent.com/morpheusadam/v2ray-config/main/subs/bundles/iran.txt',
    'https://cdn.jsdelivr.net/gh/morpheusadam/v2ray-config@main/subs/bundles/iran.txt',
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

  Future<List<String>> fetchLinks({int limit = 200}) async {
    final unique = <String>{};
    final responses = await Future.wait(feeds.map(_fetchOne));

    // First pass: prioritize verified / best bundles before broad aggregators.
    for (final body in responses) {
      if (body == null || body.isEmpty) continue;
      final decoded = decodeFeed(body);
      for (final rawLine in decoded.split(RegExp(r'\r?\n'))) {
        final line = _cleanLine(rawLine);
        if (isSupportedLink(line)) unique.add(line);
        if (unique.length >= limit) return unique.take(limit).toList();
      }
    }
    return unique.toList(growable: false);
  }

  Future<String?> _fetchOne(String source) async {
    try {
      final response = await _client
          .get(
            Uri.parse(source),
            headers: const {
              'User-Agent': 'SMH-VPN/1.2 (Android)',
              'Accept': 'text/plain, application/octet-stream, */*',
              'Cache-Control': 'no-cache',
            },
          )
          .timeout(const Duration(seconds: 18));
      if (response.statusCode < 200 || response.statusCode >= 300) return null;
      final body = response.body;
      // Reject HTML error pages and GitHub rate-limit messages.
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

    final uriPattern = RegExp(
      r'^(vless|vmess|trojan|ss|shadowsocks|hysteria2?|hy2|tuic|anytls|wireguard|wg)://',
      caseSensitive: false,
    );
    final lines = trimmed.split(RegExp(r'\r?\n'));
    if (lines.any((line) => uriPattern.hasMatch(_cleanLine(line)))) {
      return lines.map(_cleanLine).where((line) => line.isNotEmpty).join('\n');
    }

    // Most subscription endpoints encode the complete file as Base64.
    final compact = trimmed.replaceAll(RegExp(r'\s+'), '');
    final whole = _tryBase64(compact);
    if (whole != null && whole.contains('://')) return whole;

    // Others encode each share link separately, one per line.
    final decodedLines = <String>[];
    for (final rawLine in lines) {
      final line = _cleanLine(rawLine);
      if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) continue;
      final decoded = _tryBase64(line.replaceAll(RegExp(r'\s+'), ''));
      if (decoded != null && decoded.contains('://')) {
        decodedLines.addAll(decoded.split(RegExp(r'\r?\n')).map(_cleanLine));
      } else if (uriPattern.hasMatch(line)) {
        decodedLines.add(line);
      }
    }
    return decodedLines.join('\n');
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
