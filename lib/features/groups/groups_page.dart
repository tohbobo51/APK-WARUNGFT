import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../chat/chat_send.dart';
import '../chat/chat_store.dart';
import '../chat/chat_time.dart';
import '../chat/chat_widgets.dart';
import '../chat/contact_info.dart';
import '../slots/session_actions.dart';
import '../slots/session_create_page.dart';
import 'group_info.dart';

const _groupGold = chatGold;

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
            .select('id,group_id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size,created_at')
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
      setState(() {
        _groups = groups;
        _membershipIds = ids;
        _lastGroupMessages = lastMessages;
        _groupUnreadCounts = unreadCounts;
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Daftar grup tidak dapat dimuat: $e';
      });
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
      _toast('Grup berhasil dibuat');
      await _load();
    } catch (e) {
      _toast('Gagal membuat grup: $e');
    }
  }

  /// Accepts the full invite link https://hitungpointv2.vercel.app/g/CODE
  /// or the raw invite code.
  Future<void> _joinByLink() async {
    final controller = TextEditingController();
    final value = await showDialog<String>(context: context, builder: (context) => AlertDialog(
      title: const Text('Gabung lewat tautan'),
      content: TextField(
        controller: controller,
        autocorrect: false,
        maxLines: 2,
        decoration: const InputDecoration(hintText: 'https://hitungpointv2.vercel.app/g/…', labelText: 'Tautan undangan'),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Batal')), FilledButton(onPressed: () => Navigator.pop(context, controller.text.trim()), child: const Text('Gabung'))],
    ));
    if (value == null || value.isEmpty) return;
    var code = value.trim();
    final marker = '/g/';
    if (code.contains(marker)) {
      code = code.substring(code.indexOf(marker) + marker.length);
    }
    code = code.split('?').first.split('#').first.replaceAll('/', '');
    if (!RegExp(r'^[0-9a-fA-F]{64}$').hasMatch(code)) {
      _toast('Tautan undangan tidak valid.');
      return;
    }
    try {
      final result = await widget.client.rpc('join_group_by_invite', params: {'p_token': code});
      _toast(result == 'request' ? 'Permintaan bergabung dikirim; menunggu persetujuan admin.' : 'Berhasil bergabung');
      await _load();
    } catch (e) {
      _toast('Undangan tidak dapat digunakan: $e');
    }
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
      _toast(result == 'request' ? 'Permintaan bergabung dikirim' : 'Berhasil bergabung');
      await _load();
    } catch (e) {
      _toast('Tidak dapat bergabung: $e');
    }
  }

  void _toast(String message) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message))); }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Grup'), actions: [IconButton(tooltip: 'Gabung dengan tautan undangan', onPressed: _joinByLink, icon: const Icon(Icons.link)), IconButton(tooltip: 'Muat ulang', onPressed: _load, icon: const Icon(Icons.refresh))]),
    floatingActionButton: _globalAdmin ? FloatingActionButton.extended(onPressed: _createGroup, icon: const Icon(Icons.add), label: const Text('Buat grup')) : null,
    body: RefreshIndicator(onRefresh: _load, child: _loading ? const Center(child: CircularProgressIndicator()) : _error != null ? ListView(children: [const SizedBox(height: 100), Center(child: Text(_error!, textAlign: TextAlign.center)), Center(child: TextButton(onPressed: _load, child: const Text('Coba lagi')))]) : _groups.isEmpty ? ListView(children: const [SizedBox(height: 120), Center(child: Text('Belum ada grup yang tersedia.'))]) : ListView(padding: const EdgeInsets.all(8), children: [
      ..._groups.map((g) => _groupCard(g)),
    ])),
  );

  String _groupPhotoUrl(String? path) {
    if (path == null) return '';
    return Uri.parse(widget.client.storage.from('avatars').getPublicUrl(path)).toString();
  }

  Widget _groupCard(Map<String, dynamic> group) {
    final id = group['id'].toString();
    final member = _membershipIds.contains(id);
    final visibility = group['visibility'] ?? 'private';
    final last = _lastGroupMessages[id];
    final preview = last == null
        ? (group['description'] ?? 'Belum ada pesan').toString()
        : ((last['body'] ?? '').toString().isNotEmpty ? last['body'].toString() : 'Lampiran: ${last['attachment_name'] ?? 'file'}');
    final unread = _groupUnreadCounts[id] ?? 0;
    final photoPath = group['photo_path'] as String?;
    return Card(
      margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
      child: ListTile(
      leading: CircleAvatar(
        radius: 24,
        backgroundColor: _groupGold.withValues(alpha: .18),
        backgroundImage: photoPath == null ? null : CachedNetworkImageProvider(_groupPhotoUrl(photoPath)),
        child: photoPath == null ? Icon(visibility == 'private' ? Icons.lock_outline : visibility == 'staff' ? Icons.admin_panel_settings_outlined : Icons.groups_outlined, color: _groupGold) : null,
      ),
      title: Text(group['name']?.toString() ?? 'Grup', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text('${member ? (group['chat_locked'] == true ? 'Chat terkunci • ' : '') : ''}$preview', maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: member ? Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        if (last != null) Text(ChatTime.clock(last['created_at']), style: Theme.of(context).textTheme.labelSmall),
        if (unread > 0) Container(
          margin: const EdgeInsets.only(top: 4),
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(color: _groupGold, borderRadius: BorderRadius.circular(12)),
          child: Text('$unread', style: const TextStyle(color: Colors.black, fontSize: 12, fontWeight: FontWeight.bold)),
        ),
      ]) : const Icon(Icons.person_add_alt_1),
      onTap: () => member ? _openGroup(group) : _requestJoin(group),
    ));
  }

  Future<void> _openGroup(Map<String, dynamic> group) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => GroupRoom(client: widget.client, group: group, globalAdmin: _globalAdmin)));
    await _load();
  }
}

/// Public so notifications and App Links can deep-open a group room.
class GroupRoom extends StatefulWidget {
  const GroupRoom({required this.client, required this.group, required this.globalAdmin, super.key});
  final SupabaseClient client;
  final Map<String, dynamic> group;
  final bool globalAdmin;

  @override
  State<GroupRoom> createState() => _GroupRoomState();
}

class _GroupRoomState extends State<GroupRoom> with WidgetsBindingObserver {
  final _message = TextEditingController();
  final _scroll = ScrollController();
  final _keys = <String, GlobalKey>{};
  final _voice = VoicePlayerController();
  final Map<String, String> _signedImageUrls = {};

  PlatformFile? _attachment;
  int? _attachmentSize;
  int _mediaLimitBytes = 20971520;
  bool _sending = false;
  List<Map<String, dynamic>> _messages = [];
  List<Map<String, dynamic>> _members = [];
  Map<String, String> _memberLabels = {};
  Set<String> _pins = {};
  Map<String, Map<String, int>> _reactionCounts = {};
  Set<String> _myReactions = {};
  Map<String, List<Map<String, dynamic>>> _receipts = {};
  bool _busy = true;
  bool _loadingOlder = false;
  bool _hasMoreLocal = true;
  bool _searchOpen = false;
  String _searchQuery = '';
  int _visibleMessageCount = 50;
  String? _loadError;
  String? _replyId;
  String? _replyExcerpt;
  bool _selecting = false;
  final Set<String> _selected = {};
  String? _reactionPickerId;
  String? _highlightId;
  bool _typingIncoming = false;
  bool _recording = false;
  bool _recordingCancelled = false;
  int _recordingSeconds = 0;
  Timer? _recordingTimer;
  Timer? _typingStopTimer;
  Timer? _retryTimer;
  AudioRecorder? _recorder;
  String? _recordingPath;
  RealtimeChannel? _channel;
  RealtimeChannel? _typingChannel;
  Timer? _poll;

  String get _id => widget.group['id'].toString();
  String get _myId => widget.client.auth.currentUser!.id;
  bool get _admin => widget.globalAdmin || const ['owner', 'admin', 'moderator'].contains(widget.group['_member_role']);
  bool get _locked => widget.group['chat_locked'] == true;
  bool get _announcementOnly => widget.group['announcement_only'] == true;
  bool get _canSend => !_locked && (!_announcementOnly || _admin);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
    _message.addListener(_onTypingChanged);
    _retryTimer = Timer.periodic(const Duration(seconds: 12), (_) => _retryPending());
    _load();
    _loadMediaLimit();
    _channel = widget.client.channel('group-chat-$_id')
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'group_messages',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'group_id', value: _id),
        callback: (_) => _load(),
      )
      // Tanpa filter: tabel reaksi tidak menyimpan id grup.
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'group_message_reactions',
        callback: (_) => _load(),
      )
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'message_receipts',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'sender_id', value: _myId),
        callback: (_) => _load(),
      )
      ..subscribe((status, _) {
        if (!mounted) return;
        if (status == RealtimeSubscribeStatus.subscribed) {
          _poll?.cancel();
          _poll = null;
        } else if (_poll == null) {
          _poll = Timer.periodic(const Duration(seconds: 10), (_) => _load());
        }
      });
    _typingChannel = widget.client.channel('typing-g-$_id')
      ..onBroadcast(event: 'typing', callback: (payload) {
        final from = payload['user_id']?.toString();
        if (from == _myId) return;
        if (!mounted) return;
        setState(() => _typingIncoming = payload['typing'] == true);
        _typingStopTimer?.cancel();
        if (payload['typing'] == true) {
          _typingStopTimer = Timer(const Duration(seconds: 4), () {
            if (mounted) setState(() => _typingIncoming = false);
          });
        }
      })
      ..subscribe();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _typingStopTimer?.cancel();
    _retryTimer?.cancel();
    _recordingTimer?.cancel();
    if (_recording) {
      try {
        _recorder?.stop();
      } catch (_) {}
    }
    if (_channel != null) widget.client.removeChannel(_channel!);
    if (_typingChannel != null) widget.client.removeChannel(_typingChannel!);
    _voice.dispose();
    _message.removeListener(_onTypingChanged);
    _message.dispose();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _load();
      _retryPending();
    }
  }

  void _onTypingChanged() {
    if (_message.text.trim().isEmpty) return;
    try {
      _typingChannel?.sendBroadcastMessage(event: 'typing', payload: {'user_id': _myId, 'typing': true});
    } catch (_) {}
  }

  void _broadcastTypingStop() {
    try {
      _typingChannel?.sendBroadcastMessage(event: 'typing', payload: {'user_id': _myId, 'typing': false});
    } catch (_) {}
  }

  Future<void> _loadMediaLimit() async {
    try {
      final limit = await widget.client.rpc('get_group_media_limit');
      if (mounted && limit is num) setState(() => _mediaLimitBytes = limit.toInt());
    } catch (_) {}
  }

  Future<String> _resolveImageUrl(String messageId, String? path) async {
    if (path == null) throw Exception('Tidak ada lampiran');
    final cached = _signedImageUrls[messageId];
    if (cached != null) return cached;
    final url = await widget.client.storage.from('group-attachments').createSignedUrl(path, 3600);
    _signedImageUrls[messageId] = url;
    return url;
  }

  bool _refreshing = false;
  bool _refreshAgain = false;

  Future<void> _load() async {
    if (!mounted) return;
    if (_refreshing) {
      _refreshAgain = true;
      return;
    }
    _refreshing = true;
    try {
      await _loadOnce();
    } finally {
      _refreshing = false;
      if (_refreshAgain) {
        _refreshAgain = false;
        unawaited(_load());
      }
    }
  }

  Future<void> _loadOnce() async {
    final store = ChatStore.forUser(_myId);
    try {
      List<Map<String, dynamic>> remote;
      try {
        final msgRows = await widget.client.from('group_messages').select('id,group_id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size,created_at,message_kind,reply_to,deleted_at,is_forwarded').eq('group_id', _id).order('created_at', ascending: false).limit(100);
        remote = List<Map<String, dynamic>>.from(msgRows as List);
      } catch (_) {
        final msgRows = await widget.client.from('group_messages').select('id,group_id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size,created_at,message_kind').eq('group_id', _id).order('created_at', ascending: false).limit(100);
        remote = List<Map<String, dynamic>>.from(msgRows as List);
      }
      await store.cacheGroupMessages(remote);
      final memberRows = await widget.client.rpc('list_group_roster', params: {'p_group': _id});
      final pinRows = await widget.client.from('group_pins').select('message_id').eq('group_id', _id);
      final members = List<Map<String, dynamic>>.from(memberRows as List);
      await store.markGroupRead(_id, DateTime.now());
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (mounted && (lifecycle == null || lifecycle == AppLifecycleState.resumed) && (ModalRoute.of(context)?.isCurrent ?? true)) {
        try {
          await widget.client.rpc('mark_group_chat_read', params: {'p_group': _id});
        } catch (_) {}
      }
      final local = await store.groupMessagesPage(_id, limit: _visibleMessageCount);
      final labels = <String, String>{for (final member in members) member['user_id'].toString(): (member['display_name'] ?? member['username'] ?? 'Anggota').toString()};
      final ids = local.map((m) => m['id'].toString()).toList();
      final counts = <String, Map<String, int>>{};
      final mine = <String>{};
      final receipts = <String, List<Map<String, dynamic>>>{};
      if (ids.isNotEmpty) {
        try {
          final reactionRows = await widget.client.from('group_message_reactions').select('message_id,user_id,emoji').inFilter('message_id', ids);
          for (final item in List<Map<String, dynamic>>.from(reactionRows as List)) {
            final mid = item['message_id'].toString();
            final emoji = item['emoji'].toString();
            counts.putIfAbsent(mid, () => {})[emoji] = (counts[mid]?[emoji] ?? 0) + 1;
            if (item['user_id']?.toString() == _myId) mine.add('$mid|$emoji');
          }
        } catch (_) {}
        try {
          final receiptRows = await widget.client.rpc('list_group_receipts', params: {'p_group': _id});
          for (final row in List<Map<String, dynamic>>.from(receiptRows as List)) {
            receipts.putIfAbsent(row['message_id'].toString(), () => []).add(row);
          }
        } catch (_) {}
      }
      if (!mounted) return;
      setState(() {
        _messages = local;
        _members = members;
        _memberLabels = labels;
        _hasMoreLocal = local.length >= _visibleMessageCount;
        _pins = List<Map<String, dynamic>>.from(pinRows as List).map((e) => e['message_id'].toString()).toSet();
        _reactionCounts = counts;
        _myReactions = mine;
        _receipts = receipts;
        _busy = false;
        _loadError = null;
      });
    } catch (e) {
      final cached = await store.groupMessagesPage(_id, limit: _visibleMessageCount);
      if (mounted) setState(() {
        _messages = cached;
        _hasMoreLocal = cached.length >= _visibleMessageCount;
        _busy = false;
        _loadError = cached.isEmpty ? '$e' : null;
      });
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
      final older = await ChatStore.forUser(_myId).groupMessagesPage(_id, offset: _messages.length, limit: 50);
      if (!mounted) return;
      setState(() {
        _messages.addAll(older);
        _visibleMessageCount += older.length;
        _hasMoreLocal = older.length == 50;
        _loadingOlder = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  void _toast(String s) { if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s))); }

  Future<void> _pickAttachment() async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      if (!mounted || files.isEmpty) return;
      final file = files.first;
      final size = await file.length();
      if (size == null) {
        _toast('Ukuran file tidak dapat dibaca.');
        return;
      }
      if (size > _mediaLimitBytes) {
        _toast('Ukuran maksimal ${(_mediaLimitBytes / (1024 * 1024)).toStringAsFixed(1)} MB.');
        return;
      }
      setState(() { _attachment = file; _attachmentSize = size; });
    } catch (_) { _toast('Pemilih file tidak dapat dibuka.'); }
  }

  Future<void> _takePhoto() async {
    try {
      final photo = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1080, maxHeight: 1080, imageQuality: 78);
      if (photo == null || !mounted) return;
      final size = await photo.length();
      if (size > _mediaLimitBytes) {
        _toast('Ukuran maksimal ${(_mediaLimitBytes / (1024 * 1024)).toStringAsFixed(1)} MB.');
        return;
      }
      setState(() { _attachment = null; _attachmentSize = null; });
      final bytes = await photo.readAsBytes();
      _sendNow(bytes: bytes, name: p.basename(photo.path));
    } catch (_) { _toast('Kamera tidak dapat dibuka. Periksa izin kamera.'); }
  }

  Future<void> _send() async {
    final text = _message.text.trim();
    if ((text.isEmpty && _attachment == null) || _sending || !_canSend) return;
    final file = _attachment;
    Uint8List? bytes;
    String? name;
    if (file != null) {
      bytes = await file.readAsBytes();
      name = file.name;
    }
    _message.clear();
    _broadcastTypingStop();
    await _sendNow(body: text, bytes: bytes, name: name);
  }

  Future<void> _sendNow({String? body, Uint8List? bytes, String? name, String? replyTo, bool forwarded = false}) async {
    setState(() => _sending = true);
    final effectiveReply = replyTo ?? _replyId;
    try {
      String? safeName;
      var data = bytes;
      String? mime;
      if (data != null && name != null) {
        safeName = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        mime = mimeForName(safeName);
        if (mime.startsWith('image/') && !['.gif', '.heic'].contains(p.extension(safeName).toLowerCase())) {
          final decoded = img.decodeImage(data);
          if (decoded != null) {
            final resized = img.copyResize(decoded, width: decoded.width > 1080 ? 1080 : null, height: decoded.height > 1080 ? 1080 : null);
            data = Uint8List.fromList(img.encodeJpg(resized, quality: 78));
            mime = 'image/jpeg';
            final dot = safeName.lastIndexOf('.');
            safeName = '${dot > 0 ? safeName.substring(0, dot) : safeName}.jpg';
          }
        }
        if (data.length > _mediaLimitBytes) throw const FormatException('File melebihi batas ukuran grup.');
      }
      final sent = await sendGroupMessage(
        widget.client,
        groupId: _id,
        myId: _myId,
        body: body,
        bytes: data,
        name: safeName,
        replyTo: effectiveReply,
        forwarded: forwarded,
      );
      if (sent == null) throw const FormatException('offline');
      setState(() { _attachment = null; _attachmentSize = null; _replyId = null; _replyExcerpt = null; });
      await _load();
    } catch (_) {
      if (bytes != null && name != null) {
        await _queueOffline(body: body ?? '', bytes: bytes, name: name, replyTo: effectiveReply, forwarded: forwarded);
      } else {
        await _queueOffline(body: body ?? '', bytes: null, name: null, replyTo: effectiveReply, forwarded: forwarded);
      }
      await _loadLocalOnly();
      _toast('Belum terkirim. Pesan akan dikirim otomatis saat online.');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _loadLocalOnly() async {
    final rows = await ChatStore.forUser(_myId).groupMessagesPage(_id, limit: _visibleMessageCount);
    if (mounted) setState(() => _messages = rows);
  }

  Future<void> _queueOffline({required String body, Uint8List? bytes, String? name, String? replyTo, bool forwarded = false}) async {
    String? localPath;
    int? size;
    if (bytes != null && name != null) {
      final appDir = await getApplicationSupportDirectory();
      final mediaDir = Directory(p.join(appDir.path, 'chat_media'));
      await mediaDir.create(recursive: true);
      localPath = p.join(mediaDir.path, 'queued_group_${DateTime.now().microsecondsSinceEpoch}_$name');
      await File(localPath).writeAsBytes(bytes, flush: true);
      size = bytes.length;
    }
    await ChatStore.forUser(_myId).enqueuePendingGroup(
      groupId: _id,
      senderId: _myId,
      body: body,
      attachmentLocalPath: localPath,
      attachmentName: name,
      attachmentMime: name == null ? null : mimeForName(name),
      attachmentSize: size,
      replyTo: replyTo,
      forwarded: forwarded,
    );
  }

  Future<void> _retryPending() async {
    final pending = await ChatStore.forUser(_myId).pendingGroup(_id);
    if (pending.isEmpty) return;
    var anySent = false;
    for (final row in pending) {
      final localId = row['id'].toString();
      Uint8List? bytes;
      final local = row['attachment_local_path']?.toString();
      if (local != null && File(local).existsSync()) {
        bytes = await File(local).readAsBytes();
      }
      final sent = await sendGroupMessage(
        widget.client,
        groupId: _id,
        myId: _myId,
        body: row['body']?.toString(),
        bytes: bytes,
        name: row['attachment_name']?.toString(),
        replyTo: await ChatStore.forUser(_myId).pendingGroupReply(localId),
        forwarded: row['is_forwarded'] == 1,
      );
      if (sent != null) {
        await ChatStore.forUser(_myId).deleteMessageRow(localId);
        await ChatStore.forUser(_myId).forgetPendingGroupReply(localId);
        anySent = true;
      }
    }
    if (anySent) {
      await _load();
    } else if (mounted) {
      await _loadLocalOnly();
    }
  }

  // ------------------------------------------------------------------ voice

  Future<void> _startRecording() async {
    try {
      _recorder = _recorder ?? AudioRecorder();
      final hasPermission = await _recorder!.hasPermission();
      if (!hasPermission) {
        _toast('Izin mikrofon diperlukan untuk merekam pesan suara.');
        return;
      }
      final appDir = await getApplicationSupportDirectory();
      final mediaDir = Directory(p.join(appDir.path, 'chat_media'));
      await mediaDir.create(recursive: true);
      _recordingPath = p.join(mediaDir.path, 'voice_${DateTime.now().microsecondsSinceEpoch}.m4a');
      await _recorder!.start(
        const RecordConfig(encoder: AudioEncoder.aacLc, bitRate: 48000, sampleRate: 44100),
        path: _recordingPath!,
      );
      if (!mounted) return;
      setState(() { _recording = true; _recordingCancelled = false; _recordingSeconds = 0; });
      _recordingTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (mounted) setState(() => _recordingSeconds = timer.tick);
      });
    } catch (_) {
      _toast('Perekaman tidak dapat dimulai.');
    }
  }

  Future<void> _finishRecording(bool cancelled) async {
    _recordingTimer?.cancel();
    if (!_recording) return;
    setState(() => _recording = false);
    try {
      final path = await _recorder?.stop();
      if (cancelled || path == null) {
        final file = File(path ?? _recordingPath ?? '');
        if (await file.exists()) await file.delete();
        return;
      }
      if (_recordingSeconds < 1) {
        _toast('Tahan mikrofon lebih lama untuk merekam.');
        final file = File(path);
        if (await file.exists()) await file.delete();
        return;
      }
      final bytes = await File(path).readAsBytes();
      await _sendNow(bytes: bytes, name: p.basename(path));
    } catch (_) {
      _toast('Perekaman gagal. Coba lagi.');
    }
  }

  // ------------------------------------------------------- message actions

  void _enterSelection(String id) {
    setState(() { _selecting = true; _selected..clear()..add(id); _reactionPickerId = id; });
  }

  void _exitSelection() {
    if (mounted) setState(() { _selecting = false; _selected.clear(); _reactionPickerId = null; });
  }

  Map<String, dynamic>? _rowOf(String id) {
    for (final row in _messages) {
      if (row['id'].toString() == id) return row;
    }
    return null;
  }

  String _bodyOf(String id) => _rowOf(id)?['body']?.toString() ?? '';

  Future<void> _selectReaction(String id, String emoji) async {
    setState(() => _reactionPickerId = null);
    await _toggleReaction(id, emoji);
  }

  Future<void> _showMessageInfo(String id) async {
    final row = _rowOf(id);
    if (row == null) return;
    final senderId = row['sender_id']?.toString();
    final sender = senderId == _myId ? 'Anda' : (_memberLabels[senderId] ?? 'Bot / sistem');
    final sentAt = row['created_at'];
    var receipts = _receipts[id] ?? const <Map<String, dynamic>>[];
    if (senderId == _myId) {
      try {
        final rows = await widget.client.rpc('list_group_receipts', params: {'p_group': _id});
        receipts = List<Map<String, dynamic>>.from(rows as List).where((r) => r['message_id'].toString() == id).toList();
      } catch (_) {
        // Tanpa koneksi: pakai data terakhir.
      }
    }
    if (!mounted) return;
    String when(dynamic value) => '${ChatTime.dayLabel(value)}, ${ChatTime.clock(value)}';
    String name(dynamic userId) => _memberLabels[userId?.toString()] ?? 'Anggota';
    final read = receipts.where((r) => r['read_at'] != null).toList();
    final delivered = receipts.where((r) => r['read_at'] == null).toList();
    final seen = receipts.map((r) => r['recipient_id']?.toString()).toSet();
    final waiting = _memberLabels.keys.where((uid) => uid != _myId && !seen.contains(uid)).toList();

    List<Widget> section(String title, IconData icon, Color? color, List<String> lines) => [
          const SizedBox(height: 14),
          Row(children: [Icon(icon, size: 18, color: color), const SizedBox(width: 6), Text(title, style: const TextStyle(fontWeight: FontWeight.w700))]),
          const SizedBox(height: 4),
          if (lines.isEmpty) const Text('Belum ada'),
          for (final line in lines) Padding(padding: const EdgeInsets.only(bottom: 3), child: Text(line)),
        ];

    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Info pesan'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Pengirim: $sender'),
            Text('Dikirim: ${when(sentAt)}'),
            if (senderId == _myId) ...[
              ...section('Dibaca oleh', Icons.done_all, Colors.lightBlue, [for (final r in read) '${name(r['recipient_id'])} · ${when(r['read_at'])}']),
              ...section('Tersampaikan ke', Icons.done_all, null, [
                for (final r in delivered) '${name(r['recipient_id'])}${r['delivered_at'] == null ? '' : ' · ${when(r['delivered_at'])}'}',
              ]),
              ...section('Belum membuka', Icons.done, null, [for (final uid in waiting) name(uid)]),
            ],
          ]),
        ),
        actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Tutup'))],
      ),
    );
  }

  void _startReply(String id) {
    final row = _rowOf(id);
    if (row == null) return;
    setState(() {
      _replyId = id;
      _replyExcerpt = _previewOf(row);
    });
  }

  String _previewOf(Map<String, dynamic> row) {
    final body = row['body']?.toString() ?? '';
    if (body.isNotEmpty) return body;
    final mime = (row['attachment_mime'] ?? '').toString();
    if (mime.startsWith('audio/')) return 'Pesan suara';
    if (mime.startsWith('image/')) return 'Foto';
    if (row['attachment_name'] != null) return 'Lampiran';
    return 'Pesan';
  }

  Future<void> _togglePin(String id) async {
    try {
      await widget.client.rpc('pin_group_message', params: {'p_group': _id, 'p_message': id, 'p_pin': !_pins.contains(id)});
      await _load();
    } catch (e) { _toast('Gagal memperbarui pin: $e'); }
  }

  Future<void> _toggleReaction(String id, String emoji) async {
    try {
      final existing = await widget.client.from('group_message_reactions').select('emoji').eq('message_id', id).eq('user_id', _myId).eq('emoji', emoji);
      if ((existing as List).isEmpty) {
        await widget.client.from('group_message_reactions').insert({'message_id': id, 'user_id': _myId, 'emoji': emoji});
      } else {
        await widget.client.from('group_message_reactions').delete().eq('message_id', id).eq('user_id', _myId).eq('emoji', emoji);
      }
      await _load();
    } catch (_) { _toast('Reaksi tidak dapat dikirim.'); }
  }

  Future<void> _forwardSelected() async {
    final targets = await pickForwardTarget(context, widget.client);
    if (targets == null) return;
    var forwarded = 0;
    for (final target in targets) {
      for (final id in _selected) {
        final row = _rowOf(id);
        if (row == null || row['deleted_at'] != null) continue;
        final body = row['body']?.toString() ?? '';
        Uint8List? bytes;
        final remotePath = row['attachment_path']?.toString();
        if (remotePath != null) {
          try {
            final url = await widget.client.storage.from('group-attachments').createSignedUrl(remotePath, 90);
            final response = await http.get(Uri.parse(url));
            if (response.statusCode >= 200 && response.statusCode < 300) bytes = response.bodyBytes;
          } catch (_) {}
        }
        if (row['attachment_name'] != null && bytes == null) continue;
        if (target['type'] == 'direct') {
          final sent = await sendDirectMessage(widget.client, conversationId: target['conversation_id'].toString(), myId: _myId, body: body, bytes: bytes, name: row['attachment_name']?.toString(), forwarded: true);
          if (sent != null) forwarded++;
        } else {
          final sent = await sendGroupMessage(widget.client, groupId: target['group_id'].toString(), myId: _myId, body: body, bytes: bytes, name: row['attachment_name']?.toString(), forwarded: true);
          if (sent != null) forwarded++;
        }
      }
    }
    _toast(forwarded > 0 ? 'Pesan diteruskan' : 'Pesan tidak dapat diteruskan');
  }

  Future<void> _deleteSelected() async {
    final own = _selected.where((id) => (_rowOf(id)?['sender_id']?.toString()) == _myId).toList();
    final scope = await showDeleteOptionsSheet(context, allowForEveryone: own.isNotEmpty);
    if (scope == null) { _exitSelection(); return; }
    final store = ChatStore.forUser(_myId);
    final now = DateTime.now().toUtc().toIso8601String();
    if (scope == 'everyone') {
      var allOk = true;
      for (final id in own) {
        try {
          await widget.client.rpc('delete_group_message', params: {'p_message': id});
        } catch (_) { allOk = false; }
        await store.updateGroupMessage(id, {'body': null, 'deleted_at': now});
      }
      _toast(allOk ? 'Pesan dihapus untuk semua' : 'Beberapa pesan gagal dihapus (butuh migrasi terbaru).');
    } else {
      for (final id in _selected) {
        await store.updateGroupMessage(id, {'body': null, 'deleted_at': now});
      }
      _toast('Pesan dihapus untuk Anda');
    }
    _exitSelection();
    await _loadLocalOnly();
  }

  MessageMeta _metaFor(Map<String, dynamic> m) {
    final id = m['id'].toString();
    final isBot = m['message_kind'] == 'bot' || m['sender_id'] == null;
    final own = m['sender_id']?.toString() == _myId;
    final pending = m['pending'] == 1;
    final receipts = _receipts[id] ?? const <Map<String, dynamic>>[];
    final readCount = receipts.where((r) => r['read_at'] != null).length;
    final otherMembers = _members.length - 1;
    TickState tick = TickState.sent;
    if (pending) {
      tick = TickState.pending;
    } else if (own && otherMembers > 0) {
      if (readCount >= otherMembers) {
        tick = TickState.read;
      } else if (receipts.isNotEmpty) {
        tick = TickState.delivered;
      } else {
        tick = TickState.sent;
      }
    }
    final replyTo = m['reply_to']?.toString();
    String? quoteSender;
    String? quoteExcerpt;
    if (replyTo != null && replyTo.isNotEmpty) {
      final original = _rowOf(replyTo);
      if (original == null) {
        quoteSender = 'Pesan asli';
        quoteExcerpt = 'Pesan yang dikutip';
      } else {
        final originalId = original['sender_id']?.toString();
        quoteSender = originalId == _myId ? 'Anda' : (_memberLabels[originalId] ?? 'Anggota');
        quoteExcerpt = _previewOf(original);
      }
    }
    return MessageMeta(
      id: id,
      own: own,
      createdAt: m['created_at']?.toString() ?? '',
      senderId: m['sender_id']?.toString(),
      senderName: own ? 'Anda' : (_memberLabels[m['sender_id']?.toString()] ?? 'Anggota'),
      body: m['body']?.toString() ?? '',
      attachmentLocalPath: m['attachment_local_path']?.toString(),
      attachmentPath: m['attachment_path']?.toString(),
      attachmentName: m['attachment_name']?.toString(),
      attachmentMime: m['attachment_mime']?.toString() ?? '',
      attachmentSize: m['attachment_size'] is int ? m['attachment_size'] as int : null,
      edited: false,
      deleted: m['deleted_at'] != null,
      forwarded: m['is_forwarded'] == 1,
      starred: m['starred'] == 1,
      pinned: _pins.contains(id),
      replyTo: replyTo,
      replyQuoteSender: quoteSender,
      replyQuoteExcerpt: quoteExcerpt,
      reactions: _reactionCounts[id] ?? const {},
      myReactions: _myReactions,
      tick: tick,
      bot: isBot,
      pending: pending,
    );
  }

  void _jumpTo(String id) {
    final key = _keys.putIfAbsent(id, () => GlobalKey());
    final context = key.currentContext;
    if (context == null) {
      _toast('Pesan asli tidak ditemukan di layar.');
      return;
    }
    Scrollable.ensureVisible(context, duration: const Duration(milliseconds: 350), alignment: .4);
    setState(() => _highlightId = id);
    Future.delayed(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _highlightId = null);
    });
  }

  Future<void> _openImage(MessageMeta meta) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ImageViewerPage(
        title: meta.attachmentName ?? 'Foto',
        resolve: () => _resolveImageUrl(meta.id, meta.attachmentPath),
      ),
    ));
  }

  Future<void> _saveAttachment(Map<String, dynamic>? message) async {
    if (message == null) return;
    try {
      final path = message['attachment_path'] as String?;
      if (path == null) return;
      final url = await widget.client.storage.from('group-attachments').createSignedUrl(path, 90);
      final response = await http.get(Uri.parse(url));
      if (response.statusCode < 200 || response.statusCode >= 300) throw Exception('Download gagal');
      final filename = (message['attachment_name'] ?? 'lampiran').toString();
      final dot = filename.lastIndexOf('.');
      final appDir = await getApplicationSupportDirectory();
      final downloadName = dot > 0 ? filename : filename;
      final savedPath = p.join(appDir.path, 'downloads', '${DateTime.now().millisecondsSinceEpoch}_$downloadName');
      await Directory(p.dirname(savedPath)).create(recursive: true);
      await File(savedPath).writeAsBytes(response.bodyBytes, flush: true);
      _toast('Lampiran disimpan ke $savedPath');
    } catch (_) { _toast('Lampiran tidak dapat disimpan.'); }
  }

  @override
  Widget build(BuildContext context) {
    final photoPath = widget.group['photo_path'] as String?;
    final filtered = _messages.where((m) => _searchQuery.isEmpty || (m['body'] ?? m['attachment_name'] ?? '').toString().toLowerCase().contains(_searchQuery)).toList();
    final memberCount = _members.isEmpty ? (widget.group['_member_count'] ?? 0) : _members.length;

    final PreferredSizeWidget appBar = _selecting
        ? AppBar(
            leading: IconButton(icon: const Icon(Icons.close), onPressed: _exitSelection),
            title: Text('${_selected.length} dipilih'),
            actions: [
              if (_selected.length == 1)
                IconButton(tooltip: 'Balas', icon: const Icon(Icons.reply), onPressed: () { _startReply(_selected.first); _exitSelection(); }),
              IconButton(tooltip: 'Bintangi', icon: const Icon(Icons.star_border), onPressed: () async {
                final anyUnstarred = _selected.any((sel) => _rowOf(sel)?['starred'] != 1);
                await ChatStore.forUser(_myId).setStarred(_selected.toList(), anyUnstarred);
                await _loadLocalOnly();
                _toast(anyUnstarred ? 'Pesan ditambahkan ke bintang' : 'Bintang dihapus');
                _exitSelection();
              }),
              IconButton(tooltip: 'Teruskan', icon: const Icon(Icons.shortcut), onPressed: () async { await _forwardSelected(); _exitSelection(); }),
              IconButton(tooltip: 'Hapus', icon: const Icon(Icons.delete_outline), onPressed: _deleteSelected),
              PopupMenuButton<String>(
                onSelected: (value) async {
                  final id = _selected.length == 1 ? _selected.first : null;
                  if (value == 'copy') {
                    final bodies = _selected.map(_bodyOf).where((text) => text.isNotEmpty).join('\n');
                    if (bodies.isNotEmpty) copyText(context, bodies);
                    _exitSelection();
                  } else if (value == 'info' && id != null) {
                    _exitSelection();
                    await _showMessageInfo(id);
                  } else if (value == 'pin' && id != null && _admin) {
                    await _togglePin(id);
                    _exitSelection();
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'copy', child: Text('Salin')),
                  if (_selected.length == 1) const PopupMenuItem(value: 'info', child: Text('Info pesan')),
                  if (_admin && _selected.length == 1) const PopupMenuItem(value: 'pin', child: Text('Sematkan / lepas sematan')),
                ],
              ),
            ],
          )
        : AppBar(
            titleSpacing: 0,
            title: Row(children: [
              CircleAvatar(
                radius: 18,
                backgroundColor: _groupGold.withValues(alpha: .18),
                backgroundImage: photoPath == null ? null : CachedNetworkImageProvider(Uri.parse(widget.client.storage.from('avatars').getPublicUrl(photoPath)).toString()),
                child: photoPath == null ? const Icon(Icons.groups_outlined, color: _groupGold, size: 19) : null,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _openInfo,
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(widget.group['name']?.toString() ?? 'Grup', maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                    ChatSubtitle(typing: _typingIncoming, groupSubtitle: '$memberCount anggota • Ketuk untuk info grup'),
                  ]),
                ),
              ),
            ]),
            actions: [
              IconButton(tooltip: _searchOpen ? 'Tutup pencarian' : 'Cari pesan', icon: Icon(_searchOpen ? Icons.close : Icons.search), onPressed: () => setState(() { _searchOpen = !_searchOpen; _searchQuery = ''; })),
              PopupMenuButton<String>(
                onSelected: (value) async {
                  if (value == 'info') await _openInfo();
                  if (value == 'session') {
                    final created = await Navigator.of(context).push<bool>(MaterialPageRoute<bool>(
                      builder: (_) => SessionCreatePage(client: widget.client, groupId: _id, groupName: widget.group['name']?.toString() ?? 'Grup'),
                    ));
                    if (created == true) await _load();
                  }
                  if (value == 'invite' && _admin) {
                    await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => InviteLinkPage(client: widget.client, group: widget.group)));
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'info', child: Text('Info grup')),
                  if (widget.globalAdmin || const ['owner', 'admin'].contains(widget.group['_member_role']))
                    const PopupMenuItem(value: 'session', child: Text('Buat sesi turnamen')),
                  if (_admin) const PopupMenuItem(value: 'invite', child: Text('Tautan undangan')),
                ],
              ),
            ],
          );

    return Scaffold(
      appBar: appBar,
      body: Column(children: [
        if (_searchOpen)
          Padding(padding: const EdgeInsets.fromLTRB(12, 8, 12, 4), child: TextField(autofocus: true, decoration: InputDecoration(prefixIcon: const Icon(Icons.search), hintText: 'Cari dalam grup', filled: true, border: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: BorderSide.none)), onChanged: (v) => setState(() => _searchQuery = v.trim().toLowerCase()))),
        if (_loadError != null)
          MaterialBanner(content: Text('Sebagian data grup tidak dapat dibaca: $_loadError'), actions: [TextButton(onPressed: _load, child: const Text('Coba lagi'))]),
        if (_locked)
          Padding(padding: const EdgeInsets.all(8), child: Row(mainAxisAlignment: MainAxisAlignment.center, children: const [Icon(Icons.lock_outline, size: 16), SizedBox(width: 6), Text('Chat grup sedang dikunci admin')])),
        Expanded(child: _busy ? const Center(child: CircularProgressIndicator()) : filtered.isEmpty ? const Center(child: Text('Belum ada pesan')) : ListView.builder(
          controller: _scroll,
          reverse: true,
          padding: const EdgeInsets.symmetric(vertical: 10),
          itemCount: filtered.length + (_loadingOlder ? 1 : 0),
          itemBuilder: (_, i) {
            if (_loadingOlder && i == filtered.length) return const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator()));
            final row = filtered[i];
            final id = row['id'].toString();
            final beginsDay = i == 0 || !ChatTime.sameLocalDay(filtered[i - 1]['created_at'], row['created_at']);
            return Column(children: [
              if (beginsDay) DateChip(row['created_at']),
              KeyedSubtree(
                key: _keys.putIfAbsent(id, () => GlobalKey()),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  _bubbleFor(_metaFor(row)),
                  if (row['deleted_at'] == null && (row['message_kind'] == 'bot' || row['sender_id'] == null))
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        child: SessionActionBar(key: ValueKey('actions-$id'), client: widget.client, messageId: id, groupId: _id),
                      ),
                    ),
                  if (_reactionPickerId == id)
                    ReactionPicker(own: _metaFor(row).own, onSelected: (emoji) => _selectReaction(id, emoji)),
                ]),
              ),
            ]);
          },
        )),
        if (_attachment != null) ListTile(dense: true, leading: const Icon(Icons.attach_file), title: Text(_attachment!.name, maxLines: 1, overflow: TextOverflow.ellipsis), subtitle: Text('${((_attachmentSize ?? 0) / (1024 * 1024)).toStringAsFixed(1)} MB • batas ${(_mediaLimitBytes / (1024 * 1024)).toStringAsFixed(1)} MB'), trailing: IconButton(onPressed: () => setState(() { _attachment = null; _attachmentSize = null; }), icon: const Icon(Icons.close))),
        if (_replyId != null) _replyBanner(),
        if (_recording) RecordingOverlay(seconds: _recordingSeconds, cancelled: _recordingCancelled, onCancel: () => _finishRecording(true)),
        SafeArea(top: false, child: _recording
            ? const SizedBox(height: 8)
            : ChatInputBar(
                controller: _message,
                onSend: _send,
                onPickAttachment: () { if (_canSend) { _pickAttachment(); } else { _noSend(); } },
                onTakePhoto: () { if (_canSend) { _takePhoto(); } else { _noSend(); } },
                enabled: _canSend,
                sending: _sending,
                hintText: _locked ? 'Chat dikunci' : (_announcementOnly && !_admin) ? 'Hanya admin yang dapat mengirim' : 'Tulis pesan',
                onMicStart: () { if (_canSend) { _startRecording(); } else { _noSend(); } },
                onMicMove: (dx) {
                  final cancelled = dx < -90;
                  if (cancelled != _recordingCancelled) setState(() => _recordingCancelled = cancelled);
                },
                onMicEnd: (cancelled) => _finishRecording(cancelled),
              )),
      ]),
    );
  }

  void _noSend() => _toast(_locked ? 'Chat grup dikunci.' : 'Hanya admin yang dapat mengirim.');

  Future<void> _openInfo() async {
    final updated = await Navigator.of(context).push<Map<String, dynamic>>(MaterialPageRoute(builder: (_) => GroupInfoPage(client: widget.client, group: widget.group, globalAdmin: widget.globalAdmin)));
    if (updated != null) {
      widget.group
        ..['name'] = updated['name']
        ..['description'] = updated['description']
        ..['photo_path'] = updated['photo_path'];
      if (mounted) setState(() {});
      await _load();
    }
  }

  Widget _replyBanner() {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .7),
        borderRadius: const BorderRadius.only(topLeft: Radius.circular(10), topRight: Radius.circular(10)),
      ),
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
      child: Row(children: [
        Container(width: 3, height: 30, color: _groupGold),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Membalas pesan', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: _groupGold.darkenFor(context))),
            Text(_replyExcerpt ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall),
          ]),
        ),
        IconButton(visualDensity: VisualDensity.compact, onPressed: () => setState(() { _replyId = null; _replyExcerpt = null; }), icon: const Icon(Icons.close, size: 18)),
      ]),
    );
  }

  Widget _bubbleFor(MessageMeta meta) {
    return ChatBubble(
      meta: meta,
      selected: _selected.contains(meta.id),
      selecting: _selecting,
      highlighted: _highlightId == meta.id,
      showSenderName: true,
      onTap: () {
        if (_selecting) {
          setState(() {
            if (_selected.contains(meta.id)) {
              _selected.remove(meta.id);
              _reactionPickerId = null;
              if (_selected.isEmpty) _selecting = false;
            } else {
              _selected.add(meta.id);
            }
          });
        }
      },
      onLongPress: () {
        if (meta.pending || meta.deleted) return;
        if (_selecting) {
          setState(() {
            if (_selected.contains(meta.id)) {
              _selected.remove(meta.id);
              _reactionPickerId = null;
            } else {
              _selected.add(meta.id);
              _reactionPickerId = meta.id;
            }
          });
        } else {
          HapticFeedback.mediumImpact();
          _enterSelection(meta.id);
        }
      },
      onReply: () => _startReply(meta.id),
      onImageTap: meta.hasImage ? () => _openImage(meta) : null,
      onAttachmentTap: () => _saveAttachment(_rowOf(meta.id)),
      onQuoteTap: meta.replyTo != null ? () => _jumpTo(meta.replyTo!) : null,
      onReactionToggle: meta.deleted ? (_) {} : (emoji) => _toggleReaction(meta.id, emoji),
      voiceController: _voice,
      voiceUrlResolver: (messageId) => _resolveImageUrl(messageId, _rowOf(messageId)?['attachment_path']?.toString()),
      imageResolver: (messageId, path) => _resolveImageUrl(messageId, path),
    );
  }
}
