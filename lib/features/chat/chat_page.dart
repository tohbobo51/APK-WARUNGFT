import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'chat_room.dart';
import 'chat_store.dart';
import 'chat_time.dart';
import 'chat_widgets.dart';
import 'contact_info.dart';
import 'official_bot_page.dart';

class ChatPage extends StatefulWidget {
  const ChatPage({required this.client, required this.onOpenSlots, super.key});
  final SupabaseClient client;
  final VoidCallback onOpenSlots;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> with WidgetsBindingObserver {
  List<Map<String, dynamic>> _conversations = [];
  List<Map<String, dynamic>> _requests = [];
  bool _loading = true;
  bool _searchOpen = false;
  String _searchQuery = '';
  String? _error;
  Timer? _refreshTimer;
  RealtimeChannel? _listChannel;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
    _listChannel = widget.client.channel('direct-chat-list')
      ..onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'direct_messages', callback: (_) => _refresh(silent: true))
      ..onPostgresChanges(event: PostgresChangeEvent.all, schema: 'public', table: 'direct_conversations', callback: (_) => _refresh(silent: true))
      ..subscribe((status, _) {
        if (!mounted) return;
        if (status == RealtimeSubscribeStatus.subscribed) {
          _refreshTimer?.cancel();
          _refreshTimer = null;
        } else if (_refreshTimer == null) {
          _refreshTimer = Timer.periodic(const Duration(seconds: 10), (_) => _refresh(silent: true));
        }
      });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refreshTimer?.cancel();
    if (_listChannel != null) widget.client.removeChannel(_listChannel!);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh(silent: true);
  }

  String get _myId => widget.client.auth.currentUser!.id;

  /// Refreshes conversations and computes the unread badge per conversation
  /// from both the relay (server rows) and the local archive.
  Future<void> _refresh({bool silent = false}) async {
    final store = ChatStore.forUser(_myId);
    try {
      final rows = await widget.client.rpc('list_direct_conversations');
      final parsed = List<Map<String, dynamic>>.from(rows as List);
      final requestRows = await widget.client.rpc('list_direct_requests');
      final requests = List<Map<String, dynamic>>.from(requestRows as List);

      // Server-side pending incoming messages (not yet acknowledged).
      final ids = parsed.map((row) => row['conversation_id'].toString()).toList();
      final Map<String, Set<String>> serverIncoming = {};
      if (ids.isNotEmpty) {
        try {
          final pendingRows = await widget.client
              .from('direct_messages')
              .select('id,conversation_id,sender_id')
              .inFilter('conversation_id', ids)
              .neq('sender_id', _myId);
          for (final row in List<Map<String, dynamic>>.from(pendingRows as List)) {
            serverIncoming.putIfAbsent(row['conversation_id'].toString(), () => {}).add(row['id'].toString());
          }
        } catch (_) {}
      }

      await store.cacheConversations(parsed);
      final unreadByConversation = <String, int>{};
      for (final row in parsed) {
        final conversationId = row['conversation_id'].toString();
        final localIds = await store.unreadConversationIds(conversationId, _myId);
        final merged = {...localIds, ...?serverIncoming[conversationId]};
        unreadByConversation[conversationId] = merged.length;
        await (await store.database).update(
          'conversations',
          {'unread': merged.isEmpty ? 0 : 1, 'unread_count': merged.length},
          where: 'id = ?',
          whereArgs: [conversationId],
        );
      }

      final cached = await store.conversations();
      final local = {for (final row in cached) row['id'].toString(): row};
      for (final row in parsed) {
        final saved = local[row['conversation_id'].toString()];
        row['unread'] = saved?['unread'] ?? 0;
        row['unread_count'] = unreadByConversation[row['conversation_id'].toString()] ?? (saved?['unread_count'] ?? 0);
        row['muted'] = saved?['muted'] ?? 0;
      }
      if (!mounted) return;
      setState(() {
        _conversations = parsed;
        _requests = requests;
        _loading = false;
        _error = null;
      });
    } catch (_) {
      final cached = await store.conversations();
      if (!mounted) return;
      setState(() {
        _conversations = cached;
        _loading = false;
        if (!silent && cached.isEmpty) _error = 'Daftar chat tidak dapat dimuat. Periksa koneksi lalu tarik untuk mencoba lagi.';
      });
    }
  }

  Map<String, dynamic> _partnerFromRow(Map<String, dynamic> row) => {
        'id': row['partner_id'],
        'username': row['partner_username'],
        'display_name': row['partner_display_name'],
        'avatar_path': row['partner_avatar_path'],
        'avatar_updated_at': row['partner_avatar_updated_at'],
        '_conversation_id': row['conversation_id'] ?? row['id'],
      };

  Future<void> _openConversation(Map<String, dynamic> partner) async {
    try {
      final id = await widget.client.rpc('get_or_create_direct_conversation', params: {'target_user_id': partner['id']});
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => DirectChatPage(client: widget.client, conversationId: id.toString(), partner: partner),
      ));
      await _refresh();
    } catch (_) {
      final cachedId = partner['_conversation_id']?.toString();
      if (cachedId != null && mounted) {
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => DirectChatPage(client: widget.client, conversationId: cachedId, partner: partner),
        ));
        await _refresh();
        return;
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Percakapan belum dapat dibuka. Coba lagi.')));
      }
    }
  }

  Future<void> _showRequests() async {
    await _refresh();
    if (!mounted) return;
    if (_requests.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Tidak ada permintaan pesan.')));
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: SizedBox(
          height: 420,
          child: ListView(children: [
            const Padding(padding: EdgeInsets.all(14), child: Text('Permintaan pesan', style: TextStyle(fontWeight: FontWeight.bold))),
            ..._requests.map((r) {
              final path = r['requester_avatar_path'] as String?;
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: chatGold.withValues(alpha: .2),
                  backgroundImage: path == null ? null : CachedNetworkImageProvider(_avatarUrl(path)),
                  child: path == null ? const Icon(Icons.person, color: chatGold) : null,
                ),
                title: Text(r['requester_display_name']?.toString() ?? r['requester_username']?.toString() ?? 'Pengguna'),
                subtitle: Text('@${r['requester_username'] ?? ''}'),
                trailing: Wrap(children: [
                  IconButton(
                    tooltip: 'Tolak',
                    onPressed: () async {
                      await _requestResponse(r, false);
                      if (sheetContext.mounted) Navigator.pop(sheetContext);
                    },
                    icon: const Icon(Icons.close),
                  ),
                  IconButton(
                    tooltip: 'Terima',
                    onPressed: () async {
                      await _requestResponse(r, true);
                      if (sheetContext.mounted) Navigator.pop(sheetContext);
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
  }

  Future<void> _requestResponse(Map<String, dynamic> request, bool accept) async {
    try {
      await widget.client.rpc('respond_direct_request', params: {'target_conversation_id': request['conversation_id'], 'accept_request': accept});
      await _refresh();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Permintaan belum dapat diproses.')));
    }
  }

  Future<void> _openOfficialBot() async {
    String displayName = 'teman';
    try {
      final row = await widget.client.from('profiles').select('display_name').eq('id', _myId).maybeSingle();
      displayName = (row?['display_name'] ?? displayName).toString();
    } catch (_) {}
    if (!mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => OfficialBotPage(displayName: displayName, onOpenSlots: widget.onOpenSlots),
    ));
  }

  Future<void> _searchUsers() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (sheetContext) => _UserSearchSheet(
        onSelect: (partner) {
          Navigator.of(sheetContext).pop();
          _openConversation(partner);
        },
        client: widget.client,
      ),
    );
  }

  Future<void> _conversationActions(Map<String, dynamic> row) async {
    final store = ChatStore.forUser(_myId);
    final conversationId = row['conversation_id'].toString();
    final muted = row['muted'] == 1;
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.info_outline),
            title: const Text('Info kontak'),
            onTap: () => Navigator.pop(sheetContext, 'contact'),
          ),
          ListTile(
            leading: Icon(muted ? Icons.notifications_active : Icons.notifications_off_outlined),
            title: Text(muted ? 'Aktifkan notifikasi' : 'Bisukan'),
            onTap: () => Navigator.pop(sheetContext, 'mute'),
          ),
          ListTile(
            leading: Icon((row['unread_count'] ?? 0) > 0 ? Icons.mark_chat_read_outlined : Icons.mark_chat_unread_outlined),
            title: Text((row['unread_count'] ?? 0) > 0 ? 'Tandai sudah dibaca' : 'Tandai belum dibaca'),
            onTap: () => Navigator.pop(sheetContext, 'unread'),
          ),
        ]),
      ),
    );
    if (action == null) return;
    if (action == 'contact') {
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => ContactInfoPage(client: widget.client, conversationId: conversationId, partner: _partnerFromRow(row)),
      ));
      await _refresh();
      return;
    }
    if (action == 'mute') {
      await store.setMuted(conversationId, !muted);
    } else if (action == 'unread') {
      final currentlyUnread = (row['unread_count'] ?? 0) > 0;
      if (currentlyUnread) {
        await store.setLastRead(conversationId, DateTime.now());
      } else {
        await store.setUnread(conversationId, true);
        await (await store.database).update('conversations', {'unread_count': 1}, where: 'id = ?', whereArgs: [conversationId]);
      }
    }
    await _refresh();
  }

  String _avatarUrl(String? path, [dynamic version]) {
    final url = widget.client.storage.from('avatars').getPublicUrl(path!);
    if (version == null) return url;
    return Uri.parse(url).replace(queryParameters: {'v': version.toString()}).toString();
  }

  String _previewText(Map<String, dynamic> row) {
    final last = (row['last_body'] ?? '').toString();
    if (last.isNotEmpty) return last;
    final attachment = (row['last_attachment_name'] ?? '').toString();
    if (attachment.isNotEmpty) {
      final lower = attachment.toLowerCase();
      if (lower.endsWith('.m4a') || lower.endsWith('.aac') || lower.endsWith('.mp3') || lower.endsWith('.wav')) return 'Pesan suara';
      if (lower.endsWith('.jpg') || lower.endsWith('.jpeg') || lower.endsWith('.png') || lower.endsWith('.webp')) return 'Foto';
      return attachment;
    }
    return 'Mulai percakapan';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(
          title: const Text('Chat'),
          actions: [
            IconButton(
              tooltip: _searchOpen ? 'Tutup pencarian' : 'Cari chat',
              icon: Icon(_searchOpen ? Icons.close : Icons.search),
              onPressed: () => setState(() {
                _searchOpen = !_searchOpen;
                _searchQuery = '';
              }),
            ),
            IconButton(
              tooltip: 'Permintaan pesan',
              icon: Badge(
                label: Text('${_requests.length}'),
                isLabelVisible: _requests.isNotEmpty,
                child: const Icon(Icons.mail_outline),
              ),
              onPressed: _showRequests,
            ),
          ],
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _refresh,
                child: _error != null
                    ? ListView(children: [const SizedBox(height: 100), Center(child: Text(_error!))])
                    : ListView.builder(
                            padding: const EdgeInsets.only(bottom: 12),
                            itemCount: (_searchOpen ? 1 : 0) + 1 + _conversations.where((row) => _matchesSearch(row)).length,
                            itemBuilder: (context, index) {
                              if (_searchOpen && index == 0) {
                                return Padding(
                                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                                  child: TextField(
                                    autofocus: true,
                                    decoration: InputDecoration(
                                      prefixIcon: const Icon(Icons.search),
                                      hintText: 'Cari nama atau pesan',
                                      filled: true,
                                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: BorderSide.none),
                                    ),
                                    onChanged: (value) => setState(() => _searchQuery = value.trim().toLowerCase()),
                                  ),
                                );
                              }
                              final botIndex = _searchOpen ? 1 : 0;
                              if (index == botIndex) return _officialBotTile();
                              final list = _conversations.where((row) => _matchesSearch(row)).toList();
                              final row = list[index - botIndex - 1];
                              return _conversationTile(row);
                            },
                          ),
              ),
        floatingActionButton: FloatingActionButton(
          onPressed: _searchUsers,
          backgroundColor: chatGold,
          foregroundColor: Colors.black,
          tooltip: 'Cari username',
          child: const Icon(Icons.add),
        ),
      );

  Widget _officialBotTile() => ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
        leading: const CircleAvatar(radius: 26, backgroundColor: chatGold, child: Icon(Icons.smart_toy_outlined, color: Colors.black)),
        title: const Row(children: [
          Flexible(child: Text('Bot Asisten Resmi', maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontWeight: FontWeight.w700))),
          SizedBox(width: 5),
          Icon(Icons.verified, size: 16, color: chatGold),
        ]),
        subtitle: const Text('Chat tetap · disematkan · tidak dapat dihapus', maxLines: 1, overflow: TextOverflow.ellipsis),
        trailing: const Row(mainAxisSize: MainAxisSize.min, children: [Icon(Icons.push_pin, size: 17, color: chatGold), SizedBox(width: 8), Icon(Icons.lock_outline, size: 17)]),
        onTap: _openOfficialBot,
      );

  bool _matchesSearch(Map<String, dynamic> row) {
    if (_searchQuery.isEmpty) return true;
    return [row['partner_display_name'], row['partner_username'], row['last_body'], row['last_attachment_name']]
        .any((value) => (value ?? '').toString().toLowerCase().contains(_searchQuery));
  }

  Widget _conversationTile(Map<String, dynamic> row) {
    final path = row['partner_avatar_path'] as String?;
    final unread = (row['unread_count'] ?? 0) is int ? row['unread_count'] as int : 0;
    final muted = row['muted'] == 1;
    final name = (row['partner_display_name'] ?? row['partner_username'] ?? 'Pengguna').toString();
    final lastAt = row['last_message_at'];
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
      leading: GestureDetector(
        onTap: () async {
          if (!mounted) return;
          await Navigator.of(context).push(MaterialPageRoute<void>(
            builder: (_) => ContactInfoPage(client: widget.client, conversationId: row['conversation_id'].toString(), partner: _partnerFromRow(row)),
          ));
          await _refresh();
        },
        child: CircleAvatar(
          radius: 26,
          backgroundColor: chatGold.withValues(alpha: .2),
          backgroundImage: path == null ? null : CachedNetworkImageProvider(_avatarUrl(path, row['partner_avatar_updated_at'])),
          child: path == null ? const Icon(Icons.person, color: chatGold) : null,
        ),
      ),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(_previewText(row), maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: SizedBox(
        width: 74,
        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.end, children: [
          Row(mainAxisSize: MainAxisSize.min, children: [
            if (muted) const Icon(Icons.notifications_off_outlined, size: 14, color: Colors.grey),
            const SizedBox(width: 3),
            Text(ChatTime.clock(lastAt), style: Theme.of(context).textTheme.labelSmall),
          ]),
          const SizedBox(height: 4),
          if (unread > 0)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(color: chatGold, borderRadius: BorderRadius.circular(12)),
              child: Text('$unread', style: const TextStyle(color: Colors.black, fontSize: 12, fontWeight: FontWeight.bold)),
            ),
        ]),
      ),
      onTap: () => _openConversation(_partnerFromRow(row)),
      onLongPress: () => _conversationActions(row),
    );
  }
}

class _UserSearchSheet extends StatefulWidget {
  const _UserSearchSheet({required this.client, required this.onSelect});
  final SupabaseClient client;
  final ValueChanged<Map<String, dynamic>> onSelect;

  @override
  State<_UserSearchSheet> createState() => _UserSearchSheetState();
}

class _UserSearchSheetState extends State<_UserSearchSheet> {
  final _controller = TextEditingController();
  Timer? _debounce;
  List<Map<String, dynamic>> _results = [];
  bool _loading = false;
  String? _error;

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _changed(String value) {
    _debounce?.cancel();
    if (value.trim().length < 2) {
      setState(() {
        _results = [];
        _error = null;
        _loading = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(value.trim()));
  }

  Future<void> _search(String value) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await widget.client.rpc('search_profiles', params: {'search_query': value});
      if (!mounted) return;
      setState(() {
        _results = List<Map<String, dynamic>>.from(rows as List);
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Pencarian gagal. Coba beberapa saat lagi.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
        child: Padding(
          padding: EdgeInsets.fromLTRB(20, 8, 20, MediaQuery.viewInsetsOf(context).bottom + 16),
          child: SizedBox(
            height: MediaQuery.sizeOf(context).height * .72,
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Cari pengguna', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 14),
              TextField(
                controller: _controller,
                autofocus: true,
                autocorrect: false,
                onChanged: _changed,
                decoration: const InputDecoration(prefixText: '@', labelText: 'Username', prefixIcon: Icon(Icons.search)),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: _loading
                    ? const Center(child: CircularProgressIndicator())
                    : _error != null
                        ? Center(child: Text(_error!))
                        : _controller.text.trim().length < 2
                            ? const Center(child: Text('Masukkan minimal 2 karakter username.'))
                            : _results.isEmpty
                                ? const Center(child: Text('Tidak ada pengguna yang cocok.'))
                                : ListView.builder(
                                    itemCount: _results.length,
                                    itemBuilder: (context, index) {
                                      final row = _results[index];
                                      final path = row['avatar_path'] as String?;
                                      return ListTile(
                                        leading: CircleAvatar(
                                          backgroundColor: chatGold.withValues(alpha: .2),
                                          backgroundImage: path == null
                                              ? null
                                              : CachedNetworkImageProvider(
                                                  Uri.parse(widget.client.storage.from('avatars').getPublicUrl(path))
                                                      .replace(queryParameters: {'v': (row['avatar_updated_at'] ?? '').toString()})
                                                      .toString(),
                                                ),
                                          child: path == null ? const Icon(Icons.person) : null,
                                        ),
                                        title: Text((row['display_name'] ?? row['username'] ?? 'Pengguna').toString()),
                                        subtitle: Text('@${row['username']}'),
                                        onTap: () => widget.onSelect(row),
                                      );
                                    },
                                  ),
              ),
            ]),
          ),
        ),
      );
}
