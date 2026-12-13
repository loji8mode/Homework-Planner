import 'package:sqflite_common/sqlite_api.dart';

import '../../domain/date_utils.dart';
import '../../domain/timetable.dart';

class SqliteTimetableRepository implements TimetableRepository {
  SqliteTimetableRepository(this._db);

  final Database _db;

  static TimetableSlot _fromRow(Map<String, Object?> r) => TimetableSlot(
    id: r['id'] as int,
    weekday: r['weekday'] as int,
    startMinutes: r['start_minutes'] as int,
    subject: r['subject'] as String,
    weeks: LessonWeeks.values.byName(r['weeks'] as String? ?? 'every'),
  );

  @override
  Future<List<TimetableSlot>> all() async {
    final rows = await _db.query(
      'timetable_slots',
      orderBy: 'weekday ASC, start_minutes ASC, id ASC',
    );
    return [for (final r in rows) _fromRow(r)];
  }

  @override
  Future<TimetableSlot> save(TimetableSlot slot) async {
    final values = {
      'weekday': slot.weekday,
      'start_minutes': slot.startMinutes,
      'subject': slot.subject,
      'weeks': slot.weeks.name,
    };
    if (slot.id == null) {
      final id = await _db.insert('timetable_slots', values);
      return TimetableSlot(
        id: id,
        weekday: slot.weekday,
        startMinutes: slot.startMinutes,
        subject: slot.subject,
        weeks: slot.weeks,
      );
    }
    await _db.update(
      'timetable_slots',
      values,
      where: 'id = ?',
      whereArgs: [slot.id],
    );
    return slot;
  }

  static const _anchorKey = 'timetable_week_anchor';

  @override
  Future<WeekAnchor?> loadAnchor() => readAnchor(_db);

  static Future<WeekAnchor?> readAnchor(DatabaseExecutor db) async {
    final rows = await db.query(
      'kv',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [_anchorKey],
    );
    if (rows.isEmpty) return null;
    final parts = (rows.single['value'] as String).split('|');
    if (parts.length != 2) return null;
    final date = parseIsoDate(parts.first);
    if (date == null || date.weekday != DateTime.monday) return null;
    return switch (parts.last) {
      'odd' => WeekAnchor(date, WeekParity.odd),
      'even' => WeekAnchor(date, WeekParity.even),
      _ => null,
    };
  }

  @override
  Future<void> saveAnchor(WeekAnchor? anchor) async {
    if (anchor == null) {
      await _db.delete('kv', where: 'key = ?', whereArgs: [_anchorKey]);
      return;
    }
    await _db.insert('kv', {
      'key': _anchorKey,
      'value': '${formatIsoDate(anchor.monday)}|${anchor.parity.name}',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  @override
  Future<void> delete(int id) =>
      _db.delete('timetable_slots', where: 'id = ?', whereArgs: [id]);
}
