
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:sing_box/sing_box.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'server_repository.dart';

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
  List<SingBoxServerConfig> _iranServerConfigs =
      <SingBoxServerConfig>[];
  List<SingBoxServerConfig> _customServerConfigs =
      <SingBoxServerConfig>[];

  final ValueNotifier<Map<String, String>> _pingResults =
      ValueNotifier<Map<String, String>>(<String, String>{});

  bool _pinging = false;
  bool _refreshingServers = false;
  bool _busy = false;
  bool _userRequestedDisconnect = false;

  String? _selectedServerId;
  String? _selectedServerName;
  String? _connectedServerId;
  int _connectRunId = 0;
  bool _cancelRequested = false;

  bool _manualServerSelection = false;

  bool _includeMahsa = true;
  bool _includeOtherFree = true;
  bool _includeIranBundle = true;
  bool _includeCustomInputs = true;
  List<String> _customInputs = <String>[];
  final Set<String> _disabledManualSubscriptions = <String>{};
  late Future<void> _settingsReady;
  Completer<void>? _pingCompleter;
  int _pingRunId = 0;

  // Test at most the first 100 source-ordered candidates in small batches.
  // All batches are completed so successful nodes from the full sample can
  // be compared and sorted by latency.
  static const int _maxPingProbeCount = 100;
  static const int _pingBatchSize = 12;
  List<SingBoxServerConfig> _pingProbeServers = <SingBoxServerConfig>[];
  int _pingProbeOffset = 0;
  bool _pingBatchFinishing = false;

  DateTime? _connectedAt;

  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _settingsReady = _loadPreferences();
    // Feeds are refreshed only when the user presses Refresh.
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

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _includeMahsa = prefs.getBool('includeMahsa') ?? true;
      _includeOtherFree = prefs.getBool('includeOtherFree') ?? true;
      _includeIranBundle = prefs.getBool('includeIranBundle') ?? true;
      _includeCustomInputs = prefs.getBool('includeCustomInputs') ?? true;
      _customInputs = prefs.getStringList('customVpnInputs') ?? <String>[];
      _disabledManualSubscriptions
        ..clear()
        ..addAll(prefs.getStringList('manualSubscriptionDisabled') ?? <String>[]);
    });
  }

  Future<void> _savePreferences() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('includeMahsa', _includeMahsa);
    await prefs.setBool('includeOtherFree', _includeOtherFree);
    await prefs.setBool('includeIranBundle', _includeIranBundle);
    await prefs.setBool('includeCustomInputs', _includeCustomInputs);
    await prefs.setStringList('customVpnInputs', _customInputs);
    await prefs.setStringList(
      'manualSubscriptionDisabled',
      _disabledManualSubscriptions.toList(growable: false),
    );
  }

  Future<void> _showSettings() async {
    await _settingsReady;
    if (!mounted) return;

    var includeMahsa = _includeMahsa;
    var includeOther = _includeOtherFree;
    var includeIran = _includeIranBundle;
    var includeCustom = _includeCustomInputs;
    final inputs = List<String>.from(_customInputs);
    final disabledInputs = Set<String>.from(_disabledManualSubscriptions);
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
                    title: const Text('سرورهای ایران (Morpheus)'),
                    subtitle: const Text('منبع مستقل؛ جدا از مهسا و سایر منابع'),
                    value: includeIran,
                    onChanged: (value) => setDialogState(() => includeIran = value),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('کانفیگ‌های دستی'),
                    subtitle: const Text('فعال یا غیرفعال‌کردن لینک‌ها و ساب‌هایی که خودتان وارد کرده‌اید'),
                    value: includeCustom,
                    onChanged: (value) => setDialogState(() => includeCustom = value),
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
                    'افزودن لینک، اشتراک یا فایل JSON کانفیگ',
                    style: TextStyle(fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: controller,
                    minLines: 3,
                    maxLines: 8,
                    keyboardType: TextInputType.multiline,
                    decoration: InputDecoration(
                      hintText: 'لینک https:// یا vless://، متن Base64 یا JSON کامل Xray / sing-box را اینجا جای‌گذاری کنید',
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      suffixIcon: IconButton(
                        tooltip: 'افزودن',
                        icon: const Icon(Icons.add_circle_outline),
                        onPressed: () {
                          final value = controller.text.trim();
                          if (value.isEmpty) return;
                          if (value.startsWith('{') &&
                              ServerRepository.normalizeManualJson(value).isEmpty) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('JSON معتبر نیست یا هیچ کانفیگ پشتیبانی‌شده‌ای در بخش outbounds ندارد.'),
                              ),
                            );
                            return;
                          }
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
                    ...inputs.asMap().entries.map((entry) {
                      final source = entry.value;
                      final isEnabled = !disabledInputs.contains(source);
                      final parsed = Uri.tryParse(source);
                      final isSubscription = parsed != null &&
                          (parsed.scheme == 'http' || parsed.scheme == 'https') &&
                          parsed.host.isNotEmpty;
                      return Card(
                        color: const Color(0xFF1B2942),
                        child: ListTile(
                          dense: true,
                          contentPadding: const EdgeInsetsDirectional.only(start: 6, end: 4),
                          minLeadingWidth: 28,
                          leading: Checkbox(
                            value: isEnabled,
                            activeColor: const Color(0xFF35D6A0),
                            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            onChanged: (value) => setDialogState(() {
                              if (value == true) {
                                disabledInputs.remove(source);
                              } else {
                                disabledInputs.add(source);
                              }
                            }),
                          ),
                          title: Text(
                            source,
                            maxLines: 2,
                            softWrap: true,
                            overflow: TextOverflow.ellipsis,
                            textDirection: TextDirection.ltr,
                            textAlign: TextAlign.left,
                          ),
                          subtitle: Text(isEnabled ? 'فعال • در دریافت و پینگ' : 'غیرفعال • بدون دانلود و پینگ'),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (isSubscription)
                                IconButton(
                                  tooltip: 'به‌روزرسانی این ساب',
                                  icon: const Icon(Icons.sync_rounded, color: Color(0xFF35D6A0)),
                                  onPressed: isEnabled ? () async {
                                    setState(() {
                                      _includeMahsa = includeMahsa;
                                      _includeOtherFree = includeOther;
                                      _includeIranBundle = includeIran;
                                      _includeCustomInputs = includeCustom;
                                      _customInputs = List<String>.from(inputs);
                                      _disabledManualSubscriptions
                                        ..clear()
                                        ..addAll(disabledInputs);
                                    });
                                    await _savePreferences();
                                    _filterDisabledManualProfilesFromCurrentList();
                                    if (dialogContext.mounted) Navigator.pop(dialogContext);
                                    if (mounted) await _refreshServers();
                                  } : null,
                                ),
                              IconButton(
                                tooltip: 'حذف',
                                icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                                onPressed: () => setDialogState(() {
                                  disabledInputs.remove(source);
                                  inputs.removeAt(entry.key);
                                }),
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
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
                  _includeIranBundle = includeIran;
                  _includeCustomInputs = includeCustom;
                  _customInputs = List<String>.from(inputs);
                  _disabledManualSubscriptions
                    ..clear()
                    ..addAll(disabledInputs.where(inputs.contains));
                  _manualServerSelection = false;
                  _selectedServerId = null;
                  _selectedServerName = null;
                });
                await _savePreferences();
                _filterDisabledManualProfilesFromCurrentList();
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
        _connectedServerId ??= _selectedServerId;


        _message =
            _manualServerSelection && _selectedServerName != null
                ? 'اتصال برقرار شد؛ سرور انتخابی: $_selectedServerName'
                : 'اتصال برقرار شد؛ سرور خودکار انتخاب شده است.';

        _reconnectAttempts = 0;
      } else if (status == SingBoxConnectionStatus.connecting) {
        _message = 'در حال برقراری تونل امن و انتخاب سرور…';
      } else if (status == SingBoxConnectionStatus.disconnected) {
        _connectedAt = null;
        _connectedServerId = null;
        _message = 'اتصال برقرار نیست.';
      }
    });

    if (wasConnected &&
        status == SingBoxConnectionStatus.disconnected &&
        !_userRequestedDisconnect) {
      _scheduleReconnect();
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
    if (_busy || _pinging ||
        _status == SingBoxConnectionStatus.connecting) {
      await _cancelCurrentOperation();
      return;
    }

    if (_status == SingBoxConnectionStatus.connected) {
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

  Future<void> _cancelCurrentOperation() async {
    final wasConnecting = _busy ||
        _status == SingBoxConnectionStatus.connecting;
    _cancelRequested = true;
    _connectRunId++;
    _pingRunId++;
    _userRequestedDisconnect = true;
    _reconnectTimer?.cancel();
    final subscription = _pingSubscription;
    _pingSubscription = null;
    try { await subscription?.cancel(); } catch (_) {}
    final completer = _pingCompleter;
    if (completer != null && !completer.isCompleted) completer.complete();
    if (mounted) {
      setState(() {
        _pinging = false;
        _busy = wasConnecting ? true : false;
        _message = 'عملیات متوقف شد.';
      });
    }
    if (wasConnecting) {
      try { await _vpn.disconnect(); } catch (_) {}
    }
    if (mounted) {
      setState(() {
        _busy = false;
        if (wasConnecting) _connectedServerId = null;
      });
    }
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
        if (automatic) {
          setState(() => _message = '${_serverConfigs.length} سرور دریافت شد.');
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

  Future<void> _refreshIranBundle() async {
    if (_refreshingServers || _busy) return;
    if (_status == SingBoxConnectionStatus.connected) {
      if (mounted) {
        setState(() {
          _message = 'برای به‌روزرسانی سرورهای ایران، ابتدا اتصال را قطع کنید.';
        });
      }
      return;
    }
    if (!_includeIranBundle) {
      if (mounted) {
        setState(() => _message = 'منبع سرورهای ایران در تنظیمات غیرفعال است.');
      }
      return;
    }

    await _settingsReady;
    if (!mounted) return;
    setState(() {
      _refreshingServers = true;
      _message = 'در حال به‌روزرسانی مستقل سرورهای ایران (Morpheus)…';
    });

    try {
      final links = await _servers.fetchIranLinks(limit: 120);
      if (!mounted) return;
      if (links.isEmpty) {
        setState(() {
          _message = 'منبع ایران فعلاً پاسخ نداد؛ ${_iranServerConfigs.length} سرور قبلی حفظ شدند.';
        });
        return;
      }

      await _vpn.clearServerConfigs(subscriptionId: 'smh-iran');
      final imported = (await _vpn.importServerConfigs(
        links.join('\n'),
        subscriptionId: 'smh-iran',
      )).cast<SingBoxServerConfig>();
      if (!mounted) return;

      final oldIranIds = _iranServerConfigs
          .map((server) => server.id.toString())
          .toSet();
      final publicServers = _serverConfigs
          .where((server) => !oldIranIds.contains(server.id.toString()))
          .toList(growable: false);
      // Put the dedicated Iran bundle first so its source-ranked leading
      // candidates are the first ones tested for a fast automatic connection.
      final combined = <SingBoxServerConfig>[...imported, ...publicServers];
      setState(() {
        _iranServerConfigs = imported;
        _serverConfigs = combined;
        _serverCount = combined.length;
        _message = 'سرورهای ایران به‌روزرسانی شدند: ${imported.length} کانفیگ قابل‌خواندن.';
      });
      final pingable = combined.where(_isConfigPingEnabled).toList(growable: false);
    if (pingable.isNotEmpty) {
      _startPingTests(pingable);
    } else {
      _stopPingTests();
    }
    } catch (error) {
      if (mounted) setState(() => _message = _friendlyError(error.toString()));
    } finally {
      if (mounted) setState(() => _refreshingServers = false);
    }
  }

  void _filterDisabledManualProfilesFromCurrentList() {
    final allowedSubscriptionIds = _includeCustomInputs
        ? _customInputs
            .where((source) => !_disabledManualSubscriptions.contains(source))
            .map(_manualSubscriptionId)
            .toSet()
        : <String>{};
    final removedIds = _customServerConfigs
        .where((profile) => !allowedSubscriptionIds.contains(profile.subscriptionId))
        .map((profile) => profile.id.toString())
        .toSet();
    if (removedIds.isEmpty) return;

    setState(() {
      _customServerConfigs = _customServerConfigs
          .where((profile) => allowedSubscriptionIds.contains(profile.subscriptionId))
          .toList(growable: false);
      _serverConfigs = _serverConfigs
          .where((profile) => !removedIds.contains(profile.id.toString()))
          .toList(growable: false);
      _serverCount = _serverConfigs.length;
      if (!_isConnected && _selectedServerId != null && removedIds.contains(_selectedServerId)) {
        _selectedServerId = null;
        _selectedServerName = null;
        _manualServerSelection = false;
      }
    });

    // Cancel any already-running probe batch so a just-disabled source cannot
    // receive another ping. While connected, do not start a fresh batch.
    _stopPingTests();
  }

  String _manualSubscriptionId(String source) {
    // Stable FNV-1a hash: unlike String.hashCode, this is deterministic across
    // app launches and gives every manually-added source its own native group.
    var hash = 2166136261;
    for (final unit in source.codeUnits) {
      hash = ((hash ^ unit) * 16777619) & 0xffffffff;
    }
    return 'smh-manual-$hash';
  }

  // Keep Xray certificate-pin metadata in ServerRepository's normalized
  // profile (and in its tests), but this bundled sing-box core rejects the
  // certificate_pin_sha256 TLS field. Remove only that unsupported key at the
  // final native-import boundary; SNI and normal platform TLS verification
  // remain enabled.
  String _removeUnsupportedTlsPinForNativeImport(String profileJson) {
    try {
      final decoded = jsonDecode(profileJson);
      if (decoded is! Map) return profileJson;
      final root = Map<String, dynamic>.from(decoded);
      final outbounds = root['outbounds'];
      if (outbounds is! List) return profileJson;
      for (final item in outbounds) {
        if (item is! Map) continue;
        final tls = item['tls'];
        if (tls is Map) {
          tls.remove('certificate_pin_sha256');
        }
      }
      return jsonEncode(root);
    } catch (_) {
      return profileJson;
    }
  }

  Future<List<SingBoxServerConfig>> _importManualSource(
    String source,
    String subscriptionId,
  ) async {
    final links = await _servers.fetchLinks(
      limit: 160,
      includeMahsa: false,
      includeOther: false,
      customInputs: <String>[source],
    );
    if (links.isEmpty) return <SingBoxServerConfig>[];

    final jsonProfiles = links
        .where((item) => item.trimLeft().startsWith('{'))
        .toList(growable: false);
    final shareLinks = links
        .where((item) => !item.trimLeft().startsWith('{'))
        .toList(growable: false);
    final imported = <SingBoxServerConfig>[];

    await _vpn.clearServerConfigs(subscriptionId: subscriptionId);
    for (final profileJson in jsonProfiles) {
      imported.addAll((await _vpn.importServerConfigs(
        _removeUnsupportedTlsPinForNativeImport(profileJson),
        subscriptionId: subscriptionId,
      )).cast<SingBoxServerConfig>());
    }
    if (shareLinks.isNotEmpty) {
      imported.addAll((await _vpn.importServerConfigs(
        shareLinks.join('\n'),
        subscriptionId: subscriptionId,
      )).cast<SingBoxServerConfig>());
    }
    return imported;
  }

  Future<void> _loadServerList() async {
    final publicLinks = await _servers.fetchLinks(
      limit: 160,
      includeMahsa: _includeMahsa,
      includeOther: _includeOtherFree,
      includeIran: false,
    );
    // Filter source URLs before any HTTP request. A disabled subscription is
    // never downloaded and therefore cannot contribute profiles or ping jobs.
    final enabledCustomInputs = _includeCustomInputs
        ? _customInputs
            .where((source) => !_disabledManualSubscriptions.contains(source))
            .toList(growable: false)
        : <String>[];
    final iranLinks = _includeIranBundle
        ? await _servers.fetchIranLinks(limit: 120)
        : <String>[];

    if (!mounted) return;

    final hasPublicSources = _includeMahsa || _includeOtherFree;

    if (publicLinks.isEmpty && enabledCustomInputs.isEmpty && iranLinks.isEmpty &&
        hasPublicSources && _includeIranBundle) {
      setState(() {
        _message = _serverConfigs.isNotEmpty
            ? 'به‌روزرسانی ناموفق بود؛ ${_serverConfigs.length} سرور قبلی حفظ شدند.'
            : 'از منابع فعال پاسخ قابل استفاده دریافت نشد. دسترسی شبکه یا منابع را بررسی کنید.';
      });
      return;
    }

    var publicImported = List<SingBoxServerConfig>.from(
      _serverConfigs.where((server) =>
          !_iranServerConfigs.any((iran) => iran.id.toString() == server.id.toString()) &&
          !_customServerConfigs.any((custom) => custom.id.toString() == server.id.toString())),
    );
    var iranImported = List<SingBoxServerConfig>.from(_iranServerConfigs);
    final customImported = <SingBoxServerConfig>[];

    if (!hasPublicSources) publicImported = <SingBoxServerConfig>[];
    if (!_includeIranBundle) iranImported = <SingBoxServerConfig>[];

    final isDisconnected = _status != SingBoxConnectionStatus.connected;
    if (isDisconnected) {
      if (publicLinks.isNotEmpty || !hasPublicSources) {
        await _vpn.clearServerConfigs(subscriptionId: 'smh-public');
      }
      if (!_includeIranBundle || iranLinks.isNotEmpty) {
        await _vpn.clearServerConfigs(subscriptionId: 'smh-iran');
      }
      // Remove profiles imported by older app versions. New manual sources are
      // stored separately so each URL can be independently enabled/disabled.
      await _vpn.clearServerConfigs(subscriptionId: 'smh-custom');
    }

    if (publicLinks.isNotEmpty) {
      publicImported = (await _vpn.importServerConfigs(
        publicLinks.join('\n'),
        subscriptionId: 'smh-public',
      )).cast<SingBoxServerConfig>();
    }

    // Keep old profiles only for enabled sources whose refresh failed. Profiles
    // belonging to disabled sources are intentionally excluded from this list.
    final storedProfiles = await _vpn.getServerConfigs();
    for (final source in _customInputs) {
      final subscriptionId = _manualSubscriptionId(source);
      final enabled = _includeCustomInputs &&
          !_disabledManualSubscriptions.contains(source);
      if (!enabled) {
        if (isDisconnected) {
          await _vpn.clearServerConfigs(subscriptionId: subscriptionId);
        }
        continue;
      }

      final imported = await _importManualSource(source, subscriptionId);
      if (imported.isNotEmpty) {
        customImported.addAll(imported);
      } else {
        customImported.addAll(storedProfiles.where(
          (profile) => profile.subscriptionId == subscriptionId,
        ));
      }
    }

    if (iranLinks.isNotEmpty) {
      iranImported = (await _vpn.importServerConfigs(
        iranLinks.join('\n'),
        subscriptionId: 'smh-iran',
      )).cast<SingBoxServerConfig>();
    }

    if (!mounted) return;
    final combined = <SingBoxServerConfig>[
      ...iranImported,
      ...publicImported,
      ...customImported,
    ];
    setState(() {
      _iranServerConfigs = iranImported;
      _customServerConfigs = customImported;
      _serverConfigs = combined;
      _serverCount = combined.length;
      _message = combined.isEmpty
          ? 'از منابع فعال هیچ کانفیگ قابل استفاده‌ای دریافت نشد.'
          : '${combined.length} سرور دریافت شد؛ ایران: ${iranImported.length}، منابع عمومی: ${publicImported.length}، دستی: ${customImported.length}؛ در حال سنجش تأخیر…';
    });

    // Only the combined profiles above enter the ping queue. Disabled manual
    // sources were omitted before fetching and cannot reach this point.
    if (combined.isNotEmpty) {
      _startPingTests(combined);
    } else {
      _stopPingTests();
    }
  }

  // Individual manual servers inherit the enabled state of their source URL.
  // Disabled source URLs are filtered before download/import in _loadServerList.
  bool _isConfigPingEnabled(SingBoxServerConfig server) => true;

  void _stopPingTests() {
    _pingRunId++;
    final subscription = _pingSubscription;
    _pingSubscription = null;
    if (subscription != null) unawaited(subscription.cancel());
    final completer = _pingCompleter;
    if (completer != null && !completer.isCompleted) completer.complete();
    if (mounted) setState(() => _pinging = false);
  }

  List<SingBoxServerConfig> _selectPingSample(
    List<SingBoxServerConfig> servers,
  ) {
    // Keep the source order. The first entries are the source's preferred
    // candidates; evenly sampling the whole feed was mixing in stale nodes.
    return servers
        .where(_isConfigPingEnabled)
        .take(_maxPingProbeCount)
        .toList(growable: false);
  }

  void _startPingTests(List<SingBoxServerConfig> servers) {
    // Final safety gate: disabled manual profiles never enter the probe queue.
    servers = servers.where(_isConfigPingEnabled).toList(growable: false);
    final previousSubscription = _pingSubscription;
    _pingSubscription = null;
    if (previousSubscription != null) {
      unawaited(previousSubscription.cancel());
    }

    final previousPingCompleter = _pingCompleter;
    if (previousPingCompleter != null && !previousPingCompleter.isCompleted) {
      previousPingCompleter.complete();
    }

    final runId = ++_pingRunId;
    _pingCompleter = Completer<void>();
    _pingResults.value = <String, String>{};
    _pingProbeServers = _selectPingSample(servers);
    _pingProbeOffset = 0;
    _pingBatchFinishing = false;

    if (_pingProbeServers.isEmpty) {
      _pingCompleter!.complete();
      if (mounted) setState(() => _pinging = false);
      return;
    }

    if (mounted) {
      setState(() {
        _pinging = true;
        _message = 'در حال آزمایش اولین گروه از ${_pingProbeServers.length} گزینه اول فهرست…';
      });
    }
    _startNextPingBatch(runId);
  }

  void _startNextPingBatch(int runId) {
    if (!mounted || runId != _pingRunId) return;

    if (_pingProbeOffset >= _pingProbeServers.length) {
      _completePingRun();
      return;
    }

    final end = (_pingProbeOffset + _pingBatchSize < _pingProbeServers.length)
        ? _pingProbeOffset + _pingBatchSize
        : _pingProbeServers.length;
    final batch = _pingProbeServers.sublist(_pingProbeOffset, end);
    final batchNumber = (_pingProbeOffset ~/ _pingBatchSize) + 1;
    _pingProbeOffset = end;
    _pingBatchFinishing = false;

    if (mounted) {
      setState(() {
        _pinging = true;
        _message = 'آزمایش گروه $batchNumber؛ ${batch.length} گزینه اول فهرست…';
      });
    }

    _runPingBatch(
      runId,
      batch,
      method: SingBoxPingMethod.proxyHead,
      retryFailedWithGet: true,
    );
  }

  /// Probe through HTTP HEAD first, then retry every failed candidate once
  /// through HTTP GET. This avoids treating HEAD-specific/CDN behavior as a
  /// dead proxy. Both methods traverse the proxy; neither is a raw TCP check.
  void _runPingBatch(
    int runId,
    List<SingBoxServerConfig> batch, {
    required SingBoxPingMethod method,
    required bool retryFailedWithGet,
  }) {
    if (!mounted || runId != _pingRunId || batch.isEmpty) return;

    final failed = <SingBoxServerConfig>[];
    final failureMessages = <String, String>{};
    final receivedResultIds = <String>{};
    var streamFinished = false;

    void finishStream() {
      if (streamFinished) return;
      streamFinished = true;
      if (!mounted || runId != _pingRunId) return;

      // A stream that closes without a result must not silently classify a
      // node as healthy or leave it without a visible test status.
      for (final candidate in batch) {
        if (!receivedResultIds.contains(candidate.id.toString()) &&
            !failed.any((item) => item.id.toString() == candidate.id.toString())) {
          failed.add(candidate);
        }
      }

      // Some WS+TLS/CDN endpoints or probe destinations do not answer HEAD
      // consistently even when the proxy is usable. Retry every failed HEAD
      // once with GET through the same proxy. A successful GET is still a
      // proxy-level check, not proof that every application protocol works.
      final getRetryCandidates = retryFailedWithGet
          ? List<SingBoxServerConfig>.unmodifiable(failed)
          : <SingBoxServerConfig>[];

      if (getRetryCandidates.isNotEmpty) {
        final retryIds = getRetryCandidates.map((item) => item.id.toString()).toSet();
        for (final server in failed.where((item) => !retryIds.contains(item.id.toString()))) {
          _setPingResult(
            server,
            'ناموفق: ${failureMessages[server.id.toString()] ?? 'پاسخی دریافت نشد'}',
          );
        }
        _runPingBatch(
          runId,
          List<SingBoxServerConfig>.unmodifiable(getRetryCandidates),
          method: SingBoxPingMethod.proxyGet,
          retryFailedWithGet: false,
        );
        return;
      }

      for (final server in failed) {
        final existing = _pingResults.value[server.id.toString()];
        if (existing == null || !existing.startsWith('Proxy ')) {
          _setPingResult(
            server,
            'ناموفق: ${failureMessages[server.id.toString()] ?? 'پاسخ معتبر از مسیر پراکسی دریافت نشد'}',
          );
        }
      }
      unawaited(_finishPingRun(runId));
    }

    try {
      _pingSubscription = _vpn
          .pingServers(
            batch,
            method: method,
            concurrency: batch.length < _pingBatchSize
                ? batch.length
                : _pingBatchSize,
            timeout: const Duration(seconds: 10),
          )
          .listen(
        (result) {
          if (!mounted || runId != _pingRunId) return;
          SingBoxServerConfig? server;
          for (final candidate in batch) {
            if (candidate.id.toString() == result.serverId.toString()) {
              server = candidate;
              break;
            }
          }
          final matchedServer = server;
          if (matchedServer == null) return;
          receivedResultIds.add(matchedServer.id.toString());
          if (result.success && result.ping > 0) {
            _setPingResult(matchedServer, 'Proxy ${result.ping} ms');
          } else {
            failureMessages[matchedServer.id.toString()] =
                result.errorMessage ?? 'پاسخی دریافت نشد';
            if (!failed.any(
              (candidate) => candidate.id.toString() == matchedServer.id.toString(),
            )) {
              failed.add(matchedServer);
            }
          }
        },
        onError: (_) => finishStream(),
        onDone: finishStream,
      );
    } catch (_) {
      finishStream();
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
    if (!mounted || runId != _pingRunId || _pingBatchFinishing) return;
    _pingBatchFinishing = true;

    // Check the full selected sample (up to 100 servers), not just the first
    // batch that happens to contain a working node. This lets the UI compare
    // successful results across the active source and sort them by latency.
    if (_pingProbeOffset < _pingProbeServers.length) {
      _startNextPingBatch(runId);
      return;
    }

    _completePingRun();
  }

  void _completePingRun() {
    if (!mounted) return;
    if (!(_pingCompleter?.isCompleted ?? true)) {
      _pingCompleter!.complete();
    }
    setState(() => _pinging = false);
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
    // Do not make a single public endpoint the gate for VPN success. Some
    // networks block one connectivity-check host while allowing others.
    const testUrls = <String>[
      'https://cp.cloudflare.com/generate_204',
      'https://connectivitycheck.gstatic.com/generate_204',
      'https://www.google.com/generate_204',
    ];
    Object? lastError;

    for (final value in testUrls) {
      final client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 8)
        ..idleTimeout = const Duration(seconds: 4);
      try {
        final request = await client
            .getUrl(Uri.parse(value))
            .timeout(const Duration(seconds: 9));
        request.followRedirects = false;
        final response = await request.close().timeout(
          const Duration(seconds: 9),
        );
        await response.drain<void>();
        if (response.statusCode == HttpStatus.noContent ||
            response.statusCode == HttpStatus.ok) {
          return;
        }
        lastError = HttpException('${Uri.parse(value).host}: HTTP ${response.statusCode}');
      } catch (error) {
        lastError = error;
      } finally {
        client.close(force: true);
      }
    }

    throw StateError(
      'تونل شروع شد، اما هیچ‌یک از آزمون‌های HTTPS پاسخ نگرفتند. آخرین خطا: $lastError',
    );
  }

  Future<void> _showServerList({bool iranOnly = false}) async {
    var visibleServers = iranOnly ? _iranServerConfigs : _serverConfigs;
    if (visibleServers.isEmpty) {
      await _refreshServers();
      if (!mounted) return;
    }

    visibleServers = iranOnly ? _iranServerConfigs : _serverConfigs;
    if (visibleServers.isEmpty) {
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
                          iranOnly
                              ? 'سرورهای ایران (Morpheus) (${visibleServers.length})'
                              : 'همه سرورها (${visibleServers.length})',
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

                          if (iranOnly) {
                            await _refreshIranBundle();
                          } else {
                            await _refreshServers();
                          }

                          if (mounted) {
                            _showServerList(iranOnly: iranOnly);
                          }
                        },
                        icon: const Icon(Icons.refresh),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: ValueListenableBuilder<Map<String, String>>(
                    valueListenable: _pingResults,
                    builder: (context, pings, _) {
                      // Keep every server visible, but move successful ping
                      // results to the top and sort them from lowest to highest.
                      // Servers without a successful ping retain source order.
                      int? pingMs(SingBoxServerConfig server) {
                        final id = server.id.toString();
                        final name = server.name.toString();
                        final value = pings[id] ?? pings[name];
                        final match = value == null
                            ? null
                            : RegExp(r'^Proxy (\d+) ms$').firstMatch(value);
                        return match == null ? null : int.tryParse(match.group(1)!);
                      }

                      final sortedServers = List<SingBoxServerConfig>.from(visibleServers);
                      sortedServers.sort((a, b) {
                        final aPing = pingMs(a);
                        final bPing = pingMs(b);
                        if (aPing != null && bPing != null) {
                          return aPing.compareTo(bPing);
                        }
                        if (aPing != null) return -1;
                        if (bPing != null) return 1;
                        return visibleServers.indexOf(a).compareTo(visibleServers.indexOf(b));
                      });

                      return ListView.separated(
                    itemCount: sortedServers.length,
                    separatorBuilder: (_, __) =>
                        const Divider(height: 1, indent: 58),
                    itemBuilder: (context, index) {
                      final server = sortedServers[index];

                      final serverId = server.id.toString();

                      final serverName =
                          server.name.toString().trim().isNotEmpty
                              ? server.name.toString()
                              : 'سرور عمومی ${index + 1}';

                      final ping = pings[serverId] ?? pings[serverName];

                          final isConnectedServer =
                              _status == SingBoxConnectionStatus.connected &&
                              _connectedServerId == serverId;
                          final isSelected = isConnectedServer ||
                              (_status != SingBoxConnectionStatus.connected &&
                               _selectedServerId == serverId);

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
                                // Do not block manual selection on a ping endpoint.
                                // A node may pass real traffic while its probe host is blocked.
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
                                  // Connect from the selected profile object directly.
                                  // setActiveServerConfig() can return false when the
                                  // profile was re-imported or its stored ID is stale;
                                  // ignoring that result caused 'No active server configuration'.
                                  await _connectToStoredProfile(server);
                                  try {
                                    await _vpn.setClashMode('Global');
                                  } catch (_) {}
                                  await Future<void>.delayed(const Duration(seconds: 2));
                                  await _verifyTunnelTraffic();
                                  if (!mounted) return;
                                  setState(() {
                                    _selectedServerId = serverId;
                                    _connectedServerId = serverId;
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
                              isConnectedServer
                                  ? 'متصل • ${ping ?? 'پینگ ثبت نشده'}'
                                  : (ping ??
                                      (_pinging
                                          ? 'در حال سنجش پینگ…'
                                          : 'پینگ ثبت نشده')),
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
                                    ? const Icon(Icons.check_circle, color: Color(0xFF35D6A0))
                                    : Icon(
                                        ping == null ? Icons.public : Icons.speed_rounded,
                                        size: 19,
                                        color: const Color(0xFF35D6A0),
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

  /// Connects only from a profile that is present in sing-box's native store.
  /// The UI can retain an in-memory profile after a subscription refresh or
  /// native profile cleanup; passing that stale object used to surface
  /// 'No active server configuration'. Re-resolve by ID and restore the
  /// imported profile if it is missing before asking the core to connect.
  Future<void> _connectToStoredProfile(SingBoxServerConfig requested) async {
    final storedProfiles = await _vpn.getServerConfigs();
    SingBoxServerConfig? stored;
    for (final profile in storedProfiles) {
      if (profile.id.toString() == requested.id.toString()) {
        stored = profile;
        break;
      }
    }

    if (stored == null) {
      await _vpn.addServerConfig(requested);
      final refreshedProfiles = await _vpn.getServerConfigs();
      for (final profile in refreshedProfiles) {
        if (profile.id.toString() == requested.id.toString()) {
          stored = profile;
          break;
        }
      }
    }

    if (stored == null) {
      throw StateError(
        'پروفایل انتخاب‌شده در حافظه هسته ثبت نشد؛ فهرست سرورها را به‌روزرسانی کنید.',
      );
    }

    await _vpn.connectToServer(stored);
  }

  Future<void> _connect({bool automatic = false}) async {
    if (_busy || !mounted) return;
    await _settingsReady;
    if (!mounted) return;

    final runId = ++_connectRunId;
    _cancelRequested = false;
    bool isCurrent() => mounted && runId == _connectRunId && !_cancelRequested;

    setState(() {
      _busy = true;
      _resetTrafficTotals();
      _message = automatic
          ? 'تلاش برای اتصال مجدد…'
          : 'در حال آماده‌سازی سرورها و انتخاب بهترین گزینه…';
    });

    try {
      if (_serverConfigs.isEmpty) {
        await _loadServerList();
      }
      if (!isCurrent()) return;

      final imported = _serverConfigs.where(_isConfigPingEnabled).toList(growable: false);
      if (imported.isEmpty) {
        setState(() => _message =
            'هیچ سرور قابل استفاده‌ای دریافت نشد. منابع فعال، لینک‌ها یا دسترسی اینترنت را بررسی کنید.');
        return;
      }

      setState(() => _message =
          '${imported.length} سرور آماده شد؛ در حال انتخاب سرور مناسب…');

      final candidates = <SingBoxServerConfig>[];
      if (_manualServerSelection && _selectedServerId != null) {
        // Manual choice is allowed even if its background ping failed; the
        // actual connection + tunnel verification below remains authoritative.
        final selected = imported.where(
          (server) => server.id.toString() == _selectedServerId,
        );
        if (selected.isNotEmpty) candidates.add(selected.first);
      } else {
        // Automatic selection must wait for the probe sample to finish. The
        // old two-second race often selected an untested node with no ping.
        final pingCompleter = _pingCompleter;
        if (pingCompleter != null && !pingCompleter.isCompleted) {
          await pingCompleter.future;
        }
        if (!isCurrent()) return;

        final successful = <MapEntry<SingBoxServerConfig, int>>[];
        for (final server in imported) {
          final value = _pingResults.value[server.id.toString()] ?? '';
          final match = RegExp(r'^Proxy (\d+) ms$').firstMatch(value);
          final ping = int.tryParse(match?.group(1) ?? '');
          if (ping != null && ping > 0) {
            successful.add(MapEntry(server, ping));
          }
        }
        successful.sort((a, b) => a.value.compareTo(b.value));
        candidates.addAll(successful.take(20).map((item) => item.key));
        if (candidates.isEmpty) {
          throw StateError(
            'هیچ‌یک از ${_selectPingSample(imported).length} سرور آزمایش‌شده '
            'پاسخ موفق نداد. برای اتصال خودکار سرور سالمی تأیید نشد؛ '
            'می‌توانید یک سرور را دستی انتخاب و آزمایش کنید.',
          );
        }
      }

      if (candidates.isEmpty) {
        throw StateError('هیچ کانفیگ قابل انتخابی در فهرست وجود ندارد.');
      }

      Object? lastConnectError;
      var connectedToCandidate = false;
      for (final candidate in candidates) {
        if (!isCurrent()) return;
        try {
          setState(() => _message =
              'در حال اتصال واقعی به ${candidate.name}…');
          // Use the actual imported profile, not a separate active-ID lookup.
          // This avoids a false-success path where setActiveServerConfig returns
          // false and connectToActiveServer then throws 'No active server configuration'.
          await _connectToStoredProfile(candidate);
          if (!isCurrent()) return;
          try { await _vpn.setClashMode('Global'); } catch (_) {}
          await Future<void>.delayed(const Duration(seconds: 2));
          if (!isCurrent()) return;
          await _verifyTunnelTraffic();
          if (!isCurrent()) return;
          _selectedServerId = candidate.id.toString();
          _selectedServerName = candidate.name.toString();
          _connectedServerId = candidate.id.toString();
          _manualServerSelection = _manualServerSelection &&
              _selectedServerId == candidate.id.toString();
          _userRequestedDisconnect = false;
          connectedToCandidate = true;
          break;
        } catch (error) {
          if (!isCurrent()) return;
          lastConnectError = error;
          try { await _vpn.disconnect(); } catch (_) {}
        }
      }
      if (!isCurrent()) return;
      if (!connectedToCandidate) {
        throw StateError(
          'اتصال واقعی به کانفیگ‌های بررسی‌شده برقرار نشد. آخرین خطا: $lastConnectError',
        );
      }

      try { await _vpn.setClashMode('Global'); } catch (_) {}
      if (!isCurrent()) return;
      await _runRealUrlTest();
      if (isCurrent()) {
        setState(() => _message =
            'اتصال برقرار شد؛ سرور فعال: ${_selectedServerName ?? 'نامشخص'}');
      }
    } on SingBoxPermissionException {
      if (isCurrent()) {
        setState(() => _message =
            'مجوز اتصال VPN در پنجره اندروید تأیید نشد.');
      }
    } on SingBoxTimeoutException {
      if (isCurrent()) {
        setState(() => _message =
            'در زمان تعیین‌شده اتصالی برقرار نشد. سرورهای عمومی ممکن است از کار افتاده باشند.');
      }
    } on SingBoxException catch (e) {
      if (isCurrent()) setState(() => _message = _friendlyError(e.message));
    } catch (e) {
      if (isCurrent()) setState(() => _message = _friendlyError(e.toString()));
    } finally {
      if (mounted && runId == _connectRunId) {
        setState(() => _busy = false);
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

  @override
  Widget build(BuildContext context) {
    final accent = _isConnected
        ? const Color(0xFF35D6A0)
        : const Color(0xFF6D82FF);

    return Scaffold(
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: IntrinsicHeight(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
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
                ],
              ),
              const Spacer(),
              Semantics(
                button: true,
                label: _isConnected ? 'قطع اتصال' : 'اتصال',
                child: GestureDetector(
                  onTap: _toggle,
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
                        child: (_busy || _pinging ||
                                _status == SingBoxConnectionStatus.connecting)
                            ? const Icon(Icons.stop_rounded, color: Colors.orangeAccent, size: 76)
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
                (_busy || _pinging || _status == SingBoxConnectionStatus.connecting)
                    ? 'برای توقف لمس کنید'
                    : (_isConnected ? 'متصل' : 'قطع'),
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
              Wrap(
                alignment: WrapAlignment.center,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 6,
                runSpacing: 0,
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
                  TextButton.icon(
                    onPressed: _refreshingServers
                        ? null
                        : () => _showServerList(iranOnly: true),
                    icon: const Icon(Icons.flag_outlined, size: 17),
                    label: Text('ایران (${_iranServerConfigs.length})'),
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
            ),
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
