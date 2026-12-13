import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/local/attachment_store.dart';
import 'package:homework_planner/data/sources/telegram_export_parser.dart';
import 'package:homework_planner/domain/source.dart';
import 'package:homework_planner/services/telegram_import_service.dart';

import '../support/telegram_fixtures.dart';

ParsedMessage msg(
  String id,
  DateTime at, {
  String text = 'математика: параграф 12',
  String? sender = 'Вчителька',
  List<DetectedLink> links = const [],
  List<DetectedFile> files = const [],
}) =>
    ParsedMessage(messageId: id, text: text, sentAt: at, sender: sender, links: links, files: files);

ParsedChat chatOf(List<ParsedMessage> messages, {String id = 'class', String name = 'Клас'}) =>
    ParsedChat(externalId: id, name: name, kind: 'private_supergroup', messages: messages);

void main() {
  final now = DateTime(2026, 9, 20, 12, 0);
  late InMemorySourceRepository sources;
  late InMemoryCollectedRepository collected;
  late TelegramImportService service;

  late Directory managed;
  setUp(() async {
    managed = await Directory.systemTemp.createTemp('hp_managed_');
    sources = InMemorySourceRepository();
    collected = InMemoryCollectedRepository(sources);
    service = TelegramImportService(sources: sources, collected: collected, now: () => now,
        attachmentStore: AttachmentStore.forDatabase('${managed.path}/test.db'));
  });

  tearDown(() async {
    await managed.delete(recursive: true);
  });

  test('importCutoff: 1 day is today, N days reach back N-1 days', () {
    expect(TelegramImportService.importCutoff(now, 1), DateTime(2026, 9, 20));
    expect(TelegramImportService.importCutoff(now, 7), DateTime(2026, 9, 14));
    expect(TelegramImportService.importCutoff(now, 30), DateTime(2026, 8, 22));
  });

  test('imports only messages inside the window, enables a new chat, and counts the rest', () async {
    final summary = await service.importChats(
      [
        chatOf([
          msg('1', DateTime(2026, 9, 10, 10, 0)), // too old
          msg('2', DateTime(2026, 9, 14, 0, 0)), // exactly at the cutoff: kept
          msg('3', DateTime(2026, 9, 19, 18, 0)),
        ]),
      ],
      lastDays: 7,
    );

    expect(summary.chats, 1);
    expect(summary.inserted, 2);
    expect(summary.outsideWindow, 1);
    expect(summary.attachmentsFolderMissing, isFalse);

    final source = (await sources.all()).single;
    expect(source.externalId, 'class');
    expect(source.displayName, 'Клас');
    expect(source.enabled, isTrue);
    expect(source.collectMessages, isTrue);
    expect(source.collectLinks, isFalse);

    final pending = await collected.pendingForEnabledSources();
    expect(pending.map((m) => m.messageId), ['2', '3']);
    expect(pending.every((m) => m.kind == ItemKind.message), isTrue);
  });

  test('importing the same export again changes nothing', () async {
    final chat = chatOf([msg('1', DateTime(2026, 9, 19, 10, 0)), msg('2', DateTime(2026, 9, 19, 11, 0))]);
    await service.importChats([chat], lastDays: 7);
    final again = await service.importChats([chat], lastDays: 7);

    expect(again.inserted, 0);
    expect(again.updated, 0);
    expect(again.unchanged, 2);
    expect(await collected.pendingForEnabledSources(), hasLength(2));
  });

  test("re-importing never switches a chat back on that the user switched off", () async {
    final chat = chatOf([msg('1', DateTime(2026, 9, 19, 10, 0))]);
    await service.importChats([chat], lastDays: 7);
    final id = (await sources.all()).single.id!;
    await sources.setEnabled(id, false);

    await service.importChats(
      [chatOf([msg('1', DateTime(2026, 9, 19, 10, 0)), msg('2', DateTime(2026, 9, 19, 11, 0))], name: 'Клас (нова назва)')],
      lastDays: 7,
    );

    final source = (await sources.all()).single;
    expect(source.enabled, isFalse);
    expect(source.displayName, 'Клас (нова назва)');
    expect(await collected.pendingForEnabledSources(), isEmpty); // stored, but not monitored
  });

  test('a window shorter than one day is rejected', () async {
    await expectLater(service.importChats([], lastDays: 0), throwsArgumentError);
  });

  group('links: recorded but left unresolved (no network call at import time)', () {
    test('a link-only message is stored with empty message text and an unresolved link item', () async {
      final summary = await service.importChats(
        [
          chatOf([
            msg('1', DateTime(2026, 9, 19, 10, 0), text: '', links: const [DetectedLink('https://example.com/hw')]),
          ]),
        ],
        lastDays: 7,
      );
      expect(summary.linksFound, 1);
      expect(await collected.pendingForEnabledSources(), isEmpty); // the message text is empty -> nothing to batch

      final id = (await sources.all()).single.id!;
      final unresolved = await collected.unresolvedForEnabledSources(kind: ItemKind.link);
      // Not returned yet: the chat's Links toggle defaults off on import.
      expect(unresolved, isEmpty);

      await sources.setContentTypes(id, links: true);
      final nowVisible = await collected.unresolvedForEnabledSources(kind: ItemKind.link);
      expect(nowVisible.single.url, 'https://example.com/hw');
    });
  });

  group('resolveWithinDirectory (pure path safety)', () {
    // --- accepted ---
    test('a plain nested relative path resolves inside the base directory', () {
      expect(resolveWithinDirectory('/export', 'files/report.pdf'), '/export/files/report.pdf');
    });

    test('a single-segment relative path resolves directly under the base', () {
      expect(resolveWithinDirectory('/export', 'note.txt'), '/export/note.txt');
    });

    test('a path that only looks dangerous as text, but is actually a safe '
        'file/folder name, is accepted', () {
      // A filename that merely contains the substring ".." is fine; only a
      // real ".." path SEGMENT is unsafe.
      expect(resolveWithinDirectory('/export', 'files/report..final.pdf'), '/export/files/report..final.pdf');
    });

    // --- rejected: one concern per test, so a regression names itself ---
    test('a single "." is rejected', () {
      expect(resolveWithinDirectory('/export', '.'), isNull);
    });

    test('a leading "./" segment is rejected', () {
      expect(resolveWithinDirectory('/export', './file.txt'), isNull);
    });

    test('an interior "/./" segment is rejected', () {
      expect(resolveWithinDirectory('/export', 'foo/./file.txt'), isNull);
    });

    test(
      'a doubled separator (an empty segment) is rejected - checked on the RAW '
      'string, not after any normalization that could silently collapse it',
      () {
        expect(resolveWithinDirectory('/export', 'foo//file.txt'), isNull);
      },
    );

    test('a backslash-only path is rejected', () {
      expect(resolveWithinDirectory('/export', '\\'), isNull);
    });

    test('a Windows-style backslash-separated path is rejected', () {
      expect(resolveWithinDirectory('/export', 'files\\note.txt'), isNull);
    });

    test('"../file.txt" is rejected', () {
      expect(resolveWithinDirectory('/export', '../file.txt'), isNull);
    });

    test('"foo/../../file.txt" is rejected even though it has safe-looking segments too', () {
      expect(resolveWithinDirectory('/export', 'foo/../../file.txt'), isNull);
    });

    test('"a/b/../../../etc/passwd" is rejected', () {
      expect(resolveWithinDirectory('/export', 'a/b/../../../etc/passwd'), isNull);
    });

    test('a POSIX absolute path is rejected', () {
      expect(resolveWithinDirectory('/export', '/etc/passwd'), isNull);
    });

    test('a Windows-style absolute (drive-letter) path is rejected even with forward slashes', () {
      expect(resolveWithinDirectory('/export', 'C:/Users/x/file.txt'), isNull);
    });

    test('an empty path is rejected', () {
      expect(resolveWithinDirectory('/export', ''), isNull);
    });

    // Note on platform independence: every case above is validated against
    // Telegram's OWN path convention (forward slash, always) regardless of
    // which platform this test runs on - a backslash is rejected as foreign/
    // malformed even on a Windows host, where package:path's own helpers
    // would otherwise treat '\' as a normal separator.
  });

  group('attachments: a whole export directory, real files on disk', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('hp_import_dir_'));
    tearDown(() => dir.deleteSync(recursive: true));

    Future<void> writeFile(String relativePath, List<int> bytes) async {
      final file = File('${dir.path}/$relativePath');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);
    }

    test('a valid export directory WITH the attachments folder: files are extracted '
        'and messages/links import normally alongside them', () async {
      await writeFile('files/note.txt', utf8.encode('Здати до п\u2019ятниці.'));
      final summary = await service.importChats(
        [
          chatOf([
            msg(
              '1',
              DateTime(2026, 9, 19, 10, 0),
              text: 'Дивіться файл',
              links: const [DetectedLink('https://example.com/hw')],
              files: const [DetectedFile(path: 'files/note.txt', filename: 'note.txt', mimeType: 'text/plain')],
            ),
          ]),
        ],
        lastDays: 7,
        exportDirPath: dir.path,
      );

      expect(summary.attachmentsFolderMissing, isFalse);
      expect(summary.filesExtracted, 1);
      expect(summary.filesSkippedNoAttachmentsFolder, 0);
      expect(summary.linksFound, 1);

      final id = (await sources.all()).single.id!;
      await sources.setContentTypes(id, files: true);
      final pending = await collected.pendingForEnabledSources();
      final fileItem = pending.firstWhere((i) => i.kind == ItemKind.file);
      expect(fileItem.text, isNull);
      expect(fileItem.attachmentContext, 'Дивіться файл');
      expect(await service.attachmentStore.file(fileItem.storageKey!).readAsString(), 'Здати до п\u2019ятниці.');
      // The message itself still imported (Messages is on by default).
      expect(pending.any((i) => i.kind == ItemKind.message), isTrue);
    });

    test('a valid export directory WITHOUT the attachments folder: not a fatal '
        'error - messages and links import normally, files are skipped and counted', () async {
      // No "files/" directory created at all under dir.path.
      final summary = await service.importChats(
        [
          chatOf([
            msg(
              '1',
              DateTime(2026, 9, 19, 10, 0),
              text: 'Дивіться файл',
              links: const [DetectedLink('https://example.com/hw')],
              files: const [DetectedFile(path: 'files/note.txt', filename: 'note.txt', mimeType: 'text/plain')],
            ),
          ]),
        ],
        lastDays: 7,
        exportDirPath: dir.path,
      );

      expect(summary.attachmentsFolderMissing, isTrue);
      expect(summary.filesExtracted, 0);
      expect(summary.filesSkippedNoAttachmentsFolder, 1);
      expect(summary.filesUnsupported, 0); // distinct from a genuinely-unsupported format
      expect(summary.linksFound, 1);
      // ImportSummary.inserted counts newly-inserted collected_items ROWS, not
      // messages - this one message carries a link and a file alongside its
      // own text, so it inserts three rows: the message itself (kind
      // 'message'), the link (kind 'link', left unresolved), and the file
      // (kind 'file', marked unsupported because its folder is missing).
      // That has been UpsertStats' semantics since milestone 2; nothing about
      // the missing-attachments-folder handling changes it.
      expect(summary.inserted, 3);

      final id = (await sources.all()).single.id!;
      final counts = (await collected.countsBySource())[id]!;
      expect(counts.pending, 1); // the message item: batchable once sent
      expect(counts.unresolved, 1); // the link item: not fetched yet (Links is off)
      expect(counts.unsupported, 1); // the file item, marked unsupported, never batched
    });

    test('an unknown format is retained without attempting text extraction', () async {
      await writeFile('files/notes.ipynb', [1, 2, 3]);
      final summary = await service.importChats(
        [
          chatOf([
            msg('1', DateTime(2026, 9, 19, 10, 0), text: '',
                files: const [DetectedFile(path: 'files/notes.ipynb', filename: 'notes.ipynb', mimeType: 'application/octet-stream')]),
          ]),
        ],
        lastDays: 7,
        exportDirPath: dir.path,
      );
      expect(summary.filesUnsupported, 0);
      expect(summary.filesExtracted, 1);
      expect(await collected.pendingForEnabledSources(), isEmpty); // Files toggle is off.
    });

    test('a missing individual file (folder exists, this file does not) fails, not crashes', () async {
      await Directory('${dir.path}/files').create(); // the folder exists, but is empty
      final summary = await service.importChats(
        [
          chatOf([
            msg('1', DateTime(2026, 9, 19, 10, 0), text: '',
                files: const [DetectedFile(path: 'files/missing.txt', filename: 'missing.txt')]),
          ]),
        ],
        lastDays: 7,
        exportDirPath: dir.path,
      );
      expect(summary.filesExtracted, 0);
      expect(summary.filesUnsupported, 1); // "Cannot read" is reported via resolveError, not a thrown exception
      expect(summary.filesSkippedNoAttachmentsFolder, 0);
    });

    test('without an exportDirPath, a file cannot be resolved and is marked unsupported', () async {
      final summary = await service.importChats(
        [
          chatOf([
            msg('1', DateTime(2026, 9, 19, 10, 0), text: '',
                files: const [DetectedFile(path: 'files/note.txt', filename: 'note.txt')]),
          ]),
        ],
        lastDays: 7,
      );
      expect(summary.filesExtracted, 0);
      expect(summary.filesUnsupported, 1);
    });

    test('a path-traversal attempt is refused: a real file one level above '
        'the export directory is never read, and nothing crashes', () async {
      // A real "secret" file exactly one ".." above the export directory, so
      // the arithmetic of what the traversal path would reach is exact and
      // not just asserted - if the protection were absent, this exact path
      // WOULD resolve to this exact file.
      final uniqueSuffix = dir.path.split('/').last; // ties the secret file to THIS test's own temp dir
      final secretPath = '${dir.parent.path}/hp_outside_secret_$uniqueSuffix.txt';
      final secretFile = File(secretPath)..writeAsStringSync('top secret contents');
      addTearDown(() => secretFile.existsSync() ? secretFile.deleteSync() : null);

      final traversal = '../${secretFile.uri.pathSegments.last}';
      final summary = await service.importChats(
        [
          chatOf([
            msg('1', DateTime(2026, 9, 19, 10, 0), text: '',
                files: [DetectedFile(path: traversal, filename: 'secret.txt')]),
          ]),
        ],
        lastDays: 7,
        exportDirPath: dir.path,
      );

      expect(summary.filesExtracted, 0);
      expect(summary.filesUnsupported, 1);
      final id = (await sources.all()).single.id!;
      await sources.setContentTypes(id, files: true);
      final items = await collected.pendingForEnabledSources();
      // The unsupported file item is simply never batchable; its text was
      // never read, so it cannot possibly contain the secret file's content.
      expect(items.where((i) => i.kind == ItemKind.file), isEmpty);
    });

    test('an absolute-path attachment reference is refused the same way', () async {
      final summary = await service.importChats(
        [
          chatOf([
            msg('1', DateTime(2026, 9, 19, 10, 0), text: '',
                files: const [DetectedFile(path: '/etc/passwd', filename: 'passwd')]),
          ]),
        ],
        lastDays: 7,
        exportDirPath: dir.path,
      );
      expect(summary.filesExtracted, 0);
      expect(summary.filesUnsupported, 1);
    });

    test('each file stays correctly associated with its own message, in order, '
        'even with two messages carrying two files each', () async {
      await writeFile('files/m1_a.txt', utf8.encode('перший, перший файл'));
      await writeFile('files/m1_b.txt', utf8.encode('перший, другий файл'));
      await writeFile('files/m2_a.txt', utf8.encode('другий, перший файл'));
      await writeFile('files/m2_b.txt', utf8.encode('другий, другий файл'));

      await service.importChats(
        [
          chatOf([
            msg('101', DateTime(2026, 9, 19, 10, 0), text: '', files: const [
              DetectedFile(path: 'files/m1_a.txt', filename: 'm1_a.txt'),
              DetectedFile(path: 'files/m1_b.txt', filename: 'm1_b.txt'),
            ]),
            msg('102', DateTime(2026, 9, 19, 11, 0), text: '', files: const [
              DetectedFile(path: 'files/m2_a.txt', filename: 'm2_a.txt'),
              DetectedFile(path: 'files/m2_b.txt', filename: 'm2_b.txt'),
            ]),
          ]),
        ],
        lastDays: 7,
        exportDirPath: dir.path,
      );

      final id = (await sources.all()).single.id!;
      await sources.setContentTypes(id, files: true);
      final items = await collected.pendingForEnabledSources();
      final files = items.where((i) => i.kind == ItemKind.file).toList()
        ..sort((a, b) {
          final m = a.messageId.compareTo(b.messageId);
          return m != 0 ? m : a.itemIndex.compareTo(b.itemIndex);
        });

      expect(files, hasLength(4));
      expect(files.map((f) => (f.messageId, f.itemIndex, f.filename)), [
        ('101', 0, 'm1_a.txt'),
        ('101', 1, 'm1_b.txt'),
        ('102', 0, 'm2_a.txt'),
        ('102', 1, 'm2_b.txt'),
      ]);
    });
  });

  group('readExportDirectory (background isolate)', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('hp_import_'));
    tearDown(() => dir.deleteSync(recursive: true));

    Future<void> writeJson(String content) =>
        File('${dir.path}/result.json').writeAsString(content);

    test('reads and parses the result.json inside the selected folder', () async {
      await writeJson(singleChatExport);
      final preview = await TelegramImportService.readExportDirectory(dir.path);
      expect(preview.exportDirPath, dir.path);
      expect(preview.parseResult.chats.single.name, 'Клас 10-А');
      expect(preview.parseResult.totalMessages, 4);
      expect(preview.attachmentsFolderMissing, isFalse); // no files referenced at all
    });

    test('reports which attachment folder is present', () async {
      await writeJson(filesAndLinksExport);
      await Directory('${dir.path}/files').create();
      final preview = await TelegramImportService.readExportDirectory(dir.path);
      expect(preview.missingAttachmentFolders, isEmpty);
      expect(preview.attachmentsFolderMissing, isFalse);
    });

    test('reports a missing attachment folder without failing the read', () async {
      await writeJson(filesAndLinksExport); // references files/... but no such folder exists
      final preview = await TelegramImportService.readExportDirectory(dir.path);
      expect(preview.missingAttachmentFolders, {'files'});
      expect(preview.attachmentsFolderMissing, isTrue);
      expect(preview.parseResult.chats, isNotEmpty); // still parsed successfully
    });

    test('a folder that does not exist at all gives a readable error', () async {
      await expectLater(
        TelegramImportService.readExportDirectory('${dir.path}/nope'),
        throwsA(isA<ImportFormatException>().having((e) => e.message, 'message', contains('does not exist'))),
      );
    });

    test('a folder without result.json gives a readable error naming it', () async {
      // dir exists, but nothing was written into it.
      await expectLater(
        TelegramImportService.readExportDirectory(dir.path),
        throwsA(isA<ImportFormatException>().having((e) => e.message, 'message', contains('result.json'))),
      );
    });

    test('a result.json that is not a usable export gives a readable error', () async {
      await writeJson('hello');
      await expectLater(
        TelegramImportService.readExportDirectory(dir.path),
        throwsA(isA<ImportFormatException>().having((e) => e.message, 'message', contains('not valid JSON'))),
      );
    });
  });
}
