import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../chat/chat_time.dart';
import 'qris_payment.dart';
import 'session_ui.dart';

/// Form owner/admin grup untuk membuka sesi turnamen. Setelah disimpan, server
/// menerbitkan pesan Bot beserta tombol admin di grup tersebut.
class SessionCreatePage extends StatefulWidget {
  const SessionCreatePage({required this.client, required this.groupId, required this.groupName, this.initialSeriesId, super.key});
  final SupabaseClient client;
  final String groupId;
  final String groupName;
  final String? initialSeriesId;

  @override
  State<SessionCreatePage> createState() => _SessionCreatePageState();
}

class _SessionCreatePageState extends State<SessionCreatePage> {
  final _title = TextEditingController(text: 'Sesi 1');
  final _capacity = TextEditingController(text: '12');
  final _price = TextEditingController(text: '0');
  final _rules = TextEditingController();
  Map<String, String> _series = {};
  String? _seriesId;
  DateTime? _startsAt;
  XFile? _qris;
  bool _waitlist = true;
  bool _requirePayment = false;
  bool _loading = true;
  bool _saving = false;
  String? _loadError;

  @override
  void initState() {
    super.initState();
    _loadSeries();
  }

  @override
  void dispose() {
    _title.dispose();
    _capacity.dispose();
    _price.dispose();
    _rules.dispose();
    super.dispose();
  }

  Future<void> _loadSeries() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final response = await http.get(Uri.parse('https://hitungpointv2.vercel.app/api/tournaments')).timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) throw const FormatException('Server turnamen tidak dapat dimuat.');
      final rows = (jsonDecode(response.body) as Map<String, dynamic>)['tournaments'] as List;
      if (!mounted) return;
      setState(() {
        _series = {
          for (final row in rows.whereType<Map<String, dynamic>>()) row['id'].toString(): row['name'].toString(),
        };
        if (_series.containsKey(widget.initialSeriesId)) _seriesId = widget.initialSeriesId;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = 'Daftar seri dari hitungpoint tidak dapat dimuat.';
        });
      }
    }
  }

  void _toast(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _pickStart() async {
    final base = _startsAt ?? DateTime.now().add(const Duration(hours: 2));
    final date = await showDatePicker(context: context, initialDate: base, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 365)));
    if (date == null || !mounted) return;
    final time = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(base));
    if (time == null || !mounted) return;
    setState(() => _startsAt = DateTime(date.year, date.month, date.day, time.hour, time.minute));
  }

  Future<void> _save() async {
    final title = _title.text.trim();
    final capacity = int.tryParse(_capacity.text.trim()) ?? 0;
    final price = int.tryParse(_price.text.trim()) ?? 0;
    final seriesId = _seriesId;
    if (seriesId == null || title.isEmpty || capacity < 1) {
      _toast('Pilih seri, isi judul, dan jumlah slot minimal 1.');
      return;
    }
    setState(() => _saving = true);
    try {
      final sessionId = await widget.client.rpc('create_tournament_session', params: {
        'p_group': widget.groupId,
        'p_series_id': seriesId,
        'p_series_name': _series[seriesId],
        'p_title': title,
        'p_capacity': capacity,
        'p_price_idr': price,
        'p_starts_at': _startsAt?.toUtc().toIso8601String(),
        'p_rules': _rules.text.trim(),
        'p_waitlist': _waitlist,
        'p_require_payment': _requirePayment && price > 0,
      });
      var message = 'Sesi dibuat. Pesan Bot muncul di grup.';
      final qris = _qris;
      if (qris != null && price > 0) {
        try {
          final path = await uploadPaymentImage(widget.client, 'qris/$sessionId', qris);
          await widget.client.rpc('set_session_qris', params: {'p_session': sessionId, 'p_path': path});
        } catch (_) {
          // Sesi sudah ada: jangan dibuat ulang, pasang QRIS dari antrean pendaftar.
          message = 'Sesi dibuat, tetapi QRIS gagal diunggah. Pasang lagi dari antrean pendaftar.';
        }
      }
      _toast(message);
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      _toast(e is PostgrestException ? e.message : 'Sesi gagal dibuat. Periksa koneksi.');
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final start = _startsAt?.toUtc().toIso8601String();
    return Scaffold(
      appBar: AppBar(title: const Text('Buat sesi turnamen')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(16), children: [
              Text('Grup: ${widget.groupName}', style: const TextStyle(fontWeight: FontWeight.w600)),
              const SizedBox(height: 14),
              if (_loadError != null) ...[
                Text(_loadError!),
                TextButton(onPressed: _loadSeries, child: const Text('Coba lagi')),
              ],
              DropdownButtonFormField<String>(
                isExpanded: true,
                value: _seriesId,
                decoration: const InputDecoration(labelText: 'Seri turnamen'),
                items: [for (final entry in _series.entries) DropdownMenuItem(value: entry.key, child: Text(entry.value, overflow: TextOverflow.ellipsis))],
                onChanged: (value) => setState(() => _seriesId = value),
              ),
              const SizedBox(height: 12),
              TextField(controller: _title, maxLength: 80, decoration: const InputDecoration(labelText: 'Judul sesi')),
              const SizedBox(height: 8),
              TextField(controller: _capacity, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Jumlah slot tim')),
              const SizedBox(height: 12),
              TextField(controller: _price, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Biaya per tim (Rp, 0 = gratis)')),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.qr_code_2),
                title: const Text('Gambar QRIS'),
                subtitle: Text(_qris == null ? 'Belum dipilih (perlu jika berbayar)' : 'Sudah dipilih'),
                onTap: () async {
                  final image = await pickPaymentImage();
                  if (image != null && mounted) setState(() => _qris = image);
                },
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.schedule),
                title: const Text('Jam mulai'),
                subtitle: Text(start == null ? 'Belum diatur' : '${ChatTime.dayLabel(start)}, ${ChatTime.clock(start)}'),
                onTap: _pickStart,
              ),
              TextField(controller: _rules, maxLength: 2000, minLines: 3, maxLines: 6, decoration: const InputDecoration(labelText: 'Aturan sesi')),
              SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Terima daftar cadangan'), value: _waitlist, onChanged: (v) => setState(() => _waitlist = v)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Wajib lunas sebelum diterima'),
                subtitle: const Text('Admin menandai lunas secara manual.'),
                value: _requirePayment,
                onChanged: (v) => setState(() => _requirePayment = v),
              ),
              const SizedBox(height: 12),
              FilledButton(
                style: FilledButton.styleFrom(backgroundColor: waGold, foregroundColor: Colors.black, minimumSize: const Size.fromHeight(48)),
                onPressed: _saving ? null : _save,
                child: _saving ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Buat sesi'),
              ),
            ]),
    );
  }
}
