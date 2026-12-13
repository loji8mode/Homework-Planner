import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/task.dart';
import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/attachment_store.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/local/sqlite_collected_repository.dart';
import 'package:homework_planner/data/local/sqlite_college_repository.dart';
import 'package:homework_planner/data/local/sqlite_outbox_repository.dart';
import 'package:homework_planner/data/local/sqlite_source_repository.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/data/remote/api_models.dart';
import 'package:homework_planner/data/sources/college_transport.dart';
import 'package:homework_planner/data/sources/lcloud_parser.dart';
import 'package:homework_planner/diagnostics/eligibility.dart';
import 'package:homework_planner/domain/college.dart';
import 'package:homework_planner/domain/college_homework.dart';
import 'package:homework_planner/domain/source_connection.dart';
import 'package:homework_planner/services/college_detection.dart';
import 'package:homework_planner/services/college_service.dart';
import 'package:homework_planner/services/sync_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../support/fakes.dart';

const _catalog = '''
<h5 class="card-title"><a href="/ebook/456">Test Mathematics</a></h5>
<a href="/plan/123/course/789">Test course</a>
<a href="https://untrusted.invalid/ebook/999">Ignore external subject</a>
''';
const _subject =
    '<a href="/lesson?thema_id=TEST|a|b|cc&amp;session=PRIVATE_QUERY_SENTINEL">Lesson one</a>';
const _lesson = '''
<h1 class="text-center">Test lesson</h1>
<div class="card-body"><h5 class="card-title">Додаткові матеріали</h5>
<div class="ck-content">Background reading. <a href="/assets/worksheet.pdf">Worksheet</a></div></div>
''';

String _assigned({
  String title = 'Practical work 2',
  String due = '12.11.2026',
  String description = 'Complete exercises 1–5. Use the attached worksheet.',
}) => jsonEncode({
  'list_end': true,
  'text':
      '''
  <ul id="my_add_task">
  <li><button data-pid="31" class="filter_by_predmet">Test Mathematics</button></li>
  <li id="task9991" class="task-todo-card"><div class="card-body">
    <div class="task-todo-meta"><span class="task_predmet">Test Mathematics</span>
    <span class="task_date"><i class="mdi"></i>до $due 23:59</span></div>
    <h3 class="task_text">$title</h3>
    <div class="task_full_text ck-content">
      <p>$description</p>
      <p>Reference https://college.example.com/assets/info?session=PRIVATE_QUERY_SENTINEL</p>
      <script>PRIVATE_SCRIPT_SENTINEL</script>
      <a href="/assets/worksheet.pdf?token=PRIVATE_FILE_TOKEN">Worksheet</a>
      <a href="https://external.invalid/file.pdf?session=PRIVATE_EXTERNAL_TOKEN">Other resource</a>
    </div>
    <div class="task-todo-author">PRIVATE_PERSON_SENTINEL</div>
    <a href="/?do=nav_plan&amp;func=submit&amp;task_id=9991" class="task_add_done">Submit</a>
  </div></li></ul>''',
});

class _Transport implements CollegeTransport {
  String assignment = _assigned();
  String lesson = _lesson;
  bool expired = false;
  bool paginate = false;
  final visited = <Uri>[];

  @override
  Future<void> clearSession() async {
    expired = true;
  }

  @override
  Future<CollegeResponse> get(Uri url, {required int maxBytes}) async {
    expect(isCollegeUrl(url), isTrue);
    visited.add(url);
    if (expired) return _response(url, '<form><input type="password"></form>');
    if (url.path == '/ebook') return _response(url, _catalog);
    if (url.path == '/ebook/456') return _response(url, _subject);
    if (url.path == '/lesson') return _response(url, lesson);
    if (url.path == '/assets/worksheet.pdf') {
      return _response(
        url,
        '%PDF-1.7 PRIVATE_DOCUMENT_BODY',
        'application/pdf',
      );
    }
    expect(url.queryParameters['func'], 'task_to_do');
    if (paginate && url.queryParameters['page'] == '2') {
      expect(url.queryParameters['predmet_id'], isEmpty);
      return _response(
        url,
        jsonEncode({'list_end': true, 'text': '<ul id="my_add_task"></ul>'}),
      );
    }
    final body = paginate && !url.queryParameters.containsKey('predmet_id')
        ? assignment.replaceFirst('"list_end":true', '"list_end":false')
        : assignment;
    return _response(url, body);
  }

  CollegeResponse _response(
    Uri uri,
    String text, [
    String type = 'text/html',
  ]) => CollegeResponse(
    uri,
    Uint8List.fromList(utf8.encode(text)),
    mimeType: type,
  );
}

class _LongCatalogTransport extends _Transport {
  @override
  Future<CollegeResponse> get(Uri url, {required int maxBytes}) async {
    if (url.path == '/plan/123/course/789') {
      visited.add(url);
      return _response(
        url,
        [
          for (var subject = 1; subject <= 13; subject++)
            '<h5 class="card-title"><a href="/ebook/${500 + subject}">Subject $subject</a></h5>',
        ].join(),
      );
    }
    if (RegExp(r'^/ebook/5(?:0[1-9]|1[0-3])$').hasMatch(url.path)) {
      visited.add(url);
      final subject = url.pathSegments.last;
      return _response(
        url,
        [
          for (var lesson = 1; lesson <= 2; lesson++)
            '<a href="/lesson?thema_id=TEST|a|b|${subject}lesson$lesson">Lesson $lesson</a>',
        ].join(),
      );
    }
    if (url.path == '/lesson') {
      visited.add(url);
      final identity = url.queryParameters['thema_id']!.split('|').last;
      return _response(
        url,
        _lesson.replaceAll('worksheet.pdf', 'worksheet-$identity.pdf'),
      );
    }
    if (url.path.startsWith('/assets/worksheet-')) {
      visited.add(url);
      return _response(url, '%PDF-1.7 FIXTURE', 'application/pdf');
    }
    if (url.queryParameters['func'] == 'task_to_do') {
      visited.add(url);
      final page = int.tryParse(url.queryParameters['page'] ?? '') ?? 1;
      final body = _assigned().replaceAll('9991', '${9900 + page}');
      return _response(
        url,
        page == 8
            ? body
            : body.replaceFirst('"list_end":true', '"list_end":false'),
      );
    }
    return super.get(url, maxBytes: maxBytes);
  }
}

class _Pc extends ScriptedApi {
  @override
  Future<HealthInfo> health() async =>
      const HealthInfo(protocolVersion: '1.1.0');

  @override
  Future<Map<String, dynamic>> jobResult(String jobId) async {
    final request = requestsByJob[jobId]!;
    return {
      ...resultEnvelope(jobId, [
        {
          ...taskJson(
            id: 'model-task',
            title: 'Model guessed title',
            deadline: '2027-01-01',
            sources: [webSource(request)],
          ),
          'attachment_ids': ['a1'],
        },
      ]),
      'protocol_version': '1.1.0',
    };
  }
}

void main() {
  test('collects all selected subjects, lessons, assignment pages and available files', () async {
    sqfliteFfiInit();
    final directory = await Directory.systemTemp.createTemp('hp_full_college_');
    addTearDown(() => directory.delete(recursive: true));
    final db = await AppDatabase.open(
      factory: databaseFactoryFfi,
      path: '${directory.path}/test.db',
    );
    addTearDown(db.close);
    final repository = SqliteCollegeRepository(db.db);
    final transport = _LongCatalogTransport();
    final service = CollegeService(
      repository: repository,
      sources: SqliteSourceRepository(db.db),
      transport: transport,
      attachments: AttachmentStore.forDatabase(db.db.path),
    );
    addTearDown(service.dispose);
    const plan = '/plan/123/course/789';
    await repository.monitor(const CollegeChoice(plan, 'Course'));
    await repository.monitor(const CollegeChoice('assigned', 'Assigned work'));
    final result = await service.refresh();
    expect(result.notices, isEmpty);
    expect(result.pages, 34);
    expect(result.files, 27);
    expect(await repository.pages(plan), hasLength(26));
    expect(await repository.pages('assigned'), hasLength(8));
  });

  test('Hybrid routes ambiguous website content without structured pages or Telegram', () async {
    sqfliteFfiInit();
    final temp = await Directory.systemTemp.createTemp('hp_college_modes_');
    addTearDown(() => temp.delete(recursive: true));
    final db = await AppDatabase.open(
      factory: databaseFactoryFfi,
      path: '${temp.path}/test.db',
    );
    addTearDown(db.close);
    final repo = SqliteCollegeRepository(db.db);
    final source = SqliteSourceRepository(db.db);
    final collected = SqliteCollectedRepository(db.db);
    final tasks = SqliteTaskRepository(db.db);
    final detection = CollegeDetection(db.db);
    final api = _Pc();
    final transport = _Transport()
      ..lesson = _lesson.replaceFirst(
        'Background reading.',
        'Математика: виконайте вправу 7 до 15.11.',
      );
    final college = CollegeService(
      repository: repo,
      sources: source,
      transport: transport,
      detection: detection,
      attachments: AttachmentStore.forDatabase(db.db.path),
    );
    final sync = SyncService(
      settings: InMemorySettingsStore(testSettings),
      tasks: tasks,
      outbox: SqliteOutboxRepository(db.db),
      sourceRepo: source,
      collected: collected,
      apiFactory: (_) => api,
      collegeDetection: detection,
    );
    final tg = await source.upsert(
      type: 'telegram_native',
      externalId: 'fixture-native',
      displayName: 'Private fixture',
      now: DateTime.now(),
    );
    await source.setEnabled(tg.source.id!, true);
    await collected.upsertMessage(
      sourceId: tg.source.id!,
      messageId: '1',
      sentAt: DateTime.now(),
      now: DateTime.now(),
      text: 'TELEGRAM_PRIVATE_SENTINEL',
    );
    await repo.monitor(const CollegeChoice('assigned', 'Assigned'));
    await repo.monitor(
      const CollegeChoice('/lesson?thema_id=TEST%7Ca%7Cb%7Ccc', 'Lesson'),
    );
    expect(await detection.mode(), CollegeProcessingMode.qwen);
    await detection.setMode(CollegeProcessingMode.deterministic);
    expect((await college.refresh()).pages, 2);
    expect(await sync.enqueuePending(), 0);
    final task = (await tasks.all()).single;
    expect(task.deadline, '2026-11-12');
    expect(task.description, contains('23:59'));
    expect(task.sources.where((s) => s.storageKey != null), hasLength(1));
    expect(await detection.reviews(), hasLength(1));
    await tasks.setCompleted(task.id!, DateTime.utc(2026, 11, 10));
    await detection.setMode(CollegeProcessingMode.hybrid);
    expect(await sync.enqueuePending(), 1);
    expect((await sync.syncPending()).outcome, SyncOutcome.completed);
    final wire = jsonEncode(api.submitted.single);
    expect(wire, contains('вправу 7'));
    expect(wire, isNot(contains('Practical work 2')));
    expect(wire, isNot(contains('TELEGRAM_PRIVATE_SENTINEL')));
    expect(wire, isNot(contains('PRIVATE_DOCUMENT_BODY')));
    expect(await sync.enqueuePending(), 0);
    transport.assignment = _assigned(due: '19.11.2026');
    await college.refresh();
    final after = (await tasks.all()).singleWhere((row) => row.id == task.id);
    expect(after.deadline, '2026-11-19');
    expect(after.isDone, isTrue);
    expect(after.sources.where((s) => s.storageKey != null), hasLength(1));
    expect(await sync.enqueuePending(), 0);
  });

  test(
    'LCloud consent is scoped and assigned work stays available locally',
    () async {
      sqfliteFfiInit();
      final temp = await Directory.systemTemp.createTemp('hp_college_consent_');
      addTearDown(() => temp.delete(recursive: true));
      final db = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: '${temp.path}/test.db',
      );
      addTearDown(db.close);
      final repo = SqliteCollegeRepository(db.db);
      final sources = SqliteSourceRepository(db.db);
      final tasks = SqliteTaskRepository(db.db);
      final detector = CollegeDetection(db.db, requireAiConsent: true);
      final service = CollegeService(
        repository: repo,
        sources: sources,
        transport: _Transport(),
        attachments: AttachmentStore.forDatabase(db.db.path),
        detection: detector,
      );
      addTearDown(service.dispose);
      await service.probe();
      await repo.monitor(const CollegeChoice('assigned', 'Assigned'));
      await repo.monitor(
        const CollegeChoice('/lesson?thema_id=TEST%7Ca%7Cb%7Ccc', 'Lesson'),
      );
      await service.refresh();
      expect(await tasks.all(), hasLength(1));
      expect(await detector.qwenPages(), isEmpty);
      await detector.setAiConsent(true);
      expect(await detector.aiConsent(), isTrue);
      expect(await detector.qwenPages(), hasLength(1));
      await service.logout();
      await service.probe(afterSignIn: true);
      expect(await detector.aiConsent(), isFalse);
      expect(await detector.qwenPages(), isEmpty);
      expect(await tasks.all(), hasLength(1));
    },
  );

  test('website AI proposals need confirmation and retries preserve the accepted task', () async {
    sqfliteFfiInit();
    final db = await AppDatabase.open(
      factory: databaseFactoryFfi,
      path: inMemoryDatabasePath,
    );
    addTearDown(db.close);
    final repo = SqliteCollegeRepository(db.db);
    final sources = SqliteSourceRepository(db.db);
    final tasks = SqliteTaskRepository(db.db);
    final detector = CollegeDetection(db.db, requireAiConsent: true);
    final service = CollegeService(
      repository: repo,
      sources: sources,
      transport: _Transport(),
      attachments: AttachmentStore.forDatabase(db.db.path),
      detection: detector,
    );
    addTearDown(service.dispose);
    const target = '/lesson?thema_id=TEST%7Ca%7Cb%7Ccc';
    await service.probe();
    await repo.monitor(const CollegeChoice(target, 'Lesson'));
    await service.refresh();
    final lesson = (await repo.pages(target)).single;
    final proposed = ExtractedTask(
      serverTaskId: 'synthetic-result',
      title: 'Два SQL-запити',
      deadline: '2026-12-20',
      confidence: .95,
      sources: [
        SourceRef.website(siteId: collegeOrigin.host, pageKey: lesson.key),
      ],
    );
    await detector.recordRemoteReviews([proposed]);
    expect(await detector.remoteReviews(), isEmpty);
    await detector.setAiConsent(true);
    await detector.recordRemoteReviews([proposed]);
    final pending = (await detector.remoteReviews()).single;
    expect(await tasks.all(), isEmpty);
    expect(
      await detector.decideRemote(
        pending.key,
        'accepted',
        title: proposed.title,
        deadline: proposed.deadline,
      ),
      isTrue,
    );
    final saved = (await tasks.all()).single;
    expect(saved.sources.first.pageKey, lesson.key);
    expect(saved.deadline, '2026-12-20');
    await tasks.setCompleted(saved.id!, DateTime.now());
    await detector.recordRemoteReviews([proposed]);
    expect(await detector.remoteReviews(), isEmpty);
    expect((await tasks.all()).single.isDone, isTrue);
  });

  test(
    'college logout retires only its sources and keeps confirmed homework',
    () async {
      sqfliteFfiInit();
      final temp = await Directory.systemTemp.createTemp(
        'hp_college_accounts_',
      );
      addTearDown(() => temp.delete(recursive: true));
      final db = await AppDatabase.open(
        factory: databaseFactoryFfi,
        path: '${temp.path}/test.db',
      );
      addTearDown(db.close);
      final repo = SqliteCollegeRepository(db.db);
      final sources = SqliteSourceRepository(db.db);
      final tasks = SqliteTaskRepository(db.db);
      final detector = CollegeDetection(db.db);
      final transport = _Transport();
      final service = CollegeService(
        repository: repo,
        sources: sources,
        transport: transport,
        attachments: AttachmentStore.forDatabase(db.db.path),
        detection: detector,
      );
      addTearDown(service.dispose);
      await service.probe();
      expect(service.status, SourceConnection.connected);
      await detector.setMode(CollegeProcessingMode.deterministic);
      await repo.monitor(
        const CollegeChoice('assigned', 'First account selection'),
      );
      await service.refresh();
      final oldTask = (await tasks.all()).single;
      final oldPage = (await repo.pages('assigned')).single;
      await tasks.setCompleted(oldTask.id!, DateTime.utc(2026, 11, 11));

      transport.expired = true;
      await service.refresh();
      expect(service.status, SourceConnection.expired);
      expect(await detector.qwenPages(), isEmpty);

      await service.logout();
      expect(service.status, SourceConnection.disconnected);
      expect(await repo.monitors(), isEmpty);
      expect(await repo.pages('assigned'), isEmpty);
      expect((await tasks.all()).single.isDone, isTrue);
      expect(await detector.mode(), CollegeProcessingMode.deterministic);

      transport.expired = false;
      transport.assignment = _assigned(due: '19.11.2026');
      await service.probe(afterSignIn: true);
      expect(service.status, SourceConnection.connected);
      await repo.monitor(
        const CollegeChoice('assigned', 'Second account selection'),
      );
      await service.refresh();
      final newPage = (await repo.pages('assigned')).single;
      expect(newPage.key, isNot(oldPage.key));
      final all = await tasks.all();
      expect(all, hasLength(2));
      expect(
        all.singleWhere((task) => task.id == oldTask.id).deadline,
        oldTask.deadline,
      );
      expect(
        all.singleWhere((task) => task.id != oldTask.id).deadline,
        '2026-11-19',
      );
    },
  );

  test('catalog, lesson and assignment fixtures use observed structures', () {
    const parser = LcloudParser();
    final choices = parser.catalog(_catalog, collegeOrigin.resolve('/ebook'));
    expect(choices.map((choice) => choice.target), [
      '/ebook/456',
      '/plan/123/course/789',
    ]);
    final lessons = parser.lessons(
      _subject,
      collegeOrigin.resolve('/ebook/456'),
    );
    expect(lessons.single.target, '/lesson?thema_id=TEST%7Ca%7Cb%7Ccc');
    final lesson = parser.lesson(
      _lesson,
      collegeOrigin.resolve(lessons.single.target),
    );
    expect(lesson.assignmentId, isNull);
    expect(lesson.description, contains('Background reading'));
    final parsed = parser.assignments(_assigned());
    expect(parsed.subjects.single.target, 'assigned:31');
    expect(parsed.pages.single.assignmentId, '9991');
    expect(parsed.pages.single.deadline, '2026-11-12');
    expect(parsed.pages.single.deadlineTime, '23:59');
    expect(
      parsed.pages.single.resources.where((r) => r.download),
      hasLength(1),
    );
    for (final secret in [
      'PRIVATE_QUERY_SENTINEL',
      'PRIVATE_SCRIPT_SENTINEL',
      'PRIVATE_PERSON_SENTINEL',
    ]) {
      expect(parsed.pages.single.taskContext, isNot(contains(secret)));
    }
    expect(
      parser.assignments(_assigned(due: '30.02.2026')).pages.single.deadline,
      isNull,
    );
  });

  test('HTML login and malformed assignment response fail with distinct diagnostics', () {
    const parser = LcloudParser();
    expect(
      () => parser.assignments('<input type="password">'),
      throwsA(
        isA<CollegeException>().having((e) => e.expired, 'expired', true),
      ),
    );
    expect(
      () => parser.assignments('{"unexpected":"payload"}'),
      throwsA(
        isA<CollegeException>().having((e) => e.expired, 'expired', false),
      ),
    );
  });

  test('selected assignment refresh, metadata-only sync, retention and edited due date', () async {
    sqfliteFfiInit();
    final temp = await Directory.systemTemp.createTemp('hp_college_');
    addTearDown(() => temp.delete(recursive: true));
    final db = await AppDatabase.open(
      factory: databaseFactoryFfi,
      path: '${temp.path}/test.db',
    );
    addTearDown(db.close);
    final repo = SqliteCollegeRepository(db.db);
    final source = SqliteSourceRepository(db.db);
    final collected = SqliteCollectedRepository(db.db);
    final tasks = SqliteTaskRepository(db.db);
    final store = AttachmentStore.forDatabase(db.db.path);
    final transport = _Transport()..paginate = true;
    final now = DateTime(2026, 11, 9);
    final college = CollegeService(
      repository: repo,
      sources: source,
      transport: transport,
      attachments: store,
      now: () => now,
    );
    final api = _Pc();
    final sync = SyncService(
      settings: InMemorySettingsStore(testSettings),
      tasks: tasks,
      outbox: SqliteOutboxRepository(db.db),
      sourceRepo: source,
      collected: collected,
      apiFactory: (_) => api,
      now: () => now,
    );
    final choices = await college.catalog();
    expect(
      (await college.browse(
        choices.firstWhere((c) => c.target == '/ebook/456'),
      )).single.target,
      '/lesson?thema_id=TEST%7Ca%7Cb%7Ccc',
    );
    await repo.monitor(choices.firstWhere((c) => c.target == 'assigned'));
    await repo.monitor(choices.firstWhere((c) => c.target == 'assigned:31'));
    final first = await college.refresh();
    expect((first.pages, first.changed, first.files), (1, 1, 1));
    expect(
      transport.visited.any((uri) => uri.queryParameters['func'] == 'submit'),
      isFalse,
    );
    expect((await repo.pages('assigned')).single.files, ['worksheet.pdf']);
    expect((await collected.pendingForEnabledSources()), hasLength(2));
    await repo.setEnabled('assigned', false);
    await repo.setEnabled('assigned:31', false);
    expect(await collected.pendingForEnabledSources(), isEmpty);
    expect((await explainEligibility(db.db, collected)).consistent, isTrue);
    await repo.setEnabled('assigned', true);

    expect(await sync.enqueuePending(), 1);
    expect((await sync.syncPending()).outcome, SyncOutcome.completed);
    final wire = jsonEncode(api.submitted.single);
    for (final secret in [
      'PRIVATE_',
      'college.example.com',
      '9991',
      temp.path,
      'file://',
    ]) {
      expect(wire, isNot(contains(secret)));
    }
    expect(wire, contains('worksheet.pdf'));
    final initial = (await tasks.all()).single;
    expect(
      (initial.title, initial.deadline, initial.deadlineSource),
      ('Practical work 2', '2026-11-12', 'website'),
    );
    final file = initial.sources.singleWhere((s) => s.attachmentId != null);
    expect(
      await store.file(file.storageKey!).readAsString(),
      '%PDF-1.7 PRIVATE_DOCUMENT_BODY',
    );
    await tasks.setCompleted(initial.id!, now);

    expect((await college.refresh()).changed, 0);
    expect(await sync.enqueuePending(), 0);
    transport.assignment = _assigned(
      title: 'Updated work',
      due: '16.11.2026',
      description: 'Only exercise 1.',
    );
    expect((await college.refresh()).changed, 1);
    expect(await sync.enqueuePending(), 1);
    expect((await sync.syncPending()).outcome, SyncOutcome.completed);
    final updated = (await tasks.all()).single;
    expect(
      (updated.id, updated.title, updated.deadline, updated.completedAt),
      (initial.id, 'Updated work', '2026-11-16', now),
    );
    expect(updated.description, contains('Only exercise 1.'));
    expect(
      updated.sources.singleWhere((s) => s.attachmentId != null).attachmentId,
      file.attachmentId,
    );

    transport.expired = true;
    expect((await college.refresh()).notices.single, contains('Sign in again'));
    expect(
      (await repo.monitors()).firstWhere((m) => m.enabled).error,
      contains('expired'),
    );
    expect((await tasks.all()).single.deadline, '2026-11-16');
    expect((await repo.pages('assigned')).single.title, 'Updated work');
  });
}
