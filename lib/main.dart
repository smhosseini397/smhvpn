
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:sing_box/sing_box.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'server_repository.dart';
import 'advanced_settings.dart';
import 'advanced_settings_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await SingBox.instance.initialize(
    const SingBoxOptions(
      logMaxLines: 500,
      android: SingBoxAndroidOptions(
        notificationTitle: 'SMH VPN فعال است',
        showTrafficInNotification: true,
        stopActionTitle: 'قطع اتصال',
      ),
    ),
  );

  SingBox.instance.configOptions = const SingBoxConfigOptions(
    urlTestUrl: 'https://cp.cloudflare.com/generate_204',
    urlTestInterval: Duration(minutes: 2),
    dns: SingBoxDnsOptions(
      remote: 'https://1.1.1.1/dns-query',
      strategy: SingBoxDnsStrategy.preferIpv4,
    ),
    tun: SingBoxTunOptions(
      mtu: 1400,
      stack: SingBoxTunStack.mixed,
      enableIpv6: false,
    ),
    enableClashModes: true,
  );

  runApp(const SmhVpnApp());
}

class SmhVpnApp extends StatelessWidget {
  const SmhVpnApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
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
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  final SingBox _vpn = SingBox.instance;
  final ServerRepository _servers = ServerRepository();

  StreamSubscription<SingBoxConnectionStatus>? _statusSubscription;
  StreamSubscription<SingBoxConnectionState>? _stateSubscription;
  StreamSubscription<SingBoxConnectionStats>? _statsSubscription;
  StreamSubscription<dynamic>? _pingSubscription;
  StreamSubscription<dynamic>? _groupsSubscription;

  SingBoxConnectionStatus _status =
      SingBoxConnectionStatus.disconnected;

  String _message = 'برای اتصال، دکمه را لمس کنید.';
  String _download = '0 B/s';
  String _upload = '0 B/s';
  int _downloadTotal = 0;
  int _uploadTotal = 0;

  int _serverCount = 0;

  List<SingBoxServerConfig> _serverConfigs =
      <SingBoxServerConfig>[];

  final ValueNotifier<Map<String, String>> _pingResults =
      ValueNotifier<Map<String, String>>(<String, String>{});

  bool _pinging = false;
  bool _refreshingServers = false;
  bool _busy = false;
  bool _userRequestedDisconnect = false;

  String? _selectedServerId;
  String? _selectedServerName;

  bool _manualServerSelection = false;

  AdvancedSettings _advancedSettings = const AdvancedSettings();

  bool _includeMahsa = true;
  bool _includeOtherFree = true;
  List<String> _customInputs = <String>[];
  late Future<void> _settingsReady;
  Completer<void>? _pingCompleter;
  final Future<void> _pingFallbackQueue = Future<void>.value();
  int _pingRunId = 0;

  DateTime? _connectedAt;

  Timer? _reconnectTimer;
  bool _needsRefreshOnResume = false;
  DateTime? _lastSuccessfulServerRefresh;
  int _reconnectAttempts = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _settingsReady = _loadPreferences();
    _startAutomaticServerRefresh();
    _status = _vpn.status;

    _statusSubscription =
        _vpn.watchConnectionStatus().listen(_onStatus);

    _stateSubscription =
        _vpn.watchConnectionState().listen((state) {
      if (!mounted) return;

      if (state.error != null && state.error!.isNotEmpty) {
        setState(() {
          _message = _friendlyError(state.error!);
        });
      }
    });

    _groupsSubscription = _vpn.watchGroups().listen((groups) {
      final updated = Map<String, String>.from(_pingResults.value);

      for (final group in groups) {
        for (final item in group.items) {
          final delay = item.urlTestDelay;

          if (delay != null && delay > 0) {
            final tag = item.tag.toString();

            updated[tag] = 'Proxy $delay ms';

            for (final server in _serverConfigs) {
              if (server.name.toString() == tag) {
                updated[server.id.toString()] = 'Proxy $delay ms';
              }
            }
          }
        }
      }

      _pingResults.value = updated;
    });

    _statsSubscription =
        _vpn.watchConnectionStats().listen((stats) {
      if (!mounted) return;

      setState(() {
        _download = _formatRate(stats.downloadSpeed);
        _upload = _formatRate(stats.uploadSpeed);
        _downloadTotal = stats.downloadTotal;
        _uploadTotal = stats.uploadTotal;
      });
    });

    _requestNotificationPermission();
  }

  void _startAutomaticServerRefresh() {
    // Fetch feeds once whenever the app is opened. No periodic background timer.
    unawaited(() async {
      await _settingsReady;
      if (!mounted) return;
      await _refreshServers(automatic: true);
    }());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden) {
      _needsRefreshOnResume = true;
      return;
    }

    if (state == AppLifecycleState.resumed &&
        mounted &&
        _needsRefreshOnResume) {
      _needsRefreshOnResume = false;
      if (!_busy && !_refreshingServers) {
        unawaited(_refreshServers(automatic: true));
      }
    }
  }

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    final advanced = await AdvancedSettings.load();
    if (!mounted) return;
    setState(() {
      _includeMahsa = prefs.getBool('includeMahsa') ?? true;
      _includeOtherFree = prefs.getBool('includeOtherFree') ?? true;
      _customInputs = prefs.getStringList('customVpnInputs') ?? <String>[];
      _advancedSettings = advanced;
    });
  }

  Future<void> _savePreferences() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('includeMahsa', _includeMahsa);
    await prefs.setBool('includeOtherFree', _includeOtherFree);
    await prefs.setStringList('customVpnInputs', _customInputs);
  }

  Future<void> _showAdvancedSettings() async {
    await _settingsReady;
    if (!mounted) return;
    final updated = await Navigator.of(context).push<AdvancedSettings>(
      MaterialPageRoute(
        builder: (_) => AdvancedSettingsPage(initialSettings: _advancedSettings),
      ),
    );
    if (updated == null || !mounted) return;
    await updated.save();
    setState(() => _advancedSettings = updated);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('تنظیمات دقیق ذخیره شد؛ در اتصال بعدی اعمال می‌شود.')),
    );
  }

  void _applyAdvancedNetworkSettings() {
    final settings = _advancedSettings;
    _vpn.configOptions = SingBoxConfigOptions(
      urlTestUrl: 'https://cp.cloudflare.com/generate_204',
      urlTestInterval: const Duration(minutes: 2),
      dns: SingBoxDnsOptions(
        remote: settings.dohUrl,
        strategy: settings.preferIpv6
            ? SingBoxDnsStrategy.preferIpv6
            : SingBoxDnsStrategy.preferIpv4,
      ),
      tun: SingBoxTunOptions(
        mtu: settings.mtu,
        stack: SingBoxTunStack.mixed,
        enableIpv6: settings.enableIpv6,
      ),
      enableClashModes: true,
    );
  }

  Future<void> _showSettings() async {
    await _settingsReady;
    if (!mounted) return;

    var includeMahsa = _includeMahsa;
    var includeOther = _includeOtherFree;
    final inputs = List<String>.from(_customInputs);
    final controller = TextEditingController();

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: const Color(0xFF141C30),
          title: const Text('تنظیمات منابع سرور'),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('کانفیگ‌های رایگان مهسا'),
                    subtitle: const Text('MahsaFreeConfig؛ شامل MCI و MTN'),
                    value: includeMahsa,
                    onChanged: (value) => setDialogState(() => includeMahsa = value),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('سایر کانفیگ‌های رایگان'),
                    subtitle: const Text('منابع عمومی مستقل دیگر'),
                    value: includeOther,
                    onChanged: (value) => setDialogState(() => includeOther = value),
                  ),
                  const Divider(),
                  const Text(
                    'افزودن لینک کانفیگ یا لینک ساب',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: controller,
                    minLines: 1,
                    maxLines: 3,
                    decoration: InputDecoration(
                      hintText: 'https://... یا vless://... یا متن Base64',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      suffixIcon: IconButton(
                        tooltip: 'افزودن',
                        icon: const Icon(Icons.add_circle_outline),
                        onPressed: () {
                          final value = controller.text.trim();
                          if (value.isEmpty) return;
                          setDialogState(() {
                            if (!inputs.contains(value)) inputs.add(value);
                            controller.clear();
                          });
                        },
                      ),
                    ),
                  ),
                  if (inputs.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Text('لینک‌های اضافه‌شده (${inputs.length})'),
                    const SizedBox(height: 6),
                    ...inputs.asMap().entries.map((entry) => Card(
                      color: const Color(0xFF1B2942),
                      child: ListTile(
                        dense: true,
                        minLeadingWidth: 0,
                        title: Text(
                          entry.value,
                          maxLines: 2,
                          softWrap: true,
                          overflow: TextOverflow.ellipsis,
                          textDirection: TextDirection.ltr,
                          textAlign: TextAlign.left,
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (Uri.tryParse(entry.value)?.hasScheme == true &&
                                (Uri.tryParse(entry.value)?.scheme == 'http' ||
                                 Uri.tryParse(entry.value)?.scheme == 'https'))
                              IconButton(
                                tooltip: 'به‌روزرسانی ساب‌اسکریپشن',
                                icon: const Icon(Icons.sync_rounded, color: Color(0xFF35D6A0)),
                                onPressed: () async {
                                  setState(() {
                                    _includeMahsa = includeMahsa;
                                    _includeOtherFree = includeOther;
                                    _customInputs = List<String>.from(inputs);
                                  });
                                  await _savePreferences();
                                  if (dialogContext.mounted) {
                                    Navigator.pop(dialogContext);
                                  }
                                  if (mounted) await _refreshServers();
                                },
                              ),
                            IconButton(
                              tooltip: 'حذف',
                              icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                              onPressed: () => setDialogState(() => inputs.removeAt(entry.key)),
                            ),
                          ],
                        ),
                      ),
                    )),
                  ],
                  const SizedBox(height: 8),
                  const Text(
                    'لینک ساب باید از طریق اینترنت گوشی قابل دریافت باشد. لینک‌های خصوصی یا نیازمند ورود ممکن است قابل واردکردن نباشند.',
                    style: TextStyle(fontSize: 11, color: Color(0xFF9AA7C4), height: 1.5),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('انصراف'),
            ),
            FilledButton(
              onPressed: () async {
                setState(() {
                  _includeMahsa = includeMahsa;
                  _includeOtherFree = includeOther;
                  _customInputs = List<String>.from(inputs);
                  _manualServerSelection = false;
                  _selectedServerId = null;
                  _selectedServerName = null;
                });
                await _savePreferences();
                if (dialogContext.mounted) Navigator.pop(dialogContext);
                if (mounted) await _refreshServers();
              },
              child: const Text('ذخیره و دریافت سرورها'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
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

    final wasConnected =
        _status == SingBoxConnectionStatus.connected;

    setState(() {
      _status = status;

      if (status == SingBoxConnectionStatus.connected) {
        _connectedAt ??= DateTime.now();

        _message =
            _manualServerSelection && _selectedServerName != null
                ? 'اتصال برقرار شد؛ سرور انتخابی: $_selectedServerName'
                : 'اتصال برقرار شد؛ سرور خودکار انتخاب شده است.';

        _reconnectAttempts = 0;
      } else if (status == SingBoxConnectionStatus.connecting) {
        _message = 'در حال برقراری تونل امن و انتخاب سرور…';
      } else if (status == SingBoxConnectionStatus.disconnected &&
          !_busy) {
        _connectedAt = null;
        _message = 'اتصال برقرار نیست.';
      }
    });

    if (wasConnected &&
        status == SingBoxConnectionStatus.disconnected &&
        !_userRequestedDisconnect) {
      _scheduleReconnect();
    } else if (wasConnected &&
        status == SingBoxConnectionStatus.disconnected &&
        _userRequestedDisconnect) {
      // Refresh only after a deliberate disconnect; never replace the server
      // list while the active tunnel is running.
      Future<void>.delayed(const Duration(seconds: 2), () {
        if (mounted &&
            _status == SingBoxConnectionStatus.disconnected &&
            !_busy &&
            !_refreshingServers) {
          unawaited(_refreshServers(automatic: true));
        }
      });
    }
  }

  void _scheduleReconnect() {
    if (_reconnectAttempts >= 3 ||
        _reconnectTimer?.isActive == true) {
      return;
    }

    _reconnectAttempts++;

    _reconnectTimer = Timer(
      Duration(seconds: 3 * _reconnectAttempts),
      () {
        if (mounted &&
            !_userRequestedDisconnect &&
            _status == SingBoxConnectionStatus.disconnected) {
          _connect(automatic: true);
        }
      },
    );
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
        if (mounted) {
          setState(() {
            _message = _friendlyError(e.toString());
          });
        }
      } finally {
        if (mounted) {
          setState(() {
            _busy = false;
          });
        }
      }

      return;
    }

    _userRequestedDisconnect = false;
    _reconnectAttempts = 0;

    await _connect();
  }

  Future<void> _refreshServers({bool automatic = false}) async {
    if (_refreshingServers || _busy) return;
    if (_isConnected) {
      if (!automatic && mounted) {
        setState(() {
          _message =
              'برای جلوگیری از اختلال در اتصال فعال، به‌روزرسانی سرورها پس از قطع اتصال انجام می‌شود.';
        });
      }
      return;
    }
    await _settingsReady;

    setState(() {
      _refreshingServers = true;
      if (!automatic) {
        _message =
            'در حال دریافت سرورها از منابع فعال و لینک‌های شخصی…';
      }
    });

    try {
      await _loadServerList();
      if (mounted && _serverConfigs.isNotEmpty) {
        _lastSuccessfulServerRefresh = DateTime.now();
        if (automatic) {
          setState(() {
            _message =
                '${_serverConfigs.length} سرور به‌روزرسانی شد؛ آخرین بررسی خودکار: ${_formatRefreshTime(_lastSuccessfulServerRefresh!)}';
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = _friendlyError(e.toString());
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _refreshingServers = false;
        });
      }
    }
  }

  String _formatRefreshTime(DateTime time) {
    final local = time.toLocal();
    final hour = local.hour.toString().padLeft(2, '0');
    final minute = local.minute.toString().padLeft(2, '0');
    return '$hour:$minute';
  }

  Future<void> _loadServerList() async {
    final links = await _servers.fetchLinks(
      limit: 160,
      includeMahsa: _includeMahsa,
      includeOther: _includeOtherFree,
      customInputs: _customInputs,
    );

    if (!mounted) return;

    if (links.isEmpty) {
      // A temporary feed/network failure must not erase the last usable list.
      setState(() {
        _message = _serverConfigs.isNotEmpty
            ? 'به‌روزرسانی ناموفق بود؛ ${_serverConfigs.length} سرور قبلی حفظ شدند.'
            : 'از هیچ‌کدام از منابع عمومی پاسخ قابل استفاده دریافت نشد. احتمالاً دسترسی شبکه به مخازن یا آینه‌ها مسدود است.';
      });
      return;
    }

    if (_status != SingBoxConnectionStatus.connected) {
      await _vpn.clearServerConfigs(
        subscriptionId: 'smh-public',
      );
    }

    final List<SingBoxServerConfig> imported =
        (await _vpn.importServerConfigs(
      links.join('\n'),
      subscriptionId: 'smh-public',
    )).cast<SingBoxServerConfig>();

    if (!mounted) return;

    setState(() {
      _serverConfigs = imported;
      _serverCount = imported.length;

      _message = imported.isEmpty
          ? '${links.length} لینک دریافت شد، اما موتور sing-box هیچ‌کدام را نپذیرفت.'
          : '${imported.length} سرور قابل‌خواندن دریافت شد؛ در حال سنجش تأخیر…';
    });

    if (imported.isNotEmpty) {
      _startPingTests(imported);
    }
  }

  void _startPingTests(List<SingBoxServerConfig> servers) {
    _pingSubscription?.cancel();
    final previousPingCompleter = _pingCompleter;
    if (previousPingCompleter != null && !previousPingCompleter.isCompleted) {
      previousPingCompleter.complete();
    }

    final runId = ++_pingRunId;
    _pingCompleter = Completer<void>();
    _pingResults.value = <String, String>{};

    if (mounted) {
      setState(() => _pinging = true);
    }

    try {
      // A server is considered usable ONLY when an HTTP request succeeds
      // through that proxy. TCP handshake success is not a VPN health check.
      _pingSubscription = _vpn
          .pingServers(
            servers,
            method: SingBoxPingMethod.proxyGet,
            concurrency: 2,
            timeout: const Duration(seconds: 12),
          )
          .listen(
        (result) {
          if (!mounted || runId != _pingRunId) return;
          SingBoxServerConfig? server;
          for (final candidate in servers) {
            if (candidate.id.toString() == result.serverId.toString()) {
              server = candidate;
              break;
            }
          }
          if (server == null) return;
          if (result.success && result.ping > 0) {
            _setPingResult(server, 'Proxy ${result.ping} ms');
          } else {
            _setPingResult(
              server,
              'ناموفق: ${result.errorMessage ?? 'عبور ترافیک آزمایش نشد'}',
            );
          }
        },
        onError: (_) => unawaited(_finishPingRun(runId)),
        onDone: () => unawaited(_finishPingRun(runId)),
      );
    } catch (_) {
      unawaited(_finishPingRun(runId));
    }
  }

  void _setPingResult(SingBoxServerConfig server, String value) {
    final updated = Map<String, String>.from(_pingResults.value);
    updated[server.id.toString()] = value;
    final name = server.name.toString();
    if (name.isNotEmpty) updated[name] = value;
    _pingResults.value = updated;
  }

  Future<void> _finishPingRun(int runId) async {
    await _pingFallbackQueue;
    if (!mounted || runId != _pingRunId) return;
    if (!(_pingCompleter?.isCompleted ?? true)) {
      _pingCompleter!.complete();
    }
    setState(() {
      _pinging = false;
    });
  }


  Future<void> _runRealUrlTest() async {
    try {
      await _vpn.urlTest(SingBoxConfigBuilder.proxyTag);
    } catch (_) {
      // The live group stream still reports latency values.
    }
  }

  /// Tests ordinary device traffic after the Android TUN is started.
  /// Unlike a proxy ping, this verifies that packets from the phone actually
  /// traverse the VPN interface and receive an HTTP response.
  Future<void> _verifyTunnelTraffic() async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..idleTimeout = const Duration(seconds: 5);
    try {
      final request = await client
          .getUrl(Uri.parse('https://cp.cloudflare.com/generate_204'))
          .timeout(const Duration(seconds: 12));
      request.followRedirects = false;
      final response = await request.close().timeout(
        const Duration(seconds: 12),
      );
      await response.drain<void>();
      if (response.statusCode != HttpStatus.noContent &&
          response.statusCode != HttpStatus.ok) {
        throw HttpException('HTTP ${response.statusCode}');
      }
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _showServerList() async {
    if (_serverConfigs.isEmpty) {
      await _refreshServers();

      if (!mounted) return;
    }

    if (_serverConfigs.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_message)),
      );

      return;
    }

    if (!mounted) return;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF141C30),
      builder: (sheetContext) {
        return SafeArea(
          child: SizedBox(
            height: MediaQuery.of(sheetContext).size.height * 0.72,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    18,
                    18,
                    12,
                    10,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          'سرورها (${_serverConfigs.length})',
                          style: const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'به‌روزرسانی',
                        onPressed: () async {
                          Navigator.of(sheetContext).pop();

                          await _refreshServers();

                          if (mounted) {
                            _showServerList();
                          }
                        },
                        icon: const Icon(Icons.refresh),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.separated(
                    itemCount: _serverConfigs.length,
                    separatorBuilder: (_, __) =>
                        const Divider(height: 1, indent: 58),
                    itemBuilder: (context, index) {
                      final server = _serverConfigs[index];

                      final serverId = server.id.toString();

                      final serverName =
                          server.name.toString().trim().isNotEmpty
                              ? server.name.toString()
                              : 'سرور عمومی ${index + 1}';

                      return ValueListenableBuilder<
                          Map<String, String>>(
                        valueListenable: _pingResults,
                        builder: (context, pings, _) {
                          final ping =
                              pings[serverId] ?? pings[serverName];

                          final isSelected =
                              _selectedServerId == serverId;

                          return ListTile(
                            selected: isSelected,
                            selectedTileColor:
                                const Color(0x2635D6A0),
                            onTap: () async {
                              final messenger =
                                  ScaffoldMessenger.of(sheetContext);

                              final navigator =
                                  Navigator.of(sheetContext);

                              if (server.name.toString().trim().isEmpty) {
                                messenger.showSnackBar(
                                  const SnackBar(
                                    content: Text(
                                      'شناسه این سرور معتبر نیست.',
                                    ),
                                  ),
                                );

                                return;
                              }

                              try {
                                final verification = await _vpn.ping(
                                  server,
                                  method: SingBoxPingMethod.proxyGet,
                                  timeout: const Duration(seconds: 12),
                                );
                                if (!verification.success) {
                                  throw StateError(
                                    'این سرور آزمون عبور HTTP از داخل پروکسی را نگذرانده است؛ اتصال فعلی حفظ شد.',
                                  );
                                }
                                if (_status ==
                                    SingBoxConnectionStatus.connected) {
                                  // Newly imported nodes are not necessarily part
                                  // of the already-running sing-box configuration.
                                  // Restart the tunnel with the selected config
                                  // instead of calling selectOutbound on a missing tag.
                                  setState(() {
                                    _busy = true;
                                    _resetTrafficTotals();
                                    _userRequestedDisconnect = true;
                                    _reconnectTimer?.cancel();
                                    _message = 'در حال جابه‌جایی به سرور انتخابی…';
                                  });
                                  await _vpn.disconnect();
                                  await _vpn.setActiveServerConfig(serverId);
                                  await _vpn.connectToActiveServer();
                                  await Future<void>.delayed(const Duration(seconds: 2));
                                  await _verifyTunnelTraffic();
                                  try {
                                    await _vpn.setClashMode('Global');
                                  } catch (_) {}
                                  if (!mounted) return;
                                  setState(() {
                                    _selectedServerId = serverId;
                                    _selectedServerName = serverName;
                                    _manualServerSelection = true;
                                    _userRequestedDisconnect = false;
                                    _message = 'دستور اتصال به سرور انتخابی ارسال شد: $serverName';
                                  });
                                  if (mounted) setState(() => _busy = false);
                                } else {
                                  if (!mounted) return;
                                  setState(() {
                                    _selectedServerId = serverId;
                                    _selectedServerName = serverName;
                                    _manualServerSelection = true;
                                    _message = 'سرور «$serverName» انتخاب شد؛ برای اتصال دکمه اصلی را بزنید.';
                                  });
                                }
                                if (navigator.canPop()) navigator.pop();
                              } catch (e) {
                                _userRequestedDisconnect = false;
                                if (mounted) {
                                  setState(() => _busy = false);
                                }
                                if (!mounted) return;

                                messenger.showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      'انتخاب سرور ناموفق بود: ${_friendlyError(e.toString())}',
                                    ),
                                  ),
                                );
                              }
                            },
                            leading: CircleAvatar(
                              backgroundColor: isSelected
                                  ? const Color(0xFF245B4D)
                                  : const Color(0xFF263653),
                              child: Icon(
                                isSelected
                                    ? Icons.check_rounded
                                    : Icons.dns_rounded,
                                color: const Color(0xFF35D6A0),
                              ),
                            ),
                            title: Text(
                              serverName,
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              textDirection: TextDirection.ltr,
                            ),
                            subtitle: Text(
                              ping ??
                                  (_pinging
                                      ? 'در حال سنجش پینگ…'
                                      : 'پینگ ثبت نشده'),
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                            ),
                            // Never place the full ping/error text in trailing:
                            // ListTile gives trailing its intrinsic width, which
                            // can leave the title only a few pixels wide and make
                            // the server name render one character per line.
                            trailing: SizedBox(
                              width: 28,
                              child: Center(
                                child: isSelected
                                    ? const Icon(
                                        Icons.check_circle,
                                        color: Color(0xFF35D6A0),
                                      )
                                    : Icon(
                                        ping == null
                                            ? Icons.public
                                            : ping.contains('ناموفق')
                                                ? Icons.error_outline
                                                : Icons.speed_rounded,
                                        size: 19,
                                        color: ping != null && ping.contains('ناموفق')
                                            ? Colors.orangeAccent
                                            : const Color(0xFF35D6A0),
                                      ),
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.all(14),
                  child: Text(
                    'پینگ قبل از اتصال، TCP است؛ پس از اتصال، تأخیر واقعی HTTP از داخل پروکسی نمایش داده می‌شود. نمایش سرور به معنی سالم یا امن بودن دائمی آن نیست.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 11,
                      color: Color(0xFF9AA7C4),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<void> _connect({bool automatic = false}) async {
    if (_busy || !mounted) return;
    await _settingsReady;
    _applyAdvancedNetworkSettings();

    setState(() {
      _busy = true;
      _resetTrafficTotals();

      _message = automatic
          ? 'تلاش برای اتصال مجدد…'
          : 'در حال دریافت سرورها و انتخاب کم‌پینگ‌ترین گزینه…';
    });

    try {
      if (_serverConfigs.isEmpty || automatic) {
        await _loadServerList();
      }

      if (!mounted) return;

      final List<SingBoxServerConfig> imported = _serverConfigs;

      if (imported.isEmpty) {
        setState(() {
          _message =
              'هیچ سرور قابل استفاده‌ای دریافت نشد. منابع فعال، لینک‌ها یا دسترسی اینترنت را بررسی کنید.';
        });

        return;
      }

      setState(() {
        _message =
            '${imported.length} سرور آماده شد؛ در حال اتصال و سنجش تأخیر واقعی…';
      });

      // Always run a proxy-level GET test before choosing a node. Never fall
      // back to TCP ping and never ask sing-box to pick an unverified node.
      final pingCompleter = _pingCompleter;
      if (pingCompleter != null && !pingCompleter.isCompleted) {
        try {
          await pingCompleter.future.timeout(const Duration(seconds: 45));
        } catch (_) {}
      }

      final candidates = <SingBoxServerConfig>[];
      if (_manualServerSelection && _selectedServerId != null) {
        final selected = imported.where(
          (s) => s.id.toString() == _selectedServerId,
        );
        if (selected.isNotEmpty) {
          final chosen = selected.first;
          final check = await _vpn.ping(
            chosen,
            method: SingBoxPingMethod.proxyGet,
            timeout: const Duration(seconds: 12),
          );
          if (check.success && check.ping > 0) {
            _setPingResult(chosen, 'Proxy ${check.ping} ms');
            candidates.add(chosen);
          }
        }
      } else {
        final sorted = List<SingBoxServerConfig>.from(imported);
        sorted.sort((a, b) {
          int delay(SingBoxServerConfig s) {
            final value = _pingResults.value[s.id.toString()] ?? '';
            final match = RegExp(r'Proxy (\d+) ms').firstMatch(value);
            return int.tryParse(match?.group(1) ?? '') ?? (1 << 30);
          }
          return delay(a).compareTo(delay(b));
        });
        candidates.addAll(sorted.where((s) {
          final value = _pingResults.value[s.id.toString()] ?? '';
          return value.startsWith('Proxy ');
        }));
      }

      if (candidates.isEmpty) {
        throw StateError(
          'هیچ سروری آزمون عبور واقعی HTTP از داخل پروکسی را با موفقیت نگذرانده است. پینگ TCP برای انتخاب سرور کافی نیست.',
        );
      }

      Object? lastConnectError;
      var connectedToCandidate = false;
      for (final candidate in candidates) {
        if (!mounted) return;
        try {
          if (mounted) {
            setState(() => _message =
                'آزمون پروکسی موفق؛ در حال اتصال به ${candidate.name}…');
          }
          await _vpn.setActiveServerConfig(candidate.id.toString());
          await _vpn.connectToActiveServer();
          await Future<void>.delayed(const Duration(seconds: 2));
          await _verifyTunnelTraffic();
          _selectedServerId = candidate.id.toString();
          _selectedServerName = candidate.name.toString();
          _userRequestedDisconnect = false;
          connectedToCandidate = true;
          break;
        } catch (error) {
          lastConnectError = error;
          _userRequestedDisconnect = true;
          try { await _vpn.disconnect(); } catch (_) {}
        }
      }
      if (!connectedToCandidate) {
        throw StateError(
          'اتصال به سرورهای دارای آزمون Proxy موفق نشد. آخرین خطا: $lastConnectError',
        );
      }

      try {
        await _vpn.setClashMode('Global');
      } catch (_) {
        // Keep the connection alive if modes are unavailable.
      }

      // Connection status is owned by sing-box's status stream. Do not mark
      // the UI connected merely because the start command returned.
      await _runRealUrlTest();
      if (mounted) {
        setState(() {
          _message =
              'دستور اتصال ارسال شد؛ وضعیت تونل از موتور VPN دریافت می‌شود.';
        });
      }
    } on SingBoxPermissionException {
      if (mounted) {
        setState(() {
          _message =
              'مجوز اتصال VPN در پنجره اندروید تأیید نشد.';
        });
      }
    } on SingBoxTimeoutException {
      if (mounted) {
        setState(() {
          _message =
              'در زمان تعیین‌شده اتصالی برقرار نشد. سرورهای عمومی ممکن است از کار افتاده باشند.';
        });
      }
    } on SingBoxException catch (e) {
      if (mounted) {
        setState(() {
          _message = _friendlyError(e.message);
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = _friendlyError(e.toString());
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  String _friendlyError(String value) {
    final text = value.replaceAll(RegExp(r'\s+'), ' ').trim();

    if (text.isEmpty) {
      return 'اتصال ناموفق بود. دوباره تلاش کنید.';
    }

    return text.length > 180
        ? '${text.substring(0, 180)}…'
        : text;
  }

  String _formatRate(int bytesPerSecond) {
    if (bytesPerSecond < 1024) {
      return '$bytesPerSecond B/s';
    }

    if (bytesPerSecond < 1024 * 1024) {
      return '${(bytesPerSecond / 1024).toStringAsFixed(1)} KB/s';
    }

    return '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(2)} MB/s';
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  void _resetTrafficTotals() {
    _downloadTotal = 0;
    _uploadTotal = 0;
    _download = '0 B/s';
    _upload = '0 B/s';
  }

  @override
  void dispose() {
    _pingRunId++;
    WidgetsBinding.instance.removeObserver(this);
    _reconnectTimer?.cancel();

    _statusSubscription?.cancel();
    _stateSubscription?.cancel();
    _statsSubscription?.cancel();

    _pingSubscription?.cancel();
    _groupsSubscription?.cancel();

    _pingResults.dispose();

    _servers.close();

    super.dispose();
  }

  bool get _isConnected =>
      _status == SingBoxConnectionStatus.connected;

  bool get _isConnecting =>
      _busy || _status == SingBoxConnectionStatus.connecting;

  @override
  Widget build(BuildContext context) {
    final accent = _isConnected
        ? const Color(0xFF35D6A0)
        : const Color(0xFF6D82FF);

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
                        colors: [
                          Color(0xFF35D6A0),
                          Color(0xFF5575FF),
                        ],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                    ),
                    child: const Icon(
                      Icons.shield_rounded,
                      color: Colors.white,
                      size: 28,
                    ),
                  ),
                  const SizedBox(width: 12),
                  const Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'SMH VPN',
                        style: TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        'اتصال ساده، بدون کانفیگ',
                        style: TextStyle(
                          color: Color(0xFF9AA7C4),
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: _refreshingServers
                        ? 'در حال به‌روزرسانی سرورها'
                        : 'به‌روزرسانی سرورها',
                    onPressed: _refreshingServers
                        ? null
                        : () => _refreshServers(),
                    icon: _refreshingServers
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(
                            Icons.refresh_rounded,
                            color: Color(0xFF35D6A0),
                            size: 23,
                          ),
                  ),
                  IconButton(
                    tooltip: 'تنظیمات منابع و افزودن کانفیگ',
                    onPressed: _showSettings,
                    icon: Icon(
                      Icons.tune_rounded,
                      color: accent,
                      size: 25,
                    ),
                  ),
                  IconButton(
                    tooltip: 'تنظیمات دقیق شبکه',
                    onPressed: _showAdvancedSettings,
                    icon: const Icon(Icons.settings_ethernet_rounded, color: Color(0xFF35D6A0), size: 23),
                  ),
                ],
              ),
              const Spacer(),
              Semantics(
                button: true,
                label: _isConnected ? 'قطع اتصال' : 'اتصال',
                child: GestureDetector(
                  onTap: _busy ? null : _toggle,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 220),
                    width: 230,
                    height: 230,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: accent.withValues(alpha: 0.06),
                      border: Border.all(
                        color: accent.withValues(alpha: 0.22),
                        width: 1.5,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: accent.withValues(alpha: 0.12),
                          blurRadius: 55,
                          spreadRadius: 8,
                        ),
                      ],
                    ),
                    child: Center(
                      child: Container(
                        width: 176,
                        height: 176,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0xFF17223A),
                          border: Border.all(
                            color: accent.withValues(alpha: 0.45),
                            width: 2,
                          ),
                        ),
                        child: _isConnecting
                            ? const Center(
                                child: CircularProgressIndicator(),
                              )
                            : Icon(
                                _isConnected
                                    ? Icons.lock_rounded
                                    : Icons.power_settings_new_rounded,
                                color: accent,
                                size: 76,
                              ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 28),
              Text(
                _isConnected
                    ? 'متصل'
                    : (_isConnecting ? 'در حال اتصال' : 'قطع'),
                style: TextStyle(
                  fontSize: 27,
                  fontWeight: FontWeight.w800,
                  color: accent,
                ),
              ),
              const SizedBox(height: 10),
              Text(
                _message,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Color(0xFFB4BED4),
                  height: 1.7,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 18),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    'سرورهای دریافت‌شده: $_serverCount',
                    style: const TextStyle(
                      color: Color(0xFF7F8DAA),
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton.icon(
                    onPressed: _refreshingServers
                        ? null
                        : _showServerList,
                    icon: _refreshingServers
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                            ),
                          )
                        : const Icon(
                            Icons.list_alt_rounded,
                            size: 17,
                          ),
                    label: const Text('نمایش سرورها'),
                  ),
                  IconButton(
                    tooltip: 'دریافت مجدد',
                    onPressed: _refreshingServers
                        ? null
                        : _refreshServers,
                    icon: const Icon(
                      Icons.refresh_rounded,
                      size: 19,
                    ),
                  ),
                ],
              ),
              const Spacer(),
              Row(
                children: [
                  Expanded(
                    child: _TrafficCard(
                      icon: Icons.download_rounded,
                      label: 'دریافت',
                      value: _download,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _TrafficCard(
                      icon: Icons.upload_rounded,
                      label: 'ارسال',
                      value: _upload,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _TrafficTotalsCard(
                download: _formatBytes(_downloadTotal),
                upload: _formatBytes(_uploadTotal),
              ),
              const SizedBox(height: 16),
              const Text(
                'سرورهای عمومی متعلق به اشخاص ثالث هستند؛ پایداری، حریم خصوصی و رایگان‌بودن دائمی آن‌ها تضمین نمی‌شود.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Color(0xFF75819B),
                  fontSize: 10,
                  height: 1.6,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrafficCard extends StatelessWidget {
  const _TrafficCard({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: 14,
        vertical: 15,
      ),
      decoration: BoxDecoration(
        color: const Color(0xFF141C30),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: const Color(0xFF26334F),
        ),
      ),
      child: Row(
        children: [
          Icon(
            icon,
            color: const Color(0xFF35D6A0),
            size: 20,
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: const TextStyle(
                    color: Color(0xFF8F9BB4),
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  value,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}


class _TrafficTotalsCard extends StatelessWidget {
  const _TrafficTotalsCard({
    required this.download,
    required this.upload,
  });

  final String download;
  final String upload;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: const Color(0xFF141C30),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFF26334F)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'مجموع مصرف این اتصال',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Color(0xFFB4BED4),
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _TrafficTotalValue(
                  icon: Icons.download_rounded,
                  label: 'مجموع دریافت',
                  value: download,
                ),
              ),
              Container(width: 1, height: 38, color: const Color(0xFF26334F)),
              Expanded(
                child: _TrafficTotalValue(
                  icon: Icons.upload_rounded,
                  label: 'مجموع ارسال',
                  value: upload,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TrafficTotalValue extends StatelessWidget {
  const _TrafficTotalValue({
    required this.icon,
    required this.label,
    required this.value,
  });

  final IconData icon;
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: const Color(0xFF35D6A0), size: 17),
            const SizedBox(width: 6),
            Text(
              label,
              style: const TextStyle(color: Color(0xFF8F9BB4), fontSize: 11),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          value,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: Color(0xFF35D6A0),
            fontSize: 16,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
    );
  }
}
