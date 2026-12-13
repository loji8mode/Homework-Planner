import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/diagnostics/redaction.dart';

import '../support/cli_rig.dart';

void main() {
  late CliRig rig;

  setUp(() async => rig = await CliRig.create());
  tearDown(() => rig.dispose());

  String allLogText() => rig.lastLog()?.readAsStringSync() ?? '';

  group('tasks', () {
    Future<void> oneTask() async {
      final dir = rig.writeExport(messages: [exportMessage(1, text: 'Математика: параграф 12')]);
      await rig.run(['import', 'run', dir.path]);
      expect(await rig.run(['sync', 'run', '--skip-collect', '--max-wait', '30']), 0, reason: rig.stderrText);
    }

    test('list, show, done and undone use the same repository as the GUI', () async {
      await oneTask();
      expect(await rig.run(['tasks', 'list']), 0);
      expect(rig.stdoutText, contains('Параграф 12'));
      final id = await rig.count('SELECT id FROM tasks');
      expect(await rig.run(['tasks', 'show', '$id']), 0);
      expect(rig.stdoutText, contains('Sources (1)'));

      expect(await rig.run(['tasks', 'done', '$id']), 0);
      expect(await rig.count('SELECT COUNT(*) FROM tasks WHERE completed_at IS NOT NULL'), 1);
      await rig.run(['tasks', 'list']); // open only
      expect(rig.stdoutText, isNot(contains('Параграф 12')));
      await rig.run(['tasks', 'list', '--all']);
      expect(rig.stdoutText, contains('Параграф 12'));

      expect(await rig.run(['tasks', 'undone', '$id']), 0);
      expect(await rig.count('SELECT COUNT(*) FROM tasks WHERE completed_at IS NOT NULL'), 0);
    });

    test('an unknown task id exits 2', () async {
      expect(await rig.run(['tasks', 'show', '999']), 2);
      expect(await rig.run(['tasks', 'done', 'abc']), 2);
    });
  });

  group('timetable', () {
    test('add, list, edit and delete a lesson', () async {
      expect(await rig.run(['timetable', 'add', '--weekday', 'mon', '--time', '08:30', '--subject', 'Математика']), 0, reason: rig.stderrText);
      expect(await rig.count('SELECT COUNT(*) FROM timetable_slots'), 1);
      await rig.run(['timetable', 'list']);
      expect(rig.stdoutText, contains('Monday'));
      expect(rig.stdoutText, contains('08:30'));
      final id = await rig.count('SELECT id FROM timetable_slots');
      expect(await rig.run(['timetable', 'edit', '$id', '--time', '09:15', '--weekday', '3']), 0);
      await rig.run(['timetable', 'list']);
      expect(rig.stdoutText, contains('Wednesday'));
      expect(rig.stdoutText, contains('09:15'));
      expect(await rig.run(['timetable', 'delete', '$id']), 0);
      expect(await rig.count('SELECT COUNT(*) FROM timetable_slots'), 0);
    });

    test('invalid input is rejected with exit 2 before anything is written', () async {
      expect(await rig.run(['timetable', 'add', '--weekday', 'funday', '--time', '08:30', '--subject', 'X']), 2);
      expect(await rig.run(['timetable', 'add', '--weekday', 'mon', '--time', '25:00', '--subject', 'X']), 2);
      expect(await rig.run(['timetable', 'add', '--weekday', 'mon', '--time', '8-30', '--subject', 'X']), 2);
      expect(await rig.run(['timetable', 'add', '--weekday', 'mon', '--time', '08:30', '--subject', '  ']), 2);
      expect(await rig.run(['timetable', 'add', '--weekday', '8', '--time', '08:30', '--subject', 'X']), 2);
      expect(await rig.count('SELECT COUNT(*) FROM timetable_slots'), 0);
    });
  });

  group('settings', () {
    test('show never prints the token', () async {
      expect(await rig.run(['settings', 'show']), 0);
      expect(rig.stdoutText, contains('base_url'));
      expect(rig.stdoutText, contains('hidden'));
      expect(rig.stdoutText, isNot(contains('test-token')));
    });

    test('set validates like the GUI and changes nothing on invalid input', () async {
      expect(await rig.run(['settings', 'set', '--url', 'ftp://nope']), 2);
      expect(await rig.run(['settings', 'set', '--timezone', 'not a zone']), 2);
      expect(await rig.run(['settings', 'set', '--budget', '10']), 2);
      expect(await rig.run(['settings', 'set']), 2);
      await rig.run(['settings', 'show']);
      expect(rig.stdoutText, contains('http://pc.test:8080'));
    });

    test('set changes the URL, timezone and budget', () async {
      expect(await rig.run(['settings', 'set', '--url', 'http://127.0.0.1:8080', '--timezone', 'Europe/Kyiv', '--budget', '8192']), 0, reason: rig.stderrText);
      await rig.run(['settings', 'show']);
      expect(rig.stdoutText, contains('http://127.0.0.1:8080'));
      expect(rig.stdoutText, contains('8192'));
    });

    test('a token is read from stdin, never from the command line, and is never echoed', () async {
      // A token on the command line is not even an option.
      expect(await rig.run(['settings', 'set', '--token', 'abc123']), 2);
      const fresh = 'another-test-token-456';
      expect(await rig.run(['settings', 'set', '--token-stdin'], stdinLine: fresh), 0, reason: rig.stderrText);
      expect(rig.stdoutText, isNot(contains(fresh)));
      expect(rig.stderrText, isNot(contains(fresh)));
      expect(allLogText(), isNot(contains(fresh)));
      final stored = await rig.app.db.rawQuery("SELECT value FROM kv WHERE key LIKE 'secret:%'");
      expect(stored.single['value'], fresh);
      Redactor.clearSecrets();
    });

    test('an empty stdin token is refused', () async {
      expect(await rig.run(['settings', 'set', '--token-stdin'], stdinLine: '   '), 2);
    });
  });
}
