import 'dart:async';

import 'package:flutter/material_ui.dart';
import 'package:sing_box/sing_box.dart';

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

class _HomePageState extends State<HomePage> {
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

  DateTime? _connectedAt;

  Timer? _reconnectTimer;
  int _reconnectAttempts = 0;

  @override
  void initState() {
    super.initState();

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

  Future<void> _refreshServers() async {
    if (_refreshingServers || _busy) return;

    setState(() {
      _refreshingServers = true;
      _message =
          'در حال دریافت سرورهای عمومی از چند منبع و آینه…';
    });

    try {
      await _loadServerList();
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

  Future<void> _loadServerList() async {
    final links = await _servers.fetchLinks(limit: 80);

    if (!mounted) return;

    if (links.isEmpty) {
      _pingResults.value = <String, String>{};

      setState(() {
        _serverConfigs = <SingBoxServerConfig>[];
        _serverCount = 0;

        _message =
            'از هیچ‌کدام از منابع عمومی پاسخ قابل استفاده دریافت نشد. احتمالاً دسترسی شبکه به مخازن یا آینه‌ها مسدود است.';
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

    _pingResults.value = <String, String>{};

    final throughProxy =
        _status == SingBoxConnectionStatus.connected;

    if (mounted) {
      setState(() {
        _pinging = true;
      });
    }

    try {
      _pingSubscription = _vpn
          .pingServers(
            servers,
            concurrency: 8,
          )
          .listen(
        (result) {
          final updated =
              Map<String, String>.from(_pingResults.value);

          final value = result.success
              ? '${throughProxy ? 'Proxy' : 'TCP'} ${result.ping} ms'
              : (throughProxy
                  ? 'HTTP ناموفق'
                  : 'TCP ناموفق');

          updated[result.serverId.toString()] = value;

          for (final server in _serverConfigs) {
            if (server.id.toString() ==
                result.serverId.toString()) {
              updated[server.name.toString()] = value;
              break;
            }
          }

          _pingResults.value = updated;
        },
        onError: (_) {
          if (mounted) {
            setState(() {
              _pinging = false;
            });
          }
        },
        onDone: () {
          if (mounted) {
            setState(() {
              _pinging = false;
            });
          }
        },
      );
    } catch (_) {
      if (mounted) {
        setState(() {
          _pinging = false;
        });
      }
    }
  }

  Future<void> _runRealUrlTest() async {
    try {
      await _vpn.urlTest(SingBoxConfigBuilder.proxyTag);
    } catch (_) {
      // The live group stream still reports latency values.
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
                          'سرورهای عمومی (${_serverConfigs.length})',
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
                          server.name?.toString().trim().isNotEmpty ==
                                  true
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

                              if (server.name == null ||
                                  server.name.toString().trim().isEmpty) {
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
                                if (_status ==
                                    SingBoxConnectionStatus.connected) {
                                  await _vpn.selectOutbound(
                                    SingBoxConfigBuilder.proxyTag,
                                    server.name.toString(),
                                  );

                                  if (!mounted) return;

                                  setState(() {
                                    _selectedServerId = serverId;
                                    _selectedServerName = serverName;
                                    _manualServerSelection = true;

                                    _message =
                                        'سرور «$serverName» انتخاب شد.';
                                  });

                                  if (navigator.canPop()) {
                                    navigator.pop();
                                  }
                                } else {
                                  if (!mounted) return;

                                  setState(() {
                                    _selectedServerId = serverId;
                                    _selectedServerName = serverName;
                                    _manualServerSelection = true;

                                    _message =
                                        'سرور «$serverName» انتخاب شد؛ برای اتصال دکمه اصلی را بزنید.';
                                  });

                                  if (navigator.canPop()) {
                                    navigator.pop();
                                  }
                                }
                              } catch (e) {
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
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              ping ??
                                  (_pinging
                                      ? 'در حال سنجش پینگ…'
                                      : 'پینگ ثبت نشده'),
                            ),
                            trailing: isSelected
                                ? const Icon(
                                    Icons.check_circle,
                                    color: Color(0xFF35D6A0),
                                  )
                                : ping == null
                                    ? const Icon(
                                        Icons.public,
                                        size: 18,
                                        color: Color(0xFF8290AC),
                                      )
                                    : Text(
                                        ping,
                                        style: TextStyle(
                                          color: ping.contains('ناموفق')
                                              ? Colors.orangeAccent
                                              : const Color(0xFF35D6A0),
                                          fontWeight: FontWeight.bold,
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

    setState(() {
      _busy = true;

      _message = automatic
          ? 'تلاش برای اتصال مجدد…'
          : 'در حال دریافت سرورهای عمومی رایگان…';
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
              'هیچ سرور قابل استفاده‌ای دریافت نشد. منابع عمومی یا دسترسی اینترنت را بررسی کنید.';
        });

        return;
      }

      setState(() {
        _message =
            '${imported.length} سرور آماده شد؛ در حال اتصال و سنجش تأخیر واقعی…';
      });

      if (_manualServerSelection &&
          _selectedServerId != null) {
        await _vpn.setActiveServerConfig(_selectedServerId!);

        await _vpn.connectToActiveServer();
      } else {
        await _vpn.connectToServers(
          imported,
          timeout: const Duration(seconds: 90),
        );
      }

      try {
        await _vpn.setClashMode('Global');
      } catch (_) {
        // Keep the connection alive if modes are unavailable.
      }

      if (mounted) {
        setState(() {
          _status = SingBoxConnectionStatus.connected;
          _connectedAt = DateTime.now();

          _message =
              'تونل برقرار شد؛ در حال تست واقعی سرورها از داخل VPN…';
        });
      }

      _startPingTests(imported);

      await _runRealUrlTest();

      if (mounted) {
        setState(() {
          _message =
              'اتصال برقرار شد؛ پینگ Proxy برای سرورها در حال به‌روزرسانی است.';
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

  @override
  void dispose() {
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
                  Icon(
                    Icons.wifi_tethering_rounded,
                    color: accent,
                    size: 24,
                  ),
                ],
              ),

              const Spacer(),

              Container(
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

              const SizedBox(height: 22),

              SizedBox(
                width: double.infinity,
                height: 60,
                child: FilledButton(
                  onPressed: _busy ? null : _toggle,
                  style: FilledButton.styleFrom(
                    backgroundColor: _isConnected
                        ? const Color(0xFFB94C5B)
                        : const Color(0xFF35B88D),
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18),
                    ),
                  ),
                  child: Text(
                    _isConnected || _isConnecting
                        ? 'قطع اتصال'
                        : 'اتصال',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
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
                    fontSize: 12,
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
