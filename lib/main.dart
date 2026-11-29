import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/material.dart';

void main() {
  runApp(const MikroTikProApp());
}

class MikroTikProApp extends StatelessWidget {
  const MikroTikProApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'مدير شبكات مايكروتك الشامل',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF0D47A1),
          brightness: Brightness.light,
        ),
        useMaterial3: true,
        inputDecorationTheme: InputDecorationTheme(
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
          contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        ),
      ),
      builder: (context, child) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: child ?? const SizedBox.shrink(),
        );
      },
      home: const MainAppShell(),
    );
  }
}

class RouterConnectionConfig {
  final String host;
  final int port;
  final String username;
  final String password;
  final String networkName;

  const RouterConnectionConfig({
    this.host = '192.168.88.1',
    this.port = 8728,
    this.username = 'admin',
    this.password = '',
    this.networkName = 'شبكة مايكروتك',
  });

  static int parsePort(String? raw, {int fallback = 8728}) {
    if (raw == null || raw.trim().isEmpty) return fallback;
    final p = int.tryParse(raw.trim());
    if (p == null || p <= 0 || p > 65535) return fallback;
    return p;
  }

  RouterConnectionConfig copyWith({
    String? host,
    int? port,
    String? username,
    String? password,
    String? networkName,
  }) {
    return RouterConnectionConfig(
      host: host ?? this.host,
      port: port ?? this.port,
      username: username ?? this.username,
      password: password ?? this.password,
      networkName: networkName ?? this.networkName,
    );
  }
}

class MikroTikApiEngine {
  final RouterConnectionConfig config;
  const MikroTikApiEngine(this.config);

  Future<T> _execute<T>(
    Future<T> Function(Socket socket) task, {
    required T Function(String errorMessage) onError,
  }) async {
    if (config.host.trim().isEmpty || config.username.trim().isEmpty) {
      return onError('يرجى إدخال عنوان الراوتر واسم المستخدم من تبويب الإعدادات.');
    }

    Socket? socket;
    try {
      socket = await Socket.connect(
        config.host.trim(),
        config.port,
        timeout: const Duration(seconds: 6),
      );

      _sendSentence(socket, [
        '/login',
        '=name=${config.username.trim()}',
        '=password=${config.password}',
      ]);

      final loginReply = await _readSentence(socket);
      if (!loginReply.any((w) => w == '!done')) {
        return onError('فشل تسجيل الدخول. تحقق من اسم المستخدم وكلمة المرور.');
      }

      return await task(socket);
    } on SocketException {
      return onError(
        'تعذر الوصول للراوتر. تحقق من العنوان والمنفذ أو اتصال الشبكة / الـ VPN.',
      );
    } on TimeoutException {
      return onError('انتهت مهلة الاتصال بالراوتر. تحقق من استقرار الشبكة أو الـ VPN.');
    } catch (e) {
      return onError('حدث خطأ أثناء الاتصال: $e');
    } finally {
      socket?.destroy();
    }
  }

  List> _parseRecords(List<String> lines) {
    final list = >[];
    Map<String, String> current = {};

    for (final line in lines) {
      if (line == '!re') {
        if (current.isNotEmpty) {
          list.add(current);
          current = {};
        }
      } else if (line.startsWith('=')) {
        final idx = line.indexOf('=', 1);
        if (idx != -1) {
          current[line.substring(1, idx)] = line.substring(idx + 1);
        }
      }
    }
    if (current.isNotEmpty) list.add(current);
    return list;
  }

  Future> fetchSystemStatus() {
    return _execute>(
      (socket) async {
        _sendSentence(socket, ['/system/resource/print']);
        final lines = await _readSentence(socket);
        final map = <String, String>{};
        for (final l in lines) {
          if (l.startsWith('=')) {
            final idx = l.indexOf('=', 1);
            if (idx != -1) map[l.substring(1, idx)] = l.substring(idx + 1);
          }
        }
        return {
          'ok': true,
          'message': 'تم تحديث بيانات الراوتر بنجاح',
          'cpu': map['cpu-load'] ?? '0',
          'uptime': map['uptime'] ?? '-',
          'freeMem': map['free-memory'] ?? '0',
          'totalMem': map['total-memory'] ?? '0',
          'board': map['board-name'] ?? '-',
          'version': map['version'] ?? '-',
        };
      },
      onError: (err) => {'ok': false, 'message': err},
    );
  }

  Future<List>> fetchActiveUsers() {
    return _execute<List>>(
      (socket) async {
        _sendSentence(socket, ['/ip/hotspot/active/print']);
        final lines = await _readSentence(socket);
        return _parseRecords(lines)
            .map((u) => {
                  'id': u['.id'] ?? '',
                  'user': u['user'] ?? 'غير معروف',
                  'ip': u['address'] ?? '-',
                  'mac': u['mac-address'] ?? '-',
                  'uptime': u['uptime'] ?? '-',
                })
            .toList();
      },
      onError: (_) => [],
    );
  }

  Future> disconnectSession(String sessionId) {
    if (sessionId.trim().isEmpty) {
      return Future.value({'ok': false, 'message': 'معرف الجلسة غير صالح.'});
    }
    return _execute>(
      (socket) async {
        _sendSentence(socket, ['/ip/hotspot/active/remove', '=.id=${sessionId.trim()}']);
        final res = await _readSentence(socket);
        if (res.any((l) => l == '!trap')) {
          return {'ok': false, 'message': 'تعذر فصل الجلسة. تحقق من صلاحيات المستخدم.'};
        }
        return {'ok': true, 'message': 'تم فصل الجلسة بنجاح.'};
      },
      onError: (err) => {'ok': false, 'message': err},
    );
  }

  Future> blockMacAddress(String mac) {
    final clean = mac.trim().toUpperCase();
    if (clean.isEmpty) {
      return Future.value({'ok': false, 'message': 'عنوان MAC غير صالح.'});
    }
    return _execute>(
      (socket) async {
        _sendSentence(socket, [
          '/ip/hotspot/ip-binding/add',
          '=mac-address=$clean',
          '=type=blocked',
          '=comment=Blocked via MikroTik App',
        ]);
        final res = await _readSentence(socket);
        if (res.any((l) => l == '!trap')) {
          return {'ok': false, 'message': 'تعذر حظر العنوان $clean.'};
        }
        return {'ok': true, 'message': 'تم حظر الجهاز ($clean) بنجاح.'};
      },
      onError: (err) => {'ok': false, 'message': err},
    );
  }

  static String generateCode({int length = 6}) {
    const chars = '23456789ABCDEFGHJKLMNPQRSTUVWXYZ';
    final rnd = Random.secure();
    return List.generate(length, (_) => chars[rnd.nextInt(chars.length)]).join();
  }

  Future> createVoucher({
    required String code,
    required String profile,
    String limitUptime = '',
    String comment = '',
  }) {
    final cleanCode = code.trim();
    final cleanProfile = profile.trim();
    if (cleanCode.isEmpty || cleanProfile.isEmpty) {
      return Future.value({
        'ok': false,
        'message': 'يرجى إدخال رمز الكرت واسم الباقة.',
      });
    }
    return _execute>(
      (socket) async {
        final cmd = [
          '/ip/hotspot/user/add',
          '=name=$cleanCode',
          '=profile=$cleanProfile',
          if (limitUptime.trim().isNotEmpty) '=limit-uptime=${limitUptime.trim()}',
          if (comment.trim().isNotEmpty) '=comment=${comment.trim()}',
        ];
        _sendSentence(socket, cmd);
        final res = await _readSentence(socket);
        if (res.any((l) => l == '!trap')) {
          return {'ok': false, 'message': 'تعذر إضافة الكرت $cleanCode. تحقق من اسم الباقة.'};
        }
        return {'ok': true, 'message': 'تم إضافة الكرت $cleanCode', 'code': cleanCode};
      },
      onError: (err) => {'ok': false, 'message': err},
    );
  }

  static String buildPrintableBatch({
    required String networkName,
    required String profile,
    required List<String> codes,
  }) {
    final buf = StringBuffer();
    for (final c in codes) {
      buf.writeln('------------------------------');
      buf.writeln('الشبكة: $networkName');
      buf.writeln('الباقة: $profile');
      buf.writeln('الكرت: $c');
      buf.writeln('------------------------------');
      buf.writeln();
    }
    return buf.toString();
  }

  Future<List>> fetchProfiles() {
    return _execute<List>>(
      (socket) async {
        _sendSentence(socket, ['/ip/hotspot/user/profile/print']);
        final lines = await _readSentence(socket);
        return _parseRecords(lines)
            .map((p) => {
                  'id': p['.id'] ?? '',
                  'name': p['name'] ?? '',
                  'rateLimit': p['rate-limit'] ?? 'غير محدد',
                })
            .toList();
      },
      onError: (_) => [],
    );
  }

  Future> updateRateLimit(String profileId, String rateLimit) {
    if (profileId.trim().isEmpty) {
      return Future.value({'ok': false, 'message': 'معرف الباقة غير صالح.'});
    }
    return _execute>(
      (socket) async {
        _sendSentence(socket, [
          '/ip/hotspot/user/profile/set',
          '=.id=${profileId.trim()}',
          '=rate-limit=${rateLimit.trim()}',
        ]);
        final res = await _readSentence(socket);
        if (res.any((l) => l == '!trap')) {
          return {'ok': false, 'message': 'تعذر تعديل السرعة.'};
        }
        return {'ok': true, 'message': 'تم تحديث سرعة الباقة بنجاح.'};
      },
      onError: (err) => {'ok': false, 'message': err},
    );
  }

  Future<List>> fetchServices() {
    return _execute<List>>(
      (socket) async {
        _sendSentence(socket, ['/ip/service/print']);
        final lines = await _readSentence(socket);
        return _parseRecords(lines)
            .map((s) => {
                  'id': s['.id'] ?? '',
                  'name': s['name'] ?? '-',
                  'port': s['port'] ?? '-',
                  'disabled': s['disabled'] ?? 'false',
                })
            .toList();
      },
      onError: (_) => [],
    );
  }

  Future> setServiceDisabled(String serviceId, bool disabled) {
    if (serviceId.trim().isEmpty) {
      return Future.value({'ok': false, 'message': 'معرف الخدمة غير صالح.'});
    }
    return _execute>(
      (socket) async {
        _sendSentence(socket, [
          '/ip/service/set',
          '=.id=${serviceId.trim()}',
          '=disabled=${disabled ? 'yes' : 'no'}',
        ]);
        final res = await _readSentence(socket);
        if (res.any((l) => l == '!trap')) {
          return {'ok': false, 'message': 'تعذر تغيير حالة الخدمة.'};
        }
        return {
          'ok': true,
          'message': disabled ? 'تم تعطيل الخدمة.' : 'تم تفعيل الخدمة.',
        };
      },
      onError: (err) => {'ok': false, 'message': err},
    );
  }

  Future> createBackup(String backupName) {
    final clean = backupName.trim().replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
    if (clean.isEmpty) {
      return Future.value({'ok': false, 'message': 'أدخل اسماً صالحاً للنسخة الاحتياطية.'});
    }
    return _execute>(
      (socket) async {
        _sendSentence(socket, ['/system/backup/save', '=name=$clean']);
        final res = await _readSentence(socket);
        if (res.any((l) => l == '!trap')) {
          return {'ok': false, 'message': 'تعذر إنشاء النسخة الاحتياطية.'};
        }
        return {'ok': true, 'message': 'تم حفظ النسخة ($clean.backup) داخل الراوتر.'};
      },
      onError: (err) => {'ok': false, 'message': err},
    );
  }

  Future> rebootRouter() {
    return _execute>(
      (socket) async {
        _sendSentence(socket, ['/system/reboot']);
        await _readSentence(socket);
        return {'ok': true, 'message': 'تم إرسال أمر إعادة تشغيل الراوتر.'};
      },
      onError: (err) => {'ok': false, 'message': err},
    );
  }
}

void _sendSentence(Socket socket, List<String> words) {
  for (final word in words) {
    final bytes = utf8.encode(word);
    socket.add(_encodeLen(bytes.length));
    socket.add(bytes);
  }
  socket.add([0x00]);
}

List<int> _encodeLen(int length) {
  if (length < 0x80) return [length];
  if (length < 0x4000) return [((length >> 8) & 0xFF) | 0x80, length & 0xFF];
  if (length < 0x200000) {
    return [((length >> 16) & 0xFF) | 0xC0, (length >> 8) & 0xFF, length & 0xFF];
  }
  if (length < 0x10000000) {
    return [
      ((length >> 24) & 0xFF) | 0xE0,
      (length >> 16) & 0xFF,
      (length >> 8) & 0xFF,
      length & 0xFF,
    ];
  }
  return [
    0xF0,
    (length >> 24) & 0xFF,
    (length >> 16) & 0xFF,
    (length >> 8) & 0xFF,
    length & 0xFF,
  ];
}

Future<List<String>> _readSentence(Socket socket) async {
  final buffer = <int>[];
  final lines = <String>[];

  await for (final chunk in socket.timeout(const Duration(seconds: 5))) {
    buffer.addAll(chunk);
    while (buffer.isNotEmpty) {
      final info = _decodeLen(buffer);
      if (info == null) break;
      final wordLen = info.$1;
      final headerLen = info.$2;
      if (buffer.length < headerLen + wordLen) break;

      final wordBytes = buffer.sublist(headerLen, headerLen + wordLen);
      buffer.removeRange(0, headerLen + wordLen);

      if (wordLen == 0) {
        if (lines.contains('!done') || lines.contains('!trap') || lines.contains('!fatal')) {
          return lines;
        }
      } else {
        lines.add(utf8.decode(wordBytes, allowMalformed: true));
      }
    }
  }
  return lines;
}

(int, int)? _decodeLen(List<int> b) {
  if (b.isEmpty) return null;
  final c0 = b[0];
  if ((c0 & 0x80) == 0) return (c0, 1);
  if ((c0 & 0xC0) == 0x80) {
    if (b.length < 2) return null;
    return (((c0 & ~0xC0) << 8) + b[1], 2);
  }
  if ((c0 & 0xE0) == 0xC0) {
    if (b.length < 3) return null;
    return (((c0 & ~0xE0) << 16) + (b[1] << 8) + b[2], 3);
  }
  if ((c0 & 0xF0) == 0xE0) {
    if (b.length < 4) return null;
    return (((c0 & ~0xF0) << 24) + (b[1] << 16) + (b[2] << 8) + b[3], 4);
  }
  if (c0 == 0xF0) {
    if (b.length < 5) return null;
    return ((b[1] << 24) + (b[2] << 16) + (b[3] << 8) + b[4], 5);
  }
  return (c0, 1);
}

class MainAppShell extends StatefulWidget {
  const MainAppShell({super.key});

  @override
  State<MainAppShell> createState() => _MainAppShellState();
}

class _MainAppShellState extends State<MainAppShell> {
  int _selectedIndex = 0;
  RouterConnectionConfig _config = const RouterConnectionConfig();

  void _notify(String message) {
    if (message.trim().isEmpty || !mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screens = [
      DashboardScreen(config: _config, onNotify: _notify),
      UsersSecurityScreen(config: _config, onNotify: _notify),
      VouchersScreen(config: _config, onNotify: _notify),
      SystemToolsScreen(config: _config, onNotify: _notify),
      ConnectionSettingsScreen(
        config: _config,
        onSave: (next) {
          setState(() => _config = next);
          _notify('تم حفظ إعدادات الاتصال.');
        },
        onNotify: _notify,
      ),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Text('${_config.networkName} • ${_config.host}:${_config.port}'),
      ),
      body: screens[_selectedIndex],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedIndex,
        onDestinationSelected: (idx) => setState(() => _selectedIndex = idx),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard), label: 'المراقبة'),
          NavigationDestination(icon: Icon(Icons.people), label: 'المتصلون'),
          NavigationDestination(icon: Icon(Icons.confirmation_number), label: 'الكروت'),
          NavigationDestination(icon: Icon(Icons.tune), label: 'النظام'),
          NavigationDestination(icon: Icon(Icons.vpn_lock), label: 'الاتصال'),
        ],
      ),
    );
  }
}

class DashboardScreen extends StatefulWidget {
  final RouterConnectionConfig config;
  final void Function(String) onNotify;
  const DashboardScreen({super.key, required this.config, required this.onNotify});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  Map<String, dynamic>? _status;
  bool _loading = false;

  Future<void> _loadStatus() async {
    setState(() => _loading = true);
    final res = await MikroTikApiEngine(widget.config).fetchSystemStatus();
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res['ok'] == true) _status = res;
    });
    widget.onNotify(res['message']?.toString() ?? '');
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        FilledButton.icon(
          onPressed: _loading ? null : _loadStatus,
          icon: const Icon(Icons.refresh),
          label: Text(_loading ? 'جاري التحديث...' : 'تحديث حالة الراوتر'),
        ),
        const SizedBox(height: 1
