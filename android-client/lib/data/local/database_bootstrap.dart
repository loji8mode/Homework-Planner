import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'app_database.dart';

/// Opens the app database with the right SQLite backend: the platform plugin
/// on Android/iOS, sqflite_common_ffi on desktop (needs the system libsqlite3).
Future<AppDatabase> openAppDatabase() async {
  final DatabaseFactory factory;
  if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
    sqfliteFfiInit();
    factory = databaseFactoryFfi;
  } else {
    factory = databaseFactory;
  }
  final dir = await factory.getDatabasesPath();
  await Directory(dir).create(recursive: true);
  return AppDatabase.open(
    factory: factory,
    path: p.join(dir, 'homework_planner.db'),
  );
}
