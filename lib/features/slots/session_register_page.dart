import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'qris_payment.dart';
import 'session_create_page.dart';
import 'session_ui.dart';

/// Pilih sesi yang dibuka admin untuk satu seri, isi data tim, lalu kirim permintaan.
/// Permintaan berstatus "requested" sampai owner/admin memutuskan lewat bubble Bot di grup sesi.
class SessionRegisterPage extends StatefulWidget {
  const SessionRegisterPage({required this.client, this.seriesId, this.seriesName, super.key});
  final SupabaseClient client;
  final String? seriesId;
  final String? seriesName;

  @override
  State<SessionRegisterPage> createState() => _SessionRegisterPageState();
}

class _SessionRegisterPageState extends State<SessionRegisterPage> {
  List<Map<String, dynamic>> _sessions = [];
  List<Map<String, dynamic>> _mine = [];
  Set<String> _payable = {};
  List<Map<String, dynamic>> _adminGroups = [];
  bool _loading = true;
  String? _error;
  late final String _me = widget.client.auth.currentUser!.id;

  @override
  void initState() { super.initState(); _load(); _loadAdminGroups(); }

  /// Grup yang boleh dipakai pengguna ini untuk membuka sesi (server tetap memeriksa).
  Future<void> _loadAdminGroups() async {
    try {
      final memberships = await widget.client.from('group_memberships').select('group_id').eq('user_id', _me).inFilter('member_role', ['owner', 'admin']);
      final ids = List<Map<String, dynamic>>.from(memberships as List).map((m) => m['group_id'].toString()).toList();
      if (ids.isEmpty) return;
      final rows = await widget.client.from('chat_groups').select('id,name').inFilter('id', ids).isFilter('archived_at', null);
      if (mounted) setState(() => _adminGroups = List<Map<String, dynamic>>.from(rows as List));
    } catch (_) {
      // Tanpa daftar grup, halaman tetap bisa dipakai untuk mendaftar.
    }
  }

  Future<void> _createSession() async {
    var group = _adminGroups.length == 1 ? _adminGroups.first : null;
    group ??= await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => SimpleDialog(title: const Text('Pilih grup untuk sesi ini'), children: [
        for (final g in _adminGroups) SimpleDialogOption(onPressed: () => Navigator.pop(context, g), child: Text(g['name'].toString())),
      ]),
    );
    final chosen = group;
    if (chosen == null || !mounted) return;
    final created = await Navigator.of(context).push<bool>(MaterialPageRoute<bool>(
      builder: (_) => SessionCreatePage(client: widget.client, groupId: chosen['id'].toString(), groupName: chosen['name'].toString(), initialSeriesId: widget.seriesId),
    ));
    if (created == true) await _load();
  }

  Future<void> _load() async {
    try {
      final sessions = await widget.client.rpc('list_open_sessions', params: {'p_series_id': widget.seriesId});
      final mine = await widget.client
          .from('tournament_registration_requests')
          .select('id,session_id,team_name,status,payment_status,queue_no')
          .eq('user_id', _me)
          .not('session_id', 'is', null)
          .inFilter('status', ['requested', 'accepted', 'waitlisted', 'checked_in'])
          .order('created_at', ascending: false);
      // Tombol Bayar hanya untuk pendaftaran berbayar yang belum lunas.
      final payable = <String>{};
      for (final r in List<Map<String, dynamic>>.from(mine as List)) {
        if (r['payment_status'] == 'paid') continue;
        final info = await widget.client.rpc('get_payment_info', params: {'p_registration': r['id']});
        final list = List<Map<String, dynamic>>.from(info as List);
        if (list.isNotEmpty && (list.first['price_idr'] as num? ?? 0) > 0) payable.add(r['id'].toString());
      }
      if (!mounted) return;
      setState(() { _payable = payable; _sessions = List<Map<String, dynamic>>.from(sessions as List); _mine = List<Map<String, dynamic>>.from(mine as List); _loading = false; _error = null; });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _error = 'Daftar sesi belum dapat dimuat. Periksa koneksi.'; });
    }
  }

  void _toast(String s) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s))); }

  Future<void> _register(Map<String, dynamic> session) async {
    final profile = await widget.client.from('profiles').select('default_team_name,default_team_representative,default_team_id').eq('id', _me).maybeSingle();
    final team = TextEditingController(text: (profile?['default_team_name'] ?? '').toString());
    final rep = TextEditingController(text: (profile?['default_team_representative'] ?? '').toString());
    final tid = TextEditingController(text: (profile?['default_team_id'] ?? '').toString());
    var save = true;
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setLocal) => AlertDialog(
        title: Text('Daftar: ${session['title']}'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: team, maxLength: 60, decoration: const InputDecoration(labelText: 'Nama tim')),
          TextField(controller: rep, maxLength: 60, decoration: const InputDecoration(labelText: 'Nama perwakilan')),
          TextField(controller: tid, maxLength: 30, decoration: const InputDecoration(labelText: 'ID tim (opsional)')),
          SwitchListTile(contentPadding: EdgeInsets.zero, title: const Text('Simpan sebagai bawaan profil'), value: save, onChanged: (v) => setLocal(() => save = v)),
          const Text('Status awal "Menunggu". Slot baru terkunci setelah admin menerima.', style: TextStyle(fontSize: 12)),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Lanjut'))],
      )),
    );
    final values = [team.text.trim(), rep.text.trim(), tid.text.trim()];
    team.dispose(); rep.dispose(); tid.dispose();
    if (ok != true || !mounted) return;
    // Tinjau ringkasan sebelum dikirim.
    final price = session['price_idr'] as num? ?? 0;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Periksa data'),
        content: Text([
          'Sesi: ${session['title']}',
          'Nama tim: ${values[0]}',
          'Perwakilan: ${values[1]}',
          if (values[2].isNotEmpty) 'ID tim: ${values[2]}',
          'Biaya: ${price > 0 ? rupiah(price) : 'Gratis'}',
          if (save) 'Disimpan sebagai bawaan profil',
        ].join('\n')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Kirim')),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final registrationId = await widget.client.rpc('register_for_session', params: {
        'p_session': session['session_id'],
        'p_team_name': values[0],
        'p_representative_name': values[1],
        'p_team_id': values[2].isEmpty ? null : values[2],
        'p_save_profile': save,
        'p_submit_token': _newToken(),
      });
      _toast('Permintaan terkirim. Tunggu keputusan admin.');
      if ((session['price_idr'] as num? ?? 0) > 0 && mounted) await _openPayment(registrationId.toString());
      await _load();
    } catch (e) {
      _toast(e is PostgrestException ? e.message : 'Pendaftaran gagal. Coba lagi.');
    }
  }

  String _newToken() {
    final now = DateTime.now().microsecondsSinceEpoch.toRadixString(16).padLeft(12, '0');
    final seed = (_me.replaceAll('-', '') + now).padRight(32, '0').substring(0, 32);
    return '${seed.substring(0, 8)}-${seed.substring(8, 12)}-4${seed.substring(13, 16)}-8${seed.substring(17, 20)}-${seed.substring(20, 32)}';
  }

  Future<void> _openPayment(String registrationId) => Navigator.of(context).push<void>(
        MaterialPageRoute<void>(builder: (_) => QrisPaymentPage(client: widget.client, registrationId: registrationId)),
      );

  Future<void> _withdraw(Map<String, dynamic> r) async {
    try {
      await widget.client.rpc('withdraw_registration', params: {'p_registration': r['id']});
      await _load();
    } catch (e) {
      _toast(e is PostgrestException ? e.message : 'Gagal membatalkan.');
    }
  }

  static const _labels = {'requested': 'Menunggu keputusan', 'accepted': 'Diterima', 'waitlisted': 'Daftar cadangan', 'checked_in': 'Sudah check-in'};

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text(widget.seriesName == null ? 'Sesi turnamen' : 'Sesi: ${widget.seriesName}')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _load,
                child: ListView(padding: const EdgeInsets.all(12), children: [
                  if (_error != null) Padding(padding: const EdgeInsets.all(16), child: Text(_error!)),
                  if (_mine.isNotEmpty) ...[
                    const Padding(padding: EdgeInsets.fromLTRB(4, 4, 4, 8), child: Text('Pendaftaran saya', style: TextStyle(fontWeight: FontWeight.w700))),
                    for (final r in _mine)
                      Card(child: ListTile(
                        title: Text(r['team_name'].toString()),
                        subtitle: Text('${_labels[r['status']] ?? r['status']}${r['queue_no'] != null ? ' · antrean #${r['queue_no']}' : ''}${r['payment_status'] == 'paid' ? ' · Lunas' : ''}'),
                        trailing: Wrap(children: [
                          if (_payable.contains(r['id'].toString()))
                            TextButton(onPressed: () async { await _openPayment(r['id'].toString()); await _load(); }, child: const Text('Bayar')),
                          TextButton(onPressed: () => _withdraw(r), child: const Text('Batalkan')),
                        ]),
                      )),
                    const Divider(height: 28),
                  ],
                  if (_sessions.isEmpty && _error == null)
                    Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        _adminGroups.isEmpty
                            ? 'Belum ada sesi yang dibuka admin untuk seri ini.'
                            : 'Belum ada sesi pendaftaran untuk seri ini. Buat sesinya dulu agar tim bisa mendaftar.',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  if (_adminGroups.isNotEmpty && _error == null)
                    Center(
                      child: OutlinedButton.icon(icon: const Icon(Icons.add), label: const Text('Buat sesi'), onPressed: _createSession),
                    ),
                  for (final s in _sessions)
                    Card(
                      child: ListTile(
                        title: Text(s['title'].toString(), style: const TextStyle(fontWeight: FontWeight.w600)),
                        subtitle: Text([
                          '${s['taken']}/${s['capacity']} slot${s['status'] == 'full' ? ' · penuh' : ''}',
                          if (s['starts_at'] != null) 'Mulai ${infoTime(s['starts_at'])}',
                          if ((s['price_idr'] as num? ?? 0) > 0) 'Biaya ${rupiah(s['price_idr'] as num)}',
                          if (s['status'] == 'full' && s['waitlist_enabled'] == true) 'Terima cadangan',
                        ].join('\n')),
                        isThreeLine: true,
                        trailing: FilledButton(style: FilledButton.styleFrom(backgroundColor: waGold, foregroundColor: Colors.black), onPressed: () => _register(s), child: Text(s['status'] == 'full' ? 'Cadangan' : 'Daftar')),
                      ),
                    ),
                ]),
              ),
      );
}
