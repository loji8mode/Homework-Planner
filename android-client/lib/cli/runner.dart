import 'dart:io';
import 'dart:math';

import '../data/remote/pc_api.dart';
import '../diagnostics/diag.dart';
import '../diagnostics/diag_event.dart';
import '../diagnostics/diag_sinks.dart';
import '../diagnostics/redaction.dart';
import '../domain/pc_settings.dart';
import 'args.dart';
import 'context.dart';
import 'output.dart';

const String cliVersion = '1.0.0';

enum DbAccess {
  none,
  readOnly,
  write,

  /// Read-write normally, but read-only when `--dry-run` is given (the command
  /// then works on a throw-away copy, so even a schema migration is not applied
  /// to the real database).
  writeUnlessDryRun,
}

typedef CommandHandler = Future<int> Function(CliInvocation inv);

class CommandSpec {
  const CommandSpec(
    this.path,
    this.summary,
    this.handler, {
    this.options = const [],
    this.positionals = const [],
    this.requiredPositionals = 0,
    this.db = DbAccess.readOnly,
    this.examples = const [],
    this.description = '',
  });

  /// One or two words, e.g. `status` or `import run`.
  final String path;
  final String summary;
  final String description;
  final CommandHandler handler;
  final List<OptionSpec> options;

  /// Names of positional arguments, for help text (`DIR`, `ID`).
  final List<String> positionals;
  final int requiredPositionals;
  final DbAccess db;
  final List<String> examples;

  String get usage {
    final pos = [
      for (var i = 0; i < positionals.length; i++)
        i < requiredPositionals ? '<${positionals[i]}>' : '[${positionals[i]}]',
    ].join(' ');
    return 'cli $path${pos.isEmpty ? '' : ' $pos'} [options]';
  }
}

/// Everything a command receives.
class CliInvocation {
  CliInvocation({
    required this.args,
    required this.out,
    required this.diag,
    required this.global,
    required this.runner,
    this.ctx,
  });

  final ParsedArgs args;
  final CommandOutput out;
  final Diag diag;
  final CliGlobal global;
  final CliRunner runner;
  final CliContext? ctx;

  CliContext get context => ctx!;

  String positional(int i, String name) {
    if (i >= args.positionals.length) throw UsageError('Missing <$name> (see --help)');
    return args.positionals[i];
  }

  int positionalInt(int i, String name) {
    final v = positional(i, name);
    final n = int.tryParse(v);
    if (n == null) throw UsageError('<$name> must be a whole number, got "$v"');
    return n;
  }
}

/// Process-level seams, replaceable in tests.
class CliEnvironment {
  CliEnvironment({
    StringSink? stdout,
    StringSink? stderr,
    Map<String, String>? env,
    this.contextFactory,
    this.apiOverride,
    this.readStdinLine,
    this.random,
  })  : stdout = stdout ?? _ioStdout,
        stderr = stderr ?? _ioStderr,
        env = env ?? Platform.environment;

  final StringSink stdout;
  final StringSink stderr;
  final Map<String, String> env;

  /// Tests supply an in-memory context instead of opening the real database.
  final Future<CliContext> Function(CliGlobal g, Diag diag, LogLocations loc, {required bool write})?
      contextFactory;

  /// Tests supply a fake PC API instead of an HTTP client.
  final PcApi Function(PcSettings)? apiOverride;

  /// Reads one line from stdin (for `--token-stdin`); null at EOF.
  final Future<String?> Function()? readStdinLine;
  final Random? random;
}

// The real process streams (the CliEnvironment fields below shadow these names).
final StringSink _ioStdout = stdout;
final StringSink _ioStderr = stderr;

const List<OptionSpec> globalOptions = [
  OptionSpec('db',
      valueName: 'PATH',
      help: 'database file (default: the one the GUI uses, relative to the current directory)'),
  OptionSpec('verbose',
      abbr: 'v', flag: true, help: 'more console detail; repeat: -v info, -vv debug, -vvv trace'),
  OptionSpec('trace', flag: true, help: 'same as -vvv (also records TRACE in the log file)'),
  OptionSpec('quiet', abbr: 'q', flag: true, help: 'console: errors only'),
  OptionSpec('json', flag: true, help: 'print the result as one JSON object on stdout'),
  OptionSpec('log-dir', valueName: 'DIR', help: 'write logs here instead of ~/.local/state/homework_planner/logs'),
  OptionSpec('log-file', valueName: 'PATH', help: 'write this run\'s JSONL log to PATH (readable copy: PATH.log)'),
  OptionSpec('capture-payloads',
      flag: true,
      help: 'SENSITIVE: also save raw request/response bodies (private content) to a 0700 directory'),
  OptionSpec('now', valueName: 'ISO8601', help: 'pretend it is this moment (reproducible import windows)'),
  OptionSpec('allow-create', flag: true, help: 'allow creating a NEW empty database if --db does not exist'),
  OptionSpec('help', abbr: 'h', flag: true, help: 'show help'),
];

class CliRunner {
  CliRunner({required this.commands, CliEnvironment? environment})
      : env = environment ?? CliEnvironment();

  final List<CommandSpec> commands;
  final CliEnvironment env;

  CommandSpec? _find(String path) {
    for (final c in commands) {
      if (c.path == path) return c;
    }
    return null;
  }

  Set<String> get _groups => {
        for (final c in commands)
          if (c.path.contains(' ')) c.path.split(' ').first,
      };

  Future<int> run(List<String> argv) async {
    if (argv.isEmpty) {
      env.stderr.write(overviewHelp());
      return ExitCode.usage;
    }
    final first = argv.first;
    if (first == '--help' || first == '-h' || first == 'help') {
      if (first == 'help' && argv.length > 1) {
        final spec = _find(argv.skip(1).take(2).join(' ')) ?? _find(argv[1]);
        env.stdout.write(spec == null ? overviewHelp() : commandHelp(spec));
        return ExitCode.ok;
      }
      env.stdout.write(overviewHelp());
      return ExitCode.ok;
    }
    if (first.startsWith('-')) {
      env.stderr.writeln('Put the command first, then options: cli <command> [options]');
      env.stderr.write(overviewHelp());
      return ExitCode.usage;
    }

    // Resolve "group action" (two words) or a single-word command.
    CommandSpec? spec;
    var consumed = 1;
    if (argv.length > 1 && !argv[1].startsWith('-')) {
      spec = _find('$first ${argv[1]}');
      if (spec != null) consumed = 2;
    }
    spec ??= _find(first);
    if (spec == null) {
      if (_groups.contains(first)) {
        env.stderr.write(groupHelp(first, unknown: argv.length > 1 && !argv[1].startsWith('-') ? argv[1] : null));
      } else {
        env.stderr.writeln('Unknown command "$first".\n');
        env.stderr.write(overviewHelp());
      }
      return ExitCode.usage;
    }

    final tokens = argv.skip(consumed).toList();
    final ParsedArgs args;
    final CliGlobal global;
    try {
      args = parseArgs(tokens, [...globalOptions, ...spec.options]);
      if (args.flag('help')) {
        env.stdout.write(commandHelp(spec));
        return ExitCode.ok;
      }
      global = _global(args);
      if (args.positionals.length < spec.requiredPositionals) {
        final missing = spec.positionals[args.positionals.length];
        throw UsageError('Missing <$missing>');
      }
      if (args.positionals.length > spec.positionals.length) {
        throw UsageError('Unexpected argument "${args.positionals[spec.positionals.length]}"');
      }
    } on UsageError catch (e) {
      env.stderr.writeln('Error: ${e.message}');
      env.stderr.writeln('Usage: ${spec.usage}');
      env.stderr.writeln('Try: cli ${spec.path} --help');
      return ExitCode.usage;
    }

    return _execute(spec, args, global, argv);
  }

  CliGlobal _global(ParsedArgs a) {
    DateTime? fixed;
    final n = a.str('now');
    if (n != null) {
      fixed = DateTime.tryParse(n);
      if (fixed == null) throw UsageError('--now expects an ISO-8601 time like 2026-09-30T12:00:00, got "$n"');
    }
    return CliGlobal(
      dbPath: a.str('db'),
      json: a.flag('json'),
      quiet: a.flag('quiet'),
      verbosity: a.verbosity,
      trace: a.flag('trace'),
      logDir: a.str('log-dir'),
      logFile: a.str('log-file'),
      capturePayloads: a.flag('capture-payloads'),
      fixedNow: fixed,
      allowCreate: a.flag('allow-create'),
    );
  }

  DiagLevel _consoleLevel(CliGlobal g) {
    if (g.quiet) return DiagLevel.error;
    if (g.trace || g.verbosity >= 3) return DiagLevel.trace;
    return switch (g.verbosity) {
      2 => DiagLevel.debug,
      1 => DiagLevel.info,
      _ => DiagLevel.warn,
    };
  }

  Future<int> _execute(CommandSpec spec, ParsedArgs args, CliGlobal g, List<String> argv) async {
    final realNow = DateTime.now();
    final runId = newRunId(spec.path, realNow, env.random);
    final locations = LogLocations.discover(env: env.env, logDirOverride: g.logDir);

    final sinks = <DiagSink>[];
    sinks.add(ConsoleSink(env.stderr, _consoleLevel(g)));
    final fileLevel = (g.trace || g.verbosity >= 3) ? DiagLevel.trace : DiagLevel.debug;
    late final File jsonl;
    late final File text;
    if (g.logFile != null) {
      final path = File(g.logFile!).absolute.path;
      final base = path.endsWith('.jsonl') ? path.substring(0, path.length - 6) : path;
      jsonl = File(path);
      text = File('$base.log');
    } else {
      locations.prune();
      jsonl = locations.jsonlFor(runId);
      text = locations.textFor(runId);
    }
    sinks.add(FileSink.jsonl(jsonl, threshold: fileLevel));
    sinks.add(FileSink.text(text, threshold: fileLevel));
    final diag = Diag(runId: runId, sinks: sinks, command: spec.path);

    diag.info(DiagStage.cli, 'start', 'cli ${spec.path}', data: {
      'argv': [for (final a in argv) Redactor.text(a)],
      'cwd': Directory.current.path,
      'cli_version': cliVersion,
      'dart': Platform.version.split(' ').first,
      'now_override': g.fixedNow?.toIso8601String(),
      'capture_payloads': g.capturePayloads,
    });

    final out = CommandOutput();
    CliContext? ctx;
    var code = ExitCode.ok;
    final sw = Stopwatch()..start();
    try {
      if (spec.db != DbAccess.none) {
        final write = spec.db == DbAccess.write ||
            (spec.db == DbAccess.writeUnlessDryRun && !args.flag('dry-run'));
        ctx = env.contextFactory != null
            ? await env.contextFactory!(g, diag, locations, write: write)
            : await CliContext.open(g, diag, locations,
                write: write, env: env.env, apiOverride: env.apiOverride);
      }
      final inv = CliInvocation(args: args, out: out, diag: diag, global: g, runner: this, ctx: ctx);
      code = await spec.handler(inv);
    } on UsageError catch (e) {
      code = ExitCode.usage;
      diag.error(DiagStage.cli, 'usage', e.message, errorCode: DiagCode.usageError);
      env.stderr.writeln('Error: ${e.message}');
      env.stderr.writeln('Usage: ${spec.usage}');
    } on CliError catch (e) {
      code = e.exitCode;
      diag.error(DiagStage.cli, 'error', e.message, errorCode: e.code ?? DiagCode.internalError);
      env.stderr.writeln('Error: ${e.message}');
    } catch (e, st) {
      code = ExitCode.internal;
      diag.error(DiagStage.cli, 'internal_error', 'unexpected error: $e',
          errorCode: DiagCode.internalError, error: e, stack: st);
      env.stderr.writeln('Internal error (a bug): $e');
    } finally {
      try {
        await ctx?.close();
      } on Object catch (e) {
        diag.warn(DiagStage.dbOpen, 'close', 'closing the database failed: $e');
      }
    }

    final hasFailure = diag.summary().firstFailure != null;
    diag.log(
      code == ExitCode.ok ? DiagLevel.info : DiagLevel.warn,
      DiagStage.cli,
      'finish',
      'exit code $code',
      result: code == ExitCode.ok ? DiagResult.ok : (hasFailure ? null : DiagResult.failed),
      durationMs: sw.elapsedMilliseconds,
      data: {'exit_code': code},
    );
    final summary = diag.summary();
    await diag.close();

    if (g.json) {
      env.stdout.writeln(out.toJsonText(
        ok: code == ExitCode.ok,
        exitCode: code,
        runId: runId,
        logFile: jsonl.path,
      ));
    } else {
      env.stdout.write(out.text);
    }
    if (code != ExitCode.ok || g.verbosity > 0 || g.trace) {
      env.stderr.writeln();
      env.stderr.write(summary.toText());
    }
    if (!g.quiet || code != ExitCode.ok) {
      env.stderr.writeln('Log (JSONL): ${jsonl.path}');
      env.stderr.writeln('Log (text):  ${text.path}');
    }
    return code;
  }

  // ----------------------------------------------------------------- help

  String overviewHelp() {
    final b = StringBuffer()
      ..writeln('Homework Planner CLI $cliVersion - the same services and database as the app.')
      ..writeln()
      ..writeln('Usage: cli <command> [arguments] [options]')
      ..writeln('       fvm dart run tool/cli.dart <command> [arguments] [options]')
      ..writeln();
    final byGroup = <String, List<CommandSpec>>{};
    for (final c in commands) {
      byGroup.putIfAbsent(c.path.split(' ').first, () => []).add(c);
    }
    for (final e in byGroup.entries) {
      for (final c in e.value) {
        b.writeln('  ${c.path.padRight(22)} ${c.summary}');
      }
    }
    b
      ..writeln()
      ..writeln('Global options (accepted after the command):')
      ..write(_optionLines(globalOptions))
      ..writeln()
      ..writeln('Exit codes: 0 ok, 1 problems found/failed, 2 usage error, 3 environment/input '
          'problem, 4 PC server problem, 70 internal error.')
      ..writeln('Details: README_DIAGNOSTICS.md');
    return b.toString();
  }

  String groupHelp(String group, {String? unknown}) {
    final b = StringBuffer();
    if (unknown != null) b.writeln('Unknown action "$unknown" for "$group".\n');
    b.writeln('Commands in "$group":');
    for (final c in commands.where((c) => c.path.startsWith('$group '))) {
      b.writeln('  ${c.path.padRight(22)} ${c.summary}');
    }
    return b.toString();
  }

  String commandHelp(CommandSpec c) {
    final b = StringBuffer()
      ..writeln('${c.summary}')
      ..writeln()
      ..writeln('Usage: ${c.usage}');
    if (c.description.isNotEmpty) b.writeln('\n${c.description}');
    if (c.positionals.isNotEmpty) {
      b.writeln('\nArguments: ${c.positionals.join(', ')}');
    }
    if (c.options.isNotEmpty) {
      b
        ..writeln('\nOptions:')
        ..write(_optionLines(c.options));
    }
    b
      ..writeln('\nGlobal options:')
      ..write(_optionLines(globalOptions));
    if (c.examples.isNotEmpty) {
      b.writeln('\nExamples:');
      for (final e in c.examples) {
        b.writeln('  fvm dart run tool/cli.dart $e');
      }
    }
    b.writeln('\nDatabase access: ${switch (c.db) {
      DbAccess.none => 'none',
      DbAccess.readOnly => 'read-only (safe while the GUI is open)',
      DbAccess.write => 'READ-WRITE (same database as the GUI; close the GUI first)',
      DbAccess.writeUnlessDryRun =>
        'READ-WRITE, or read-only with --dry-run (works on a discarded copy)',
    }}');
    return b.toString();
  }

  String _optionLines(List<OptionSpec> specs) {
    final b = StringBuffer();
    for (final s in specs) {
      final name = '${s.abbr != null ? '-${s.abbr}, ' : '    '}--${s.name}${s.flag ? '' : ' ${s.valueName}'}';
      final allowed = s.allowed == null ? '' : ' (${s.allowed!.join('|')})';
      b.writeln('  ${name.padRight(34)} ${s.help}$allowed');
    }
    return b.toString();
  }
}
