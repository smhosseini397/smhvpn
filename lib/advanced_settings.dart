import 'package:shared_preferences/shared_preferences.dart';

class AdvancedSettings {
  const AdvancedSettings({
    this.dnsProvider = 'cloudflare',
    this.customDohUrl = '',
    this.preferIpv6 = false,
    this.enableIpv6 = false,
    this.mtu = 1400,
    this.autoDiagnostics = true,
  });

  final String dnsProvider;
  final String customDohUrl;
  final bool preferIpv6;
  final bool enableIpv6;
  final int mtu;
  final bool autoDiagnostics;

  String get dohUrl {
    switch (dnsProvider) {
      case 'google':
        return 'https://dns.google/dns-query';
      case 'quad9':
        return 'https://dns.quad9.net/dns-query';
      case 'custom':
        final value = customDohUrl.trim();
        return value.isEmpty ? 'https://1.1.1.1/dns-query' : value;
      case 'cloudflare':
      default:
        return 'https://1.1.1.1/dns-query';
    }
  }

  static Future<AdvancedSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    return AdvancedSettings(
      dnsProvider: prefs.getString('adv_dns_provider') ?? 'cloudflare',
      customDohUrl: prefs.getString('adv_custom_doh') ?? '',
      preferIpv6: prefs.getBool('adv_prefer_ipv6') ?? false,
      enableIpv6: prefs.getBool('adv_enable_ipv6') ?? false,
      mtu: (prefs.getInt('adv_mtu') ?? 1400).clamp(1280, 9000),
      autoDiagnostics: prefs.getBool('adv_auto_diagnostics') ?? true,
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('adv_dns_provider', dnsProvider);
    await prefs.setString('adv_custom_doh', customDohUrl);
    await prefs.setBool('adv_prefer_ipv6', preferIpv6);
    await prefs.setBool('adv_enable_ipv6', enableIpv6);
    await prefs.setInt('adv_mtu', mtu.clamp(1280, 9000));
    await prefs.setBool('adv_auto_diagnostics', autoDiagnostics);
  }

  AdvancedSettings copyWith({
    String? dnsProvider,
    String? customDohUrl,
    bool? preferIpv6,
    bool? enableIpv6,
    int? mtu,
    bool? autoDiagnostics,
  }) => AdvancedSettings(
    dnsProvider: dnsProvider ?? this.dnsProvider,
    customDohUrl: customDohUrl ?? this.customDohUrl,
    preferIpv6: preferIpv6 ?? this.preferIpv6,
    enableIpv6: enableIpv6 ?? this.enableIpv6,
    mtu: (mtu ?? this.mtu).clamp(1280, 9000),
    autoDiagnostics: autoDiagnostics ?? this.autoDiagnostics,
  );
}
