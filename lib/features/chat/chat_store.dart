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
      version: 2,
      onCreate: (db, version) async {
        await db.execute('''CREATE TABLE conversations (
          id TEXT PRIMARY KEY, partner_id TEXT NOT NULL, partner_username TEXT,
          partner_display_name TEXT, partner_avatar_path TEXT, last_body TEXT,
          partner_avatar_updated_at TEXT, last_attachment_name TEXT, last_message_at TEXT NOT NULL)''');
        await db.execute('''CREATE TABLE messages (
          id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, sender_id TEXT NOT NULL,
          body TEXT, attachment_path TEXT, attachment_local_path TEXT,
          attachment_name TEXT, attachment_mime TEXT, attachment_size INTEGER,
          created_at TEXT NOT NULL, is_delivered INTEGER NOT NULL DEFAULT 0)''');
        await db.execute('CREATE INDEX messages_conversation_idx ON messages(conversation_id, created_at)');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) await db.execute('ALTER TABLE conversations ADD COLUMN partner_avatar_updated_at TEXT');
      },
    );
    return _database!;
  }

  Future<void> cacheConversations(List<Map<String, dynamic>> rows) async {
    final db = await database;
    final batch = db.batch();
    for (final row in rows) {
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
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> messages(String conversationId) async =>
      (await (await database).query('messages', where: 'conversation_id = ?', whereArgs: [conversationId], orderBy: 'created_at DESC', limit: 500))
          .map((e) => Map<String, dynamic>.from(e)).toList();

  Future<void> markDelivered(String id) async => (await database).update('messages', {'is_delivered': 1}, where: 'id = ?', whereArgs: [id]);

  Future<void> setLocalAttachment(String id, String path) async =>
      (await database).update('messages', {'attachment_local_path': path}, where: 'id = ?', whereArgs: [id]);

  Future<void> saveOwnMessage(Map<String, dynamic> row) async => cacheMessages(row['conversation_id'].toString(), [row]);
}
