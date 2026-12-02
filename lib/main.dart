import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sing_box/sing_box.dart';

import 'server_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SingBox.instance.initialize(const SingBoxOptions(
    logMaxLines: 500,
    android: SingBoxAndroidOptions(
      notificationTitle: 'SMH VPN فعال است',
      showTrafficInNotification: true,
      stopActionTitle: 'قطع اتصال',
    ),
  ));
  SingBox.instance.configOptions = const SingBoxConfigOptions(
    urlTestInterval: Duration(minutes: 2),
  );
  runApp(const SmhVpnApp());
}

class SmhVpnApp extends StatelessWidget {
  const SmhVpnApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        debugShowCheckedModeBanner: false,
        title: 'SMH VPN',
        theme: ThemeData(
          useMaterial3: true,
          brightness: Brightness.dark,
          scaffoldBackgroundColor: const Color(0xFF0B1020),
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF35D6A0),
            brightness: Brightness.dark,
            surface: const Color(0xFF141C30),
          ),
          fontFamily: 'sans-serif',
        ),
        home: const HomePage(),
      );
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final _vpn = SingBox.instance;
  final _servers = ServerRepository();
  StreamSubscription<SingBoxConnectionStatus>? _statusSubscription;
  StreamSubscription<SingBoxConnectionState>? _stateSubscription;
  StreamSubscription<SingBoxConnectionStats>? _statsSubscription;
  SingBoxConnectionStatus _status = SingBoxConnectionStatus.disconnected;
  String _message = 'برای اتصال، دکمه را لمس کنید.';
  String _download = '0 B/s';
  String _upload = '0 B/s';
  int _serverCount = 0;
  bool _busy = false;
  bool _userRequestedDisconnect = false;
  DateTime? _connectedAt;
  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;

  @override
  void initState() {
    super.initState();
    _status = _vpn.status;
    _statusSubscription = _vpn.watchConnectionStatus().listen(_onStatus);
    _stateSubscription = _vpn.watchConnectionState().listen((state) {
      if (!mounted) return;
      if (state.error != null && state.error!.isNotEmpty) {
        setState(() => _message = _friendlyError(state.error!));
      }
    });
    _statsSubscription = _vpn.watchConnectionStats().listen((stats) {
      if (!mounted) return;
      setState(() {
        _download = _formatRate(stats.downloadSpeed);
        _upload = _formatRate(stats.uploadSpeed);
      });
    });
    _requestNotificationPermission();
  }

  Future<void> _requestNotificationPermission() async {
    try {
      await _vpn.requestNotificationPermission();
    } catch (_) {
      // Android versions below 13 do not need this permission.
    }
  }

  void _onStatus(SingBoxConnectionStatus status) {
    if (!mounted) return;
    final wasConnected = _status == SingBoxConnectionStatus.connected;
    setState(() {
      _status = status;
      if (status == SingBoxConnectionStatus.connected) {
        _connectedAt ??= DateTime.now();
        _message = 'اتصال برقرار شد؛ سرور خودکار انتخاب شده است.';
        _reconnectAttempts = 0;
      } else if (status == SingBoxConnectionStatus.connecting) {
        _message = 'در حال برقراری تونل امن و انتخاب سرور…';
      } else if (status == SingBoxConnectionStatus.disconnected && !_busy) {
        _connectedAt = null;
        _message = 'اتصال برقرار نیست.';
      }
    });

    if (wasConnected && status == SingBoxConnectionStatus.disconnected &&
        !_userRequestedDisconnect) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (_reconnectAttempts >= 3 || _reconnectTimer?.isActive == true) return;
    _reconnectAttempts++;
    _reconnectTimer = Timer(Duration(seconds: 3 * _reconnectAttempts), () {
      if (mounted && !_userRequestedDisconnect &&
          _status == SingBoxConnectionStatus.disconnected) {
        _connect(automatic: true);
      }
    });
  }

  Future<void> _toggle() async {
    if (_busy) return;
    if (_status == SingBoxConnectionStatus.connected ||
        _status == SingBoxConnectionStatus.connecting) {
      _userRequestedDisconnect = true;
      _reconnectTimer?.cancel();
      setState(() {
        _busy = true;
        _message = 'در حال قطع اتصال…';
      });
      try {
        await _vpn.disconnect();
      } catch (e) {
        if (mounted) setState(() => _message = _friendlyError(e.toString()));
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }
    _userRequestedDisconnect = false;
    _reconnectAttempts = 0;
    await _connect();
  }

  Future<void> _connect({bool automatic = false}) async {
    if (_busy || !mounted) return;
    setState(() {
      _busy = true;
      _message = automatic
          ? 'تلاش برای اتصال مجدد…'
          : 'در حال دریافت سرورهای عمومی رایگان…';
    });
    try {
      final links = await _servers.fetchLinks(limit: 80);
      if (!mounted) return;
      _serverCount = links.length;
      if (links.isEmpty) {
        setState(() => _message =
            'سرور عمومی در دسترس پیدا نشد. ممکن است منابع مسدود یا موقتاً قطع باشند.');
        return;
      }
      setState(() => _message =
          '${links.length} سرور دریافت شد؛ در حال تست و انتخاب خودکار…');

      // Import through sing-box's own share-link parser. Unsupported or malformed
      // entries are skipped by the plugin instead of poisoning the whole batch.
      await _vpn.clearServerConfigs(subscriptionId: 'smh-public');
      final imported = await _vpn.importServerConfigs(
        links.join('\n'),
        subscriptionId: 'smh-public',
      );
      if (imported.isEmpty) {
        setState(() => _message = 'لینک دریافت شد اما هیچ کانفیگ قابل استفاده‌ای در آن نبود.');
        return;
      }
      setState(() => _message =
          '${imported.length} سرور معتبر شد؛ در حال تست و انتخاب خودکار…');
      // sing-box creates a selector with an automatic URL-test member.
      await _vpn.connectToServers(
        imported,
        timeout: const Duration(seconds: 55),
      );
      if (mounted) {
        setState(() {
          _status = SingBoxConnectionStatus.connected;
          _connectedAt = DateTime.now();
          _message = 'اتصال برقرار شد؛ انتخاب سرور با sing-box انجام می‌شود.';
        });
      }
    } on SingBoxPermissionException {
      if (mounted) setState(() => _message = 'مجوز اتصال VPN در پنجره اندروید تأیید نشد.');
    } on SingBoxTimeoutException {
      if (mounted) setState(() => _message =
          'در زمان تعیین‌شده اتصالی برقرار نشد. سرورهای عمومی ممکن است از کار افتاده باشند.');
    } on SingBoxException catch (e) {
      if (mounted) setState(() => _message = _friendlyError(e.message));
    } catch (e) {
      if (mounted) setState(() => _message = _friendlyError(e.toString()));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _friendlyError(String value) {
    final text = value.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (text.isEmpty) return 'اتصال ناموفق بود. دوباره تلاش کنید.';
    return text.length > 180 ? '${text.substring(0, 180)}…' : text;
  }

  String _formatRate(int bytesPerSecond) {
    if (bytesPerSecond < 1024) return '$bytesPerSecond B/s';
    if (bytesPerSecond < 1024 * 1024) {
      return '${(bytesPerSecond / 1024).toStringAsFixed(1)} KB/s';
    }
    return '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(2)} MB/s';
  }

  @override
  void dispose() {
    _reconnectTimer?.cancel();
    _statusSubscription?.cancel();
    _stateSubscription?.cancel();
    _statsSubscription?.cancel();
    _servers.close();
    super.dispose();
  }

  bool get _isConnected => _status == SingBoxConnectionStatus.connected;
  bool get _isConnecting => _busy || _status == SingBoxConnectionStatus.connecting;

  @override
  Widget build(BuildContext context) {
    final accent = _isConnected ? const Color(0xFF35D6A0) : const Color(0xFF6D82FF);
    return Scaffold(
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(24, 18, 24, 20),
          child: Column(
            children: [
              Row(
                children: [
                  Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(15),
                      gradient: const LinearGradient(
                        colors: [Color(0xFF35D6A0), Color(0xFF5575FF)],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                    ),
                    child: const Icon(Icons.shield_rounded, color: Colors.white, size: 28),
                  ),
                  const SizedBox(width: 12),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('SMH VPN', style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
                      Text('اتصال ساده، بدون کانفیگ', style: TextStyle(color: Color(0xFF9AA7C4), fontSize: 12)),
                    ],
                  ),
                  const Spacer(),
                  Icon(Icons.wifi_tethering_rounded, color: accent, size: 24),
                ],
              ),
              const Spacer(),
              Container(
                width: 230,
                height: 230,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: accent.withValues(alpha: 0.06),
                  border: Border.all(color: accent.withValues(alpha: 0.22), width: 1.5),
                  boxShadow: [
                    BoxShadow(color: accent.withValues(alpha: 0.12), blurRadius: 55, spreadRadius: 8),
                  ],
                ),
                child: Center(
                  child: Container(
                    width: 176,
                    height: 176,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: const Color(0xFF17223A),
                      border: Border.all(color: accent.withValues(alpha: 0.45), width: 2),
                    ),
                    child: _isConnecting
                        ? const Center(child: CircularProgressIndicator())
                        : Icon(_isConnected ? Icons.lock_rounded : Icons.power_settings_new_rounded,
                            color: accent, size: 76),
                  ),
                ),
              ),
              const SizedBox(height: 28),
              Text(
                _isConnected ? 'متصل' : (_isConnecting ? 'در حال اتصال' : 'قطع'),
                style: TextStyle(fontSize: 27, fontWeight: FontWeight.w800, color: accent),
              ),
              const SizedBox(height: 10),
              Text(_message, textAlign: TextAlign.center,
                  style: const TextStyle(color: Color(0xFFB4BED4), height: 1.7, fontSize: 13)),
              const SizedBox(height: 18),
              if (_serverCount > 0)
                Text('سرورهای دریافت‌شده: $_serverCount',
                    style: const TextStyle(color: Color(0xFF7F8DAA), fontSize: 12)),
              const Spacer(),
              Row(
                children: [
                  Expanded(child: _TrafficCard(icon: Icons.download_rounded, label: 'دریافت', value: _download)),
                  const SizedBox(width: 12),
                  Expanded(child: _TrafficCard(icon: Icons.upload_rounded, label: 'ارسال', value: _upload)),
                ],
              ),
              const SizedBox(height: 22),
              SizedBox(
                width: double.infinity,
                height: 60,
                child: FilledButton(
                  onPressed: _busy ? null : _toggle,
                  style: FilledButton.styleFrom(
                    backgroundColor: _isConnected ? const Color(0xFFB94C5B) : const Color(0xFF35B88D),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
                  ),
                  child: Text(_isConnected || _isConnecting ? 'قطع اتصال' : 'اتصال',
                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'سرورهای عمومی متعلق به اشخاص ثالث هستند؛ پایداری، حریم خصوصی و رایگان‌بودن دائمی آن‌ها تضمین نمی‌شود.',
                textAlign: TextAlign.center,
                style: TextStyle(color: Color(0xFF75819B), fontSize: 10, height: 1.6),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrafficCard extends StatelessWidget {
  const _TrafficCard({required this.icon, required this.label, required this.value});
  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 15),
        decoration: BoxDecoration(
          color: const Color(0xFF141C30),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFF26334F)),
        ),
        child: Row(
          children: [
            Icon(icon, color: const Color(0xFF35D6A0), size: 20),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(label, style: const TextStyle(color: Color(0xFF8F9BB4), fontSize: 11)),
                  const SizedBox(height: 4),
                  Text(value, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                ],
              ),
            ),
          ],
        ),
      );
}
