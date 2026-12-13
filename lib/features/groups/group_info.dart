import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../chat/chat_store.dart';
import '../chat/chat_widgets.dart';

const _inviteBase = 'https://hitungpointv2.vercel.app/g/';

/// Group profile with the two classic tabs: Members and Settings.
class GroupInfoPage extends StatefulWidget {
  const GroupInfoPage({required this.client, required this.group, required this.globalAdmin, super.key});
  final SupabaseClient client;
  final Map<String, dynamic> group;
  final bool globalAdmin;

  @override
  State<GroupInfoPage> createState() => _GroupInfoPageState();
}

class _GroupInfoPageState extends State<GroupInfoPage> {
  bool _loading = true;
  List<Map<String, dynamic>> _members = [];
  String _search = '';
  String? _photoPath;
  late String _name;
  late String _description;

  String get _id => widget.group['id'].toString();
  String get _myId => widget.client.auth.currentUser!.id;
  bool get _admin => widget.globalAdmin || const ['owner', 'admin', 'moderator'].contains(widget.group['_member_role']);
  bool get _owner => widget.globalAdmin || widget.group['_member_role'] == 'owner';
  bool get _canManageBot => const ['owner', 'admin'].contains(widget.group['_member_role']);

  @override
  void initState() {
    super.initState();
    _name = widget.group['name']?.toString() ?? 'Grup';
    _description = widget.group['description']?.toString() ?? '';
    _photoPath = widget.group['photo_path'] as String?;
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await widget.client.rpc('list_group_roster', params: {'p_group': _id});
      if (!mounted) return;
      setState(() {
        _members = List<Map<String, dynamic>>.from(rows as List);
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toast(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _editIdentity() async {
    final name = TextEditingController(text: _name);
    final description = TextEditingController(text: _description);
    final values = await showDialog<List<String>>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit grup'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(controller: name, maxLength: 100, decoration: const InputDecoration(labelText: 'Nama grup')),
          TextField(controller: description, maxLength: 2000, maxLines: 3, decoration: const InputDecoration(labelText: 'Deskripsi')),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(context, [name.text.trim(), description.text.trim()]), child: const Text('Simpan')),
        ],
      ),
    );
    if (values == null || values[0].isEmpty) return;
    try {
      await widget.client.rpc('update_chat_group', params: {
        'p_group': _id,
        'p_name': values[0],
        'p_description': values[1],
        'p_photo': _photoPath,
        'p_visibility': widget.group['visibility'],
      });
      setState(() {
        _name = values[0];
        _description = values[1];
      });
      widget.group['name'] = values[0];
      widget.group['description'] = values[1];
      _toast('Grup diperbarui');
    } catch (e) {
      _toast('Gagal memperbarui: $e');
    }
  }

  Future<void> _editPhoto() async {
    try {
      final picked = await ImagePicker().pickImage(source: ImageSource.gallery, imageQuality: 85, maxWidth: 640);
      if (picked == null) return;
      final source = await picked.readAsBytes();
      final decoded = img.decodeImage(source);
      if (decoded == null) {
        _toast('Format foto tidak didukung.');
        return;
      }
      final square = img.copyResizeCropSquare(decoded, size: 256);
      final bytes = img.encodeJpg(square, quality: 72);
      final path = '$_myId/group_$_id.jpg';
      await widget.client.storage.from('avatars').uploadBinary(path, bytes, fileOptions: const FileOptions(upsert: true, contentType: 'image/jpeg'));
      await widget.client.rpc('update_chat_group', params: {
        'p_group': _id,
        'p_name': _name,
        'p_description': _description,
        'p_photo': path,
        'p_visibility': widget.group['visibility'],
      });
      setState(() => _photoPath = path);
      widget.group['photo_path'] = path;
      _toast('Foto grup diperbarui');
    } catch (_) {
      _toast('Foto gagal diunggah.');
    }
  }

  Future<void> _openAddMember() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => AddMemberSheet(
        client: widget.client,
        groupId: _id,
        onAdded: () {
          _load();
          if (sheetContext.mounted) Navigator.pop(sheetContext);
        },
      ),
    );
  }

  Future<void> _showJoinRequests() async {
    try {
      final rows = await widget.client.rpc('list_group_join_requests', params: {'p_group': _id});
      final requests = List<Map<String, dynamic>>.from(rows as List);
      if (!mounted) return;
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          child: SizedBox(
            height: 420,
            child: requests.isEmpty
                ? const Center(child: Text('Tidak ada permintaan yang menunggu.'))
                : ListView(children: [
                    const ListTile(title: Text('Permintaan bergabung')),
                    ...requests.map((r) {
                      final requestId = r['request_id']?.toString() ?? r['id']?.toString();
                      return ListTile(
                        title: Text((r['display_name'] ?? r['username'] ?? 'Pengguna').toString()),
                        subtitle: Text('@${r['username'] ?? ''}'),
                        trailing: Wrap(children: [
                          IconButton(
                            tooltip: 'Tolak',
                            onPressed: () async {
                              try {
                                await widget.client.rpc('review_group_join_request', params: {'p_request': requestId, 'p_approve': false});
                              } catch (_) {}
                              if (sheetContext.mounted) Navigator.pop(sheetContext);
                            },
                            icon: const Icon(Icons.close),
                          ),
                          IconButton(
                            tooltip: 'Terima',
                            onPressed: () async {
                              try {
                                await widget.client.rpc('review_group_join_request', params: {'p_request': requestId, 'p_approve': true});
                              } catch (_) {}
                              if (sheetContext.mounted) Navigator.pop(sheetContext);
                              await _load();
                            },
                            icon: const Icon(Icons.check),
                          ),
                        ]),
                      );
                    }),
                  ]),
          ),
        ),
      );
    } catch (e) {
      _toast('Permintaan belum dapat dimuat: $e');
    }
  }

  Future<void> _memberActions(Map<String, dynamic> member) async {
    if (!_admin) return;
    final uid = member['user_id'].toString();
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Wrap(children: [
          ListTile(title: Text('${member['display_name'] ?? member['username'] ?? 'Anggota'} • ${_roleLabel(member['member_role']?.toString())}')),
          if (_owner) ...['admin', 'moderator', 'member'].map((r) => ListTile(leading: const Icon(Icons.badge_outlined), title: Text('Atur peran: ${_roleLabel(r)}'), onTap: () => Navigator.pop(context, 'role:$r'))),
          ListTile(leading: const Icon(Icons.person_remove_outlined), title: const Text('Keluarkan'), onTap: () => Navigator.pop(context, 'kick')),
          ListTile(leading: const Icon(Icons.block), title: const Text('Blokir dari grup'), onTap: () => Navigator.pop(context, 'ban')),
        ]),
      ),
    );
    if (action == null) return;
    try {
      if (action.startsWith('role:')) {
        await widget.client.rpc('set_group_member_role', params: {'p_group': _id, 'p_target': uid, 'p_role': action.substring(5)});
      } else {
        await widget.client.rpc('moderate_group_member', params: {'p_group': _id, 'p_target': uid, 'p_action': action, 'p_reason': null});
      }
      await _load();
    } catch (e) {
      _toast('Aksi anggota gagal: $e');
    }
  }

  String _roleLabel(String? role) {
    switch (role) {
      case 'owner':
        return 'Owner';
      case 'admin':
        return 'Admin';
      case 'moderator':
        return 'Moderator';
      default:
        return 'Anggota';
    }
  }

  Future<void> _controls() async {
    var locked = widget.group['chat_locked'] == true;
    var announce = widget.group['announcement_only'] == true;
    var approval = widget.group['join_approval_required'] == true;
    final slow = TextEditingController(text: '${widget.group['slow_mode_seconds'] ?? 0}');
    final values = await showDialog<List<String>>(
      context: context,
      builder: (context) => StatefulBuilder(builder: (context, setDialog) => AlertDialog(
        title: const Text('Kontrol grup'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            SwitchListTile(title: const Text('Kunci chat'), value: locked, onChanged: (v) => setDialog(() => locked = v)),
            SwitchListTile(title: const Text('Hanya admin/moderator dapat mengirim'), value: announce, onChanged: (v) => setDialog(() => announce = v)),
            SwitchListTile(title: const Text('Perlu persetujuan admin untuk anggota baru'), value: approval, onChanged: (v) => setDialog(() => approval = v)),
            TextField(controller: slow, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Slow mode (detik; 0 nonaktif)')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(context, [locked.toString(), announce.toString(), slow.text, approval.toString()]), child: const Text('Terapkan')),
        ],
      )),
    );
    if (values == null) return;
    try {
      await widget.client.rpc('set_group_controls', params: {
        'p_group': _id,
        'p_locked': values[0] == 'true',
        'p_lock_at': null,
        'p_unlock_at': null,
        'p_announcement_only': values[1] == 'true',
        'p_slow_mode_seconds': int.tryParse(values[2]) ?? 0,
        'p_join_approval_required': values[3] == 'true',
      });
      widget.group
        ..['chat_locked'] = values[0] == 'true'
        ..['announcement_only'] = values[1] == 'true'
        ..['join_approval_required'] = values[3] == 'true'
        ..['slow_mode_seconds'] = int.tryParse(values[2]) ?? 0;
      if (mounted) setState(() {});
      _toast('Kontrol disimpan');
    } catch (e) {
      _toast('Gagal menyimpan kontrol: $e');
    }
  }

  Future<void> _botSettings() async {
    if (!_canManageBot) {
      _toast('Hanya owner/admin grup yang dapat mengatur bot.');
      return;
    }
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
      final values = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => StatefulBuilder(builder: (context, setDialog) => AlertDialog(
          title: const Text('Bot admin grup'),
          content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
            SwitchListTile(title: const Text('Aktifkan bot'), subtitle: const Text('Bot berjalan di server. Secara default fitur bot nonaktif.'), value: enabled, onChanged: (v) => setDialog(() => enabled = v)),
            SwitchListTile(title: const Text('Sambutan anggota baru'), value: welcome, onChanged: (v) => setDialog(() => welcome = v)),
            SwitchListTile(title: const Text('Perintah /aturan'), value: rules, onChanged: (v) => setDialog(() => rules = v)),
            TextField(controller: rulesText, maxLength: 2000, maxLines: 4, decoration: const InputDecoration(labelText: 'Teks aturan grup')),
            SwitchListTile(title: const Text('Filter tautan'), subtitle: const Text('Menolak tautan http/https dan www dari anggota biasa.'), value: links, onChanged: (v) => setDialog(() => links = v)),
            SwitchListTile(title: const Text('Filter spam'), value: spam, onChanged: (v) => setDialog(() => spam = v)),
            Text('Spam berulang: batas ${repeatLimit}x dalam ${windowSeconds} detik', style: Theme.of(context).textTheme.bodySmall),
          ])),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')),
            FilledButton(onPressed: () => Navigator.pop(context, {
              'enabled': enabled, 'welcome': welcome, 'rules': rules, 'links': links, 'spam': spam,
              'rulesText': rulesText.text.trim(), 'windowSeconds': windowSeconds, 'repeatLimit': repeatLimit,
            }), child: const Text('Simpan')),
          ],
        )),
      );
      rulesText.dispose();
      if (values == null) return;
      await widget.client.rpc('update_group_bot_settings', params: {
        'p_group': _id,
        'p_bot_enabled': values['enabled'],
        'p_welcome_enabled': values['welcome'],
        'p_rules_enabled': values['rules'],
        'p_link_filter_enabled': values['links'],
        'p_spam_filter_enabled': values['spam'],
        'p_rules_text': values['rulesText'],
        'p_spam_window_seconds': values['windowSeconds'],
        'p_spam_repeat_limit': values['repeatLimit'],
      });
      _toast('Pengaturan bot disimpan.');
    } catch (e) {
      _toast('Pengaturan bot gagal dimuat/disimpan: $e');
    }
  }

  Future<void> _archive() async {
    final ok = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Arsipkan grup?'),
      content: const Text('Grup akan disembunyikan dari daftar aktif.'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Arsipkan'))],
    ));
    if (ok != true) return;
    try {
      await widget.client.rpc('archive_chat_group', params: {'p_group': _id, 'p_delete': false});
      if (mounted) Navigator.pop(context, widget.group);
    } catch (e) {
      _toast('Arsip gagal: $e');
    }
  }

  Future<void> _leave() async {
    if (_owner) {
      _toast('Owner tidak dapat keluar dari grup. Arsipkan grup atau serahkan kepemilikan.');
      return;
    }
    final ok = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Keluar dari grup?'),
      content: const Text('Anda tidak akan lagi menerima pesan dari grup ini dan perlu undangan untuk bergabung kembali.'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Keluar'))],
    ));
    if (ok != true) return;
    try {
      await widget.client.from('group_memberships').delete().eq('group_id', _id).eq('user_id', _myId);
      if (mounted) Navigator.pop(context, widget.group);
    } catch (_) {
      _toast('Keluar grup gagal. Coba lagi.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final photoUrl = _photoPath == null ? null : Uri.parse(widget.client.storage.from('avatars').getPublicUrl(_photoPath!)).toString();
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Info grup'),
          bottom: TabBar(tabs: const [
            Tab(text: 'Anggota'),
            Tab(text: 'Pengaturan'),
          ]),
        ),
        body: Column(children: [
          Container(
            width: double.infinity,
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
            child: Row(children: [
              GestureDetector(
                onTap: _admin ? _editPhoto : null,
                child: CircleAvatar(
                  radius: 30,
                  backgroundColor: chatGold.withValues(alpha: .18),
                  backgroundImage: photoUrl == null ? null : CachedNetworkImageProvider(photoUrl),
                  child: photoUrl == null ? const Icon(Icons.groups_outlined, color: chatGold, size: 30) : null,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_name, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold), maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text('${_members.length} anggota', style: Theme.of(context).textTheme.labelMedium),
                  if (_description.isNotEmpty)
                    Text(_description, maxLines: 2, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.bodySmall),
                ]),
              ),
              if (_admin)
                PopupMenuButton<String>(
                  onSelected: (value) {
                    if (value == 'edit') _editIdentity();
                  },
                  itemBuilder: (_) => const [PopupMenuItem(value: 'edit', child: Text('Edit nama & deskripsi'))],
                ),
            ]),
          ),
          Expanded(
            child: TabBarView(children: [
              _membersTab(),
              _settingsTab(),
            ]),
          ),
        ]),
      ),
    );
  }

  Widget _membersTab() {
    final visible = _members.where((m) {
      if (_search.isEmpty) return true;
      return [m['display_name'], m['username']].any((v) => (v ?? '').toString().toLowerCase().contains(_search.toLowerCase()));
    }).toList();
    return Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Row(children: [
                  Expanded(
                    child: TextField(
                      decoration: InputDecoration(
                        prefixIcon: const Icon(Icons.search),
                        hintText: 'Cari anggota',
                        filled: true,
                        contentPadding: const EdgeInsets.symmetric(vertical: 8),
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: BorderSide.none),
                      ),
                      onChanged: (v) => setState(() => _search = v.trim()),
                    ),
                  ),
                  if (_admin)
                    IconButton(
                      tooltip: 'Tambah anggota',
                      onPressed: _openAddMember,
                      icon: const Icon(Icons.person_add_alt_1),
                    ),
                ]),
              ),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : ListView(children: [
                        ...visible.map((m) {
                          final role = m['member_role']?.toString();
                          final roleLabel = _roleLabel(role);
                          return ListTile(
                            leading: const Icon(Icons.person_outline),
                            title: Text((m['display_name'] ?? m['username'] ?? m['user_id']).toString()),
                            subtitle: Text('@${m['username'] ?? ''}'),
                            trailing: role == null || role == 'member'
                                ? null
                                : Chip(
                                    label: Text(roleLabel, style: const TextStyle(fontSize: 11)),
                                    backgroundColor: chatGold.withValues(alpha: .25),
                                    visualDensity: VisualDensity.compact,
                                  ),
                            onTap: _admin ? () => _memberActions(m) : null,
                          );
                        }),
                      ]),
              ),
            ]),
  }

  Widget _settingsTab() {
    return ListView(children: [
      const Divider(height: 1),
      FutureBuilder<bool>(
        future: ChatStore.forUser(_myId).groupMuted(_id),
        builder: (context, snapshot) => SwitchListTile(
          secondary: Icon(snapshot.data == true ? Icons.notifications_off_outlined : Icons.notifications_active_outlined),
          title: const Text('Bisukan notifikasi'),
          subtitle: const Text('Notifikasi pesan baru dari grup ini diredam di perangkat ini'),
          value: snapshot.data == true,
          onChanged: (value) async {
            await ChatStore.forUser(_myId).setGroupMuted(_id, value);
            setState(() {});
          },
        ),
      ),
      if (_admin) ...[
        ListTile(
          leading: const Icon(Icons.link),
          title: const Text('Tautan undangan'),
          subtitle: const Text('Bagikan tautan, QR, atau atur ulang'),
          onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => InviteLinkPage(client: widget.client, group: widget.group))),
        ),
        ListTile(
          leading: const Icon(Icons.person_add_alt_1),
          title: const Text('Tambah anggota'),
          subtitle: const Text('Cari username atau bagikan undangan'),
          onTap: _openAddMember,
        ),
        ListTile(
          leading: const Icon(Icons.how_to_reg_outlined),
          title: const Text('Permintaan bergabung'),
          subtitle: Text(widget.group['join_approval_required'] == true ? 'Persetujuan admin aktif — tinjau permintaan' : 'Persetujuan admin nonaktif'),
          onTap: _showJoinRequests,
        ),
        ListTile(
          leading: const Icon(Icons.tune),
          title: const Text('Kontrol grup'),
          subtitle: Text('Kunci • mode pengumuman • slow mode • persetujuan: ${widget.group['join_approval_required'] == true ? 'aktif' : 'nonaktif'}'),
          onTap: _controls,
        ),
        if (_canManageBot)
          ListTile(
            leading: const Icon(Icons.smart_toy_outlined),
            title: const Text('Bot admin grup'),
            subtitle: const Text('Sambutan, aturan, filter tautan & spam'),
            onTap: _botSettings,
          ),
      ],
      ListTile(
        leading: const Icon(Icons.lock_outline),
        title: const Text('Visibilitas'),
        subtitle: Text((widget.group['visibility'] ?? 'private') == 'public' ? 'Publik' : (widget.group['visibility'] ?? 'private') == 'staff' ? 'Staf' : 'Privat'),
      ),
      const Divider(),
      if (_owner)
        ListTile(
          leading: const Icon(Icons.archive_outlined),
          title: const Text('Arsipkan grup'),
          onTap: _archive,
        ),
      ListTile(
        leading: const Icon(Icons.logout, color: Colors.red),
        title: const Text('Keluar dari grup', style: TextStyle(color: Colors.red)),
        onTap: _leave,
      ),
      if (!_admin)
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text('Pengaturan grup hanya dapat diatur oleh admin.', style: TextStyle(color: Colors.grey)),
        ),
    ]);
  }
}

/// Bottom sheet: add member by username or share the invite link.
class AddMemberSheet extends StatefulWidget {
  const AddMemberSheet({required this.client, required this.groupId, required this.onAdded, super.key});
  final SupabaseClient client;
  final String groupId;
  final VoidCallback onAdded;

  @override
  State<AddMemberSheet> createState() => _AddMemberSheetState();
}

class _AddMemberSheetState extends State<AddMemberSheet> {
  final _controller = TextEditingController();
  List<Map<String, dynamic>> _results = [];
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search(String value) async {
    if (value.trim().length < 2) {
      setState(() { _results = []; _error = null; });
      return;
    }
    setState(() => _loading = true);
    try {
      final rows = await widget.client.rpc('search_profiles', params: {'search_query': value.trim()});
      if (!mounted) return;
      setState(() {
        _results = List<Map<String, dynamic>>.from(rows as List);
        _loading = false;
      });
    } catch (_) {
      if (mounted) setState(() { _loading = false; _error = 'Pencarian gagal.'; });
    }
  }

  Future<void> _add(Map<String, dynamic> row) async {
    try {
      await widget.client.rpc('add_group_member_by_username', params: {'p_group': widget.groupId, 'p_username': row['username']});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('@${row['username']} ditambahkan ke grup.')));
      }
      widget.onAdded();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Gagal menambahkan: $e')));
      }
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 8, 20, MediaQuery.viewInsetsOf(context).bottom + 16),
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * .68,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Tambah anggota', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 12),
              TextField(
                controller: _controller,
                autofocus: true,
                autocorrect: false,
                onChanged: _search,
                decoration: const InputDecoration(prefixText: '@', labelText: 'Cari username', prefixIcon: Icon(Icons.search)),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Center(child: Text(_error!))
                        : _results.isEmpty
                            ? const Center(child: Text('Masukkan minimal 2 karakter username.'))
                            : ListView(children: _results.map((row) {
                                final path = row['avatar_path'] as String?;
                                return ListTile(
                                  leading: CircleAvatar(
                                    backgroundColor: chatGold.withValues(alpha: .2),
                                    backgroundImage: path == null
                                        ? null
                                        : CachedNetworkImageProvider(Uri.parse(widget.client.storage.from('avatars').getPublicUrl(path)).toString()),
                                    child: path == null ? const Icon(Icons.person) : null,
                                  ),
                                  title: Text((row['display_name'] ?? row['username'] ?? 'Pengguna').toString()),
                                  subtitle: Text('@${row['username']}'),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.person_add_alt),
                                    onPressed: () => _add(row),
                                  ),
                                );
                              }).toList()),
              ),
            ]),
          ),
        ),
      );
}

/// Invite link page: copy, share, forward, QR code, reset, approval toggle.
class InviteLinkPage extends StatefulWidget {
  const InviteLinkPage({required this.client, required this.group, super.key});
  final SupabaseClient client;
  final Map<String, dynamic> group;

  @override
  State<InviteLinkPage> createState() => _InviteLinkPageState();
}

class _InviteLinkPageState extends State<InviteLinkPage> {
  String? _token;
  bool _busy = true;
  bool _approval = false;
  String? _error;

  String get _id => widget.group['id'].toString();
  String get _link => '$_inviteBase${_token ?? ''}';

  @override
  void initState() {
    super.initState();
    _approval = widget.group['join_approval_required'] == true;
    _prepareLink();
  }

  Future<void> _prepareLink() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final cached = prefs.getString('invite_$_id');
      if (cached != null && RegExp(r'^[0-9a-f]{64}$').hasMatch(cached)) {
        setState(() { _token = cached; _busy = false; });
        return;
      }
      await _createNewLink();
    } catch (e) {
      if (mounted) setState(() { _busy = false; _error = '$e'; });
    }
  }

  Future<void> _createNewLink() async {
    setState(() { _busy = true; _error = null; });
    try {
      final token = await widget.client.rpc('create_group_invite', params: {'p_group': _id, 'p_expires': null, 'p_max_uses': null});
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('invite_$_id', token.toString());
      if (mounted) setState(() { _token = token.toString(); _busy = false; });
    } catch (e) {
      if (mounted) setState(() { _busy = false; _error = '$e'; });
    }
  }

  Future<void> _resetLink() async {
    final ok = await showDialog<bool>(context: context, builder: (context) => AlertDialog(
      title: const Text('Atur ulang tautan?'),
      content: const Text('Tautan lama akan tidak berlaku dan tidak bisa dipakai siapa pun yang belum bergabung.'),
      actions: [TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Atur ulang'))],
    ));
    if (ok != true) return;
    setState(() => _busy = true);
    try {
      final rows = await widget.client.from('group_invites').select('id,revoked_at').eq('group_id', _id);
      for (final row in List<Map<String, dynamic>>.from(rows as List)) {
        if (row['revoked_at'] == null) {
          try {
            await widget.client.rpc('revoke_group_invite', params: {'p_invite': row['id']});
          } catch (_) {}
        }
      }
    } catch (_) {}
    await _createNewLink();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Tautan baru dibuat. Tautan lama tidak berlaku.')));
    }
  }

  Future<void> _toggleApproval(bool value) async {
    try {
      await widget.client.rpc('set_group_controls', params: {
        'p_group': _id,
        'p_locked': null,
        'p_lock_at': null,
        'p_unlock_at': null,
        'p_announcement_only': null,
        'p_slow_mode_seconds': null,
        'p_join_approval_required': value,
      });
      widget.group['join_approval_required'] = value;
      setState(() => _approval = value);
    } catch (_) {
      if (mounted) {
        setState(() => _approval = !value);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pengaturan persetujuan gagal disimpan.')));
      }
    }
  }

  void _showQr() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('${widget.group['name'] ?? 'Grup'} — Kode QR'),
        content: SizedBox(
          width: 260,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
              child: QrImageView(data: _link, size: 220, backgroundColor: Colors.white),
            ),
            const SizedBox(height: 10),
            Text('Pindai untuk bergabung', style: Theme.of(context).textTheme.labelMedium),
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Tutup'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final photoPath = widget.group['photo_path'] as String?;
    return Scaffold(
      appBar: AppBar(title: const Text('Tautan grup')),
      body: _busy
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(20), child: Text('Tautan tidak dapat dibuat: $_error')))
              : ListView(padding: const EdgeInsets.all(16), children: [
                  Center(
                    child: CircleAvatar(
                      radius: 46,
                      backgroundColor: chatGold.withValues(alpha: .18),
                      backgroundImage: photoPath == null ? null : CachedNetworkImageProvider(Uri.parse(widget.client.storage.from('avatars').getPublicUrl(photoPath)).toString()),
                      child: photoPath == null ? const Icon(Icons.groups_outlined, color: chatGold, size: 42) : null,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Center(child: Text(widget.group['name']?.toString() ?? 'Grup', style: Theme.of(context).textTheme.titleLarge)),
                  const SizedBox(height: 4),
                  const Center(child: Text('Siapa pun yang membuka tautan ini bisa bergabung ke grup', style: TextStyle(color: Colors.grey))),
                  const SizedBox(height: 18),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: SelectableText(_link, style: const TextStyle(fontWeight: FontWeight.w600), textAlign: TextAlign.center),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    children: [
                      FilledButton.icon(
                        onPressed: _token == null ? null : () { Clipboard.setData(ClipboardData(text: _link)); ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Tautan disalin'))); },
                        icon: const Icon(Icons.copy),
                        label: const Text('Salin'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _token == null
                            ? null
                            : () => SharePlus.instance.share(
                                  ShareParams(
                                    text: 'Undangan bergabung ke grup "${widget.group['name'] ?? ''}" di Chat WarungFT:\n$_link',
                                  ),
                                ),
                        icon: const Icon(Icons.share),
                        label: const Text('Bagikan'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _showQr,
                        icon: const Icon(Icons.qr_code_2),
                        label: const Text('Kode QR'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  SwitchListTile(
                    secondary: const Icon(Icons.how_to_reg_outlined),
                    title: const Text('Perlu persetujuan admin'),
                    subtitle: const Text('Peminta tautan harus disetujui admin sebelum masuk'),
                    value: _approval,
                    onChanged: _toggleApproval,
                  ),
                  const Divider(),
                  ListTile(
                    leading: const Icon(Icons.refresh),
                    title: const Text('Atur ulang tautan'),
                    subtitle: const Text('Tautan lama tidak berlaku lagi'),
                    onTap: _resetLink,
                  ),
                  const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('Hanya admin grup yang dapat membuat atau mengatur ulang tautan.', style: TextStyle(color: Colors.grey)),
                  ),
                ]),
    );
  }
}
