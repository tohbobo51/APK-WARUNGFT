import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Dipakai MaterialApp supaya pesan bisa ditampilkan saat aplikasi terbuka.
final pushMessengerKey = GlobalKey<ScaffoldMessengerState>();

/// Wajib fungsi top-level. Notifikasi saat aplikasi di latar belakang atau
/// tertutup sudah ditampilkan otomatis oleh Android.
@pragma('vm:entry-point')
Future<void> _onBackgroundMessage(RemoteMessage message) async {
  await Firebase.initializeApp();
}

class PushService {
  static bool _ready = false;
  static String? _userId;
  static StreamSubscription<String>? _tokenSub;
  static StreamSubscription<RemoteMessage>? _messageSub;

  /// Dipanggil sekali di main(). Kalau Firebase gagal, aplikasi tetap jalan.
  static Future<void> init() async {
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(_onBackgroundMessage);
      _ready = true;
    } catch (e) {
      debugPrint('Firebase tidak aktif: ${e.runtimeType}');
    }
  }

  /// Dipanggil setelah pengguna login: minta izin lalu daftarkan token.
  static Future<void> start(SupabaseClient client) async {
    final userId = client.auth.currentUser?.id;
    if (!_ready || userId == null || _userId == userId) return;
    _userId = userId;
    try {
      final messaging = FirebaseMessaging.instance;
      final permission = await messaging.requestPermission();
      if (permission.authorizationStatus == AuthorizationStatus.denied) return;

      await _messageSub?.cancel();
      _messageSub = FirebaseMessaging.onMessage.listen((message) {
        final title = message.notification?.title;
        if (title == null) return;
        final body = message.notification?.body ?? '';
        pushMessengerKey.currentState?.showSnackBar(
          SnackBar(content: Text(body.isEmpty ? title : '$title\n$body')),
        );
      });

      await _tokenSub?.cancel();
      _tokenSub = messaging.onTokenRefresh.listen((t) => _save(client, t));

      final token = await messaging.getToken();
      if (token != null) await _save(client, token);
    } catch (e) {
      _userId = null; // supaya dicoba lagi nanti
      debugPrint('Pendaftaran notifikasi gagal: ${e.runtimeType}');
    }
  }

  static Future<void> _save(SupabaseClient client, String token) async {
    final userId = client.auth.currentUser?.id;
    if (userId == null) return;
    try {
      await client.from('fcm_device_tokens').upsert({
        'user_id': userId,
        'token': token,
        'platform': 'android',
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'revoked_at': null,
      }, onConflict: 'token');
    } catch (e) {
      debugPrint('Token gagal disimpan: ${e.runtimeType}');
    }
  }

  /// Panggil SEBELUM signOut, selagi masih punya hak menghapus baris sendiri.
  static Future<void> removeFromServer(
    SupabaseClient client, {
    bool allDevices = false,
  }) async {
    final userId = client.auth.currentUser?.id;
    if (!_ready || userId == null) return;
    try {
      var query = client.from('fcm_device_tokens').delete().eq('user_id', userId);
      if (!allDevices) {
        final token = await FirebaseMessaging.instance
            .getToken()
            .timeout(const Duration(seconds: 5));
        if (token == null) return;
        query = query.eq('token', token);
      }
      await query.timeout(const Duration(seconds: 5));
    } catch (e) {
      debugPrint('Token gagal dihapus: ${e.runtimeType}');
    }
  }

  /// Dipanggil setiap sesi berakhir: matikan token di perangkat ini.
  static Future<void> stop() async {
    if (!_ready || _userId == null) return;
    _userId = null;
    await _tokenSub?.cancel();
    await _messageSub?.cancel();
    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (e) {
      debugPrint('Token perangkat gagal direset: ${e.runtimeType}');
    }
  }
}
