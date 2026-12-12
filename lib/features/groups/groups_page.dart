import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../chat/chat_store.dart';
import '../chat/chat_time.dart';

const _groupGold = Color(0xFFD9A441);

/// Group discovery, membership and messaging backed by the group_chat_platform migration.
class GroupsPage extends StatefulWidget {
  const GroupsPage({required this.client, required this.role, super.key});
  final SupabaseClient client;
  final String role;

  @override
  State<GroupsPage> createState() => _GroupsPageState();
}

class _GroupsPageState extends State<GroupsPage> {
  List<Map<String, dynamic>> _groups = [];
  Set<String> _membershipIds = {};
  Map<String, Map<String, dynamic>> _lastGroupMessages = {};
  Map<String, int> _groupUnreadCounts = {};
  bool _loading = true;
  String? _error;
  bool get _globalAdmin => widget.role == 'owner' || widget.role == 'admin';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await widget.client.from('chat_groups').select(
          'id,name,description,photo_path,visibility,created_by,created_at,archived_at,chat_locked,lock_at,unlock_at,announcement_only,join_approval_required,slow_mode_seconds');
      final membershipRows = await widget.client.from('group_memberships').select('group_id,user_id,member_role,joined_at');
      final memberships = List<Map<String, dynamic>>.from(membershipRows as List);
      final myId = widget.client.auth.currentUser?.id;
      final mine = memberships.where((e) => e['user_id']?.toString() == myId).toList();
      final ids = mine.map((e) => e['group_id'].toString()).toSet();
      final lastMessages = <String, Map<String, dynamic>>{};
      final unreadCounts = <String, int>{};
      if (ids.isNotEmpty) {
        final messageRows = await widget.client.from('group_messages')
            .select('id,group_id,sender_id,message_kind,body,attachment_path,attachment_name,attachment_mime,attachment_size,created_at')
            .inFilter('group_id', ids.toList())
            .order('created_at', ascending: false)
            .limit(500);
        final messages = List<Map<String, dynamic>>.from(messageRows as List);
        final store = ChatStore.forUser(myId!);
        await store.cacheGroupMessages(messages);
        for (final message in messages) {
          lastMessages.putIfAbsent(message['group_id'].toString(), () => message);
        }
        for (final groupId in ids) {
          unreadCounts[groupId] = await store.groupUnreadCount(groupId, myId);
        }
      }
      final groups = List<Map<String, dynamic>>.from(rows as List)
        ..sort((a, b) => (a['name'] ?? '').toString().toLowerCase().compareTo((b['name'] ?? '').toString().toLowerCase()));
      for (final group in groups) {
        final membership = mine.where((e) => e['group_id'].toString() == group['id'].toString());
        if (membership.isNotEmpty) group['_member_role'] = membership.first['member_role'];
      }
      if (!mounted) return;
      setState(() { _groups = groups; _membershipIds = ids; _lastGroupMessages = lastMessages; _groupUnreadCounts = unreadCounts; _loading = false; _error = null; });
    } catch (e) {
      if (!mounted) return;
      setState(() { _loading = false; _error = 'Daftar grup tidak dapat dimuat: $e'; });
    }
  }

  Future<void> _createGroup() async {
    final name = TextEditingController();
    final description = TextEditingController();
    var visibility = 'public';
    final values = await showDialog<List<String>>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setDialog) => AlertDialog(
        title: const Text('Buat grup'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, maxLength: 100, decoration: const InputDecoration(labelText: 'Nama grup')),
          TextField(controller: description, maxLength: 2000, decoration: const InputDecoration(labelText: 'Deskripsi'), maxLines: 3),
          DropdownButtonFormField<String>(value: visibility, decoration: const InputDecoration(labelText: 'Visibilitas'), items: const [
            DropdownMenuItem(value: 'public', child: Text('Publik — dapat ditemukan')),
            DropdownMenuItem(value: 'staff', child: Text('Staf — owner/admin')),
            DropdownMenuItem(value: 'private', child: Text('Privat — undangan/permintaan')),
          ], onChanged: (v) { if (v != null) setDialog(() => visibility = v); }),
        ]),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, [name.text, description.text, visibility]), child: const Text('Buat'))],
      )),
    );
    if (values == null || values[0].trim().isEmpty) return;
    try {
      await widget.client.rpc('create_chat_group', params: {'p_name': values[0].trim(), 'p_description': values[1], 'p_photo': null, 'p_visibility': values[2]});
      _toast('Grup berhasil dibuat'); await _load();
    } catch (e) { _toast('Gagal membuat grup: $e'); }
  }

  Future<void> _joinByToken() async {
    final token = TextEditingController();
    final value = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: const Text('Masuk melalui undangan'),
      content: TextField(controller: token, decoration: const InputDecoration(labelText: 'Token undangan (64 karakter)'), autocorrect: false),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, token.text.trim()), child: const Text('Gabung'))],
    ));
    if (value == null || value.isEmpty) return;
    try { final result = await widget.client.rpc('join_group_by_invite', params: {'p_token': value}); _toast(result == 'request' ? 'Permintaan bergabung dikirim; menunggu persetujuan admin.' : 'Berhasil bergabung'); await _load(); }
    catch (e) { _toast('Undangan tidak dapat digunakan: $e'); }
  }

  Future<void> _requestJoin(Map<String, dynamic> group) async {
    final username = TextEditingController();
    final value = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: const Text('Gabung / minta akses'),
      content: TextField(controller: username, autocorrect: false, decoration: const InputDecoration(labelText: 'Username akun Anda (untuk verifikasi)')),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, username.text.trim()), child: const Text('Lanjutkan'))],
    ));
    if (value == null || value.isEmpty) return;
    try {
      final result = await widget.client.rpc('join_group_by_username', params: {'p_group': group['id'], 'p_username': value});
      _toast(result == 'request' ? 'Permintaan bergabung dikirim' : 'Berhasil bergabung'); await _load();
    } catch (e) { _toast('Tidak dapat bergabung: $e'); }
  }

  void _toast(String message) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message))); }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Grup'), actions: [IconButton(tooltip: 'Gabung dengan token undangan', onPressed: _joinByToken, icon: const Icon(Icons.key)), IconButton(tooltip: 'Muat ulang', onPressed: _load, icon: const Icon(Icons.refresh))]),
    floatingActionButton: _globalAdmin ? FloatingActionButton.extended(onPressed: _createGroup, icon: const Icon(Icons.add), label: const Text('Buat grup')) : null,
    body: RefreshIndicator(onRefresh: _load, child: _loading ? const Center(child: CircularProgressIndicator()) : _error != null ? ListView(children: [const SizedBox(height: 100), Center(child: Text(_error!, textAlign: TextAlign.center)), Center(child: TextButton(onPressed: _load, child: const Text('Coba lagi')))]) : _groups.isEmpty ? ListView(children: const [SizedBox(height: 120), Center(child: Text('Belum ada grup yang tersedia.'))]) : ListView(padding: const EdgeInsets.all(12), children: [
      const Padding(padding: EdgeInsets.all(8), child: Text('Grup publik dan grup tempat Anda menjadi anggota akan tampil di sini. Grup staf hanya terlihat oleh owner/admin.', style: TextStyle(color: Colors.grey))),
      ..._groups.map((g) => _groupCard(g)),
    ])),
  );

  Widget _groupCard(Map<String, dynamic> group) {
    final id = group['id'].toString();
    final member = _membershipIds.contains(id);
    final visibility = group['visibility'] ?? 'private';
    final last = _lastGroupMessages[id];
    final preview = last == null
        ? (group['description'] ?? 'Belum ada pesan').toString()
        : ((last['body'] ?? '').toString().isNotEmpty ? last['body'].toString() : 'Lampiran: ${last['attachment_name'] ?? 'file'}');
    final unread = _groupUnreadCounts[id] ?? 0;
    return Card(child: ListTile(
      leading: CircleAvatar(child: Icon(visibility == 'private' ? Icons.lock_outline : visibility == 'staff' ? Icons.admin_panel_settings_outlined : Icons.groups_outlined)),
      title: Text(group['name']?.toString() ?? 'Grup'),
      subtitle: Text('${visibility == 'public' ? 'Publik' : visibility == 'staff' ? 'Staf' : 'Privat'}${member ? ' • Anggota' : ''}${group['chat_locked'] == true ? ' • Chat terkunci' : ''}\n$preview', maxLines: 2, overflow: TextOverflow.ellipsis),
      isThreeLine: true,
      trailing: member ? Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        if (last != null) Text(ChatTime.clock(last['created_at']), style: Theme.of(context).textTheme.labelSmall),
        if (unread > 0) Badge(label: Text('$unread'), backgroundColor: _groupGold),
        if (unread == 0) const Icon(Icons.chevron_right, size: 18),
      ]) : const Icon(Icons.person_add_alt_1),
      onTap: () => member ? _openGroup(group) : _requestJoin(group),
    ));
  }

  Future<void> _openGroup(Map<String, dynamic> group) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => _GroupRoom(client: widget.client, group: group, globalAdmin: _globalAdmin)));
    await _load();
  }
}

class _GroupRoom extends StatefulWidget {
  const _GroupRoom({required this.client, required this.group, required this.globalAdmin});
  final SupabaseClient client;
  final Map<String, dynamic> group;
  final bool globalAdmin;
  @override
  State<_GroupRoom> createState() => _GroupRoomState();
}

class _GroupRoomState extends State<_GroupRoom> {
  final _message = TextEditingController();
  final _scroll = ScrollController();
  PlatformFile? _attachment;
  int? _attachmentSize;
  int _mediaLimitBytes = 20971520;
  bool _sending = false;
  List<Map<String, dynamic>> _messages = [];
  List<Map<String, dynamic>> _members = [];
  Map<String, String> _memberLabels = {};
  Set<String> _pins = {};
  bool _busy = true;
  bool _loadingOlder = false;
  bool _hasMoreLocal = true;
  bool _searchOpen = false;
  String _searchQuery = '';
  int _visibleMessageCount = 50;
  String? _loadError;
  String get _id => widget.group['id'].toString();
  bool get _admin => widget.globalAdmin || const ['owner', 'admin', 'moderator'].contains(widget.group['_member_role']);
  bool get _owner => widget.globalAdmin || widget.group['_member_role'] == 'owner';
  bool get _canManageBot => const ['owner', 'admin'].contains(widget.group['_member_role']);

  @override
  void initState() { super.initState(); _scroll.addListener(_onScroll); _load(); _loadMediaLimit(); }
  @override
  void dispose() { _scroll.removeListener(_onScroll); _scroll.dispose(); _message.dispose(); super.dispose(); }

  Future<void> _loadMediaLimit() async {
    try {
      final limit = await widget.client.rpc('get_group_media_limit');
      if (mounted && limit is num) setState(() => _mediaLimitBytes = limit.toInt());
    } catch (_) { /* Server-side send_group_message check remains authoritative. */ }
  }

  Future<void> _load() async {
    try {
      final msgRows = await widget.client.from('group_messages').select('id,group_id,sender_id,message_kind,body,attachment_path,attachment_name,attachment_mime,attachment_size,created_at').eq('group_id', _id).order('created_at', ascending: false).limit(100);
      final remote = List<Map<String, dynamic>>.from(msgRows as List);
      await ChatStore.forUser(widget.client.auth.currentUser!.id).cacheGroupMessages(remote);
      final memberRows = await widget.client.rpc('list_group_roster', params: {'p_group': _id});
      final pinRows = await widget.client.from('group_pins').select('message_id').eq('group_id', _id);
      final members = List<Map<String, dynamic>>.from(memberRows as List);
      await ChatStore.forUser(widget.client.auth.currentUser!.id).markGroupRead(_id, DateTime.now());
      final local = await ChatStore.forUser(widget.client.auth.currentUser!.id).groupMessagesPage(_id, limit: _visibleMessageCount);
      final labels = <String, String>{for (final member in members) member['user_id'].toString(): (member['display_name'] ?? member['username'] ?? 'Anggota').toString()};
      if (!mounted) return;
      setState(() { _messages = local; _members = members; _memberLabels = labels; _hasMoreLocal = local.length >= _visibleMessageCount; _pins = List<Map<String, dynamic>>.from(pinRows as List).map((e) => e['message_id'].toString()).toSet(); _busy = false; _loadError = null; });
    } catch (e) {
      final cached = await ChatStore.forUser(widget.client.auth.currentUser!.id).groupMessagesPage(_id, limit: _visibleMessageCount);
      if (mounted) setState(() { _messages = cached; _hasMoreLocal = cached.length >= _visibleMessageCount; _busy = false; _loadError = cached.isEmpty ? '$e' : null; });
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients || _loadingOlder || !_hasMoreLocal || _messages.isEmpty) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 100) _loadOlder();
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasMoreLocal) return;
    setState(() => _loadingOlder = true);
    try {
      final older = await ChatStore.forUser(widget.client.auth.currentUser!.id).groupMessagesPage(_id, offset: _messages.length, limit: 50);
      if (!mounted) return;
      setState(() { _messages.addAll(older); _visibleMessageCount += older.length; _hasMoreLocal = older.length == 50; _loadingOlder = false; });
    } catch (_) { if (mounted) setState(() => _loadingOlder = false); }
  }

  void _toast(String s) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s))); }

  Future<void> _pickAttachment() async {
    try {
      final result = await FilePicker.platform.pickFiles(type: FileType.any, withData: true);
      if (!mounted || result == null || result.files.isEmpty) return;
      final file = result.files.first;
      if (file.size > _mediaLimitBytes) {
        _toast('Ukuran maksimal ${(_mediaLimitBytes / (1024 * 1024)).toStringAsFixed(1)} MB.');
        return;
      }
      setState(() { _attachment = file; _attachmentSize = file.size; });
    } catch (_) { _toast('Pemilih file tidak dapat dibuka.'); }
  }

  String _mimeFor(String name) {
    switch (p.extension(name).toLowerCase()) {
      case '.jpg': case '.jpeg': return 'image/jpeg';
      case '.png': return 'image/png';
      case '.webp': return 'image/webp';
      case '.gif': return 'image/gif';
      case '.heic': return 'image/heic';
      case '.pdf': return 'application/pdf';
      case '.txt': return 'text/plain';
      case '.zip': return 'application/zip';
      case '.docx': return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case '.xlsx': return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case '.pptx': return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
      default: return 'application/octet-stream';
    }
  }

  Future<void> _send() async {
    final text = _message.text.trim();
    if ((text.isEmpty && _attachment == null) || _sending) return;
    String? uploadedPath;
    setState(() => _sending = true);
    try {
      String? name, mime;
      int? size;
      if (_attachment != null) {
        final file = _attachment!;
        var bytes = file.bytes ?? (file.path == null ? null : await File(file.path!).readAsBytes());
        if (bytes == null) throw const FormatException('File tidak dapat dibaca.');
        if (bytes.length > _mediaLimitBytes) throw const FormatException('File melebihi batas ukuran grup.');
        name = file.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        mime = _mimeFor(name);
        if (mime.startsWith('image/') && !['.gif', '.heic'].contains(p.extension(name).toLowerCase())) {
          final decoded = img.decodeImage(bytes);
          if (decoded != null) {
            final resized = img.copyResize(decoded, width: decoded.width > 1080 ? 1080 : null, height: decoded.height > 1080 ? 1080 : null);
            bytes = Uint8List.fromList(img.encodeJpg(resized, quality: 78));
            mime = 'image/jpeg';
            final dot = name.lastIndexOf('.');
            name = '${dot > 0 ? name.substring(0, dot) : name}.jpg';
          }
        }
        if (bytes.length > _mediaLimitBytes) throw const FormatException('Foto/file setelah diproses melebihi batas ukuran grup.');
        size = bytes.length;
        final uid = widget.client.auth.currentUser!.id;
        uploadedPath = '$_id/$uid/${DateTime.now().microsecondsSinceEpoch}_$name';
        await widget.client.storage.from('group-attachments').uploadBinary(uploadedPath, bytes, fileOptions: FileOptions(contentType: mime, upsert: false));
      }
      await widget.client.rpc('send_group_message', params: {'p_group': _id, 'p_body': text.isEmpty ? null : text, 'p_attachment_path': uploadedPath, 'p_attachment_name': name, 'p_attachment_mime': mime, 'p_attachment_size': size});
      _message.clear();
      setState(() { _attachment = null; _attachmentSize = null; });
      await _load();
    } catch (_) {
      if (uploadedPath != null) { try { await widget.client.storage.from('group-attachments').remove([uploadedPath]); } catch (_) {} }
      _toast('Pesan/lampiran tidak terkirim. Periksa keanggotaan, koneksi, dan batas file.');
    } finally { if (mounted) setState(() => _sending = false); }
  }

  Future<void> _saveAttachment(Map<String, dynamic> message) async {
    try {
      final path = message['attachment_path'] as String?;
      if (path == null) return;
      final url = await widget.client.storage.from('group-attachments').createSignedUrl(path, 90);
      final response = await http.get(Uri.parse(url));
      if (response.statusCode < 200 || response.statusCode >= 300) throw Exception('Download gagal');
      final filename = (message['attachment_name'] ?? 'lampiran').toString();
      final dot = filename.lastIndexOf('.');
      await FileSaver.instance.saveFile(name: dot > 0 ? filename.substring(0, dot) : filename, bytes: response.bodyBytes, fileExtension: dot > 0 ? filename.substring(dot + 1) : '', mimeType: MimeType.other, customMimeType: (message['attachment_mime'] ?? 'application/octet-stream').toString());
      _toast('Lampiran disimpan ke perangkat.');
    } catch (_) { _toast('Lampiran tidak dapat disimpan. Pastikan Anda masih menjadi anggota grup.'); }
  }

  Future<void> _invite() async {
    final token = await widget.client.rpc('create_group_invite', params: {'p_group': _id, 'p_expires': null, 'p_max_uses': null});
    if (!mounted) return;
    await showDialog<void>(context: context, builder: (context) => AlertDialog(title: const Text('Token undangan'), content: SelectableText(token.toString()), actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Tutup'))]));
  }

  Future<void> _edit() async {
    final name = TextEditingController(text: widget.group['name']?.toString());
    final description = TextEditingController(text: widget.group['description']?.toString());
    var visibility = (widget.group['visibility'] ?? 'private').toString();
    final values = await showDialog<List<String>>(context: context, builder: (context) => StatefulBuilder(builder: (context, setDialog) => AlertDialog(
      title: const Text('Identitas dan visibilitas'),
      content: Column(mainAxisSize: MainAxisSize.min, children: [TextField(controller: name, maxLength: 100, decoration: const InputDecoration(labelText: 'Nama')), TextField(controller: description, maxLength: 2000, decoration: const InputDecoration(labelText: 'Deskripsi'), maxLines: 3), DropdownButtonFormField<String>(value: visibility, items: const [DropdownMenuItem(value: 'public', child: Text('Publik')), DropdownMenuItem(value: 'staff', child: Text('Staf')), DropdownMenuItem(value: 'private', child: Text('Privat'))], onChanged: (v) { if (v != null) setDialog(() => visibility = v); })]),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, [name.text, description.text, visibility]), child: const Text('Simpan'))],
    )));
    if (values == null) return;
    try { await widget.client.rpc('update_chat_group', params: {'p_group': _id, 'p_name': values[0], 'p_description': values[1], 'p_photo': widget.group['photo_path'], 'p_visibility': values[2]}); _toast('Grup diperbarui'); if (mounted) Navigator.pop(context); }
    catch (e) { _toast('Gagal memperbarui: $e'); }
  }

  Future<void> _controls() async {
    var locked = widget.group['chat_locked'] == true;
    var announce = widget.group['announcement_only'] == true;
    var approval = widget.group['join_approval_required'] == true;
    final slow = TextEditingController(text: '${widget.group['slow_mode_seconds'] ?? 0}');
    final values = await showDialog<List<String>>(context: context, builder: (context) => StatefulBuilder(builder: (context, setDialog) => AlertDialog(
      title: const Text('Kontrol grup'), content: Column(mainAxisSize: MainAxisSize.min, children: [SwitchListTile(title: const Text('Kunci chat'), value: locked, onChanged: (v) => setDialog(() => locked = v)), SwitchListTile(title: const Text('Hanya admin/moderator dapat mengirim'), value: announce, onChanged: (v) => setDialog(() => announce = v)), SwitchListTile(title: const Text('Persetujuan admin untuk anggota baru'), value: approval, onChanged: (v) => setDialog(() => approval = v)), TextField(controller: slow, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Slow mode (detik; 0 nonaktif)'))]),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, [locked.toString(), announce.toString(), slow.text, approval.toString()]), child: const Text('Terapkan'))],
    )));
    if (values == null) return;
    try { await widget.client.rpc('set_group_controls', params: {'p_group': _id, 'p_locked': values[0] == 'true', 'p_lock_at': null, 'p_unlock_at': null, 'p_announcement_only': values[1] == 'true', 'p_slow_mode_seconds': int.parse(values[2]), 'p_join_approval_required': values[3] == 'true'}); _toast('Kontrol disimpan'); await _load(); }
    catch (e) { _toast('Gagal menyimpan kontrol: $e'); }
  }

  Future<void> _botSettings() async {
    if (!_canManageBot) { _toast('Hanya owner/admin grup yang dapat mengatur bot.'); return; }
    try {
      final result = await widget.client.rpc('get_group_bot_settings', params: {'p_group': _id});
      final rows = List<Map<String, dynamic>>.from(result as List);
      if (rows.isEmpty || !mounted) return;
      final settings = rows.first;
      var enabled = settings['bot_enabled'] == true;
      var welcome = settings['welcome_enabled'] == true;
      var rules = settings['rules_enabled'] == true;
      var links = settings['link_filter_enabled'] == true;
      var spam = settings['spam_filter_enabled'] == true;
      final rulesText = TextEditingController(text: settings['rules_text']?.toString() ?? 'Aturan grup belum ditetapkan.');
      final windowSeconds = int.tryParse(settings['spam_window_seconds']?.toString() ?? '') ?? 30;
      final repeatLimit = int.tryParse(settings['spam_repeat_limit']?.toString() ?? '') ?? 2;
      final values = await showDialog<Map<String, dynamic>>(context: context, builder: (context) => StatefulBuilder(builder: (context, setDialog) => AlertDialog(
        title: const Text('Bot admin grup'),
        content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
          SwitchListTile(title: const Text('Aktifkan bot'), subtitle: const Text('Bot berjalan di server. Secara default fitur bot nonaktif.'), value: enabled, onChanged: (v) => setDialog(() => enabled = v)),
          SwitchListTile(title: const Text('Sambutan anggota baru'), value: welcome, onChanged: (v) => setDialog(() => welcome = v)),
          SwitchListTile(title: const Text('Perintah /aturan'), value: rules, onChanged: (v) => setDialog(() => rules = v)),
          TextField(controller: rulesText, maxLength: 2000, maxLines: 4, decoration: const InputDecoration(labelText: 'Teks aturan grup')),
          SwitchListTile(title: const Text('Filter tautan'), subtitle: const Text('Menolak tautan http/https dan www dari anggota biasa.'), value: links, onChanged: (v) => setDialog(() => links = v)),
          SwitchListTile(title: const Text('Filter spam'), subtitle: const Text('Menolak pengulangan cepat dan lebih dari 8 pesan dalam 10 detik.'), value: spam, onChanged: (v) => setDialog(() => spam = v)),
          Text('Spam berulang: batas ${repeatLimit}x dalam ${windowSeconds} detik', style: Theme.of(context).textTheme.bodySmall),
        ])),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, {
          'enabled': enabled, 'welcome': welcome, 'rules': rules, 'links': links, 'spam': spam,
          'rulesText': rulesText.text.trim(), 'windowSeconds': windowSeconds, 'repeatLimit': repeatLimit,
        }), child: const Text('Simpan'))],
      )));
      rulesText.dispose();
      if (values == null) return;
      await widget.client.rpc('update_group_bot_settings', params: {
        'p_group': _id, 'p_bot_enabled': values['enabled'], 'p_welcome_enabled': values['welcome'],
        'p_rules_enabled': values['rules'], 'p_link_filter_enabled': values['links'],
        'p_spam_filter_enabled': values['spam'], 'p_rules_text': values['rulesText'],
        'p_spam_window_seconds': values['windowSeconds'], 'p_spam_repeat_limit': values['repeatLimit'],
      });
      _toast('Pengaturan bot disimpan.');
    } catch (e) { _toast('Pengaturan bot gagal dimuat/disimpan: $e'); }
  }

  Future<void> _scheduleLock() async {
    final when = await showDatePicker(context: context, firstDate: DateTime.now(), lastDate: DateTime.now().add(const Duration(days: 365)), initialDate: DateTime.now().add(const Duration(days: 1)));
    if (when == null) return;
    final at = DateTime(when.year, when.month, when.day, 23, 59).toUtc().toIso8601String();
    try { await widget.client.rpc('set_group_controls', params: {'p_group': _id, 'p_locked': null, 'p_lock_at': at, 'p_unlock_at': null, 'p_announcement_only': null, 'p_slow_mode_seconds': null}); _toast('Jadwal kunci disimpan'); }
    catch (e) { _toast('Jadwal gagal disimpan: $e'); }
  }

  Future<void> _togglePin(Map<String, dynamic> message) async {
    final id = message['id'].toString();
    try { await widget.client.rpc('pin_group_message', params: {'p_group': _id, 'p_message': id, 'p_pin': !_pins.contains(id)}); await _load(); }
    catch (e) { _toast('Gagal memperbarui pin: $e'); }
  }

  Future<void> _memberActions(Map<String, dynamic> member) async {
    final uid = member['user_id'].toString();
    final action = await showModalBottomSheet<String>(context: context, builder: (context) => SafeArea(child: Wrap(children: [ListTile(title: Text('Anggota ${uid.substring(0, uid.length > 8 ? 8 : uid.length)} • ${member['member_role']}')), if (_owner) ...['admin', 'moderator', 'member'].map((r) => ListTile(leading: const Icon(Icons.badge_outlined), title: Text('Atur peran: $r'), onTap: () => Navigator.pop(context, 'role:$r'))), ListTile(leading: const Icon(Icons.person_remove_outlined), title: const Text('Keluarkan'), onTap: () => Navigator.pop(context, 'kick')), ListTile(leading: const Icon(Icons.block), title: const Text('Blokir dari grup'), onTap: () => Navigator.pop(context, 'ban'))])));
    if (action == null) return;
    try {
      if (action.startsWith('role:')) { await widget.client.rpc('set_group_member_role', params: {'p_group': _id, 'p_target': uid, 'p_role': action.substring(5)}); }
      else { await widget.client.rpc('moderate_group_member', params: {'p_group': _id, 'p_target': uid, 'p_action': action, 'p_reason': null}); }
      await _load();
    } catch (e) { _toast('Aksi anggota gagal: $e'); }
  }

  Future<void> _archive() async {
    final ok = await showDialog<bool>(context: context, builder: (context) => AlertDialog(title: const Text('Arsipkan grup?'), content: const Text('Grup akan disembunyikan dari daftar aktif.'), actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Arsipkan'))]));
    if (ok != true) return;
    try { await widget.client.rpc('archive_chat_group', params: {'p_group': _id, 'p_delete': false}); if (mounted) Navigator.pop(context); }
    catch (e) { _toast('Arsip gagal: $e'); }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Row(children: [CircleAvatar(radius: 17, backgroundColor: _groupGold.withValues(alpha: .2), child: const Icon(Icons.groups_outlined, color: _groupGold, size: 19)), const SizedBox(width: 9), Expanded(child: Text(widget.group['name']?.toString() ?? 'Grup', maxLines: 1, overflow: TextOverflow.ellipsis))]), actions: [IconButton(tooltip: _searchOpen ? 'Tutup pencarian' : 'Cari pesan', icon: Icon(_searchOpen ? Icons.close : Icons.search), onPressed: () => setState(() { _searchOpen = !_searchOpen; _searchQuery = ''; })), if (_admin) PopupMenuButton<String>(onSelected: (v) async { try { if (v == 'invite') await _invite(); if (v == 'edit') await _edit(); if (v == 'controls') await _controls(); if (v == 'schedule') await _scheduleLock(); if (v == 'archive') await _archive(); if (v == 'bot') await _botSettings(); } catch (e) { _toast('Aksi gagal: $e'); } }, itemBuilder: (_) => [const PopupMenuItem(value: 'invite', child: Text('Buat undangan')), const PopupMenuItem(value: 'edit', child: Text('Identitas/visibilitas')), const PopupMenuItem(value: 'controls', child: Text('Kontrol chat')), if (_canManageBot) const PopupMenuItem(value: 'bot', child: Text('Bot admin grup')), const PopupMenuItem(value: 'schedule', child: Text('Jadwalkan kunci')), if (_owner) const PopupMenuItem(value: 'archive', child: Text('Arsipkan grup'))])]),
    body: Column(children: [
      if (_searchOpen) Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 4), child: TextField(autofocus: true, decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: 'Cari dalam grup', filled: true, border: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: BorderSide.none)), onChanged: (v) => setState(() => _searchQuery = v.trim().toLowerCase()))),
      if (_loadError != null) MaterialBanner(content: Text('Sebagian data grup tidak dapat dibaca: $_loadError'), actions: [TextButton(onPressed: _load, child: const Text('Coba lagi'))]),
      _identity(),
      if (_admin) Wrap(alignment: WrapAlignment.start, children: [TextButton.icon(onPressed: _showMembers, icon: const Icon(Icons.people_outline), label: Text('Anggota (${_members.length})')), TextButton.icon(onPressed: _showJoinRequests, icon: const Icon(Icons.person_add_alt_1), label: const Text('Permintaan join'))]),
      Expanded(child: _busy ? const Center(child: CircularProgressIndicator()) : _messages.isEmpty ? const Center(child: Text('Belum ada pesan')) : ListView.builder(controller: _scroll, reverse: true, padding: const EdgeInsets.symmetric(vertical: 10), itemCount: _filteredMessages().length + (_loadingOlder ? 1 : 0), itemBuilder: (_, i) { if (_loadingOlder && i == _filteredMessages().length) return const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator())); final filtered = _filteredMessages(); final message = filtered[i]; final beginsDay = i == 0 || !ChatTime.sameLocalDay(filtered[i - 1]['created_at'], message['created_at']); return Column(children: [if (beginsDay) _dateSeparator(message['created_at']), _messageTile(message)]); })),
      if (_attachment != null) ListTile(dense: true, leading: const Icon(Icons.attach_file), title: Text(_attachment!.name, maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text('${((_attachmentSize ?? 0) / (1024 * 1024)).toStringAsFixed(1)} MB • batas ${(_mediaLimitBytes / (1024 * 1024)).toStringAsFixed(1)} MB'), trailing: IconButton(onPressed: () => setState(() { _attachment = null; _attachmentSize = null; }), icon: const Icon(Icons.close))),
      SafeArea(top: false, child: Padding(padding: const EdgeInsets.fromLTRB(8, 5, 8, 8), child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [IconButton(tooltip: 'Lampirkan foto/file', onPressed: _sending ? null : _pickAttachment, icon: const Icon(Icons.attach_file)), Expanded(child: TextField(controller: _message, minLines: 1, maxLines: 5, maxLength: 10000, decoration: InputDecoration(hintText: 'Tulis pesan…', counterText: '', filled: true, fillColor: Theme.of(context).colorScheme.surfaceContainerHighest, contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12), border: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: BorderSide.none), focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: const BorderSide(color: _groupGold))), onSubmitted: (_) => _send())), const SizedBox(width: 7), IconButton.filled(onPressed: _sending ? null : _send, icon: _sending ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send))]))),
    ]),
  );

  List<Map<String, dynamic>> _filteredMessages() => _messages.where((m) => _searchQuery.isEmpty || (m['body'] ?? m['attachment_name'] ?? '').toString().toLowerCase().contains(_searchQuery)).toList();

  Widget _identity() => Container(width: double.infinity, color: Theme.of(context).colorScheme.surfaceContainerLow, padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text('${widget.group['visibility'] ?? 'private'} • ${_members.length} anggota terlihat', style: const TextStyle(fontWeight: FontWeight.w600)), if ((widget.group['description'] ?? '').toString().isNotEmpty) Text(widget.group['description'].toString()), if (widget.group['chat_locked'] == true) const Text('Chat terkunci'), if (widget.group['announcement_only'] == true) const Text('Mode pengumuman'), if ((widget.group['slow_mode_seconds'] ?? 0) != 0) Text('Slow mode ${widget.group['slow_mode_seconds']} detik')]));

  Widget _dateSeparator(dynamic timestamp) => Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Center(child: DecoratedBox(decoration: BoxDecoration(color: Theme.of(context).colorScheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(14)), child: Padding(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5), child: Text(ChatTime.dayLabel(timestamp), style: Theme.of(context).textTheme.labelSmall)))));

  Widget _messageTile(Map<String, dynamic> m) {
    final isBot = m['message_kind'] == 'bot';
    final own = m['sender_id']?.toString() == widget.client.auth.currentUser?.id;
    final sender = isBot ? 'Bot WarungFT' : (_memberLabels[m['sender_id']?.toString()] ?? 'Anggota');
    final body = (m['body'] ?? '').toString();
    final pinned = _pins.contains(m['id'].toString());
    final path = m['attachment_path'] as String?;
    final mime = (m['attachment_mime'] ?? '').toString();
    return Align(
      alignment: own ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 320),
        margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: own ? _groupGold.withValues(alpha: .24) : Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(15),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (!own) Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text(sender, style: const TextStyle(fontWeight: FontWeight.w600, color: _groupGold)),
          ),
          if (path != null && mime.startsWith('image/')) FutureBuilder<String>(
            future: widget.client.storage.from('group-attachments').createSignedUrl(path, 90),
            builder: (context, snap) => snap.hasData
                ? ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.network(snap.data!, width: 240, height: 180, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined)))
                : const SizedBox(width: 240, height: 70, child: Center(child: CircularProgressIndicator())),
          ),
          if (path != null) Row(children: [
            const Icon(Icons.insert_drive_file_outlined, size: 18),
            const SizedBox(width: 6),
            Expanded(child: Text((m['attachment_name'] ?? 'Lampiran').toString(), maxLines: 2, overflow: TextOverflow.ellipsis)),
            TextButton.icon(onPressed: () => _saveAttachment(m), icon: const Icon(Icons.download, size: 18), label: const Text('Simpan')),
          ]),
          if (body.isNotEmpty) Text(body),
          if (body.isEmpty && path == null) const Text('Pesan tidak tersedia'),
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (pinned) const Padding(
              padding: EdgeInsets.only(right: 4),
              child: Icon(Icons.push_pin, size: 13),
            ),
            Text(ChatTime.clock(m['created_at']), style: Theme.of(context).textTheme.labelSmall),
            if (!isBot && _admin) IconButton(
              visualDensity: VisualDensity.compact,
              constraints: const BoxConstraints(minWidth: 28, minHeight: 24),
              padding: EdgeInsets.zero,
              tooltip: pinned ? 'Lepas pin' : 'Pin pesan',
              icon: Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined, size: 16),
              onPressed: () => _togglePin(m),
            ),
          ]),
        ]),
      ),
    );
  }

  Future<void> _showMembers() async {
    await showModalBottomSheet<void>(context: context, isScrollControlled: true, showDragHandle: true, builder: (context) => SafeArea(child: SizedBox(height: 420, child: _members.isEmpty ? const Center(child: Text('Belum ada anggota.')) : ListView(children: [const ListTile(title: Text('Anggota grup')),..._members.map((m) => ListTile(leading: const Icon(Icons.person_outline), title: Text((m['display_name'] ?? m['username'] ?? m['user_id']).toString()), subtitle: Text('@${m['username'] ?? ''} • ${m['member_role'] ?? 'member'}'), onTap: _admin ? () => _memberActions(m) : null))]))));
  }

  Future<void> _showJoinRequests() async {
    try {
      final rows = await widget.client.rpc('list_group_join_requests', params: {'p_group': _id});
      final requests = List<Map<String, dynamic>>.from(rows as List);
      if (!mounted) return;
      await showModalBottomSheet<void>(context: context, isScrollControlled: true, showDragHandle: true, builder: (sheetContext) => SafeArea(child: SizedBox(height: 420, child: requests.isEmpty ? const Center(child: Text('Tidak ada permintaan yang menunggu.')) : ListView(children: requests.map((r) => ListTile(title: Text((r['display_name'] ?? r['username'] ?? 'Pengguna').toString()), subtitle: Text('@${r['username'] ?? ''}'), trailing: Wrap(children: [IconButton(onPressed: () async { await widget.client.rpc('review_group_join_request', params: {'p_request': r['request_id'], 'p_approve': false}); if (sheetContext.mounted) Navigator.pop(sheetContext); }, icon: const Icon(Icons.close)), IconButton(onPressed: () async { await widget.client.rpc('review_group_join_request', params: {'p_request': r['request_id'], 'p_approve': true}); if (sheetContext.mounted) Navigator.pop(sheetContext); await _load(); }, icon: const Icon(Icons.check))]))).toList()))));
    } catch (e) { _toast('Permintaan belum dapat dimuat: $e'); }
  }
}
