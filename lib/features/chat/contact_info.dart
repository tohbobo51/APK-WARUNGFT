import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'chat_store.dart';
import 'chat_time.dart';
import 'chat_widgets.dart';

/// Big contact header with the essential chat actions (WhatsApp-style).
class ContactInfoPage extends StatefulWidget {
  const ContactInfoPage({required this.client, required this.conversationId, required this.partner, super.key});
  final SupabaseClient client;
  final String conversationId;
  final Map<String, dynamic> partner;

  @override
  State<ContactInfoPage> createState() => _ContactInfoPageState();
}

class _ContactInfoPageState extends State<ContactInfoPage> {
  bool _muted = false;
  bool _blocked = false;
  bool _loading = true;
  List<Map<String, dynamic>> _media = [];
  List<Map<String, dynamic>> _commonGroups = [];

  String get _myId => widget.client.auth.currentUser!.id;
  String get _partnerName => (widget.partner['display_name'] ?? widget.partner['username'] ?? 'Pengguna').toString();
  String get _partnerId => widget.partner['id'].toString();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final store = ChatStore.forUser(_myId);
    final conversations = await store.conversations();
    final row = conversations.where((c) => c['id'].toString() == widget.conversationId).firstOrNull;
    _muted = row != null && row['muted'] == 1;
    _media = await store.conversationMedia(widget.conversationId);
    try {
      final blocks = await widget.client.from('user_blocks').select('blocked_id').eq('blocker_id', _myId);
      _blocked = List<Map<String, dynamic>>.from(blocks as List).any((b) => b['blocked_id'].toString() == _partnerId);
    } catch (_) {}
    await _loadCommonGroups();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _loadCommonGroups() async {
    try {
      final memberships = await widget.client.from('group_memberships').select('group_id,user_id').eq('user_id', _myId).limit(12);
      final mine = List<Map<String, dynamic>>.from(memberships as List);
      final results = <Map<String, dynamic>>[];
      for (final membership in mine.take(12)) {
        try {
          final roster = await widget.client.rpc('list_group_roster', params: {'p_group': membership['group_id']});
          final members = List<Map<String, dynamic>>.from(roster as List);
          if (members.any((m) => m['user_id'].toString() == _partnerId)) {
            results.add({'group_id': membership['group_id']});
          }
        } catch (_) {}
      }
      if (results.isEmpty) return;
      final ids = results.map((r) => r['group_id'].toString()).toList();
      final groups = await widget.client.from('chat_groups').select('id,name,photo_path').inFilter('id', ids);
      if (mounted) setState(() => _commonGroups = List<Map<String, dynamic>>.from(groups as List));
    } catch (_) {}
  }

  String _avatarUrl(String? path) {
    final url = widget.client.storage.from('avatars').getPublicUrl(path!);
    final version = widget.partner['avatar_updated_at'];
    if (version == null) return url;
    return Uri.parse(url).replace(queryParameters: {'v': version.toString()}).toString();
  }

  Future<void> _toggleMute(bool value) async {
    setState(() => _muted = value);
    await ChatStore.forUser(_myId).setMuted(widget.conversationId, value);
  }

  Future<void> _toggleBlock() async {
    try {
      if (_blocked) {
        await widget.client.from('user_blocks').delete().eq('blocker_id', _myId).eq('blocked_id', _partnerId);
        _toast('Pengguna dibuka blokirnya');
      } else {
        await widget.client.rpc('block_chat_user', params: {'target_user_id': _partnerId});
        _toast('Pengguna diblokir. Pesan baru antara kalian ditolak.');
      }
      setState(() => _blocked = !_blocked);
    } catch (_) {
      _toast('Perubahan blokir gagal. Coba lagi.');
    }
  }

  Future<void> _clearChat() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Bersihkan chat?'),
        content: const Text('Pesan yang tersimpan di perangkat ini akan dihapus.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Bersihkan')),
        ],
      ),
    );
    if (ok != true) return;
    await ChatStore.forUser(_myId).clearConversationMessages(widget.conversationId);
    _toast('Chat dibersihkan');
    await _load();
  }

  Future<void> _report() async {
    final reason = TextEditingController();
    final submitted = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Laporkan pengguna'),
        content: TextField(controller: reason, maxLines: 4, maxLength: 1000, decoration: const InputDecoration(hintText: 'Jelaskan alasan laporan')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Kirim laporan')),
        ],
      ),
    );
    if (submitted != true) {
      reason.dispose();
      return;
    }
    try {
      await widget.client.rpc('report_chat_user', params: {
        'target_user_id': _partnerId,
        'report_reason': reason.text.trim(),
        'target_conversation_id': widget.conversationId,
      });
      _toast('Laporan terkirim. Terima kasih.');
    } catch (_) {
      _toast('Laporan tidak terkirim. Pastikan alasan minimal 3 karakter.');
    } finally {
      reason.dispose();
    }
  }

  void _toast(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final path = widget.partner['avatar_path'] as String?;
    final bio = (widget.partner['bio'] ?? '').toString();
    return Scaffold(
      appBar: AppBar(title: const Text('Info kontak')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              const SizedBox(height: 18),
              Center(
                child: CircleAvatar(
                  radius: 54,
                  backgroundColor: chatGold.withValues(alpha: .2),
                  backgroundImage: path == null ? null : CachedNetworkImageProvider(_avatarUrl(path)),
                  child: path == null ? const Icon(Icons.person, size: 54, color: chatGold) : null,
                ),
              ),
              const SizedBox(height: 12),
              Center(child: Text(_partnerName, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold))),
              Center(child: Text('@${widget.partner['username'] ?? ''}', style: Theme.of(context).textTheme.bodyMedium)),
              if (bio.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 10, 24, 6),
                  child: Text(bio, textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodyMedium),
                ),
              if (_blocked)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Center(
                    child: Chip(
                      avatar: const Icon(Icons.block, size: 16),
                      label: const Text('Diblokir'),
                      backgroundColor: Colors.red.withValues(alpha: .15),
                    ),
                  ),
                ),
              const Divider(height: 26),
              SwitchListTile(
                secondary: Icon(_muted ? Icons.notifications_off_outlined : Icons.notifications_active_outlined),
                title: const Text('Bisukan notifikasi'),
                subtitle: const Text('Notifikasi pesan baru dari kontak ini diredam'),
                value: _muted,
                onChanged: _toggleMute,
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Media'),
                subtitle: Text('${_media.length} berkas'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => MediaGridPage(media: _media, title: _partnerName))),
              ),
              ListTile(
                leading: const Icon(Icons.groups_outlined),
                title: const Text('Grup bersama'),
                subtitle: _commonGroups.isEmpty
                    ? const Text('Tidak ada grup bersama')
                    : Text(_commonGroups.map((g) => g['name']?.toString() ?? 'Grup').join(', '), maxLines: 1, overflow: TextOverflow.ellipsis),
              ),
              const Divider(height: 26),
              ListTile(
                leading: const Icon(Icons.clear_all),
                title: const Text('Bersihkan chat'),
                subtitle: const Text('Hapus pesan yang tersimpan di perangkat ini'),
                onTap: _clearChat,
              ),
              ListTile(
                leading: Icon(_blocked ? Icons.lock_open : Icons.block, color: _blocked ? chatGold : Colors.red),
                title: Text(_blocked ? 'Buka blokir' : 'Blokir', style: TextStyle(color: _blocked ? null : Colors.red)),
                onTap: _toggleBlock,
              ),
              ListTile(
                leading: const Icon(Icons.flag_outlined, color: Colors.red),
                title: const Text('Laporkan', style: TextStyle(color: Colors.red)),
                onTap: _report,
              ),
            ]),
    );
  }
}

/// Local media grid for a conversation.
class MediaGridPage extends StatelessWidget {
  const MediaGridPage({required this.media, required this.title, super.key});
  final List<Map<String, dynamic>> media;
  final String title;

  @override
  Widget build(BuildContext context) {
    final images = media.where((row) => ((row['attachment_mime'] ?? '') as String).toString().startsWith('image/')).toList();
    return Scaffold(
      appBar: AppBar(title: Text('Media • $title')),
      body: images.isEmpty
          ? const Center(child: Text('Belum ada media foto.'))
          : GridView.builder(
              padding: const EdgeInsets.all(8),
              gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount: 3, mainAxisSpacing: 6, crossAxisSpacing: 6),
              itemCount: images.length,
              itemBuilder: (context, index) {
                final row = images[index];
                final local = row['attachment_local_path']?.toString();
                if (local == null || !File(local).existsSync()) {
                  return Container(color: Theme.of(context).colorScheme.surfaceContainerHighest, child: const Icon(Icons.broken_image_outlined));
                }
                return GestureDetector(
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => ImageViewerPage(title: row['attachment_name']?.toString() ?? 'Foto', resolve: () async => local),
                  )),
                  child: Image.file(File(local), fit: BoxFit.cover),
                );
              },
            ),
    );
  }
}

/// Message info: sent, delivered, and read times from the receipts table.
class MessageInfoPage extends StatefulWidget {
  const MessageInfoPage({required this.client, required this.conversationId, required this.partnerName, required this.messageId, super.key});
  final SupabaseClient client;
  final String conversationId;
  final String partnerName;
  final String messageId;

  @override
  State<MessageInfoPage> createState() => _MessageInfoPageState();
}

class _MessageInfoPageState extends State<MessageInfoPage> {
  Map<String, dynamic>? _receipt;
  Map<String, dynamic>? _message;
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final store = ChatStore.forUser(widget.client.auth.currentUser!.id);
    final rows = await store.messages(widget.conversationId);
    _message = rows.where((row) => row['id'].toString() == widget.messageId).firstOrNull;
    try {
      final result = await widget.client.rpc('list_direct_receipts', params: {'p_conversation': widget.conversationId});
      final list = List<Map<String, dynamic>>.from(result as List);
      _receipt = list.where((row) => row['message_id'].toString() == widget.messageId).firstOrNull;
    } catch (_) {
      _receipt = null;
    }
    if (mounted) setState(() => _loaded = true);
  }

  Widget _row(IconData icon, String title, String subtitle, {Color? color}) => ListTile(
        leading: Icon(icon, color: color ?? chatGold),
        title: Text(title),
        subtitle: Text(subtitle, style: Theme.of(context).textTheme.bodySmall),
      );

  @override
  Widget build(BuildContext context) {
    final body = (_message?['body'] ?? '').toString();
    final createdAt = _message?['created_at'];
    final deliveredAt = _receipt?['delivered_at'];
    final readAt = _receipt?['read_at'];
    return Scaffold(
      appBar: AppBar(title: const Text('Info pesan')),
      body: !_loaded
          ? const Center(child: CircularProgressIndicator())
          : ListView(children: [
              Padding(
                padding: const EdgeInsets.all(18),
                child: Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: chatGold.withValues(alpha: .18),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Text(body.isEmpty ? 'Pesan atau lampiran' : body, style: Theme.of(context).textTheme.bodyLarge),
                ),
              ),
              _row(Icons.schedule, 'Dikirim ke server', ChatTime.dayLabel(createdAt) == 'Hari ini' ? 'Hari ini ${ChatTime.clock(createdAt)}' : '${ChatTime.dayLabel(createdAt)} ${ChatTime.clock(createdAt)}'),
              if (deliveredAt != null)
                _row(
                  Icons.done_all,
                  'Tersampaikan ke ${widget.partnerName}',
                  ChatTime.dayLabel(deliveredAt) == 'Hari ini' ? 'Hari ini ${ChatTime.clock(deliveredAt)}' : '${ChatTime.dayLabel(deliveredAt)} ${ChatTime.clock(deliveredAt)}',
                )
              else
                _row(Icons.done_all, 'Tersampaikan ke ${widget.partnerName}', 'Belum diterima perangkat penerima'),
              if (readAt != null)
                _row(
                  Icons.done_all,
                  'Dibaca oleh ${widget.partnerName}',
                  ChatTime.dayLabel(readAt) == 'Hari ini' ? 'Hari ini ${ChatTime.clock(readAt)}' : '${ChatTime.dayLabel(readAt)} ${ChatTime.clock(readAt)}',
                  color: chatBlueTick,
                )
              else
                _row(Icons.visibility_outlined, 'Dibaca oleh ${widget.partnerName}', 'Belum dibaca'),
              if (_receipt == null)
                const Padding(
                  padding: EdgeInsets.all(18),
                  child: Text(
                    'Informasi pengiriman rinci membutuhkan migrasi basis data terbaru (message_receipts). Centang dua tetap berfungsi.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.grey),
                  ),
                ),
            ]),
    );
  }
}

/// Multi-select picker used by "Teruskan": contacts plus groups.
Future<List<Map<String, dynamic>>?> pickForwardTarget(BuildContext context, SupabaseClient client) async {
  final myId = client.auth.currentUser!.id;
  List<Map<String, dynamic>> conversations = [];
  List<Map<String, dynamic>> groups = [];
  try {
    final rows = await client.rpc('list_direct_conversations');
    conversations = List<Map<String, dynamic>>.from(rows as List);
  } catch (_) {}
  try {
    final memberships = await client.from('group_memberships').select('group_id').eq('user_id', myId);
    final ids = List<Map<String, dynamic>>.from(memberships as List).map((m) => m['group_id'].toString()).toList();
    if (ids.isNotEmpty) {
      final rows = await client.from('chat_groups').select('id,name,photo_path').inFilter('id', ids);
      groups = List<Map<String, dynamic>>.from(rows as List);
    }
  } catch (_) {}

  final selected = <Map<String, dynamic>>{};
  final result = await showModalBottomSheet<List<Map<String, dynamic>>>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (sheetContext, setSheet) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * .8,
          child: Column(children: [
            Padding(padding: const EdgeInsets.all(14), child: Text('Teruskan ke', style: Theme.of(sheetContext).textTheme.titleLarge)),
            Expanded(
              child: conversations.isEmpty && groups.isEmpty
                  ? const Center(child: Text('Belum ada chat atau grup untuk dipilih.'))
                  : ListView(children: [
                      if (conversations.isNotEmpty) const Padding(padding: EdgeInsets.fromLTRB(16, 8, 16, 4), child: Text('Chat pribadi', style: TextStyle(fontWeight: FontWeight.bold))),
                      ...conversations.map((row) {
                        final target = {'type': 'direct', 'conversation_id': row['conversation_id'], 'name': row['partner_display_name'] ?? row['partner_username'] ?? 'Pengguna'};
                        return CheckboxListTile(
                          value: selected.any((t) => t['conversation_id'] == target['conversation_id'] && t['type'] == 'direct'),
                          title: Text(target['name'].toString()),
                          subtitle: Text('@${row['partner_username'] ?? ''}'),
                          onChanged: (value) => setSheet(() {
                            value == true ? selected.add(target) : selected.removeWhere((t) => t['conversation_id'] == target['conversation_id'] && t['type'] == 'direct');
                          }),
                        );
                      }),
                      if (groups.isNotEmpty) const Padding(padding: EdgeInsets.fromLTRB(16, 12, 16, 4), child: Text('Grup', style: TextStyle(fontWeight: FontWeight.bold))),
                      ...groups.map((row) {
                        final target = {'type': 'group', 'group_id': row['id'], 'name': row['name']};
                        return CheckboxListTile(
                          value: selected.any((t) => t['group_id'] == target['group_id'] && t['type'] == 'group'),
                          title: Text(target['name'].toString()),
                          onChanged: (value) => setSheet(() {
                            value == true ? selected.add(target) : selected.removeWhere((t) => t['group_id'] == target['group_id'] && t['type'] == 'group');
                          }),
                        );
                      }),
                    ]),
            ),
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: selected.isEmpty ? null : () => Navigator.pop(sheetContext, selected.toList()),
                    child: Text(selected.isEmpty ? 'Pilih chat tujuan' : 'Kirim ke ${selected.length} chat'),
                  ),
                ),
              ),
            ),
          ]),
        ),
      ),
    ),
  );
  return result;
}

/// "Kontak diblokir" page linked from the profile tab.
class BlockedContactsPage extends StatefulWidget {
  const BlockedContactsPage({required this.client, super.key});
  final SupabaseClient client;

  @override
  State<BlockedContactsPage> createState() => _BlockedContactsPageState();
}

class _BlockedContactsPageState extends State<BlockedContactsPage> {
  bool _loading = true;
  List<Map<String, dynamic>> _rows = [];

  String get _myId => widget.client.auth.currentUser!.id;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final blocks = await widget.client.from('user_blocks').select('blocked_id,created_at').eq('blocker_id', _myId);
      final rows = List<Map<String, dynamic>>.from(blocks as List);
      final ids = rows.map((r) => r['blocked_id'].toString()).toList();
      if (ids.isNotEmpty) {
        try {
          final profiles = await widget.client.from('profiles').select('id,username,display_name,avatar_path').inFilter('id', ids);
          final byId = {for (final p in List<Map<String, dynamic>>.from(profiles as List)) p['id'].toString(): p};
          for (final row in rows) {
            row['profile'] = byId[row['blocked_id'].toString()];
          }
        } catch (_) {}
      }
      if (mounted) {
        setState(() {
          _rows = rows;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _unblock(String blockedId) async {
    try {
      await widget.client.from('user_blocks').delete().eq('blocker_id', _myId).eq('blocked_id', blockedId);
      _load();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pengguna belum dapat dibuka blokirnya.')));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Kontak diblokir')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : _rows.isEmpty
                ? const Center(child: Text('Tidak ada kontak yang diblokir.'))
                : ListView(children: [
                    ..._rows.map((row) {
                      final profile = row['profile'] as Map<String, dynamic>?;
                      final blockedId = row['blocked_id'].toString();
                      return ListTile(
                        leading: CircleAvatar(
                          backgroundColor: chatGold.withValues(alpha: .2),
                          child: const Icon(Icons.person, color: chatGold),
                        ),
                        title: Text(profile == null ? blockedId : (profile['display_name'] ?? profile['username'] ?? blockedId).toString()),
                        subtitle: Text(profile == null ? '' : '@${profile['username'] ?? ''}'),
                        trailing: TextButton(onPressed: () => _unblock(blockedId), child: const Text('Buka blokir')),
                      );
                    }),
                  ]),
      );
}
