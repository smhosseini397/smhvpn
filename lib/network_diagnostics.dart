import 'dart:io';

class DiagnosticResult {
  const DiagnosticResult({required this.name, required this.success, required this.detail});
  final String name;
  final bool success;
  final String detail;
}

/// Checks DNS resolution and HTTPS reachability of service domains.
/// A successful domain check does not guarantee that the mobile app API works.
class NetworkDiagnostics {
  static const serviceHosts = <String, String>{
    'Instagram': 'www.instagram.com',
    'Telegram': 'telegram.org',
    'WhatsApp': 'www.whatsapp.com',
  };

  Future<List<DiagnosticResult>> runServiceChecks({
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final results = <DiagnosticResult>[];
    for (final entry in serviceHosts.entries) {
      results.add(await checkHost(entry.key, entry.value, timeout: timeout));
    }
    return results;
  }

  Future<DiagnosticResult> checkHost(
    String name,
    String host, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    try {
      final addresses = await InternetAddress.lookup(host).timeout(timeout);
      if (addresses.isEmpty) {
        return DiagnosticResult(name: name, success: false, detail: 'DNS پاسخی نداد');
      }
      final client = HttpClient()..connectionTimeout = timeout;
      try {
        final request = await client.getUrl(Uri.https(host, '/')).timeout(timeout);
        request.followRedirects = true;
        final response = await request.close().timeout(timeout);
        await response.drain<void>();
        return DiagnosticResult(
          name: name,
          success: true,
          detail: 'DNS و HTTPS پاسخ دادند (HTTP ${response.statusCode})',
        );
      } finally {
        client.close(force: true);
      }
    } on SocketException catch (error) {
      return DiagnosticResult(name: name, success: false, detail: 'خطای شبکه/DNS: ${error.message}');
    } on HandshakeException {
      return DiagnosticResult(name: name, success: false, detail: 'خطای TLS');
    } catch (error) {
      return DiagnosticResult(name: name, success: false, detail: 'عدم دسترسی یا timeout: $error');
    }
  }

  Future<DiagnosticResult> checkDoh(String url, {Duration timeout = const Duration(seconds: 8)}) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty) {
      return const DiagnosticResult(name: 'DNS رمزنگاری‌شده', success: false, detail: 'نشانی HTTPS معتبر نیست');
    }
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      request.headers.set(HttpHeaders.acceptHeader, 'application/dns-message');
      final response = await request.close().timeout(timeout);
      await response.drain<void>();
      // A DoH endpoint may return 400 when queried without a DNS message.
      final ok = response.statusCode < 500;
      return DiagnosticResult(
        name: 'DNS رمزنگاری‌شده',
        success: ok,
        detail: ok ? 'سرور پاسخ HTTP ${response.statusCode} داد' : 'خطای سرور HTTP ${response.statusCode}',
      );
    } catch (error) {
      return DiagnosticResult(name: 'DNS رمزنگاری‌شده', success: false, detail: 'عدم دسترسی: $error');
    } finally {
      client.close(force: true);
    }
  }
}
