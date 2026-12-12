import 'dart:async';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../notifications/push_service.dart';

/// Samakan dengan `version:` di pubspec.yaml (tanpa angka setelah tanda +).
const appVersion = '0.1.0';

/// true kalau [current] lebih lama daripada [minimum], format 1.2.3.
bool isOlder(String current, String minimum) {
  List<int> parse(String v) =>
      v.split('+').first.split('.').map((p) => int.tryParse(p.trim()) ?? 0).toList();
  final a = parse(current), b = parse(minimum);
  for (var i = 0; i < 3; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x < y;
  }
  return false;
}

/// Menutup aplikasi bagi pengguna biasa saat pemeliharaan atau versi terlalu lama.
/// Owner/admin tetap bisa masuk supaya bisa mematikannya lagi.
class AppGate extends StatefulWidget {
  const AppGate({required this.client, required this.role, required this.child, super.key});
  final SupabaseClient client;
  final String role;
  final Widget child;

  @override
  State<AppGate> createState() => _AppGateState();
}

class _AppGateState extends State<AppGate> with WidgetsBindingObserver {
  Map<String, dynamic>? _settings;
  bool _checked = false;
  bool _wasBlocked = false;
  Timer? _timer;

  bool get _staff => widget.role == 'owner' || widget.role == 'admin';
  bool get _maintenance => _settings?['maintenance_mode'] == true;
  bool get _outdated =>
      isOlder(appVersion, (_settings?['min_supported_version'] ?? '0.0.0').toString());
  bool get _blocked => !_staff && (_maintenance || _outdated);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
    _timer = Timer.periodic(const Duration(seconds: 60), (_) => _check());
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _check();
  }

  Future<void> _check() async {
    try {
      final row = await widget.client
          .from('app_runtime_settings')
          .select('min_supported_version,maintenance_mode,maintenance_message')
          .eq('id', true)
          .maybeSingle()
          .timeout(const Duration(seconds: 6));
      if (!mounted) return;
      setState(() {
        _settings = row;
        _checked = true;
      });
      // Tutup halaman yang sedang terbuka (misalnya ruang chat) saat mulai diblokir.
      if (_blocked && !_wasBlocked) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
      _wasBlocked = _blocked;
    } catch (_) {
      // Gagal cek (mis. offline): jangan kunci pengguna, pakai status terakhir.
      if (mounted) setState(() => _checked = true);
    }
  }

  Future<void> _logout() async {
    await PushService.removeFromServer(widget.client);
    await widget.client.auth.signOut();
  }

  @override
  Widget build(BuildContext context) {
    if (!_checked) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (!_blocked) return widget.child;

    final custom = (_settings?['maintenance_message'] ?? '').toString().trim();
    final title = _maintenance ? 'Sedang pemeliharaan' : 'Perbarui aplikasi';
    final message = _maintenance
        ? (custom.isEmpty ? 'Chat WarungFT sedang dirawat. Coba lagi nanti.' : custom)
        : 'Versi ini sudah tidak didukung. Pasang APK terbaru dari admin WarungFT.';
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Icon(_maintenance ? Icons.build_circle_outlined : Icons.system_update,
                  size: 72, color: const Color(0xFFD9A441)),
              const SizedBox(height: 20),
              Text(title,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 10),
              Text(message, textAlign: TextAlign.center),
              const SizedBox(height: 24),
              FilledButton(onPressed: _check, child: const Text('Cek lagi')),
              TextButton(onPressed: _logout, child: const Text('Keluar')),
            ]),
          ),
        ),
      ),
    );
  }
}
