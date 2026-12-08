import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:smh_vpn/server_repository.dart';

void main() {
  group('ServerRepository', () {
    test('accepts supported share links and rejects unsupported schemes', () {
      expect(ServerRepository.isSupportedLink('vless://id@example.org:443'), isTrue);
      expect(ServerRepository.isSupportedLink('vmess://YWJj'), isTrue);
      expect(ServerRepository.isSupportedLink('ss://YWVzLTEyOC1nY206cA@example.org:8388'), isTrue);
      expect(ServerRepository.isSupportedLink('ssr://YWJj'), isFalse);
      expect(ServerRepository.isSupportedLink('socks5://user:pass@node.example.net:1080'), isTrue);
      expect(ServerRepository.isSupportedLink('tt://token@node.example.net'), isTrue);
      expect(ServerRepository.isSupportedLink('not-a-link'), isFalse);
    });

    test('recognizes lx-supported links in plain subscriptions', () {
      const payload = 'vless://uuid@node.example.net:443?type=xhttp&mode=packet-up#xhttp\ntt://token@node.example.net';
      expect(ServerRepository.decodeFeed(payload), payload);
    });

    test('converts Xray VLESS WebSocket TLS JSON to sing-box JSON', () {
      const xray = '''{
        "remarks": "IR Netherlands",
        "outbounds": [{
          "tag": "proxy",
          "protocol": "vless",
          "settings": {"vnext": [{
            "address": "37.32.44.70",
            "port": 443,
            "users": [{"id": "deadcde7-5ead-542b-9aaf-5e0d0426ff89", "encryption": "none"}]
          }]},
          "streamSettings": {
            "network": "ws",
            "security": "tls",
            "tlsSettings": {"serverName": "asset.aparat.com", "pinnedPeerCertSha256": "fc0c5a6d1f82a4a1d2b01ff17aa0574a8a016cacce4b8d82a422765f0048a146"},
            "wsSettings": {"path": "/u/l/w/RXLEvg1sIb3uJFm0", "headers": {"Host": "vod.ufduiudud.site"}}
          }
        }]
      }''';
      final decoded = jsonDecode(ServerRepository.decodeFeed(xray)) as Map<String, dynamic>;
      final outbound = (decoded['outbounds'] as List).first as Map<String, dynamic>;
      expect(outbound['type'], 'vless');
      expect(outbound['server'], '37.32.44.70');
      expect(outbound['server_port'], 443);
      final tls = outbound['tls'] as Map<String, dynamic>;
      expect(tls['server_name'], 'asset.aparat.com');
      expect(tls['certificate_pin_sha256'], 'fc0c5a6d1f82a4a1d2b01ff17aa0574a8a016cacce4b8d82a422765f0048a146');
      final transport = outbound['transport'] as Map<String, dynamic>;
      expect(transport['type'], 'ws');
      expect(transport['path'], '/u/l/w/RXLEvg1sIb3uJFm0');
      expect((transport['headers'] as Map)['Host'], 'vod.ufduiudud.site');
    });

    test('decodes base64 subscription payloads', () {
      const payload = 'vless://uuid@node.example.net:443#one\ntrojan://password@node2.example.net:443#two';
      final encoded = base64.encode(utf8.encode(payload));
      expect(ServerRepository.decodeFeed(encoded), payload);
    });

    test('decodes individually Base64-encoded lines', () {
      final first = base64.encode(utf8.encode('vless://uuid@node.example.net:443#one'));
      final second = base64.encode(utf8.encode('trojan://password@node2.example.net:443#two'));
      expect(ServerRepository.decodeFeed('$first\n$second'),
          'vless://uuid@node.example.net:443#one\ntrojan://password@node2.example.net:443#two');
    });

    test('leaves plain text feed intact', () {
      const payload = 'vless://uuid@node.example.net:443#one\ninvalid';
      expect(ServerRepository.decodeFeed(payload), payload);
    });

    test('has direct node feeds and CDN mirrors', () {
      expect(ServerRepository.feeds.any((url) => url.contains('cdn.jsdelivr.net')), isTrue);
      expect(ServerRepository.feeds.any((url) => url.endsWith('/iran.txt')), isTrue);
      expect(ServerRepository.feeds.any((url) => url.contains('best59_base64.txt')), isTrue);
    });

    test('cleans markdown-wrapped links before validation', () {
      const link = 'vless://uuid@node.example.net:443#node';
      final decoded = ServerRepository.decodeFeed('`$link`');
      expect(decoded, link);
      expect(ServerRepository.isSupportedLink(decoded), isTrue);
    });
  });
}
