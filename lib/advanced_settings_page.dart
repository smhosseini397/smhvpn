import 'package:flutter/material.dart';
import 'advanced_settings.dart';
import 'network_diagnostics.dart';

class AdvancedSettingsPage extends StatefulWidget {
  const AdvancedSettingsPage({super.key, required this.initialSettings});
  final AdvancedSettings initialSettings;

  @override
  State<AdvancedSettingsPage> createState() => _AdvancedSettingsPageState();
}

class _AdvancedSettingsPageState extends State<AdvancedSettingsPage> {
  late AdvancedSettings settings;
  late final TextEditingController customDohController;
  bool testing = false;
  List<DiagnosticResult> results = const [];
  DiagnosticResult? dohResult;

  @override
  void initState() {
    super.initState();
    settings = widget.initialSettings;
    customDohController = TextEditingController(text: settings.customDohUrl);
  }

  @override
  void dispose() {
    customDohController.dispose();
    super.dispose();
  }

  void update(AdvancedSettings next) => setState(() => settings = next);

  Future<void> runTests() async {
    setState(() { testing = true; results = const []; dohResult = null; });
    final diagnostics = NetworkDiagnostics();
    final dns = await diagnostics.checkDoh(settings.dohUrl);
    final services = await diagnostics.runServiceChecks();
    if (!mounted) return;
    setState(() { dohResult = dns; results = services; testing = false; });
  }

  @override
  Widget build(BuildContext context) {
    const panel = Color(0xFF141C30);
    return Scaffold(
      appBar: AppBar(title: const Text('تنظیمات دقیق شبکه')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Card(color: panel, child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('DNS رمزنگاری‌شده (DoH)', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                value: settings.dnsProvider,
                decoration: const InputDecoration(labelText: 'ارائه‌دهنده DNS', border: OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(value: 'cloudflare', child: Text('Cloudflare')),
                  DropdownMenuItem(value: 'google', child: Text('Google')),
                  DropdownMenuItem(value: 'quad9', child: Text('Quad9')),
                  DropdownMenuItem(value: 'custom', child: Text('سفارشی')),
                ],
                onChanged: (value) => update(settings.copyWith(dnsProvider: value ?? 'cloudflare')),
              ),
              if (settings.dnsProvider == 'custom') ...[
                const SizedBox(height: 10),
                TextField(controller: customDohController, textDirection: TextDirection.ltr,
                  decoration: const InputDecoration(labelText: 'آدرس DoH', hintText: 'https://example.com/dns-query', border: OutlineInputBorder()),
                  onChanged: (value) => update(settings.copyWith(customDohUrl: value)),
                ),
              ],
              const SizedBox(height: 8),
              Text('آدرس فعال: ${settings.dohUrl}', textDirection: TextDirection.ltr, style: const TextStyle(fontSize: 11, color: Colors.white70)),
              const SizedBox(height: 8),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('ترجیح IPv6 در DNS'), value: settings.preferIpv6,
                onChanged: (v) => update(settings.copyWith(preferIpv6: v))),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('فعال‌سازی IPv6 در تونل'), subtitle: const Text('در صورت ناسازگاری شبکه خاموش بماند.'), value: settings.enableIpv6,
                onChanged: (v) => update(settings.copyWith(enableIpv6: v))),
            ]),
          )),
          Card(color: panel, child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const Text('بهینه‌سازی تونل', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text('MTU: ${settings.mtu}'),
              Slider(min: 1280, max: 9000, divisions: 143, value: settings.mtu.toDouble(), label: '${settings.mtu}',
                onChanged: (v) => update(settings.copyWith(mtu: v.round()))),
              const Text('مقدار پیش‌فرض ۱۴۰۰ است. مقادیر نامناسب ممکن است باعث افت سرعت یا قطع ارتباط شوند.', style: TextStyle(fontSize: 12, color: Colors.white70)),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('اجرای تست شبکه از این صفحه'), value: settings.autoDiagnostics,
                onChanged: (v) => update(settings.copyWith(autoDiagnostics: v))),
            ]),
          )),
          FilledButton.icon(onPressed: testing ? null : runTests,
            icon: testing ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.network_check),
            label: Text(testing ? 'در حال آزمایش…' : 'آزمایش DNS و سرویس‌ها')),
          if (dohResult != null) _resultTile(dohResult!),
          ...results.map(_resultTile),
          const Padding(padding: EdgeInsets.only(top: 8), child: Text(
            'توجه: این آزمایش فقط دسترسی DNS و HTTPS به دامنه‌های عمومی را می‌سنجد؛ موفقیت آن تضمین‌کننده عملکرد کامل اپلیکیشن یا دور زدن فیلترینگ نیست. DoT در این نسخه به‌صورت مستقل پیاده‌سازی نشده است.',
            style: TextStyle(fontSize: 11, color: Colors.white60, height: 1.5),
          )),
          const SizedBox(height: 12),
          FilledButton(onPressed: () => Navigator.pop(context, settings), child: const Text('ذخیره تنظیمات')),
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('بازگشت بدون ذخیره')),
        ],
      ),
    );
  }

  Widget _resultTile(DiagnosticResult result) => Card(
    color: const Color(0xFF1B2942),
    child: ListTile(
      leading: Icon(result.success ? Icons.check_circle : Icons.error_outline,
        color: result.success ? const Color(0xFF35D6A0) : Colors.orangeAccent),
      title: Text(result.name), subtitle: Text(result.detail),
    ),
  );
}
