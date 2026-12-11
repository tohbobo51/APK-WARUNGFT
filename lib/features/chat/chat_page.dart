import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:file_saver/file_saver.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

const _chatGold = Color(0xFFD9A441);

class ChatPage extends StatefulWidget {
  const ChatPage({required this.client, super.key});
  final SupabaseClient client;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  List<Map<String, dynamic>> _conversations = [];
  bool _loading = true;
  String? _error;
  Timer? _refreshTimer;

  @override
  void initState() {
    super.initState();
    _refresh();
    _refreshTimer = Timer.periodic(const Duration(seconds: 8), (_) => _refresh(silent: true));
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  Future<void> _refresh({bool silent = false}) async {
    try {
      final rows = await widget.client.rpc('list_direct_conversations');
      if (!mounted) return;
      setState(() {
        _conversations = List<Map<String, dynamic>>.from(rows as List);
        _loading = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (!silent) _error = 'Daftar chat tidak dapat dimuat. Periksa koneksi lalu tarik untuk mencoba lagi.';
      });
    }
  }

  Future<void> _openConversation(Map<String, dynamic> partner) async {
    try {
      final id = await widget.client.rpc('get_or_create_direct_conversation', params: {
        'target_user_id': partner['id'],
      });
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => DirectChatPage(
          client: widget.client,
          conversationId: id.toString(),
          partner: partner,
        ),
      ));
      await _refresh();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Percakapan belum dapat dibuka. Coba lagi.')),
        );
      }
    }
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

  String _avatarUrl(String? path) => widget.client.storage.from('avatars').getPublicUrl(path!);

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Chat')),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : RefreshIndicator(
                onRefresh: _refresh,
                child: _error != null
                    ? ListView(children: [const SizedBox(height: 100), Center(child: Text(_error!))])
                    : _conversations.isEmpty
                        ? ListView(children: const [
                            SizedBox(height: 120),
                            Icon(Icons.chat_bubble_outline, size: 54, color: _chatGold),
                            SizedBox(height: 14),
                            Center(child: Text('Belum ada percakapan. Ketuk + untuk mencari username.')),
                          ])
                        : ListView.separated(
                            itemCount: _conversations.length,
                            separatorBuilder: (_, __) => const Divider(height: 1, indent: 76),
                            itemBuilder: (context, index) {
                              final row = _conversations[index];
                              final path = row['partner_avatar_path'] as String?;
                              final last = (row['last_body'] ?? '').toString();
                              final attachment = (row['last_attachment_name'] ?? '').toString();
                              final preview = last.isNotEmpty ? last : (attachment.isNotEmpty ? 'Lampiran: $attachment' : 'Mulai percakapan');
                              return ListTile(
                                leading: CircleAvatar(
                                  backgroundColor: _chatGold.withValues(alpha: .2),
                                  backgroundImage: path == null ? null : NetworkImage(_avatarUrl(path)),
                                  child: path == null ? const Icon(Icons.person, color: _chatGold) : null,
                                ),
                                title: Text((row['partner_display_name'] ?? row['partner_username'] ?? 'Pengguna').toString()),
                                subtitle: Text('@${row['partner_username'] ?? ''} · $preview', maxLines: 1, overflow: TextOverflow.ellipsis),
                                onTap: () => _openConversation({
                                  'id': row['partner_id'],
                                  'username': row['partner_username'],
                                  'display_name': row['partner_display_name'],
                                  'avatar_path': row['partner_avatar_path'],
                                }),
                              );
                            },
                          ),
              ),
        floatingActionButton: FloatingActionButton(
          onPressed: _searchUsers,
          backgroundColor: _chatGold,
          foregroundColor: Colors.black,
          tooltip: 'Cari username',
          child: const Icon(Icons.add),
        ),
      );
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
      setState(() { _results = []; _error = null; _loading = false; });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 300), () => _search(value.trim()));
  }

  Future<void> _search(String value) async {
    setState(() { _loading = true; _error = null; });
    try {
      final rows = await widget.client.rpc('search_profiles', params: {'search_query': value});
      if (!mounted) return;
      setState(() {
        _results = List<Map<String, dynamic>>.from(rows as List);
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() { _loading = false; _error = 'Pencarian gagal. Coba beberapa saat lagi.'; });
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
                                          backgroundImage: path == null ? null : NetworkImage(widget.client.storage.from('avatars').getPublicUrl(path)),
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

class DirectChatPage extends StatefulWidget {
  const DirectChatPage({required this.client, required this.conversationId, required this.partner, super.key});
  final SupabaseClient client;
  final String conversationId;
  final Map<String, dynamic> partner;

  @override
  State<DirectChatPage> createState() => _DirectChatPageState();
}

class _DirectChatPageState extends State<DirectChatPage> {
  final _text = TextEditingController();
  final _scroll = ScrollController();
  List<Map<String, dynamic>> _messages = [];
  PlatformFile? _attachment;
  int? _attachmentSize;
  bool _loading = true;
  bool _sending = false;
  Timer? _poll;
  RealtimeChannel? _channel;

  @override
  void initState() {
    super.initState();
    _loadMessages();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) => _loadMessages());
    _channel = widget.client.channel('direct-chat-${widget.conversationId}')
      .onPostgresChanges(
        event: PostgresChangeEvent.all,
        schema: 'public',
        table: 'direct_messages',
        filter: PostgresChangeFilter(
          type: PostgresChangeFilterType.eq,
          column: 'conversation_id',
          value: widget.conversationId,
        ),
        callback: (_) => _loadMessages(),
      )
      .subscribe();
  }

  @override
  void dispose() {
    _poll?.cancel();
    if (_channel != null) widget.client.removeChannel(_channel!);
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadMessages() async {
    try {
      final rows = await widget.client.from('direct_messages')
          .select('id,sender_id,body,attachment_path,attachment_name,attachment_mime,attachment_size,created_at')
          .eq('conversation_id', widget.conversationId)
          .order('created_at', ascending: false)
          .limit(100);
      if (!mounted) return;
      setState(() { _messages = List<Map<String, dynamic>>.from(rows); _loading = false; });
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _pickFile() async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.any);
      if (!mounted || files.isEmpty) return;
      final file = files.first;
      final size = await file.length();
      if (!mounted) return;
      if (size == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Ukuran file tidak dapat dibaca.')));
        return;
      }
      if (size > 20 * 1024 * 1024) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Ukuran lampiran maksimal 20 MB.')));
        return;
      }
      setState(() { _attachment = file; _attachmentSize = size; });
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Pemilih file tidak dapat dibuka.')));
    }
  }

  String _mimeFor(String name) {
    switch (name.toLowerCase().split('.').last) {
      case 'jpg': case 'jpeg': return 'image/jpeg';
      case 'png': return 'image/png';
      case 'webp': return 'image/webp';
      case 'gif': return 'image/gif';
      case 'heic': return 'image/heic';
      case 'pdf': return 'application/pdf';
      case 'txt': return 'text/plain';
      case 'zip': return 'application/zip';
      case 'docx': return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'xlsx': return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
      case 'pptx': return 'application/vnd.openxmlformats-officedocument.presentationml.presentation';
      default: return 'application/octet-stream';
    }
  }

  Future<void> _send() async {
    final body = _text.text.trim();
    final file = _attachment;
    if (_sending || (body.isEmpty && file == null)) return;
    setState(() => _sending = true);
    String? uploadedPath;
    int? uploadedSize;
    try {
      String? mime;
      if (file != null) {
        final bytes = await file.readAsBytes();
        if (bytes.length > 20 * 1024 * 1024) throw const FormatException('Ukuran lampiran maksimal 20 MB.');
        uploadedSize = bytes.length;
        final safeName = file.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        mime = _mimeFor(safeName);
        uploadedPath = '${widget.conversationId}/${DateTime.now().microsecondsSinceEpoch}_$safeName';
        await widget.client.storage.from('chat-attachments').uploadBinary(
          uploadedPath,
          bytes,
          fileOptions: FileOptions(contentType: mime, upsert: false),
        );
      }
      await widget.client.from('direct_messages').insert({
        'conversation_id': widget.conversationId,
        'sender_id': widget.client.auth.currentUser!.id,
        'body': body.isEmpty ? null : body,
        if (file != null) ...{
          'attachment_path': uploadedPath,
          'attachment_name': file.name,
          'attachment_mime': mime,
          'attachment_size': uploadedSize,
        },
      });
      if (!mounted) return;
      _text.clear();
      setState(() { _attachment = null; _attachmentSize = null; });
      await _loadMessages();
    } catch (e) {
      if (uploadedPath != null) {
        try { await widget.client.storage.from('chat-attachments').remove([uploadedPath]); } catch (_) {}
      }
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Pesan gagal dikirim. Periksa koneksi, hak akses, dan batas file.')),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _saveAttachment(Map<String, dynamic> message) async {
    try {
      final path = message['attachment_path'] as String;
      final signedUrl = await widget.client.storage.from('chat-attachments').createSignedUrl(path, 90);
      final response = await http.get(Uri.parse(signedUrl));
      if (response.statusCode < 200 || response.statusCode >= 300) throw Exception('Download gagal');
      final filename = (message['attachment_name'] ?? 'lampiran').toString();
      final dot = filename.lastIndexOf('.');
      final baseName = dot > 0 ? filename.substring(0, dot) : filename;
      final extension = dot > 0 ? filename.substring(dot + 1) : '';
      await FileSaver.instance.saveFile(
        name: baseName,
        bytes: Uint8List.fromList(response.bodyBytes),
        fileExtension: extension,
        mimeType: MimeType.other,
        customMimeType: (message['attachment_mime'] ?? 'application/octet-stream').toString(),
      );
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Lampiran disimpan ke perangkat.')));
    } catch (_) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Lampiran tidak dapat disimpan. Coba lagi.')));
    }
  }

  String _clock(dynamic value) {
    final date = DateTime.tryParse(value?.toString() ?? '')?.toLocal();
    if (date == null) return '';
    return '${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }

  Widget _message(Map<String, dynamic> message) {
    final own = message['sender_id'] == widget.client.auth.currentUser?.id;
    final body = (message['body'] ?? '').toString();
    final path = message['attachment_path'] as String?;
    final mime = (message['attachment_mime'] ?? '').toString();
    final name = (message['attachment_name'] ?? 'Lampiran').toString();
    return Align(
      alignment: own ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 310),
        margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 10),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: own ? _chatGold.withValues(alpha: .24) : Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          if (path != null) ...[
            if (mime.startsWith('image/'))
              FutureBuilder<String>(
                future: widget.client.storage.from('chat-attachments').createSignedUrl(path, 90),
                builder: (context, snapshot) => snapshot.hasData
                    ? ClipRRect(borderRadius: BorderRadius.circular(10), child: Image.network(
                        snapshot.data!, width: 220, height: 180, fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) => const Icon(Icons.broken_image_outlined, size: 42),
                      ))
                    : const SizedBox(width: 220, height: 70, child: Center(child: CircularProgressIndicator())),
              )
            else
              Row(children: [const Icon(Icons.insert_drive_file_outlined), const SizedBox(width: 8), Expanded(child: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis))]),
            TextButton.icon(
              onPressed: () => _saveAttachment(message),
              icon: const Icon(Icons.download, size: 18),
              label: const Text('Simpan ke perangkat'),
            ),
          ],
          if (body.isNotEmpty) Text(body),
          Align(alignment: Alignment.centerRight, child: Text(_clock(message['created_at']), style: Theme.of(context).textTheme.labelSmall)),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final partnerName = (widget.partner['display_name'] ?? widget.partner['username'] ?? 'Pengguna').toString();
    final avatarPath = widget.partner['avatar_path'] as String?;
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          CircleAvatar(
            radius: 18,
            backgroundImage: avatarPath == null ? null : NetworkImage(widget.client.storage.from('avatars').getPublicUrl(avatarPath)),
            child: avatarPath == null ? const Icon(Icons.person, size: 20) : null,
          ),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(partnerName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 16)),
            Text('@${widget.partner['username'] ?? ''}', style: Theme.of(context).textTheme.labelSmall),
          ])),
        ]),
      ),
      body: Column(children: [
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _messages.isEmpty
                  ? const Center(child: Text('Belum ada pesan. Mulai percakapan sekarang.'))
                  : ListView.builder(
                      controller: _scroll,
                      reverse: true,
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      itemCount: _messages.length,
                      itemBuilder: (_, index) => _message(_messages[index]),
                    ),
        ),
        if (_attachment != null)
          ListTile(
            leading: const Icon(Icons.attach_file),
            title: Text(_attachment!.name, maxLines: 1, overflow: TextOverflow.ellipsis),
            subtitle: Text('${((_attachmentSize ?? 0) / (1024 * 1024)).toStringAsFixed(1)} MB'),
            trailing: IconButton(onPressed: () => setState(() { _attachment = null; _attachmentSize = null; }), icon: const Icon(Icons.close)),
          ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              IconButton(onPressed: _sending ? null : _pickFile, tooltip: 'Lampirkan file', icon: const Icon(Icons.attach_file)),
              Expanded(child: TextField(
                controller: _text,
                minLines: 1,
                maxLines: 5,
                maxLength: 10000,
                decoration: const InputDecoration(hintText: 'Tulis pesan', counterText: '', contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 12)),
              )),
              const SizedBox(width: 6),
              IconButton.filled(
                onPressed: _sending ? null : _send,
                icon: _sending ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.send),
              ),
            ]),
          ),
        ),
      ]),
    );
  }
}
