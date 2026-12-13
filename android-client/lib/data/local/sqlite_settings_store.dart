import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/pc_settings.dart';
import '../../domain/repositories.dart';

/// Non-secret settings live in the `kv` table; the token goes to a SecretStore.
class SqliteSettingsStore implements SettingsStore {
  SqliteSettingsStore(this._db, this._secrets);

  final Database _db;
  final SecretStore _secrets;

  static const String tokenKey = 'pc_api_token';

  Future<String?> _get(String key) async {
    final rows = await _db.query('kv', where: 'key = ?', whereArgs: [key]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  Future<void> _put(String key, String value) async {
    await _db.insert(
      'kv',
      {'key': key, 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<PcSettings> load() async {
    const d = PcSettings();
    final budget = int.tryParse(await _get('batch_byte_budget') ?? '');
    var token = '';
    try {
      token = await _secrets.read(tokenKey) ?? '';
    } catch (_) {
      // A keystore that cannot be read (e.g. no keyring service on a desktop
      // Linux) is treated as "no token saved": the user is asked to enter it.
    }
    return PcSettings(
      baseUrl: await _get('base_url') ?? d.baseUrl,
      token: token,
      timezone: await _get('timezone') ?? d.timezone,
      batchByteBudget: budget ?? d.batchByteBudget,
    );
  }

  @override
  Future<void> save(PcSettings s) async {
    // The token goes first: if the keystore refuses (e.g. no Secret Service on
    // desktop Linux) the exception propagates before anything else changes, so
    // the previously saved settings stay intact.
    final token = s.token.trim();
    if (token.isEmpty) {
      await _secrets.delete(tokenKey);
    } else {
      await _secrets.write(tokenKey, token);
    }
    await _put('base_url', s.baseUrl.trim());
    await _put('timezone', s.timezone.trim());
    await _put('batch_byte_budget', s.batchByteBudget.toString());
  }
}

/// DEVELOPMENT ONLY: keeps "secrets" in the plain `kv` table. Enabled with
/// --dart-define=DEV_PLAINTEXT_SECRETS=true, for desktop machines without a
/// keyring service. Never use this for real credentials on a phone.
class PlaintextKvSecretStore implements SecretStore {
  PlaintextKvSecretStore(this._db);

  final Database _db;

  @override
  Future<String?> read(String key) async {
    final rows =
        await _db.query('kv', where: 'key = ?', whereArgs: ['secret:$key']);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  @override
  Future<void> write(String key, String value) async {
    await _db.insert(
      'kv',
      {'key': 'secret:$key', 'value': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<void> delete(String key) async {
    await _db.delete('kv', where: 'key = ?', whereArgs: ['secret:$key']);
  }
}
