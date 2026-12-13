import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/cli/args.dart';
import 'package:homework_planner/cli/commands/registry.dart';
import 'package:homework_planner/cli/context.dart';
import 'package:homework_planner/cli/runner.dart';

void main() {
  group('parseArgs', () {
    const specs = [
      OptionSpec('days', valueName: 'N'),
      OptionSpec('chat', repeatable: true),
      OptionSpec('dry-run', flag: true),
      OptionSpec('verbose', abbr: 'v', flag: true),
      OptionSpec('quiet', abbr: 'q', flag: true),
      OptionSpec('mode', allowed: ['on', 'off']),
    ];

    test('parses values, flags, repeatable options and positionals', () {
      final a = parseArgs(['dir', '--days', '14', '--chat', 'a', '--chat', 'b', '--dry-run'], specs);
      expect(a.positionals, ['dir']);
      expect(a.integer('days'), 14);
      expect(a.all('chat'), ['a', 'b']);
      expect(a.flag('dry-run'), isTrue);
      expect(a.flag('quiet'), isFalse);
    });

    test('accepts --option=value', () {
      expect(parseArgs(['--days=3'], specs).integer('days'), 3);
    });

    test('-v can be repeated and bundled: -vv counts as verbosity 2', () {
      expect(parseArgs(['-vv'], specs).verbosity, 2);
      expect(parseArgs(['-v', '--verbose'], specs).verbosity, 2);
      expect(parseArgs(['-vq'], specs).flag('quiet'), isTrue);
    });

    test('-- stops option parsing', () {
      final a = parseArgs(['--', '--days'], specs);
      expect(a.positionals, ['--days']);
    });

    test('rejects unknown options, missing values, bad choices and duplicates', () {
      expect(() => parseArgs(['--nope'], specs), throwsA(isA<UsageError>()));
      expect(() => parseArgs(['-z'], specs), throwsA(isA<UsageError>()));
      expect(() => parseArgs(['--days'], specs), throwsA(isA<UsageError>()));
      expect(() => parseArgs(['--mode', 'maybe'], specs), throwsA(isA<UsageError>()));
      expect(() => parseArgs(['--days', '1', '--days', '2'], specs), throwsA(isA<UsageError>()));
      expect(() => parseArgs(['--dry-run=yes'], specs), throwsA(isA<UsageError>()));
    });

    test('integer() and onOff() validate their input', () {
      expect(() => parseArgs(['--days', 'x'], specs).integer('days'), throwsA(isA<UsageError>()));
      expect(parseArgs(['--mode', 'on'], specs).onOff('mode'), isTrue);
      expect(parseArgs(['--mode', 'off'], specs).onOff('mode'), isFalse);
      expect(parseArgs([], specs).onOff('mode'), isNull);
    });
  });

  group('CliRunner without a database', () {
    Future<({int code, String out, String err})> run(List<String> argv) async {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await CliRunner(
        commands: allCommands(),
        environment: CliEnvironment(
          stdout: out,
          stderr: err,
          env: const {'HOME': '/nonexistent'},
          // Safety net: these tests must never open any database.
          contextFactory: (g, diag, loc, {required write}) async =>
              throw CliError('test: no database', exitCode: ExitCode.environment),
        ),
      ).run(argv);
      return (code: code, out: out.toString(), err: err.toString());
    }

    test('--help prints the overview with every command group and exits 0', () async {
      final r = await run(['--help']);
      expect(r.code, 0);
      for (final c in ['status', 'import run', 'sources set', 'collect probe', 'sync run', 'tasks done', 'timetable add', 'settings set', 'diagnostics export', 'logs show']) {
        expect(r.out, contains(c), reason: 'overview should list "$c"');
      }
      expect(r.out, contains('Exit codes'));
    });

    test('<command> --help and `help <command>` show that command\'s usage', () async {
      final a = await run(['import', 'run', '--help']);
      expect(a.code, 0);
      expect(a.out, contains('--dry-run'));
      expect(a.out, contains('Usage: cli import run <DIR>'));
      final b = await run(['help', 'sync', 'plan']);
      expect(b.code, 0);
      expect(b.out, contains('DRY-RUN'));
    });

    test('no arguments, unknown command and unknown action exit 2', () async {
      expect((await run([])).code, 2);
      final unknown = await run(['frobnicate']);
      expect(unknown.code, 2);
      expect(unknown.err, contains('Unknown command'));
      final action = await run(['sources', 'explode']);
      expect(action.code, 2);
      expect(action.err, contains('sources list'));
    });

    test('options before the command are rejected', () async {
      final r = await run(['--json', 'status']);
      expect(r.code, 2);
    });

    test('a missing required argument or an extra argument exits 2 with usage', () async {
      final missing = await run(['import', 'run']);
      expect(missing.code, 2);
      expect(missing.err, contains('Missing <DIR>'));
      expect(missing.err, contains('Usage: cli import run'));
      final extra = await run(['sources', 'show', '1', '2']);
      expect(extra.code, 2);
      expect(extra.err, contains('Unexpected argument'));
    });

    test('an unknown option or an invalid --now exits 2', () async {
      expect((await run(['status', '--bogus'])).code, 2);
      final now = await run(['status', '--now', 'yesterday']);
      expect(now.code, 2);
      expect(now.err, contains('--now'));
    });

    test('an environment problem (no database) exits 3, not 70', () async {
      final r = await run(['status']);
      expect(r.code, ExitCode.environment);
      expect(r.err, contains('no database'));
    });

    test('every command has a summary, and command paths are unique', () {
      final paths = <String>{};
      for (final c in allCommands()) {
        expect(c.summary.trim(), isNotEmpty, reason: c.path);
        expect(paths.add(c.path), isTrue, reason: 'duplicate command ${c.path}');
      }
    });
  });
}
