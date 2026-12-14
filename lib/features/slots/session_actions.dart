import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../chat/chat_time.dart';
import 'qris_payment.dart';
import 'session_register_page.dart';
import 'session_ui.dart';

String _err(Object e) {
  if (e is PostgrestException) return e.message;
  return 'Aksi gagal. Periksa koneksi lalu coba lagi.';
}

/// Tombol Bot di bawah bubble pesan grup sesi. Daftar tombol datang dari tabel
/// group_message_actions (RLS membatasi tombol admin); setiap tombol memanggil RPC khusus
/// yang memeriksa peran, status, dan waktu di server.
class SessionActionBar extends StatefulWidget {
  const SessionActionBar({required this.client, required this.messageId, required this.groupId, super.key});
  final SupabaseClient client;
  final String messageId;
  final String groupId;

  @override
  State<SessionActionBar> createState() => _SessionActionBarState();
}

class _SessionActionBarState extends State<SessionActionBar> {
  late Future<List<Map<String, dynamic>>> _future = _load();
  late final String _me = widget.client.auth.currentUser!.id;

  Future<List<Map<String, dynamic>>> _load() async {
    try {
      final rows = List<Map<String, dynamic>>.from(await widget.client
          .from('group_message_actions')
          .select('id,session_id,action_key,label,audience,expires_at')
          .eq('message_id', widget.messageId) as List);
      if (rows.isEmpty) return rows;
      final sessionId = rows.first['session_id'].toString();
      final mine = await widget.client
          .from('tournament_registration_requests')
          .select('id')
          .eq('session_id', sessionId)
          .eq('user_id', _me)
          .inFilter('status', ['accepted', 'checked_in']);
      final registrant = (mine as List).isNotEmpty;
      final now = DateTime.now().toUtc();
      return rows.where((r) {
        final exp = r['expires_at'] == null ? null : DateTime.tryParse(r['expires_at'].toString());
        if (exp != null && exp.isBefore(now)) return false;
        return r['audience'] != 'registrant' || registrant;
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  void _toast(String s) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s))); }

  Future<DateTime?> _pick(DateTime? initial) async {
    final base = initial ?? DateTime.now().add(const Duration(minutes: 30));
    final d = await showDatePicker(context: context, initialDate: base, firstDate: DateTime.now().subtract(const Duration(days: 1)), lastDate: DateTime.now().add(const Duration(days: 365)));
    if (d == null || !mounted) return null;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(base));
    if (t == null) return null;
    return DateTime(d.year, d.month, d.day, t.hour, t.minute);
  }

  Future<void> _setSchedule(String sessionId) async {
    DateTime? opr;
    DateTime? gas;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setLocal) {
        String show(DateTime? v) => v == null ? 'Belum diatur' : '${ChatTime.dayLabel(v.toUtc().toIso8601String())}, ${ChatTime.clock(v.toUtc().toIso8601String())}';
        return AlertDialog(
          title: const Text('Atur jadwal'),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            ListTile(title: const Text('Waktu OPR'), subtitle: Text(show(opr)), trailing: const Icon(Icons.schedule), onTap: () async { final v = await _pick(opr); if (v != null) setLocal(() => opr = v); }),
            ListTile(title: const Text('Waktu GAS'), subtitle: Text(show(gas)), trailing: const Icon(Icons.schedule), onTap: () async { final v = await _pick(gas); if (v != null) setLocal(() => gas = v); }),
          ]),
          actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')), FilledButton(onPressed: gas == null ? null : () => Navigator.pop(context, true), child: const Text('Simpan'))],
        );
      }),
    );
    if (ok != true || gas == null) return;
    try {
      await widget.client.rpc('set_session_schedule', params: {'p_session': sessionId, 'p_opr_at': opr?.toUtc().toIso8601String(), 'p_gas_at': gas!.toUtc().toIso8601String(), 'p_starts_at': null});
      _toast('Jadwal disimpan');
    } catch (e) { _toast(_err(e)); }
  }

  Future<void> _fillRoom(String sessionId) async {
    final id = TextEditingController();
    final pw = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Isi room'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: id, autofocus: true, maxLength: 40, decoration: const InputDecoration(labelText: 'ID room')),
          TextField(controller: pw, maxLength: 40, decoration: const InputDecoration(labelText: 'Password room')),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Terbitkan'))],
      ),
    );
    final roomId = id.text.trim();
    final password = pw.text.trim();
    id.dispose();
    pw.dispose();
    if (ok != true) return;
    try {
      await widget.client.rpc('publish_room_credentials', params: {'p_session': sessionId, 'p_room_id': roomId, 'p_password': password});
      _toast('Room diterbitkan');
    } catch (e) { _toast(_err(e)); }
  }

  Future<void> _showRoom(String sessionId) async {
    try {
      final rows = List<Map<String, dynamic>>.from(await widget.client.rpc('get_room_credentials', params: {'p_session': sessionId}) as List);
      if (!mounted) return;
      if (rows.isEmpty) { _toast('Admin belum menerbitkan data room.'); return; }
      final room = rows.first;
      Widget line(String label, String value) => ListTile(
            title: Text(label),
            subtitle: Text(value, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            trailing: IconButton(icon: const Icon(Icons.copy), tooltip: 'Salin $label', onPressed: () async { await Clipboard.setData(ClipboardData(text: value)); _toast('$label disalin'); }),
          );
      await showDialog<void>(context: context, builder: (context) => AlertDialog(title: const Text('Data room'), content: Column(mainAxisSize: MainAxisSize.min, children: [line('ID', room['room_id'].toString()), line('Password', room['room_password'].toString())]), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Tutup'))]));
    } catch (e) { _toast(_err(e)); }
  }

  Future<void> _checkin(String sessionId) async {
    try {
      await widget.client.rpc('session_checkin', params: {'p_session': sessionId});
      _toast('Check-in berhasil. Sampai jumpa di room!');
    } catch (e) { _toast(_err(e)); }
  }

  Future<void> _report(String sessionId) async {
    final text = TextEditingController();
    XFile? shot;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setLocal) => AlertDialog(
        title: const Text('Laporkan hasil'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: text, maxLines: 4, maxLength: 2000, decoration: const InputDecoration(labelText: 'Uraian laporan atau protes')),
          const SizedBox(height: 8),
          OutlinedButton.icon(icon: const Icon(Icons.image_outlined), label: Text(shot == null ? 'Tambah screenshot' : 'Screenshot dipilih'), onPressed: () async { final v = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 80); if (v != null) setLocal(() => shot = v); }),
          const Text('Laporan hanya terlihat oleh owner/admin, tidak masuk timeline grup.', style: TextStyle(fontSize: 12)),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Kirim'))],
      )),
    );
    final body = text.text.trim();
    text.dispose();
    if (ok != true) return;
    if (body.length < 3) { _toast('Uraian laporan terlalu pendek.'); return; }
    try {
      String? path;
      if (shot != null) {
        final Uint8List bytes = await shot!.readAsBytes();
        path = '${widget.groupId}/$_me/report_${DateTime.now().microsecondsSinceEpoch}.jpg';
        await widget.client.storage.from('group-attachments').uploadBinary(path, bytes, fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: false));
      }
      await widget.client.rpc('submit_session_report', params: {'p_session': sessionId, 'p_body': body, 'p_screenshot_path': path});
      _toast('Laporan terkirim ke admin');
    } catch (e) { _toast(_err(e)); }
  }

  Future<void> _requests(String sessionId) async {
    await showModalBottomSheet<void>(context: context, isScrollControlled: true, showDragHandle: true, builder: (_) => _RequestsSheet(client: widget.client, sessionId: sessionId));
  }

  Future<void> _reports(String sessionId) async {
    await showModalBottomSheet<void>(context: context, isScrollControlled: true, showDragHandle: true, builder: (_) => _ReportsSheet(client: widget.client, sessionId: sessionId));
  }

  void _run(Map<String, dynamic> a) {
    final sid = a['session_id'].toString();
    switch (a['action_key']) {
      case 'set_schedule': _setSchedule(sid);
      case 'fill_room': _fillRoom(sid);
      case 'open_requests': _requests(sid);
      case 'copy_room': _showRoom(sid);
      case 'checkin': _checkin(sid);
      case 'report_result': _report(sid);
      case 'open_reports': _reports(sid);
      case 'join_waitlist':
        Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => SessionRegisterPage(client: widget.client)));
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<Map<String, dynamic>>>(
        future: _future,
        builder: (context, snap) {
          final actions = snap.data ?? const <Map<String, dynamic>>[];
          if (actions.isEmpty) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Wrap(spacing: 6, runSpacing: 6, children: [
              for (final a in actions)
                FilledButton.tonal(
                  style: FilledButton.styleFrom(backgroundColor: waGold.withValues(alpha: .3), foregroundColor: Theme.of(context).colorScheme.onSurface, visualDensity: VisualDensity.compact),
                  onPressed: () => _run(a),
                  child: Text(a['label'].toString()),
                ),
            ]),
          );
        },
      );
}

class _RequestsSheet extends StatefulWidget {
  const _RequestsSheet({required this.client, required this.sessionId});
  final SupabaseClient client;
  final String sessionId;

  @override
  State<_RequestsSheet> createState() => _RequestsSheetState();
}

class _RequestsSheetState extends State<_RequestsSheet> {
  List<Map<String, dynamic>> _rows = [];
  Map<String, String> _proofs = {};
  bool? _waitlist;
  bool _loading = true;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final rows = await widget.client.rpc('list_session_requests', params: {'p_session': widget.sessionId});
      final list = List<Map<String, dynamic>>.from(rows as List);
      final proofs = <String, String>{};
      for (final r in list) {
        final info = await widget.client.rpc('get_payment_info', params: {'p_registration': r['registration_id']});
        final rowsInfo = List<Map<String, dynamic>>.from(info as List);
        final path = rowsInfo.isEmpty ? null : rowsInfo.first['proof_path']?.toString();
        if (path != null) proofs[r['registration_id'].toString()] = path;
      }
      final session = await widget.client.from('tournament_sessions').select('waitlist_enabled').eq('id', widget.sessionId).maybeSingle();
      if (mounted) setState(() { _rows = list; _proofs = proofs; _waitlist = session?['waitlist_enabled'] as bool?; _loading = false; });
    } catch (e) {
      if (mounted) { setState(() => _loading = false); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e)))); }
    }
  }

  Future<void> _call(String fn, Map<String, dynamic> params) async {
    try {
      await widget.client.rpc(fn, params: params);
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  Future<void> _setQris() async {
    final image = await pickPaymentImage();
    if (image == null) return;
    try {
      final path = await uploadPaymentImage(widget.client, 'qris/${widget.sessionId}', image);
      await widget.client.rpc('set_session_qris', params: {'p_session': widget.sessionId, 'p_path': path});
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Gambar QRIS dipasang')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  Future<void> _close(String status) async {
    final finished = status == 'finished';
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(finished ? 'Selesaikan sesi?' : 'Batalkan sesi?'),
        content: const Text('Pendaftaran ditutup dan tidak bisa dibuka lagi. Grup ini bisa dipakai untuk sesi baru.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Tidak')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Ya')),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await widget.client.rpc('close_session', params: {'p_session': widget.sessionId, 'p_status': status});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(finished ? 'Sesi diselesaikan' : 'Sesi dibatalkan')));
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  static const _labels = {'requested': 'Menunggu', 'waitlisted': 'Cadangan', 'accepted': 'Diterima', 'checked_in': 'Hadir', 'no_show': 'Tidak hadir'};

  @override
  Widget build(BuildContext context) => SizedBox(
        height: MediaQuery.sizeOf(context).height * .75,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(children: [
                    ListTile(leading: const Icon(Icons.qr_code_2), title: const Text('Pasang / ganti gambar QRIS'), onTap: _setQris),
                    if (_waitlist != null)
                      SwitchListTile(
                        secondary: const Icon(Icons.queue),
                        title: const Text('Daftar cadangan'),
                        subtitle: Text(_waitlist! ? 'Aktif: tim tambahan masuk antrean' : 'Mati: ditolak kalau slot penuh'),
                        value: _waitlist!,
                        onChanged: (value) => _call('set_session_waitlist', {'p_session': widget.sessionId, 'p_enabled': value}),
                      ),
                    if (_rows.isEmpty) const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('Belum ada pendaftaran.'))),
                    for (final r in _rows)
                      ListTile(
                        title: Text(r['team_name'].toString()),
                        subtitle: Text('${nameOrUsername(r['display_name'], r['username'])} · ${_labels[r['status']] ?? r['status']}${r['payment_status'] == 'paid' ? ' · Lunas' : ''}${r['queue_no'] != null ? ' · #${r['queue_no']}' : ''}'),
                        trailing: Wrap(children: [
                          if (_proofs[r['registration_id'].toString()] != null)
                            IconButton(tooltip: 'Lihat bukti bayar', icon: const Icon(Icons.receipt_long), onPressed: () => showPaymentImage(context, widget.client, _proofs[r['registration_id'].toString()]!)),
                          if (r['status'] == 'requested' || r['status'] == 'waitlisted') ...[
                            IconButton(tooltip: 'Terima', icon: const Icon(Icons.check_circle_outline), onPressed: () => _call('decide_registration', {'p_registration': r['registration_id'], 'p_decision': 'accept'})),
                            IconButton(tooltip: 'Tolak', icon: const Icon(Icons.cancel_outlined), onPressed: () => _call('decide_registration', {'p_registration': r['registration_id'], 'p_decision': 'decline'})),
                          ],
                          IconButton(
                            tooltip: r['payment_status'] == 'paid' ? 'Batalkan tanda lunas' : 'Tandai lunas (verifikasi manual)',
                            icon: Icon(r['payment_status'] == 'paid' ? Icons.paid : Icons.paid_outlined),
                            onPressed: () => _call('mark_registration_paid', {'p_registration': r['registration_id'], 'p_paid': r['payment_status'] != 'paid'}),
                          ),
                        ]),
                      ),
                    const Divider(),
                    ListTile(leading: const Icon(Icons.flag_outlined), title: const Text('Selesaikan sesi'), onTap: () => _close('finished')),
                    ListTile(leading: const Icon(Icons.block), title: const Text('Batalkan sesi'), onTap: () => _close('cancelled')),
                  ]),
      );
}

class _ReportsSheet extends StatefulWidget {
  const _ReportsSheet({required this.client, required this.sessionId});
  final SupabaseClient client;
  final String sessionId;

  @override
  State<_ReportsSheet> createState() => _ReportsSheetState();
}

class _ReportsSheetState extends State<_ReportsSheet> {
  List<Map<String, dynamic>> _rows = [];
  bool _loading = true;

  @override
  void initState() { super.initState(); _load(); }

  Future<void> _load() async {
    try {
      final rows = await widget.client.rpc('list_session_reports', params: {'p_session': widget.sessionId, 'p_status': null});
      if (mounted) setState(() { _rows = List<Map<String, dynamic>>.from(rows as List); _loading = false; });
    } catch (e) {
      if (mounted) { setState(() => _loading = false); ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e)))); }
    }
  }

  Future<void> _resolve(Map<String, dynamic> r, String status) async {
    try {
      await widget.client.rpc('resolve_session_report', params: {'p_report': r['report_id'], 'p_status': status, 'p_note': null});
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_err(e))));
    }
  }

  Future<void> _showShot(String path) async {
    try {
      final url = await widget.client.storage.from('group-attachments').createSignedUrl(path, 300);
      if (!mounted) return;
      await showDialog<void>(context: context, builder: (_) => Dialog(child: InteractiveViewer(child: Image.network(url))));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Screenshot tidak dapat dibuka.')));
    }
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        height: MediaQuery.sizeOf(context).height * .75,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : _rows.isEmpty
                ? const Center(child: Text('Belum ada laporan.'))
                : ListView(children: [
                    for (final r in _rows)
                      Card(
                        margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                        child: Padding(
                          padding: const EdgeInsets.all(12),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            Text('${r['reporter_name']} · ${infoTime(r['created_at'])} · ${r['status']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                            const SizedBox(height: 6),
                            Text(r['body'].toString()),
                            Row(children: [
                              if (r['screenshot_path'] != null) TextButton.icon(icon: const Icon(Icons.image_outlined), label: const Text('Lihat bukti'), onPressed: () => _showShot(r['screenshot_path'].toString())),
                              const Spacer(),
                              if (r['status'] == 'open') TextButton(onPressed: () => _resolve(r, 'reviewed'), child: const Text('Tinjau')),
                              if (r['status'] != 'closed') TextButton(onPressed: () => _resolve(r, 'closed'), child: const Text('Tutup')),
                            ]),
                          ]),
                        ),
                      ),
                  ]),
      );
}
