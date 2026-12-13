import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/sqlite_app_language_store.dart';
import 'package:homework_planner/data/local/sqlite_college_repository.dart';
import 'package:homework_planner/domain/app_language.dart';
import 'package:homework_planner/domain/college.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  test(
    'language survives restart using only the existing settings table',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'homework_language_',
      );
      addTearDown(() => directory.delete(recursive: true));
      final path = '${directory.path}/test.db';
      var app = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
      final schema = await app.db.getVersion();
      var settings = SqliteAppLanguageStore(app.db);
      expect(await settings.load(), AppLanguage.system);
      const server = {'key': 'base_url', 'value': 'https://pc.test'};
      await app.db.insert('kv', server);
      await settings.save(AppLanguage.ukrainian);
      await app.close();

      app = await AppDatabase.open(factory: databaseFactoryFfi, path: path);
      addTearDown(app.close);
      settings = SqliteAppLanguageStore(app.db);
      expect(await settings.load(), AppLanguage.ukrainian);
      await settings.save(AppLanguage.english);
      expect(await settings.load(), AppLanguage.english);
      await settings.save(AppLanguage.system);
      expect(await settings.load(), AppLanguage.system);
      expect(await app.db.getVersion(), schema);
      expect(await app.db.query('kv'), [server]);
    },
  );

  test(
    'local college subject catalog keeps stable IDs and renamed labels',
    () async {
      final app = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: inMemoryDatabasePath,
      );
      addTearDown(app.close);
      final college = SqliteCollegeRepository(app.db);
      await college.monitor(
        const CollegeChoice('assigned:17', 'Assigned work · Old'),
      );
      await college.monitor(const CollegeChoice('/ebook/12', 'Databases'));
      await college.monitor(
        const CollegeChoice('assigned', 'All assigned work'),
      );
      await college.monitor(const CollegeChoice('/plan/1/course/2', 'Course'));
      await college.monitor(
        const CollegeChoice('assigned:17', 'Assigned work · Renamed'),
      );
      expect(await college.homeworkSubjects(), [
        (id: '/ebook/12', name: 'Databases', pageKey: null),
        (id: 'assigned:17', name: 'Renamed', pageKey: null),
      ]);
    },
  );
}
