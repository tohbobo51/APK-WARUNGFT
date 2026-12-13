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

import 'chat_send.dart';
import 'chat_store.dart';
import 'chat_time.dart';
import 'chat_widgets.dart';
import 'contact_info.dart';

class DirectChatPage extends StatefulWidget {
  const DirectChatPage({required this.client, required this.conversationId, required this.partner, super.key});
  final SupabaseClient client;
  final String conversationId;
  final Map<String, dynamic> partner;

  @override
  State<DirectChatPage> createState() => _DirectChatPageState();
}

class _DirectChatPageState extends State<DirectChatPage> with WidgetsBindingObserver {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  final _keys = <String, GlobalKey>{};
  final _voice = VoicePlayerController();

  List<Map<String, dynamic>> _messages = [];
  Map<String, Map<String, int>> _reactionCounts = {};
  Set<String> _myReactions = {};
  Set<String> _serverIds = {};
  _SelectedChatAttachment? _attachment;
  int? _attachmentSize;
  Map<String, dynamic>? _pinnedRow;
  String? _replyId;
  String? _replyExcerpt;
  bool _selecting = false;
  final Set<String> _selected = {};
  String? _highlightId;
  bool _loading = true;
  bool _sending = false;
  bool _syncing = false;
  bool _loadingOlder = false;
  bool _hasMoreLocal = true;
  bool _openedOnce = false;
  int _visibleMessageCount = 50;
  String _requestStatus = 'accepted';
  bool _incomingRequest = false;
  String _searchQuery = '';
  bool _searchOpen = false;
  bool _typingByPartner = false;
  bool _partnerOnline = false;
  bool _presenceHidden = false;
  bool _recording = false;
  bool _recordingCancelled = false;
  int _recordingSeconds = 0;
  Timer? _recordingTimer;
  Timer? _typingStopTimer;
  Timer? _retryTimer;
  DateTime _lastTypingSent = DateTime.fromMillisecondsSinceEpoch(0);
  String? _recordingPath;
  AudioRecorder? _recorder;
  Timer? _poll;
  RealtimeChannel? _channel;
  RealtimeChannel? _typingChannel;
  RealtimeChannel? _presenceChannel;

  String get _myId => widget.client.auth.currentUser!.id;
  String get _partnerName => (widget.partner['display_name'] ?? widget.partner['username'] ?? 'Pengguna').toString();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scroll.addListener(_onScroll);
    _text.addListener(_onTypingChanged);
    _loadMessages();
    _loadConversationState();
    _loadPresencePreference();
    _loadPinned();
    _retryTimer = Timer.periodic(const Duration(seconds: 12), (_) => _retryPending());

    _channel = widget.client.channel('direct-chat-${widget.conversationId}')
      ..onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'direct_messages',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'conversation_id', value: widget.conversationId),
        callback: (_) => _loadMessages(),
      )
      ..onPostgresChanges(
        event: PostgresChangeEvent.update,
        schema: 'public',
        table: 'message_receipts',
        filter: PostgresChangeFilter(type: PostgresChangeFilterType.eq, column: 'sender_id', value: _myId),
        callback: (_) => _loadReceipts(),
      )
      ..subscribe((status, _) {
        if (!mounted) return;
        if (status == RealtimeSubscribeStatus.subscribed) {
          _poll?.cancel();
          _poll = null;
        } else if (_poll == null) {
          _poll = Timer.periodic(const Duration(seconds: 6), (_) => _loadMessages());
        }
      });

    _typingChannel = widget.client.channel('typing-${widget.conversationId}')
      ..onBroadcast(event: 'typing', callback: (payload) {
        final from = payload['user_id']?.toString();
        if (from == _myId) return;
        if (!mounted) return;
        setState(() => _typingByPartner = payload['typing'] == true);
        _typingStopTimer?.cancel();
        if (payload['typing'] == true) {
          _typingStopTimer = Timer(const Duration(seconds: 4), () {
            if (mounted) setState(() => _typingByPartner = false);
          });
        }
      })
      ..subscribe();

    _presenceChannel = widget.client.channel('presence-${widget.conversationId}', opts: RealtimeChannelConfig(key: _myId))
      ..onPresenceSync((_) {
        final states = _presenceChannel?.presenceState();
        final keys = states is Map ? (states as Map).keys.toList() : const <dynamic>[];
        final others = keys.where((key) => key != _myId);
        if (mounted) setState(() => _partnerOnline = others.isNotEmpty);
      })
      ..subscribe((status, _) async {
        if (status == RealtimeSubscribeStatus.subscribed && !_presenceHidden) {
          try {
            await _presenceChannel?.track({'user_id': _myId, 'online_at': DateTime.now().toUtc().toIso8601String()});
          } catch (_) {}
        }
      });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _poll?.cancel();
    _typingStopTimer?.cancel();
    _retryTimer?.cancel();
    _recordingTimer?.cancel();
    if (_channel != null) widget.client.removeChannel(_channel!);
    if (_typingChannel != null) widget.client.removeChannel(_typingChannel!);
    if (_presenceChannel != null) {
      try {
        _presenceChannel!.untrack();
      } catch (_) {}
      widget.client.removeChannel(_presenceChannel!);
    }
    _voice.dispose();
    _text.removeListener(_onTypingChanged);
    _text.dispose();
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    if (_recording) {
      _recordingTimer?.cancel();
      try {
        _recorder?.stop();
      } catch (_) {}
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadMessages();
      _retryPending();
    }
  }

  Future<void> _loadPresencePreference() async {
    try {
      final row = await widget.client.from('profiles').select('presence_hidden').eq('id', _myId).maybeSingle();
      if (mounted && row != null) setState(() => _presenceHidden = row['presence_hidden'] == true);
    } catch (_) {
      // Column not migrated yet: keep showing presence.
    }
  }

  Future<void> _loadConversationState() async {
    try {
      final row = await widget.client.from('direct_conversations').select('request_status,requester_id').eq('id', widget.conversationId).single();
      if (mounted) {
        setState(() {
          _requestStatus = row['request_status']?.toString() ?? 'accepted';
          _incomingRequest = row['requester_id']?.toString() != _myId;
        });
      }
    } catch (_) {}
  }

  Future<void> _respondToRequest(bool accept) async {
    try {
      await widget.client.rpc('respond_direct_request', params: {'target_conversation_id': widget.conversationId, 'accept_request': accept});
      if (!mounted) return;
      setState(() => _requestStatus = accept ? 'accepted' : 'rejected');
      if (!accept && mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Permintaan belum dapat diproses.')));
    }
  }

  Future<void> _loadReceipts() async {
    try {
      final rows = await widget.client.rpc('list_direct_receipts', params: {'p_conversation': widget.conversationId});
      final list = List<Map<String, dynamic>>.from(rows as List);
      final readIds = <String>[];
      for (final row in list) {
        if (row['read_at'] != null) readIds.add(row['message_id'].toString());
      }
      await ChatStore.forUser(_myId).setReadState(readIds, 2);
    } catch (_) {
      // Read receipts need the latest migration; grey ticks still work.
    }
  }

  Future<void> _loadMessages() async {
    if (_syncing) return;
    _syncing = true;
    final store = ChatStore.forUser(_myId);
    try {
      List<Map<String, dynamic>> incoming;
      try {
        final rows = await widget.client
            .from('direct_messages')
            .select('id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size,created_at,reply_to,edited_at,deleted_at,is_forwarded')
            .eq('conversation_id', widget.conversationId)
            .order('created_at', ascending: false)
            .limit(100);
        incoming = List<Map<String, dynamic>>.from(rows);
      } catch (_) {
        // Older server schema without is_forwarded readable.
        final rows = await widget.client
            .from('direct_messages')
            .select('id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size,created_at,reply_to,edited_at,deleted_at')
            .eq('conversation_id', widget.conversationId)
            .order('created_at', ascending: false)
            .limit(100);
        incoming = List<Map<String, dynamic>>.from(rows);
      }
      _serverIds = incoming.map((m) => m['id'].toString()).toSet();
      final ids = incoming.map((m) => m['id'].toString()).toList();
      final counts = <String, Map<String, int>>{};
      final mine = <String>{};
      if (ids.isNotEmpty) {
        try {
          final reactionRows = await widget.client.from('direct_message_reactions').select('message_id,user_id,emoji').inFilter('message_id', ids);
          for (final item in List<Map<String, dynamic>>.from(reactionRows as List)) {
            final mid = item['message_id'].toString();
            final emoji = item['emoji'].toString();
            counts.putIfAbsent(mid, () => {})[emoji] = (counts[mid]?[emoji] ?? 0) + 1;
            if (item['user_id']?.toString() == _myId) mine.add('$mid|$emoji');
          }
        } catch (_) {}
      }
      await store.cacheMessages(widget.conversationId, incoming);
      for (final message in incoming) {
        if (message['sender_id'] == _myId) continue;
        final id = message['id'].toString();
        final remotePath = message['attachment_path']?.toString();
        if (remotePath != null) {
          try {
            final dir = await getApplicationSupportDirectory();
            final mediaDir = Directory(p.join(dir.path, 'chat_media'));
            await mediaDir.create(recursive: true);
            final ext = p.extension((message['attachment_name'] ?? '').toString());
            final localPath = p.join(mediaDir.path, '$id$ext');
            if (!await File(localPath).exists()) {
              final signedUrl = await widget.client.storage.from('chat-attachments').createSignedUrl(remotePath, 90);
              final response = await http.get(Uri.parse(signedUrl));
              if (response.statusCode < 200 || response.statusCode >= 300) continue;
              await File(localPath).writeAsBytes(response.bodyBytes, flush: true);
            }
            await store.setLocalAttachment(id, localPath);
            try {
              await widget.client.storage.from('chat-attachments').remove([remotePath]);
            } catch (_) {}
          } catch (_) {
            continue; // Try again on the next sync; keep the relay copy.
          }
        }
        try {
          await widget.client.rpc('ack_direct_message', params: {'message_id': id});
          await store.markDelivered(id);
        } catch (_) {}
      }
      await _loadReceipts();
      final localRows = await store.messagesPage(widget.conversationId, limit: _visibleMessageCount);
      final promoted = await _reconcileDelivered(store, localRows);
      for (final row in localRows) {
        if (promoted.contains(row['id'].toString())) row['read_state'] = 1;
      }
      if (!mounted) return;
      setState(() {
        _messages = localRows;
        _hasMoreLocal = localRows.length >= _visibleMessageCount;
        _reactionCounts = counts;
        _myReactions = mine;
        _loading = false;
      });
      if (!_openedOnce) {
        _openedOnce = true;
        await _markOpened(store);
      }
    } catch (_) {
      final cached = await store.messagesPage(widget.conversationId, limit: _visibleMessageCount);
      if (mounted) {
        setState(() {
          _messages = cached;
          _hasMoreLocal = cached.length >= _visibleMessageCount;
          _loading = false;
        });
      }
    } finally {
      _syncing = false;
    }
  }

  /// Own messages that vanished from the relay were acknowledged (or expired):
  /// promote them to the grey double tick without downgrading blue ones.
  Future<List<String>> _reconcileDelivered(ChatStore store, List<Map<String, dynamic>> rows) async {
    final candidates = <String>[];
    for (final row in rows) {
      final id = row['id'].toString();
      if (row['sender_id']?.toString() != _myId) continue;
      if (row['pending'] == 1 || (row['read_state'] ?? 0) is int && (row['read_state'] as int) >= 1) continue;
      if (row['deleted_at'] != null) continue;
      if (!_serverIds.contains(id)) candidates.add(id);
    }
    if (candidates.isNotEmpty) await store.markDeliveredMany(candidates);
    return candidates;
  }

  /// Mark the conversation read only once the chat screen is actually opened.
  Future<void> _markOpened(ChatStore store) async {
    await store.setLastRead(widget.conversationId, DateTime.now());
    final partnerIds = _messages.where((row) => row['sender_id']?.toString() != _myId).map((row) => row['id'].toString()).toList();
    if (partnerIds.isEmpty) return;
    try {
      await widget.client.rpc('mark_direct_chat_read', params: {'p_conversation': widget.conversationId, 'p_messages': partnerIds});
    } catch (_) {
      // Requires the receipts migration; ignore until it is applied.
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients || _messages.isEmpty || !_hasMoreLocal || _loadingOlder) return;
    final position = _scroll.position;
    if (position.pixels >= position.maxScrollExtent - 100) _loadOlder();
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasMoreLocal || _messages.isEmpty) return;
    setState(() => _loadingOlder = true);
    try {
      final older = await ChatStore.forUser(_myId).messagesPage(widget.conversationId, offset: _messages.length, limit: 50);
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

  // ---------------------------------------------------------------- compose

  Future<void> _pickFile() async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      if (!mounted || files.isEmpty) return;
      final file = files.first;
      final size = await file.length();
      if (size == null) {
        _toast('Ukuran file tidak dapat dibaca.');
        return;
      }
      if (size > 10 * 1024 * 1024) {
        _toast('Ukuran lampiran maksimal 10 MB.');
        return;
      }
      setState(() {
        _attachment = _SelectedChatAttachment(name: file.name, readBytes: file.readAsBytes);
        _attachmentSize = size;
      });
    } catch (_) {
      _toast('Pemilih file tidak dapat dibuka.');
    }
  }

  Future<void> _takePhoto() async {
    try {
      final photo = await ImagePicker().pickImage(source: ImageSource.camera, maxWidth: 1080, maxHeight: 1080, imageQuality: 78);
      if (photo == null || !mounted) return;
      final size = await photo.length();
      if (size > 10 * 1024 * 1024) {
        _toast('Ukuran foto maksimal 10 MB.');
        return;
      }
      setState(() {
        _attachment = _SelectedChatAttachment(name: p.basename(photo.path), readBytes: photo.readAsBytes);
        _attachmentSize = size;
      });
    } catch (_) {
      _toast('Kamera tidak dapat dibuka. Periksa izin kamera.');
    }
  }

  String _mimeFor(String name) => mimeForName(name);


  Future<void> _send() async {
    final body = _text.text.trim();
    final file = _attachment;
    if (_sending || (body.isEmpty && file == null) || _requestStatus == 'rejected' || (_requestStatus == 'pending' && (_incomingRequest || _messages.isNotEmpty))) return;
    setState(() => _sending = true);
    try {
      Uint8List? bytes;
      String? name;
      if (file != null) {
        bytes = await file.readBytes();
        name = file.name;
      }
      final ok = await _deliver(
        body: body,
        bytes: bytes,
        name: name,
        replyTo: _replyId,
      );
      if (ok) {
        _text.clear();
        _broadcastTyping(false);
        setState(() {
          _attachment = null;
          _attachmentSize = null;
          _replyId = null;
          _replyExcerpt = null;
        });
        await _loadMessages();
      } else {
        await _queueOffline(body: body, bytes: bytes, name: name);
        _text.clear();
        setState(() {
          _attachment = null;
          _attachmentSize = null;
          _replyId = null;
          _replyExcerpt = null;
        });
        await _loadLocalOnly();
        _toast('Belum terkirim. Pesan akan dikirim otomatis saat online.');
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _loadLocalOnly() async {
    final rows = await ChatStore.forUser(_myId).messagesPage(widget.conversationId, limit: _visibleMessageCount);
    if (mounted) setState(() => _messages = rows);
  }

  Future<bool> _deliver({
    required String body,
    Uint8List? bytes,
    String? name,
    String? replyTo,
    bool forwarded = false,
    bool suppressReply = false,
  }) async {
    String? uploadedPath;
    String? localAttachmentPath;
    String? attachmentName;
    int? uploadedSize;
    try {
      String? mime;
      if (bytes != null && name != null) {
        var safeName = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        var data = bytes;
        if (data.length > 10 * 1024 * 1024) throw const FormatException('Ukuran lampiran maksimal 10 MB.');
        mime = _mimeFor(safeName);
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
        if (data.length > 10 * 1024 * 1024) throw const FormatException('Lampiran setelah diproses melebihi 10 MB.');
        uploadedSize = data.length;
        final appDir = await getApplicationSupportDirectory();
        final mediaDir = Directory(p.join(appDir.path, 'chat_media'));
        await mediaDir.create(recursive: true);
        localAttachmentPath = p.join(mediaDir.path, 'sent_${DateTime.now().microsecondsSinceEpoch}_$safeName');
        await File(localAttachmentPath).writeAsBytes(data, flush: true);
        uploadedPath = '${widget.conversationId}/${DateTime.now().microsecondsSinceEpoch}_$safeName';
        await widget.client.storage.from('chat-attachments').uploadBinary(uploadedPath, data, fileOptions: FileOptions(contentType: mime, upsert: false));
        attachmentName = safeName;
      }
      final inserted = await widget.client.from('direct_messages').insert({
        'conversation_id': widget.conversationId,
        'sender_id': _myId,
        'body': body.isEmpty ? null : body,
        if (!suppressReply && replyTo != null && !replyTo.startsWith('local-')) 'reply_to': replyTo,
        'is_forwarded': forwarded,
        if (attachmentName != null) ...{
          'attachment_path': uploadedPath,
          'attachment_name': attachmentName,
          'attachment_mime': mime,
          'attachment_size': uploadedSize,
        },
      }).select('id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size,created_at,reply_to,edited_at,deleted_at').single();
      await ChatStore.forUser(_myId).saveOwnMessage({...Map<String, dynamic>.from(inserted), 'conversation_id': widget.conversationId, 'attachment_local_path': localAttachmentPath, 'is_forwarded': forwarded ? 1 : 0});
      return true;
    } catch (_) {
      if (uploadedPath != null) {
        try {
          await widget.client.storage.from('chat-attachments').remove([uploadedPath]);
        } catch (_) {}
      }
      return false;
    }
  }

  /// Failed sends become queued rows with pending=1 (clock icon) and are
  /// retried automatically every 12 seconds and whenever the app resumes.
  Future<void> _queueOffline({required String body, Uint8List? bytes, String? name, String? replyTo}) async {
    String? localPath;
    int? size;
    if (bytes != null && name != null) {
      final appDir = await getApplicationSupportDirectory();
      final mediaDir = Directory(p.join(appDir.path, 'chat_media'));
      await mediaDir.create(recursive: true);
      localPath = p.join(mediaDir.path, 'queued_${DateTime.now().microsecondsSinceEpoch}_$name');
      await File(localPath).writeAsBytes(bytes, flush: true);
      size = bytes.length;
    }
    await ChatStore.forUser(_myId).enqueuePendingDirect(
      conversationId: widget.conversationId,
      senderId: _myId,
      body: body,
      attachmentLocalPath: localPath,
      attachmentName: name,
      attachmentMime: name == null ? null : _mimeFor(name),
      attachmentSize: size,
      replyTo: replyTo,
    );
  }

  Future<void> _retryPending() async {
    final pending = await ChatStore.forUser(_myId).pendingDirect(widget.conversationId);
    if (pending.isEmpty) return;
    var anySent = false;
    for (final row in pending) {
      final id = row['id'].toString();
      Uint8List? bytes;
      final local = row['attachment_local_path']?.toString();
      if (local != null && File(local).existsSync()) {
        bytes = await File(local).readAsBytes();
      }
      final ok = await _deliver(
        body: row['body']?.toString() ?? '',
        bytes: bytes,
        name: row['attachment_name']?.toString(),
        replyTo: row['reply_to']?.toString(),
      );
      if (ok) {
        await ChatStore.forUser(_myId).deleteMessageRow(id);
        anySent = true;
      }
    }
    if (anySent) {
      await _loadMessages();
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
      setState(() {
        _recording = true;
        _recordingCancelled = false;
        _recordingSeconds = 0;
      });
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
      final ok = await _deliver(
        body: '',
        bytes: bytes,
        name: p.basename(path),
        replyTo: _replyId,
      );
      if (ok) {
        setState(() {
          _replyId = null;
          _replyExcerpt = null;
        });
        await _loadMessages();
      } else {
        await _queueOffline(body: '', bytes: bytes, name: p.basename(path), replyTo: _replyId);
        await _loadLocalOnly();
        _toast('Belum terkirim. Pesan suara akan dikirim saat online.');
      }
    } catch (_) {
      _toast('Perekaman gagal. Coba lagi.');
    }
  }

  void _onTypingChanged() {
    if (_text.text.trim().isNotEmpty) _broadcastTyping(true);
  }

  void _broadcastTyping(bool typing) {
    if (_presenceHidden) return;
    final now = DateTime.now();
    if (typing && now.difference(_lastTypingSent).inMilliseconds < 1500) return;
    if (!typing && now.difference(_lastTypingSent).inMilliseconds < 700) return;
    _lastTypingSent = now;
    try {
      _typingChannel?.sendBroadcastMessage(event: 'typing', payload: {'user_id': _myId, 'typing': typing});
    } catch (_) {}
  }

  // ------------------------------------------------------- message actions

  void _enterSelection(String id) {
    setState(() {
      _selecting = true;
      _selected
        ..clear()
        ..add(id);
    });
    _openActionSheetFor(id);
  }

  Future<void> _openActionSheetFor(String id) async {
    if (_messages.isEmpty) {
      _exitSelection();
      return;
    }
    final row = _metaRow(id);
    if (row == null) {
      _exitSelection();
      return;
    }
    final meta = _metaFor(row);
    final result = await showMessageActionsSheet(
      context,
      own: meta.own,
      hasText: _selected.any((sel) => (_bodyOf(sel)).isNotEmpty),
      canPin: _selected.length == 1,
      canEdit: _selected.length == 1 && (_bodyOf(id).isNotEmpty),
    );
    if (result == null) {
      if (_selected.length == 1) _exitSelection();
      return;
    }
    if (result.emoji != null) {
      await _toggleReaction(id, result.emoji!);
      _exitSelection();
      return;
    }
    switch (result.action) {
      case MessageSheetAction.reply:
        _startReply(id);
        _exitSelection();
        break;
      case MessageSheetAction.star:
        await _starSelected();
        _exitSelection();
        break;
      case MessageSheetAction.copy:
        final bodies = _selected.map(_bodyOf).where((text) => text.isNotEmpty).join('\n');
        if (bodies.isNotEmpty) copyText(context, bodies);
        _exitSelection();
        break;
      case MessageSheetAction.pin:
        await _pinMessage(id);
        _exitSelection();
        break;
      case MessageSheetAction.edit:
        await _editMessage(id);
        _exitSelection();
        break;
      case MessageSheetAction.info:
        _exitSelection();
        if (!mounted) return;
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => MessageInfoPage(client: widget.client, conversationId: widget.conversationId, partnerName: _partnerName, messageId: id),
        ));
        break;
      case MessageSheetAction.forward:
        await _forwardSelected();
        _exitSelection();
        break;
      case MessageSheetAction.delete:
        await _deleteSelected();
        break;
      case null:
        _exitSelection();
    }
  }

  void _exitSelection() {
    if (mounted) setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _startReply(String id) {
    final row = _messages.firstWhere((m) => m['id'].toString() == id, orElse: () => _messages.first);
    setState(() {
      _replyId = id;
      _replyExcerpt = _previewOf(row);
    });
    _broadcastTyping(true);
  }

  Future<void> _starSelected() async {
    final anyUnstarred = _selected.any((id) => _metaRow(id)?['starred'] != 1);
    await ChatStore.forUser(_myId).setStarred(_selected.toList(), anyUnstarred);
    await _loadLocalOnly();
    _toast(anyUnstarred ? 'Pesan ditambahkan ke bintang' : 'Bintang dihapus');
  }

  Future<void> _pinMessage(String id) async {
    final store = ChatStore.forUser(_myId);
    final currently = await store.pinnedMessage(widget.conversationId);
    final already = currently != null && currently['id'].toString() == id;
    await store.setPinned(widget.conversationId, id, !already);
    await _loadPinned();
    await _loadLocalOnly();
    _toast(already ? 'Sematan dilepas' : 'Pesan disematkan');
  }

  Future<void> _loadPinned() async {
    final row = await ChatStore.forUser(_myId).pinnedMessage(widget.conversationId);
    if (mounted) setState(() => _pinnedRow = row);
  }

  Future<void> _editMessage(String id) async {
    final row = _metaRow(id);
    if (row == null) return;
    final controller = TextEditingController(text: row['body']?.toString() ?? '');
    final value = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Edit pesan'),
        content: TextField(controller: controller, maxLength: 10000, maxLines: 4, autofocus: true),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Batal')),
          FilledButton(onPressed: () => Navigator.pop(c, controller.text.trim()), child: const Text('Simpan')),
        ],
      ),
    );
    controller.dispose();
    if (value == null || value.isEmpty) return;
    try {
      await widget.client.rpc('edit_direct_message', params: {'target_message_id': id, 'new_body': value});
      await ChatStore.forUser(_myId).updateMessage(id, {'body': value, 'edited_at': DateTime.now().toUtc().toIso8601String()});
      await _loadMessages();
    } catch (_) {
      _toast('Pesan tidak dapat diedit.');
    }
  }

  Future<void> _deleteSelected() async {
    final own = _selected.where((id) => (_metaRow(id)?['sender_id']?.toString()) == _myId).toList();
    final others = _selected.where((id) => !own.contains(id)).toList();
    final scope = await showDeleteOptionsSheet(context, allowForEveryone: own.isNotEmpty);
    if (scope == null) {
      _exitSelection();
      return;
    }
    final store = ChatStore.forUser(_myId);
    final now = DateTime.now().toUtc().toIso8601String();
    if (scope == 'me') {
      final ids = [...own, ...others];
      for (final id in ids) {
        await store.updateMessage(id, {
          'body': null,
          'deleted_at': now,
          'attachment_path': null,
          'attachment_local_path': null,
          'attachment_name': null,
          'attachment_mime': null,
          'attachment_size': null,
        });
      }
      _toast('Pesan dihapus untuk Anda');
    } else {
      for (final id in own) {
        try {
          await widget.client.rpc('delete_direct_message', params: {'target_message_id': id});
        } catch (_) {}
        await store.updateMessage(id, {
          'body': null,
          'deleted_at': now,
          'attachment_path': null,
          'attachment_local_path': null,
          'attachment_name': null,
          'attachment_mime': null,
          'attachment_size': null,
        });
      }
      _toast('Pesan dihapus untuk semua');
    }
    _exitSelection();
    await _loadLocalOnly();
  }

  Future<void> _forwardSelected() async {
    final targets = await pickForwardTarget(context, widget.client);
    if (targets == null) return;
    final metas = _selected.map((id) => _metaRow(id)).whereType<Map<String, dynamic>>().toList();
    var forwarded = 0;
    for (final target in targets) {
      for (final row in metas) {
        if (row['deleted_at'] != null) continue;
        final body = row['body']?.toString() ?? '';
        Uint8List? bytes;
        String? name;
        final local = row['attachment_local_path']?.toString();
        if (row['attachment_name'] != null && local != null && File(local).existsSync()) {
          bytes = await File(local).readAsBytes();
          name = row['attachment_name'].toString();
        }
        if (target['type'] == 'direct') {
          final sent = await sendDirectMessage(
            widget.client,
            conversationId: target['conversation_id'].toString(),
            myId: _myId,
            body: body,
            bytes: bytes,
            name: name,
            forwarded: true,
          );
          if (sent != null) forwarded++;
        } else {
          final sent = await sendGroupMessage(
            widget.client,
            groupId: target['group_id'].toString(),
            myId: _myId,
            body: body,
            bytes: bytes,
            name: name,
            forwarded: true,
          );
          if (sent != null) forwarded++;
        }
      }
    }
    _toast(forwarded > 0 ? 'Pesan diteruskan' : 'Pesan tidak dapat diteruskan');
  }

  Future<void> _toggleReaction(String id, String emoji) async {
    try {
      final existing = await widget.client.from('direct_message_reactions').select('emoji').eq('message_id', id).eq('user_id', _myId).eq('emoji', emoji);
      if ((existing as List).isEmpty) {
        await widget.client.from('direct_message_reactions').insert({'message_id': id, 'user_id': _myId, 'emoji': emoji});
      } else {
        await widget.client.from('direct_message_reactions').delete().eq('message_id', id).eq('user_id', _myId).eq('emoji', emoji);
      }
      await _loadMessages();
    } catch (_) {
      _toast('Reaksi tidak dapat dikirim.');
    }
  }

  // ----------------------------------------------------------------- view

  Map<String, dynamic>? _metaRow(String id) {
    for (final row in _messages) {
      if (row['id'].toString() == id) return row;
    }
    return null;
  }

  String _bodyOf(String id) => _metaRow(id)?['body']?.toString() ?? '';

  String _previewOf(Map<String, dynamic> row) {
    final body = row['body']?.toString() ?? '';
    if (body.isNotEmpty) return body;
    final name = row['attachment_name']?.toString() ?? '';
    if (name.isNotEmpty) return 'Lampiran';
    return 'Pesan';
  }

  MessageMeta _metaFor(Map<String, dynamic> row) {
    final id = row['id'].toString();
    final own = row['sender_id']?.toString() == _myId;
    final pending = row['pending'] == 1;
    final readState = row['read_state'] is int ? row['read_state'] as int : 0;
    TickState tick = TickState.sent;
    if (pending) {
      tick = TickState.pending;
    } else if (readState >= 2) {
      tick = TickState.read;
    } else if (readState == 1) {
      tick = TickState.delivered;
    } else if (!_serverIds.contains(id) && !own) {
      tick = TickState.sent;
    } else if (!_serverIds.contains(id)) {
      tick = TickState.delivered;
    } else {
      tick = TickState.sent;
    }
    final replyTo = row['reply_to']?.toString();
    String? quoteSender;
    String? quoteExcerpt;
    if (replyTo != null && replyTo.isNotEmpty) {
      final original = _metaRow(replyTo);
      quoteSender = original == null ? 'Pesan asli' : (original['sender_id']?.toString() == _myId ? 'Anda' : _partnerName);
      quoteExcerpt = original == null ? 'Pesan yang dikutip' : _previewOf(original);
    }
    return MessageMeta(
      id: id,
      own: own,
      createdAt: row['created_at']?.toString() ?? '',
      senderId: row['sender_id']?.toString(),
      senderName: own ? 'Anda' : _partnerName,
      body: row['body']?.toString() ?? '',
      attachmentLocalPath: row['attachment_local_path']?.toString(),
      attachmentPath: row['attachment_path']?.toString(),
      attachmentName: row['attachment_name']?.toString(),
      attachmentMime: row['attachment_mime']?.toString() ?? '',
      attachmentSize: row['attachment_size'] is int ? row['attachment_size'] as int : null,
      edited: row['edited_at'] != null,
      deleted: row['deleted_at'] != null,
      forwarded: row['is_forwarded'] == 1,
      starred: row['starred'] == 1,
      pinned: row['pinned'] == 1,
      replyTo: replyTo,
      replyQuoteSender: quoteSender,
      replyQuoteExcerpt: quoteExcerpt,
      reactions: _reactionCounts[id] ?? const {},
      myReactions: _myReactions,
      tick: tick,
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

  void _toast(String message) {
    if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message), duration: const Duration(seconds: 2)));
  }

  Future<void> _openImage(MessageMeta meta) async {
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => ImageViewerPage(
        title: meta.attachmentName ?? 'Foto',
        resolve: () async {
          final local = meta.attachmentLocalPath;
          if (local != null && File(local).existsSync()) return local;
          throw Exception('Berkas lokal tidak tersedia');
        },
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final avatarPath = widget.partner['avatar_path'] as String?;
    final filtered = _messages.where((m) => _searchQuery.isEmpty || (m['body'] ?? m['attachment_name'] ?? '').toString().toLowerCase().contains(_searchQuery)).toList();

    final PreferredSizeWidget appBar = _selecting
        ? AppBar(
            leading: IconButton(icon: const Icon(Icons.close), onPressed: _exitSelection),
            title: Text('${_selected.length} dipilih'),
            actions: [
              if (_selected.length == 1)
                IconButton(
                  tooltip: 'Balas',
                  icon: const Icon(Icons.reply),
                  onPressed: () {
                    _startReply(_selected.first);
                    _exitSelection();
                  },
                ),
              IconButton(tooltip: 'Bintangi', icon: const Icon(Icons.star_border), onPressed: _starSelected),
              IconButton(
                tooltip: 'Teruskan',
                icon: const Icon(Icons.shortcut),
                onPressed: () async {
                  await _forwardSelected();
                  _exitSelection();
                },
              ),
              IconButton(
                tooltip: 'Hapus',
                icon: const Icon(Icons.delete_outline),
                onPressed: _deleteSelected,
              ),
              PopupMenuButton<String>(
                onSelected: (value) async {
                  final id = _selected.length == 1 ? _selected.first : null;
                  if (value == 'copy') {
                    final bodies = _selected.map(_bodyOf).where((text) => text.isNotEmpty).join('\n');
                    if (bodies.isNotEmpty) copyText(context, bodies);
                    _exitSelection();
                  } else if (value == 'info' && id != null) {
                    _exitSelection();
                    await Navigator.of(context).push(MaterialPageRoute<void>(
                      builder: (_) => MessageInfoPage(client: widget.client, conversationId: widget.conversationId, partnerName: _partnerName, messageId: id),
                    ));
                  } else if (value == 'edit' && id != null) {
                    await _editMessage(id);
                    _exitSelection();
                  }
                },
                itemBuilder: (_) => [
                  const PopupMenuItem(value: 'copy', child: Text('Salin')),
                  if (_selected.length == 1) const PopupMenuItem(value: 'info', child: Text('Info pesan')),
                  if (_selected.length == 1) const PopupMenuItem(value: 'edit', child: Text('Edit')),
                ],
              ),
            ],
          )
        : AppBar(
            titleSpacing: 0,
            title: Row(children: [
              GestureDetector(
                onTap: () async {
                  await Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => ContactInfoPage(client: widget.client, conversationId: widget.conversationId, partner: widget.partner),
                  ));
                  await _loadConversationState();
                },
                child: CircleAvatar(
                  radius: 18,
                  backgroundColor: chatGold.withValues(alpha: .2),
                  backgroundImage: avatarPath == null
                      ? null
                      : CachedNetworkImageProvider(
                          Uri.parse(widget.client.storage.from('avatars').getPublicUrl(avatarPath))
                              .replace(queryParameters: {'v': (widget.partner['avatar_updated_at'] ?? '').toString()})
                              .toString(),
                        ),
                  child: avatarPath == null ? const Icon(Icons.person, size: 20) : null,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(
                    builder: (_) => ContactInfoPage(client: widget.client, conversationId: widget.conversationId, partner: widget.partner),
                  )),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(_partnerName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                    ChatSubtitle(typing: _typingByPartner, online: _partnerOnline, fallback: '@${widget.partner['username'] ?? ''}'),
                  ]),
                ),
              ),
            ]),
            actions: [
              IconButton(
                tooltip: _searchOpen ? 'Tutup pencarian' : 'Cari pesan',
                icon: Icon(_searchOpen ? Icons.close : Icons.search),
                onPressed: () => setState(() {
                  _searchOpen = !_searchOpen;
                  _searchQuery = '';
                }),
              ),
              PopupMenuButton<String>(
                onSelected: _headerAction,
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'contact', child: Text('Info kontak')),
                  PopupMenuItem(value: 'search', child: Text('Cari pesan')),
                  PopupMenuItem(value: 'clear', child: Text('Bersihkan chat')),
                  PopupMenuItem(value: 'report', child: Text('Laporkan pengguna')),
                  PopupMenuItem(value: 'block', child: Text('Blokir pengguna')),
                ],
              ),
            ],
          );

    return Scaffold(
      appBar: appBar,
      body: Column(children: [
        if (_searchOpen)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            child: TextField(
              autofocus: true,
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.search),
                hintText: 'Cari dalam percakapan',
                filled: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(26), borderSide: BorderSide.none),
              ),
              onChanged: (v) => setState(() => _searchQuery = v.trim().toLowerCase()),
            ),
          ),
        if (_requestStatus == 'pending' && _incomingRequest)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Row(children: [
              const Expanded(child: Text('Permintaan pesan menunggu persetujuan Anda')),
              TextButton(onPressed: () => _respondToRequest(false), child: const Text('Tolak')),
              FilledButton(onPressed: () => _respondToRequest(true), child: const Text('Terima')),
            ]),
          ),
        if (_requestStatus == 'pending' && !_incomingRequest) const Padding(padding: EdgeInsets.all(8), child: Text('Pesan awal terkirim; menunggu persetujuan.')),
        if (_requestStatus == 'rejected') const Padding(padding: EdgeInsets.all(8), child: Text('Permintaan pesan ditolak.')),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : filtered.isEmpty
                  ? const Center(child: Text('Belum ada pesan. Mulai percakapan sekarang.'))
                  : ListView.builder(
                      controller: _scroll,
                      reverse: true,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      itemCount: filtered.length,
                      itemBuilder: (_, index) {
                        final row = filtered[index];
                        final id = row['id'].toString();
                        final beginsDay = index == 0 || !ChatTime.sameLocalDay(filtered[index - 1]['created_at'], row['created_at']);
                        return Column(children: [
                          if (beginsDay) DateChip(row['created_at']),
                          KeyedSubtree(
                            key: _keys.putIfAbsent(id, () => GlobalKey()),
                            child: _bubbleFor(_metaFor(row)),
                          ),
                        ]);
                      },
                    ),
        ),
        if (_pinnedRow != null) _pinnedBanner(),
        if (_replyId != null) _replyBanner(),
        if (_attachment != null)
          ListTile(
            dense: true,
            leading: const Icon(Icons.attach_file),
            title: Text(_attachment!.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${((_attachmentSize ?? 0) / (1024 * 1024)).toStringAsFixed(1)} MB'),
            trailing: IconButton(
              onPressed: () => setState(() {
                _attachment = null;
                _attachmentSize = null;
              }),
              icon: const Icon(Icons.close),
            ),
          ),
        if (_recording) RecordingOverlay(seconds: _recordingSeconds, cancelled: _recordingCancelled, onCancel: () => _finishRecording(true)),
        SafeArea(
          top: false,
          child: _recording
              ? const SizedBox(height: 8)
              : ChatInputBar(
                  controller: _text,
                  onSend: _send,
                  onPickAttachment: _pickFile,
                  onTakePhoto: _takePhoto,
                  enabled: _requestStatus == 'accepted' || (_requestStatus == 'pending' && !_incomingRequest && _messages.isEmpty),
                  sending: _sending,
                  hintText: _requestStatus == 'pending' && _incomingRequest ? 'Menunggu persetujuan' : 'Tulis pesan',
                  onMicStart: () {
                    _broadcastTyping(true);
                    _startRecording();
                  },
                  onMicMove: (dx) {
                    final cancelled = dx < -90;
                    if (cancelled != _recordingCancelled) setState(() => _recordingCancelled = cancelled);
                  },
                  onMicEnd: (cancelled) {
                    _broadcastTyping(false);
                    _finishRecording(cancelled);
                  },
                ),
        ),
      ]),
    );
  }

  Widget _pinnedBanner() {
    final row = _pinnedRow!;
    return GestureDetector(
      onTap: () => _jumpTo(row['id'].toString()),
      child: Container(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: .6),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(children: [
          const Icon(Icons.push_pin, size: 16, color: chatGold),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _previewOf(row),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () async {
              await ChatStore.forUser(_myId).setPinned(widget.conversationId, row['id'].toString(), false);
              await _loadPinned();
            },
            icon: const Icon(Icons.close, size: 16),
          ),
        ]),
      ),
    );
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
        Container(width: 3, height: 30, color: chatGold),
        const SizedBox(width: 8),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Membalas $_partnerName', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: chatGold.darkenFor(context))),
            Text(_replyExcerpt ?? '', maxLines: 1, overflow: TextOverflow.ellipsis, style: Theme.of(context).textTheme.labelSmall),
          ]),
        ),
        IconButton(
          visualDensity: VisualDensity.compact,
          onPressed: () => setState(() {
            _replyId = null;
            _replyExcerpt = null;
          }),
          icon: const Icon(Icons.close, size: 18),
        ),
      ]),
    );
  }

  Widget _bubbleFor(MessageMeta meta) {
    return ChatBubble(
      meta: meta,
      selected: _selected.contains(meta.id),
      selecting: _selecting,
      highlighted: _highlightId == meta.id,
      showSenderName: false,
      onTap: () {
        if (_selecting) {
          setState(() {
            if (_selected.contains(meta.id)) {
              _selected.remove(meta.id);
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
            } else {
              _selected.add(meta.id);
            }
          });
        } else {
          HapticFeedback.mediumImpact();
          _enterSelection(meta.id);
        }
      },
      onReply: () => _startReply(meta.id),
      onImageTap: meta.hasImage ? () => _openImage(meta) : null,
      onAttachmentTap: () => _saveAttachment(_metaRow(meta.id)),
      onQuoteTap: meta.replyTo != null ? () => _jumpTo(meta.replyTo!) : null,
      onReactionToggle: meta.deleted ? (_) {} : (emoji) => _toggleReaction(meta.id, emoji),
      voiceController: _voice,
      voiceUrlResolver: (messageId) async {
        final row = _metaRow(messageId);
        final local = row?['attachment_local_path']?.toString();
        if (local != null && File(local).existsSync()) return File(local).uri.toString();
        throw Exception('Audio belum tersedia');
      },
    );
  }

  Future<void> _saveAttachment(Map<String, dynamic>? message) async {
    if (message == null) return;
    try {
      Uint8List bytes;
      final localPath = message['attachment_local_path'] as String?;
      if (localPath != null && File(localPath).existsSync()) {
        bytes = await File(localPath).readAsBytes();
      } else {
        final path = message['attachment_path'] as String;
        final signedUrl = await widget.client.storage.from('chat-attachments').createSignedUrl(path, 90);
        final response = await http.get(Uri.parse(signedUrl));
        if (response.statusCode < 200 || response.statusCode >= 300) throw Exception('Download gagal');
        bytes = response.bodyBytes;
      }
      final filename = (message['attachment_name'] ?? 'lampiran').toString();
      final dot = filename.lastIndexOf('.');
      final appDir = await getApplicationSupportDirectory();
      final downloadName = dot > 0 ? filename : filename;
      final savedPath = p.join(appDir.path, 'downloads', '${DateTime.now().millisecondsSinceEpoch}_$downloadName');
      await Directory(p.dirname(savedPath)).create(recursive: true);
      await File(savedPath).writeAsBytes(bytes, flush: true);
      _toast('Lampiran disimpan ke $savedPath');
    } catch (_) {
      _toast('Lampiran tidak dapat disimpan.');
    }
  }

  Future<void> _headerAction(String action) async {
    switch (action) {
      case 'contact':
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ContactInfoPage(client: widget.client, conversationId: widget.conversationId, partner: widget.partner),
        ));
        await _loadConversationState();
        break;
      case 'search':
        setState(() {
          _searchOpen = true;
          _searchQuery = '';
        });
        break;
      case 'clear':
        final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Bersihkan chat?'),
            content: const Text('Pesan yang tersimpan di perangkat ini akan dihapus. Pesan yang belum Anda terima tetap berada di server hingga diunduh.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Batal')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Bersihkan')),
            ],
          ),
        );
        if (ok == true) {
          await ChatStore.forUser(_myId).clearConversationMessages(widget.conversationId);
          await _loadLocalOnly();
          _toast('Chat dibersihkan');
        }
        break;
      case 'report':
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
            'target_user_id': widget.partner['id'],
            'report_reason': reason.text.trim(),
            'target_conversation_id': widget.conversationId,
          });
          _toast('Laporan terkirim. Terima kasih telah membantu menjaga komunitas.');
        } catch (_) {
          _toast('Laporan tidak terkirim. Pastikan alasan minimal 3 karakter.');
        } finally {
          reason.dispose();
        }
        break;
      case 'block':
        try {
          await widget.client.rpc('block_chat_user', params: {'target_user_id': widget.partner['id']});
          _toast('Pengguna diblokir. Pesan baru antara kalian ditolak.');
        } catch (_) {
          _toast('Pengguna belum dapat diblokir. Coba lagi.');
        }
        break;
    }
  }
}

class _SelectedChatAttachment {
  const _SelectedChatAttachment({required this.name, required this.readBytes});
  final String name;
  final Future<Uint8List> Function() readBytes;
}
