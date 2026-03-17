import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import '../services/xiaozhi_protocol.dart';

class ChatDatabase {
  static Database? _db;
  static Future<void>? _initFuture;

  static Future<Database> get database async {
    if (_db != null) return _db!;
    // Ensure only one initialization runs at a time
    _initFuture ??= _initDb();
    await _initFuture;
    return _db!;
  }

  static Future<void> _initDb() async {
    final dbPath = await getDatabasesPath();
    _db = await openDatabase(
      join(dbPath, 'chat.db'),
      version: 1,
      singleInstance: true, // sqflite returns same instance for same path
      onCreate: (db, version) => db.execute('''
        CREATE TABLE messages (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          role TEXT NOT NULL,
          text TEXT NOT NULL,
          time INTEGER NOT NULL
        )
      '''),
    );
  }

  static Future<void> insert(ChatMessage msg) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.insert('messages', {
        'role': msg.role,
        'text': msg.text,
        'time': msg.time.millisecondsSinceEpoch,
      });
      // Auto-prune: keep only the most recent 500 messages
      final count = Sqflite.firstIntValue(
        await txn.rawQuery('SELECT COUNT(*) FROM messages'),
      ) ?? 0;
      if (count > 500) {
        await txn.rawDelete('''
          DELETE FROM messages WHERE id NOT IN (
            SELECT id FROM messages ORDER BY id DESC LIMIT 500
          )
        ''');
      }
    });
  }

  static Future<List<ChatMessage>> loadRecent({int limit = 50, int offset = 0}) async {
    final db = await database;
    final rows = await db.query(
      'messages',
      orderBy: 'id DESC',
      limit: limit,
      offset: offset,
    );
    return rows.map((r) => ChatMessage(
      role: r['role'] as String,
      text: r['text'] as String,
      time: DateTime.fromMillisecondsSinceEpoch(r['time'] as int),
    )).toList();
  }

  static Future<void> clear() async {
    final db = await database;
    await db.delete('messages');
  }
}
