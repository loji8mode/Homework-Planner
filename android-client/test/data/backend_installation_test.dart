import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/local/sqlite_app_language_store.dart';
import 'package:homework_planner/data/remote/backend_installation.dart';
import 'package:homework_planner/domain/pc_settings.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/material.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  const internalSettings = PcSettings(
    baseUrl: 'http://127.0.0.1:18080',
    token: 'synthetic-legacy-proof',
  );

  test('initializes secure installation identity offline without contacting a backend', () async {
    final secrets = InMemorySecretStore();
    final backend = BackendInstallation(
      secrets,
      internal: false,
      publicEnabled: false,
      client: MockClient((_) async => throw StateError('No network expected')),
    );
    expect(await backend.credentials(const PcSettings()), isNull);
    final identity = await secrets.read('backend_installation_v1');
    expect(identity, matches(r'^[a-f0-9]{32}\.[a-f0-9]{64}$'));
    expect(await backend.credentials(const PcSettings()), isNull);
    expect(await secrets.read('backend_installation_v1'), identity);
  });

  test('provisions once, renews without legacy proof and does not bypass revocation', () async {
    final secrets = InMemorySecretStore();
    final requests = <http.Request>[];
    var time = DateTime.utc(2026);
    var revoked = false;
    final client = MockClient((request) async {
      requests.add(request);
      final body = jsonDecode(request.body) as Map;
      expect(body.keys, unorderedEquals(['id', 'refresh']));
      expect(request.followRedirects, isFalse);
      if (revoked) return http.Response('{}', 401);
      final current = requests.length.toRadixString(16).padLeft(64, '0');
      return http.Response(
        jsonEncode({
          'access_token': 'installation.${body['id']}.$current',
          'expires_in': 900,
        }),
        200,
      );
    });
    BackendInstallation installation() => BackendInstallation(
      secrets,
      client: client,
      now: () => time,
      internal: true,
      publicEnabled: false,
    );
    final original = installation();
    final first = (await original.credentials(internalSettings))!;
    expect(
      await Future.wait(
        List.generate(4, (_) => original.credentials(internalSettings)),
      ),
      everyElement(isNotNull),
    );
    expect(requests, hasLength(1));
    expect(
      requests.first.headers['Authorization'],
      'Bearer synthetic-legacy-proof',
    );
    expect(requests.first.url.path, '/api/v1/installations/credential');
    time = time.add(const Duration(minutes: 15));
    final renewed = (await original.credentials(internalSettings))!;
    expect(renewed.token, isNot(first.token));
    expect(requests.last.headers['Authorization'], isNull);
    expect(requests.last.body, requests.first.body);
    revoked = true;
    expect(await installation().credentials(internalSettings), isNull);
    expect(requests.last.headers['Authorization'], isNull);
  });

  test('normal builds address only the permanent HTTPS origin and keep legacy proof local', () async {
    final secrets = InMemorySecretStore();
    final backend = BackendInstallation(
      secrets,
      internal: false,
      publicEnabled: true,
      client: MockClient((request) async {
        expect(request.url.origin, permanentBackend);
        expect(request.headers['Authorization'], isNull);
        expect(request.followRedirects, isFalse);
        return http.Response('', 403);
      }),
    );
    expect(await backend.credentials(internalSettings), isNull);
  });

  test('public enrollment waits for approval and reuses its original secure identity', () async {
    final secrets = InMemorySecretStore();
    var approved = false;
    String? seen;
    final backend = BackendInstallation(secrets, internal: false, publicEnabled: true,
      client: MockClient((request) async {
        expect(request.headers['Authorization'], isNull);
        expect(request.url.origin, permanentBackend);
        seen ??= request.body;
        expect(request.body, seen);
        if (!approved) return http.Response('{"status":"pending_approval"}', 202);
        final id = (jsonDecode(request.body) as Map)['id'];
        return http.Response(jsonEncode({'access_token': 'installation.$id.${'a' * 64}',
          'expires_in': 900}), 200);
      }));
    expect(await backend.credentials(const PcSettings()), isNull);
    expect(backend.approvalPending, isTrue);
    expect(backend.approvalCode, matches(r'^[0-9A-F]{12}$'));
    approved = true;
    expect(await backend.credentials(const PcSettings()), isNotNull);
    expect(backend.approvalPending, isFalse);
    expect(backend.approvalCode, isNull);
  });

  test('theme preference survives a new settings store instance', () async {
    sqfliteFfiInit();
    final app = await AppDatabase.open(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    try {
      final first = SqliteAppLanguageStore(app.db);
      expect(await first.loadTheme(), ThemeMode.system);
      await first.saveTheme(ThemeMode.dark);
      final restarted = SqliteAppLanguageStore(app.db);
      expect(await restarted.loadTheme(), ThemeMode.dark);
      await restarted.saveTheme(ThemeMode.light);
      expect(await first.loadTheme(), ThemeMode.light);
    } finally {
      await app.close();
    }
  });
}
