import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// Local SQLite store: offline cache, read state, stars, pins, and the
/// outgoing queue for messages composed while offline.
class ChatStore {
  ChatStore._(this.userId);
  static final Map<String, ChatStore> _instances = {};
  static ChatStore forUser(String userId) => _instances.putIfAbsent(userId, () => ChatStore._(userId));
  final String userId;
  Database? _database;

  Future<Database> get database async {
    if (_database != null) return _database!;
    final dir = await getApplicationSupportDirectory();
    _database = await openDatabase(
      p.join(dir.path, 'warungft_chat_$userId.db'),
      version: 6,
      onCreate: (db, version) async {
        await db.execute('''CREATE TABLE conversations (
          id TEXT PRIMARY KEY, partner_id TEXT NOT NULL, partner_username TEXT,
          partner_display_name TEXT, partner_avatar_path TEXT, last_body TEXT,
          partner_avatar_updated_at TEXT, last_attachment_name TEXT, last_message_at TEXT NOT NULL,
          muted INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0,
          last_read_at TEXT NOT NULL DEFAULT '', unread_count INTEGER NOT NULL DEFAULT 0)''');
        await db.execute('''CREATE TABLE messages (
          id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, sender_id TEXT NOT NULL,
          body TEXT, attachment_path TEXT, attachment_local_path TEXT,
          attachment_name TEXT, attachment_mime TEXT, attachment_size INTEGER,
          created_at TEXT NOT NULL, is_delivered INTEGER NOT NULL DEFAULT 0,
          reply_to TEXT, edited_at TEXT, deleted_at TEXT, reactions TEXT,
          starred INTEGER NOT NULL DEFAULT 0, pinned INTEGER NOT NULL DEFAULT 0,
          read_state INTEGER NOT NULL DEFAULT 0, pending INTEGER NOT NULL DEFAULT 0,
          is_forwarded INTEGER NOT NULL DEFAULT 0)''');
        await db.execute('CREATE INDEX messages_conversation_idx ON messages(conversation_id, created_at)');
        await db.execute('''CREATE TABLE cached_group_messages (
          id TEXT PRIMARY KEY, group_id TEXT NOT NULL, sender_id TEXT,
          message_kind TEXT NOT NULL DEFAULT 'user', body TEXT,
          attachment_path TEXT, attachment_name TEXT, attachment_mime TEXT,
          attachment_size INTEGER, created_at TEXT NOT NULL,
          starred INTEGER NOT NULL DEFAULT 0, deleted_at TEXT,
          is_forwarded INTEGER NOT NULL DEFAULT 0, pending INTEGER NOT NULL DEFAULT 0)''');
        await db.execute('CREATE INDEX cached_group_messages_idx ON cached_group_messages(group_id, created_at DESC, id DESC)');
        await db.execute('CREATE TABLE group_read_state (group_id TEXT PRIMARY KEY, last_read_at TEXT NOT NULL)');
        await db.execute('CREATE TABLE group_mute (group_id TEXT PRIMARY KEY, muted INTEGER NOT NULL DEFAULT 0)');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) await db.execute('ALTER TABLE conversations ADD COLUMN partner_avatar_updated_at TEXT');
        if (oldVersion < 3) {
          await db.execute('ALTER TABLE conversations ADD COLUMN muted INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE conversations ADD COLUMN unread INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE messages ADD COLUMN reply_to TEXT');
          await db.execute('ALTER TABLE messages ADD COLUMN edited_at TEXT');
          await db.execute('ALTER TABLE messages ADD COLUMN deleted_at TEXT');
          await db.execute('ALTER TABLE messages ADD COLUMN reactions TEXT');
        }
        if (oldVersion < 4) {
          await db.execute('''CREATE TABLE cached_group_messages (
            id TEXT PRIMARY KEY, group_id TEXT NOT NULL, sender_id TEXT,
            body TEXT, attachment_name TEXT, created_at TEXT NOT NULL)''');
          await db.execute('CREATE INDEX cached_group_messages_idx ON cached_group_messages(group_id, created_at DESC, id DESC)');
          await db.execute('CREATE TABLE group_read_state (group_id TEXT PRIMARY KEY, last_read_at TEXT NOT NULL)');
        }
        if (oldVersion < 5) {
          await db.execute("ALTER TABLE cached_group_messages ADD COLUMN message_kind TEXT NOT NULL DEFAULT 'user'");
          await db.execute('ALTER TABLE cached_group_messages ADD COLUMN attachment_path TEXT');
          await db.execute('ALTER TABLE cached_group_messages ADD COLUMN attachment_mime TEXT');
          await db.execute('ALTER TABLE cached_group_messages ADD COLUMN attachment_size INTEGER');
        }
        if (oldVersion < 6) {
          await db.execute("ALTER TABLE conversations ADD COLUMN last_read_at TEXT NOT NULL DEFAULT ''");
          await db.execute('ALTER TABLE conversations ADD COLUMN unread_count INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE messages ADD COLUMN starred INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE messages ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE messages ADD COLUMN read_state INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE messages ADD COLUMN pending INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE messages ADD COLUMN is_forwarded INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE cached_group_messages ADD COLUMN starred INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE cached_group_messages ADD COLUMN deleted_at TEXT');
          await db.execute('ALTER TABLE cached_group_messages ADD COLUMN is_forwarded INTEGER NOT NULL DEFAULT 0');
          await db.execute('ALTER TABLE cached_group_messages ADD COLUMN pending INTEGER NOT NULL DEFAULT 0');
          await db.execute('CREATE TABLE group_mute (group_id TEXT PRIMARY KEY, muted INTEGER NOT NULL DEFAULT 0)');
        }
      },
    );
    return _database!;
  }

  Future<void> cacheConversations(List<Map<String, dynamic>> rows) async {
    final db = await database;
    final batch = db.batch();
    for (final row in rows) {
      final old = await db.query('conversations', columns: ['muted', 'unread', 'unread_count', 'last_read_at'], where: 'id = ?', whereArgs: [row['conversation_id'].toString()], limit: 1);
      batch.insert('conversations', {
        'id': row['conversation_id'].toString(),
        'partner_id': row['partner_id'].toString(),
        'partner_username': row['partner_username'],
        'partner_display_name': row['partner_display_name'],
        'partner_avatar_path': row['partner_avatar_path'],
        'partner_avatar_updated_at': row['partner_avatar_updated_at'],
        'last_body': row['last_body'],
        'last_attachment_name': row['last_attachment_name'],
        'last_message_at': (row['last_message_at'] ?? DateTime.now().toUtc().toIso8601String()).toString(),
        'muted': old.isEmpty ? 0 : old.first['muted'],
        'unread': old.isEmpty ? 0 : old.first['unread'],
        'unread_count': old.isEmpty ? 0 : old.first['unread_count'],
        'last_read_at': old.isEmpty ? '' : old.first['last_read_at'],
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> conversations() async =>
      (await (await database).query('conversations', orderBy: 'last_message_at DESC'))
          .map((e) => Map<String, dynamic>.from(e)).toList();

  Future<void> cacheMessages(String conversationId, List<Map<String, dynamic>> rows) async {
    final db = await database;
    final batch = db.batch();
    for (final row in rows) {
      final existing = await db.query('messages', columns: ['attachment_local_path', 'is_delivered', 'starred', 'pinned', 'read_state', 'pending'], where: 'id = ?', whereArgs: [row['id'].toString()], limit: 1);
      final old = existing.isEmpty ? const <String, Object?>{} : existing.first;
      batch.insert('messages', {
        'id': row['id'].toString(),
        'conversation_id': conversationId,
        'sender_id': row['sender_id'].toString(),
        'body': row['body'],
        'attachment_path': row['attachment_path'],
        'attachment_local_path': row['attachment_local_path'] ?? old['attachment_local_path'],
        'attachment_name': row['attachment_name'],
        'attachment_mime': row['attachment_mime'],
        'attachment_size': row['attachment_size'],
        'created_at': row['created_at'].toString(),
        'is_delivered': row['is_delivered'] == true || old['is_delivered'] == 1 ? 1 : 0,
        'reply_to': row['reply_to'] ?? old['reply_to'],
        'edited_at': row['edited_at'] ?? old['edited_at'],
        'deleted_at': row['deleted_at'] ?? old['deleted_at'],
        'reactions': row['reactions'] ?? old['reactions'],
        'starred': old['starred'] ?? 0,
        'pinned': old['pinned'] ?? 0,
        'read_state': row['read_state'] ?? old['read_state'] ?? 0,
        'pending': row['pending'] ?? old['pending'] ?? 0,
        'is_forwarded': row['is_forwarded'] ?? old['is_forwarded'] ?? 0,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> messages(String conversationId) async =>
      (await (await database).query('messages', where: 'conversation_id = ?', whereArgs: [conversationId], orderBy: 'created_at DESC', limit: 500))
          .map((e) => Map<String, dynamic>.from(e)).toList();

  Future<List<Map<String, dynamic>>> messagesPage(
    String conversationId, {
    int offset = 0,
    int limit = 50,
  }) async =>
      (await (await database).query(
        'messages',
        where: 'conversation_id = ?',
        whereArgs: [conversationId],
        orderBy: 'created_at DESC, id DESC',
        limit: limit,
        offset: offset,
      )).map((row) => Map<String, dynamic>.from(row)).toList();

  /// All local messages of a conversation that carry a media attachment.
  Future<List<Map<String, dynamic>>> conversationMedia(String conversationId) async =>
      (await (await database).query(
        'messages',
        where: 'conversation_id = ? AND (attachment_path IS NOT NULL OR attachment_local_path IS NOT NULL)',
        whereArgs: [conversationId],
        orderBy: 'created_at DESC',
        limit: 200,
      )).map((row) => Map<String, dynamic>.from(row)).toList();

  Future<List<Map<String, dynamic>>> groupMedia(String groupId) async =>
      (await (await database).query(
        'cached_group_messages',
        where: 'group_id = ? AND attachment_path IS NOT NULL',
        whereArgs: [groupId],
        orderBy: 'created_at DESC',
        limit: 200,
      )).map((row) => Map<String, dynamic>.from(row)).toList();

  Future<void> cacheGroupMessages(List<Map<String, dynamic>> rows) async {
    final db = await database;
    final batch = db.batch();
    for (final row in rows) {
      final existing = await db.query('cached_group_messages', columns: ['starred', 'deleted_at', 'pending'], where: 'id = ?', whereArgs: [row['id'].toString()], limit: 1);
      final old = existing.isEmpty ? const <String, Object?>{} : existing.first;
      batch.insert('cached_group_messages', {
        'id': row['id'].toString(),
        'group_id': row['group_id'].toString(),
        'sender_id': row['sender_id']?.toString(),
        'message_kind': row['message_kind'] ?? (row['sender_id'] == null ? 'bot' : 'user'),
        'body': row['body'],
        'attachment_path': row['attachment_path'],
        'attachment_name': row['attachment_name'],
        'attachment_mime': row['attachment_mime'],
        'attachment_size': row['attachment_size'],
        'created_at': row['created_at'].toString(),
        'starred': old['starred'] ?? 0,
        'deleted_at': row['deleted_at'] ?? old['deleted_at'],
        'is_forwarded': row['is_forwarded'] ?? old['is_forwarded'] ?? 0,
        'pending': row['pending'] ?? old['pending'] ?? 0,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> groupMessagesPage(
    String groupId, {
    int offset = 0,
    int limit = 50,
  }) async =>
      (await (await database).query(
        'cached_group_messages',
        where: 'group_id = ?',
        whereArgs: [groupId],
        orderBy: 'created_at DESC, id DESC',
        limit: limit,
        offset: offset,
      )).map((row) => Map<String, dynamic>.from(row)).toList();

  Future<void> markGroupRead(String groupId, DateTime at) async => (await database).insert(
        'group_read_state',
        {'group_id': groupId, 'last_read_at': at.toUtc().toIso8601String()},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

  Future<int> groupUnreadCount(String groupId, String currentUserId) async {
    final db = await database;
    final state = await db.query('group_read_state', where: 'group_id = ?', whereArgs: [groupId], limit: 1);
    if (state.isEmpty) return 0;
    final result = await db.rawQuery(
      'SELECT COUNT(*) AS total FROM cached_group_messages WHERE group_id = ? AND sender_id IS NOT NULL AND sender_id <> ? AND created_at > ?',
      [groupId, currentUserId, state.first['last_read_at']],
    );
    return (result.first['total'] as int?) ?? 0;
  }

  Future<void> setGroupMuted(String groupId, bool value) async => (await database).insert(
        'group_mute',
        {'group_id': groupId, 'muted': value ? 1 : 0},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

  Future<bool> groupMuted(String groupId) async {
    final rows = await (await database).query('group_mute', where: 'group_id = ?', whereArgs: [groupId], limit: 1);
    return rows.isNotEmpty && rows.first['muted'] == 1;
  }

  Future<Set<String>> mutedGroupIds() async => (await (await database).query('group_mute'))
      .where((row) => row['muted'] == 1)
      .map((row) => row['group_id'].toString())
      .toSet();

  Future<void> clearConversationMessages(String conversationId) async =>
      (await database).delete('messages', where: 'conversation_id = ?', whereArgs: [conversationId]);

  Future<void> clearGroupCache(String groupId) async =>
      (await database).delete('cached_group_messages', where: 'group_id = ?', whereArgs: [groupId]);

  /// Server messages acknowledged by the device are removed from the relay;
  /// the row survives only here. Keep the newest `limit` rows per conversation.
  Future<void> pruneConversation(String conversationId, {int limit = 500}) async {
    final db = await database;
    await db.execute(
      'DELETE FROM messages WHERE conversation_id = ? AND id NOT IN '
      '(SELECT id FROM messages WHERE conversation_id = ? ORDER BY created_at DESC, id DESC LIMIT ?)',
      [conversationId, conversationId, limit],
    );
  }

  Future<void> markDelivered(String id) async => (await database).update('messages', {'is_delivered': 1}, where: 'id = ?', whereArgs: [id]);

  Future<void> markDeliveredMany(List<String> ids) async {
    if (ids.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final id in ids) {
      batch.update('messages', {'is_delivered': 1, 'read_state': 1}, where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
  }

  Future<void> setReadState(List<String> ids, int state) async {
    if (ids.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final id in ids) {
      batch.update('messages', {'read_state': state}, where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
  }

  Future<void> setStarred(List<String> ids, bool value) async {
    if (ids.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final id in ids) {
      batch.update('messages', {'starred': value ? 1 : 0}, where: 'id = ?', whereArgs: [id]);
      batch.update('cached_group_messages', {'starred': value ? 1 : 0}, where: 'id = ?', whereArgs: [id]);
    }
    await batch.commit(noResult: true);
  }

  /// Only one message may stay pinned per direct conversation (WhatsApp style).
  Future<void> setPinned(String conversationId, String messageId, bool value) async {
    final db = await database;
    final batch = db.batch();
    batch.update('messages', {'pinned': 0}, where: 'conversation_id = ?', whereArgs: [conversationId]);
    if (value) batch.update('messages', {'pinned': 1}, where: 'id = ?', whereArgs: [messageId]);
    await batch.commit(noResult: true);
  }

  Future<Map<String, dynamic>?> pinnedMessage(String conversationId) async {
    final rows = await (await database).query('messages', where: 'conversation_id = ? AND pinned = 1', whereArgs: [conversationId], limit: 1);
    return rows.isEmpty ? null : Map<String, dynamic>.from(rows.first);
  }

  Future<void> updateMessage(String id, Map<String, dynamic> values) async => (await database).update('messages', values, where: 'id = ?', whereArgs: [id]);

  Future<void> updateGroupMessage(String id, Map<String, dynamic> values) async => (await database).update('cached_group_messages', values, where: 'id = ?', whereArgs: [id]);

  Future<void> deleteMessageRow(String id) async {
    final db = await database;
    await db.delete('messages', where: 'id = ?', whereArgs: [id]);
    await db.delete('cached_group_messages', where: 'id = ?', whereArgs: [id]);
  }

  /// Compose-while-offline queue: the row gets a temporary id and pending=1.
  Future<String> enqueuePendingDirect({
    required String conversationId,
    required String senderId,
    String? body,
    String? attachmentLocalPath,
    String? attachmentName,
    String? attachmentMime,
    int? attachmentSize,
    String? replyTo,
    bool forwarded = false,
  }) async {
    final id = 'local-${DateTime.now().microsecondsSinceEpoch}';
    await (await database).insert('messages', {
      'id': id,
      'conversation_id': conversationId,
      'sender_id': senderId,
      'body': body,
      'attachment_path': null,
      'attachment_local_path': attachmentLocalPath,
      'attachment_name': attachmentName,
      'attachment_mime': attachmentMime,
      'attachment_size': attachmentSize,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'is_delivered': 0,
      'reply_to': replyTo,
      'starred': 0,
      'pinned': 0,
      'read_state': 0,
      'pending': 1,
      'is_forwarded': forwarded ? 1 : 0,
    });
    return id;
  }

  Future<List<Map<String, dynamic>>> pendingDirect(String conversationId) async =>
      (await (await database).query('messages', where: 'conversation_id = ? AND pending = 1', whereArgs: [conversationId]))
          .map((row) => Map<String, dynamic>.from(row)).toList();

  Future<String> enqueuePendingGroup({
    required String groupId,
    required String senderId,
    String? body,
    String? attachmentLocalPath,
    String? attachmentName,
    String? attachmentMime,
    int? attachmentSize,
    String? replyTo,
    bool forwarded = false,
  }) async {
    final id = 'local-group-${DateTime.now().microsecondsSinceEpoch}';
    await (await database).insert('cached_group_messages', {
      'id': id,
      'group_id': groupId,
      'sender_id': senderId,
      'message_kind': 'user',
      'body': body,
      'attachment_path': null,
      'attachment_name': attachmentName,
      'attachment_mime': attachmentMime,
      'attachment_size': attachmentSize,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'starred': 0,
      'is_forwarded': forwarded ? 1 : 0,
      'pending': 1,
    });
    // Group pending rows keep their reply target in the read-state table
    // to avoid schema churn; store it as a plain mapping row.
    await (await database).insert('group_read_state', {'group_id': 'reply:$id', 'last_read_at': replyTo ?? ''},
        conflictAlgorithm: ConflictAlgorithm.replace);
    return id;
  }

  Future<String?> pendingGroupReply(String localId) async {
    final rows = await (await database).query('group_read_state', where: 'group_id = ?', whereArgs: ['reply:$localId'], limit: 1);
    final value = rows.isEmpty ? null : rows.first['last_read_at']?.toString();
    if (value != null && value.isNotEmpty) return value;
    return null;
  }

  Future<void> forgetPendingGroupReply(String localId) async =>
      (await database).delete('group_read_state', where: 'group_id = ?', whereArgs: ['reply:$localId']);

  Future<List<Map<String, dynamic>>> pendingGroup(String groupId) async =>
      (await (await database).query('cached_group_messages', where: 'group_id = ? AND pending = 1', whereArgs: [groupId]))
          .map((row) => Map<String, dynamic>.from(row)).toList();

  Future<void> setLocalAttachment(String id, String path) async =>
      (await database).update('messages', {'attachment_local_path': path}, where: 'id = ?', whereArgs: [id]);

  /// Read/mute are device-local preferences, not server-synchronized state.
  Future<void> setMuted(String id, bool value) async => (await database).update('conversations', {'muted': value ? 1 : 0}, where: 'id = ?', whereArgs: [id]);
  Future<void> setUnread(String id, bool value) async => (await database).update('conversations', {'unread': value ? 1 : 0}, where: 'id = ?', whereArgs: [id]);

  Future<void> setLastRead(String conversationId, DateTime at) async => (await database).update(
        'conversations',
        {'last_read_at': at.toUtc().toIso8601String(), 'unread': 0, 'unread_count': 0},
        where: 'id = ?',
        whereArgs: [conversationId],
      );

  Future<String> lastReadAt(String conversationId) async {
    final rows = await (await database).query('conversations', columns: ['last_read_at'], where: 'id = ?', whereArgs: [conversationId], limit: 1);
    return rows.isEmpty ? '' : (rows.first['last_read_at']?.toString() ?? '');
  }

  /// Ids of partner messages newer than the locally stored read marker.
  Future<Set<String>> unreadConversationIds(String conversationId, String myId) async {
    final marker = await lastReadAt(conversationId);
    final markerTime = marker.isEmpty ? null : DateTime.tryParse(marker);
    final rows = await (await database).query(
      'messages',
      columns: ['id', 'sender_id', 'created_at'],
      where: 'conversation_id = ? AND sender_id <> ?',
      whereArgs: [conversationId, myId],
      orderBy: 'created_at DESC',
      limit: 500,
    );
    if (markerTime == null) return rows.map((row) => row['id'].toString()).toSet();
    return rows
        .where((row) {
          final created = DateTime.tryParse(row['created_at']?.toString() ?? '');
          return created == null || created.isAfter(markerTime);
        })
        .map((row) => row['id'].toString())
        .toSet();
  }

  Future<void> saveOwnMessage(Map<String, dynamic> row) async => cacheMessages(row['conversation_id'].toString(), [row]);
}
