import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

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
      version: 5,
      onCreate: (db, version) async {
        await db.execute('''CREATE TABLE conversations (
          id TEXT PRIMARY KEY, partner_id TEXT NOT NULL, partner_username TEXT,
          partner_display_name TEXT, partner_avatar_path TEXT, last_body TEXT,
          partner_avatar_updated_at TEXT, last_attachment_name TEXT, last_message_at TEXT NOT NULL,
          muted INTEGER NOT NULL DEFAULT 0, unread INTEGER NOT NULL DEFAULT 0)''');
        await db.execute('''CREATE TABLE messages (
          id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, sender_id TEXT NOT NULL,
          body TEXT, attachment_path TEXT, attachment_local_path TEXT,
          attachment_name TEXT, attachment_mime TEXT, attachment_size INTEGER,
          created_at TEXT NOT NULL, is_delivered INTEGER NOT NULL DEFAULT 0,
          reply_to TEXT, edited_at TEXT, deleted_at TEXT, reactions TEXT)''');
        await db.execute('CREATE INDEX messages_conversation_idx ON messages(conversation_id, created_at)');
        await db.execute('''CREATE TABLE cached_group_messages (
          id TEXT PRIMARY KEY, group_id TEXT NOT NULL, sender_id TEXT,
          message_kind TEXT NOT NULL DEFAULT 'user', body TEXT,
          attachment_path TEXT, attachment_name TEXT, attachment_mime TEXT,
          attachment_size INTEGER, created_at TEXT NOT NULL)''');
        await db.execute('CREATE INDEX cached_group_messages_idx ON cached_group_messages(group_id, created_at DESC, id DESC)');
        await db.execute('CREATE TABLE group_read_state (group_id TEXT PRIMARY KEY, last_read_at TEXT NOT NULL)');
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
      },
    );
    return _database!;
  }

  Future<void> cacheConversations(List<Map<String, dynamic>> rows) async {
    final db = await database;
    final batch = db.batch();
    for (final row in rows) {
      final old = await db.query('conversations', columns: ['muted', 'unread'], where: 'id = ?', whereArgs: [row['conversation_id'].toString()], limit: 1);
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
      final existing = await db.query('messages', columns: ['attachment_local_path', 'is_delivered'], where: 'id = ?', whereArgs: [row['id'].toString()], limit: 1);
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

  Future<void> cacheGroupMessages(List<Map<String, dynamic>> rows) async {
    final db = await database;
    final batch = db.batch();
    for (final row in rows) {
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

  Future<void> markDelivered(String id) async => (await database).update('messages', {'is_delivered': 1}, where: 'id = ?', whereArgs: [id]);

  Future<void> updateMessage(String id, Map<String, dynamic> values) async => (await database).update('messages', values, where: 'id = ?', whereArgs: [id]);

  Future<void> setLocalAttachment(String id, String path) async =>
      (await database).update('messages', {'attachment_local_path': path}, where: 'id = ?', whereArgs: [id]);

  // Mute/unread are device-local preferences, not server-synchronized state.
  Future<void> setMuted(String id, bool value) async => (await database).update('conversations', {'muted': value ? 1 : 0}, where: 'id = ?', whereArgs: [id]);
  Future<void> setUnread(String id, bool value) async => (await database).update('conversations', {'unread': value ? 1 : 0}, where: 'id = ?', whereArgs: [id]);

  Future<void> saveOwnMessage(Map<String, dynamic> row) async => cacheMessages(row['conversation_id'].toString(), [row]);
}
