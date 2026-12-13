import 'dart:io';

import 'package:path/path.dart' as p;

import '../../diagnostics/diag_event.dart';
import '../../diagnostics/file_probe.dart';
import '../../domain/source.dart';
import '../args.dart';
import '../context.dart';
import '../runner.dart';

List<CommandSpec> collectCommands() => [
      CommandSpec(
        'collect run',
        'Resolve pending links (fetch pages), exactly like the GUI before a sync',
        _run,
        db: DbAccess.write,
        description:
            'Only LINKS are resolved here, and only for enabled sources with the links toggle on. '
            'Files are read at import time, so a file that failed is fixed by re-importing, not by this '
            'command. Needs network access to the linked sites.',
        examples: const ['collect run -v'],
      ),
      CommandSpec(
        'collect probe',
        'Test one real file (e.g. a DOCX) without the GUI or the database',
        _probe,
        db: DbAccess.none,
        positionals: const ['FILE'],
        requiredPositionals: 1,
        options: const [
          OptionSpec('mime', valueName: 'TYPE', help: 'mime type as in result.json'),
          OptionSpec('name', valueName: 'NAME', help: 'file name as in result.json (default: the real name)'),
          OptionSpec('names', flag: true, help: 'show the file name in the output'),
        ],
        description:
            'Runs the app\'s own DocumentExtractor on the file and prints what the importer would decide: '
            'size, magic bytes, outcome and the exact error. Reads the file only; nothing is stored.',
        examples: const ['collect probe ~/Downloads/homework.docx -v'],
      ),
    ];

Future<int> _run(CliInvocation inv) async {
  final c = inv.context;
  final o = inv.out;
  final settings = await c.loadSettings();
  final (collector, fetcher) = c.buildCollector();
  final t = c.diag.start(DiagStage.collect, 'resolve_pending', message: 'resolving pending links');
  try {
    final before = await c.collected.countsBySource();
    final report = await collector.resolvePending();
    final after = await c.collected.countsBySource();
    int sum(Map<int, SourceCounts> m, int Function(SourceCounts) f) => m.values.fold(0, (s, x) => s + f(x));
    t.ok('attempted ${report.attempted} link(s): ${report.resolved} resolved, '
        '${report.unsupported} unsupported, ${report.failed} failed',
        data: {
          'attempted': report.attempted,
          'resolved': report.resolved,
          'unsupported': report.unsupported,
          'failed': report.failed,
          'unresolved_before': sum(before, (x) => x.unresolved),
          'unresolved_after': sum(after, (x) => x.unresolved),
          'batch_byte_budget': settings.batchByteBudget,
        });
    o.kv('links_attempted', report.attempted);
    o.kv('links_resolved', report.resolved);
    o.kv('links_unsupported', report.unsupported);
    o.kv('links_failed', report.failed);
    o.kv('unresolved_before', sum(before, (x) => x.unresolved));
    o.kv('unresolved_after', sum(after, (x) => x.unresolved));
    if (report.attempted == 0) {
      o.say('Nothing to resolve (no unresolved links for enabled sources with the links toggle on).');
    }
    return report.failed > 0 ? ExitCode.problems : ExitCode.ok;
  } catch (e, st) {
    t.fail(DiagCode.linkFetchFailed, 'link resolution threw', error: e, stack: st);
    rethrow;
  } finally {
    fetcher.close();
  }
}

Future<int> _probe(CliInvocation inv) async {
  final file = File(p.absolute(inv.positional(0, 'FILE')));
  final o = inv.out;
  final diag = inv.diag;
  final names = inv.args.flag('names');
  if (!file.existsSync() && !FileSystemEntity.isDirectorySync(file.path)) {
    diag.warn(DiagStage.fileProbe, 'probe', 'the file does not exist',
        result: DiagResult.failed, errorCode: DiagCode.attachmentNotFound, data: {'path': file.path});
  }
  // The folder acts as the "export directory"; the file name is the relative path.
  final probe = FileProbe(file.parent.path);
  final name = inv.args.str('name') ?? p.basename(file.path);
  final r = await probe.probePath(p.basename(file.path),
      mimeType: inv.args.str('mime'), filename: name);
  final level = r.predictedState == ResolveState.failed ? DiagLevel.warn : DiagLevel.info;
  diag.log(level, DiagStage.fileProbe, 'probe', 'file ${r.predictedState.name} (${r.pathClass.name})',
      result: r.predictedState == ResolveState.resolved
          ? DiagResult.ok
          : r.predictedState == ResolveState.failed
              ? DiagResult.failed
              : DiagResult.unsupported,
      errorCode: r.diagnosticCode,
      kind: 'file',
      durationMs: r.durationMs,
      data: {'file_name': name, ...r.toJson()});
  o.kv('file', names ? p.basename(file.path) : '(hidden, use --names)');
  o.kv('path_class', r.pathClass.name);
  o.kv('exists', r.exists);
  o.kv('size_bytes', r.sizeBytes ?? '-');
  o.kv('first_bytes_hex', r.magicHex ?? '-');
  o.kv('format_hint', r.formatHint);
  o.kv('predicted_state', r.predictedState.name);
  o.kv('text_chars', r.textChars);
  o.kv('error', r.error ?? 'none');
  o.kv('diagnostic_code', r.diagnosticCode ?? 'none');
  o.set('probe', r.toJson());
  o.say('\nMagic bytes: 504b0304 = ZIP/DOCX, d0cf11e0 = legacy .doc or an encrypted document, 25504446 = PDF.');
  return r.predictedState == ResolveState.failed ? ExitCode.problems : ExitCode.ok;
}
