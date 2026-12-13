import 'package:flutter/material.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/app_language.dart';

class SqliteAppLanguageStore implements AppLanguageStore {
  const SqliteAppLanguageStore(this._db);

  final Database _db;
  static const _key = 'app_language';

  Future<ThemeMode> loadTheme() async {
    final rows = await _db.query(
      'kv',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['app_theme'],
    );
    final value = rows.firstOrNull?['value'];
    return ThemeMode.values.where((mode) => mode.name == value).firstOrNull ??
        ThemeMode.system;
  }

  Future<void> saveTheme(ThemeMode mode) async {
    await _db.insert('kv', {
      'key': 'app_theme',
      'value': mode.name,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
  Future<AppLanguage> load() async {
    final rows = await _db.query(
      'kv',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [_key],
    );
    return AppLanguage.fromCode(rows.firstOrNull?['value'] as String?);
  }

  @override
  Future<void> save(AppLanguage language) async {
    final code = language.code;
    if (code == null) {
      await _db.delete('kv', where: 'key = ?', whereArgs: [_key]);
    } else {
      await _db.insert('kv', {
        'key': _key,
        'value': code,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }
}
