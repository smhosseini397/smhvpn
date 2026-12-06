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
