import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Admin console for platform settings and announcements.
///
/// The supplied [role] controls only presentation. Backend RLS/RPC authorization
/// remains authoritative and may reject writes when app_metadata is not aligned.
class AdminPage extends StatefulWidget {
  const AdminPage({super.key, required this.client, required this.role});

  final SupabaseClient client;
  final String role;

  @override
  State<AdminPage> createState() => _AdminPageState();
}

class _AdminPageState extends State<AdminPage> {
  Map<String, dynamic>? _settings;
  List<Map<String, dynamic>> _announcements = [];
  List<Map<String, dynamic>> _accounts = [];
  List<Map<String, dynamic>> _reports = [];
  bool _loading = true;
  String? _loadError;
  bool _savingSettings = false;

  bool get _canManage => const {'owner', 'admin'}.contains(widget.role.toLowerCase());
  bool get _isOwner => widget.role.toLowerCase() == 'owner';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final settingRows = await widget.client
          .from('app_runtime_settings')
          .select('id,min_supported_version,maintenance_mode,maintenance_message,updated_at,updated_by')
          .eq('id', true)
          .limit(1);
      final announcementRows = await widget.client
          .from('app_announcements')
          .select('id,title,body,is_published,published_at,starts_at,ends_at,created_at,updated_at')
          .order('created_at', ascending: false)
          .limit(100);
      final accounts = _canManage ? await widget.client.rpc('list_admin_accounts') : <dynamic>[];
      final reports = _canManage ? await widget.client.rpc('list_open_chat_reports') : <dynamic>[];
      if (!mounted) return;
      setState(() {
        _settings = settingRows.isEmpty ? null : Map<String, dynamic>.from(settingRows.first);
        _announcements = announcementRows.map((r) => Map<String, dynamic>.from(r)).toList();
        _accounts = List<Map<String, dynamic>>.from(accounts as List);
        _reports = List<Map<String, dynamic>>.from(reports as List);
      });
    } catch (e) {
      if (mounted) setState(() => _loadError = _friendlyError(e));
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  String _friendlyError(Object error) {
    final text = error.toString();
    if (text.contains('PGRST') || text.toLowerCase().contains('does not exist') || text.contains('42P01')) {
      return 'Fitur ini belum tersedia di backend atau migrasi belum diterapkan.';
    }
    if (text.contains('42501') || text.toLowerCase().contains('permission') || text.toLowerCase().contains('policy')) {
      return 'Backend menolak akses. Aksi admin hanya diizinkan jika role akun disahkan di server.';
    }
    return text;
  }

  Future<void> _saveSettings({required String version, required bool maintenance, required String message}) async {
    setState(() => _savingSettings = true);
    try {
      final userId = widget.client.auth.currentUser?.id;
      final values = <String, dynamic>{
        'id': true,
        'min_supported_version': version.trim(),
        'maintenance_mode': maintenance,
        'maintenance_message': message.trim(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'updated_by': userId,
      };
      if (_settings == null) {
        await widget.client.from('app_runtime_settings').insert(values);
      } else {
        await widget.client.from('app_runtime_settings').update(values).eq('id', true);
      }
      await _load();
      _notify('Pengaturan tersimpan.');
    } catch (e) {
      _notify(_friendlyError(e));
    } finally {
      if (mounted) setState(() => _savingSettings = false);
    }
  }

  Future<void> _editSettings() async {
    final version = TextEditingController(text: (_settings?['min_supported_version'] ?? '0.0.0').toString());
    final message = TextEditingController(text: (_settings?['maintenance_message'] ?? '').toString());
    var maintenance = _settings?['maintenance_mode'] == true;
    final result = await showDialog<(String, bool, String)>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, setDialogState) => AlertDialog(
        title: const Text('Pengaturan runtime'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: version, decoration: const InputDecoration(labelText: 'Versi minimum yang didukung')),
          SwitchListTile(title: const Text('Mode pemeliharaan'), value: maintenance, onChanged: (v) => setDialogState(() => maintenance = v)),
          TextField(controller: message, maxLines: 3, maxLength: 1000, decoration: const InputDecoration(labelText: 'Pesan pemeliharaan')),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, (version.text, maintenance, message.text)), child: const Text('Simpan'))],
      )),
    );
    if (result != null) await _saveSettings(version: result.$1, maintenance: result.$2, message: result.$3);
  }

  Future<void> _editAnnouncement([Map<String, dynamic>? existing]) async {
    final title = TextEditingController(text: (existing?['title'] ?? '').toString());
    final body = TextEditingController(text: (existing?['body'] ?? '').toString());
    var published = existing?['is_published'] == true;
    final result = await showDialog<(String, String, bool)>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(builder: (context, setDialogState) => AlertDialog(
        title: Text(existing == null ? 'Pengumuman baru' : 'Ubah pengumuman'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: title, maxLength: 160, decoration: const InputDecoration(labelText: 'Judul')),
          TextField(controller: body, maxLines: 6, maxLength: 10000, decoration: const InputDecoration(labelText: 'Isi')),
          SwitchListTile(title: const Text('Terbitkan'), value: published, onChanged: (v) => setDialogState(() => published = v)),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, (title.text, body.text, published)), child: const Text('Simpan'))],
      )),
    );
    if (result == null) return;
    try {
      final now = DateTime.now().toUtc().toIso8601String();
      final values = <String, dynamic>{
        'title': result.$1.trim(), 'body': result.$2.trim(), 'is_published': result.$3,
        'published_at': result.$3 ? (existing?['published_at'] ?? now) : null,
        'updated_at': now, 'updated_by': widget.client.auth.currentUser?.id,
      };
      if (existing == null) {
        values['created_by'] = widget.client.auth.currentUser?.id;
        await widget.client.from('app_announcements').insert(values);
      } else {
        await widget.client.from('app_announcements').update(values).eq('id', existing['id']);
      }
      await _load();
      _notify('Pengumuman tersimpan.');
    } catch (e) {
      _notify(_friendlyError(e));
    }
  }

  Future<void> _deleteAnnouncement(Map<String, dynamic> item) async {
    final confirmed = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Hapus pengumuman?'), content: Text((item['title'] ?? '').toString()),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Hapus'))],
    ));
    if (confirmed != true) return;
    try {
      await widget.client.from('app_announcements').delete().eq('id', item['id']);
      await _load();
      _notify('Pengumuman dihapus.');
    } catch (e) {
      _notify(_friendlyError(e));
    }
  }

  void _notify(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _changeRole(Map<String, dynamic> account, String role) async {
    try {
      await widget.client.rpc('set_chat_profile_role', params: {'p_target': account['user_id'], 'p_role': role});
      await _load();
      _notify('Peran akun diperbarui.');
    } catch (e) { _notify(_friendlyError(e)); }
  }

  Future<void> _reviewReport(Map<String, dynamic> report, String status) async {
    try {
      await widget.client.rpc('review_chat_report', params: {'p_report': report['report_id'], 'p_status': status});
      await _load();
      _notify('Laporan ditandai: $status.');
    } catch (e) { _notify(_friendlyError(e)); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Administrasi'), actions: [IconButton(onPressed: _load, tooltip: 'Muat ulang', icon: const Icon(Icons.refresh))]),
    floatingActionButton: _canManage ? FloatingActionButton.extended(onPressed: () => _editAnnouncement(), icon: const Icon(Icons.add), label: const Text('Pengumuman')) : null,
    body: _loading ? const Center(child: CircularProgressIndicator()) : RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(16), children: [
        if (!_canManage) const _Notice(text: 'Akses admin tidak ditampilkan untuk role ini.'),
        if (_loadError != null) _Notice(text: _loadError!),
        const _SectionTitle('Akun admin'),
        if (widget.role.toLowerCase() == 'owner') ..._accounts.map((a) => Card(child: ListTile(leading: Icon(a['role'] == 'admin' ? Icons.admin_panel_settings : Icons.person_outline), title: Text((a['display_name'] ?? a['username'] ?? a['user_id']).toString()), subtitle: Text('@${a['username'] ?? ''} · ${a['role']}'), trailing: PopupMenuButton<String>(onSelected: (r) => _changeRole(a, r), itemBuilder: (_) => [if (a['role'] != 'admin') const PopupMenuItem(value: 'admin', child: Text('Jadikan admin')), if (a['role'] == 'admin') const PopupMenuItem(value: 'user', child: Text('Turunkan ke pengguna'))])))),
        const _SectionTitle('Antrean laporan'),
        if (_reports.isEmpty) const Card(child: ListTile(leading: Icon(Icons.flag_outlined), title: Text('Tidak ada laporan terbuka'))),
        ..._reports.map((r) => Card(child: ListTile(title: Text('@${r['reported_username'] ?? r['reported_id']}'), subtitle: Text('${r['reason']}\n${r['created_at']}', maxLines: 4, overflow: TextOverflow.ellipsis), trailing: PopupMenuButton<String>(onSelected: (s) => _reviewReport(r, s), itemBuilder: (_) => const [PopupMenuItem(value: 'reviewed', child: Text('Tandai ditinjau')), PopupMenuItem(value: 'actioned', child: Text('Tindakan diambil')), PopupMenuItem(value: 'dismissed', child: Text('Tutup laporan'))])))),
        const SizedBox(height: 16),
        const _SectionTitle('Pengaturan runtime'),
        Card(child: Column(children: [
          ListTile(leading: const Icon(Icons.system_update_alt), title: const Text('Versi minimum'), subtitle: Text((_settings?['min_supported_version'] ?? 'Belum tersedia').toString())),
          SwitchListTile(secondary: const Icon(Icons.build_outlined), title: const Text('Mode pemeliharaan'), subtitle: Text((_settings?['maintenance_message'] ?? '').toString()), value: _settings?['maintenance_mode'] == true, onChanged: null),
          if (_isOwner) Padding(padding: const EdgeInsets.fromLTRB(16, 0, 16, 12), child: SizedBox(width: double.infinity, child: OutlinedButton.icon(onPressed: _savingSettings ? null : _editSettings, icon: const Icon(Icons.edit), label: const Text('Ubah pengaturan (owner)')))),
        ])),
        const SizedBox(height: 16),
        Row(children: [const Expanded(child: _SectionTitle('Pengumuman')), if (_canManage) Text('${_announcements.length}')]),
        if (_announcements.isEmpty) const Card(child: ListTile(leading: Icon(Icons.campaign_outlined), title: Text('Belum ada pengumuman'))),
        ..._announcements.map((item) => Card(child: ListTile(
          leading: Icon(item['is_published'] == true ? Icons.campaign : Icons.drafts_outlined),
          title: Text((item['title'] ?? '').toString()),
          subtitle: Text('${item['is_published'] == true ? 'Terbit' : 'Draf'} · ${(item['body'] ?? '').toString()}', maxLines: 2, overflow: TextOverflow.ellipsis),
          trailing: _canManage ? PopupMenuButton<String>(onSelected: (action) { if (action == 'edit') _editAnnouncement(item); if (action == 'delete') _deleteAnnouncement(item); }, itemBuilder: (_) => const [PopupMenuItem(value: 'edit', child: Text('Ubah')), PopupMenuItem(value: 'delete', child: Text('Hapus'))]) : null,
        ))),
        const SizedBox(height: 12),
        const _Notice(text: 'Semua tindakan sensitif diverifikasi ulang oleh RPC/RLS server; role yang ditampilkan pada aplikasi hanya mengatur tampilan.'),
      ]),
    ),
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(text, style: Theme.of(context).textTheme.titleLarge));
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text});
  final String text;
  @override
  Widget build(BuildContext context) => Card(color: Theme.of(context).colorScheme.surfaceContainerHighest, child: Padding(padding: const EdgeInsets.all(14), child: Text(text)));
}
