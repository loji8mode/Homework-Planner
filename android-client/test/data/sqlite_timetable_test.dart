import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/sqlite_timetable_repository.dart';
import 'package:homework_planner/domain/timetable.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test(
    'overlapping odd/even lessons and the anchor survive reopening SQLite',
    () async {
      sqfliteFfiInit();
      final dir = await Directory.systemTemp.createTemp('hp_timetable_');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/timetable.db';
      final original = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      try {
        final repo = SqliteTimetableRepository(original.db);
        final odd = await repo.save(
          const TimetableSlot(
            weekday: 1,
            startMinutes: 600,
            subject: 'Math',
            weeks: LessonWeeks.odd,
          ),
        );
        final even = await repo.save(
          const TimetableSlot(
            weekday: 1,
            startMinutes: 600,
            subject: 'Programming',
            weeks: LessonWeeks.even,
          ),
        );
        expect(odd.id, isNot(even.id));
        await repo.save(odd.copyWith(subject: 'Algebra'));
        await repo.saveAnchor(
          WeekAnchor(DateTime.utc(2025, 12, 29), WeekParity.even),
        );
      } finally {
        await original.close();
      }
      final reopened = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: path,
      );
      addTearDown(reopened.close);
      final repo = SqliteTimetableRepository(reopened.db);
      final slots = await repo.all();
      expect(
        slots.map((s) => (s.weekday, s.startMinutes, s.subject, s.weeks)),
        [
          (1, 600, 'Algebra', LessonWeeks.odd),
          (1, 600, 'Programming', LessonWeeks.even),
        ],
      );
      final anchor = (await repo.loadAnchor())!;
      expect(anchor.monday, DateTime.utc(2025, 12, 29));
      expect(anchor.parity, WeekParity.even);
      await repo.delete(slots.first.id!);
      expect((await repo.all()).single.subject, 'Programming');
      await repo.saveAnchor(null);
      expect(await repo.loadAnchor(), isNull);
    },
  );
}
