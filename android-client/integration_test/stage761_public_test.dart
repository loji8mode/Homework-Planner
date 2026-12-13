import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';

import 'package:homework_planner/data/local/app_database.dart';
import 'package:homework_planner/data/local/attachment_store.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/local/secure_secret_store.dart';
import 'package:homework_planner/data/local/sqlite_academic_store.dart';
import 'package:homework_planner/data/local/sqlite_collected_repository.dart';
import 'package:homework_planner/data/local/sqlite_college_repository.dart';
import 'package:homework_planner/data/local/sqlite_outbox_repository.dart';
import 'package:homework_planner/data/local/sqlite_source_repository.dart';
import 'package:homework_planner/data/local/sqlite_task_repository.dart';
import 'package:homework_planner/data/remote/backend_installation.dart';
import 'package:homework_planner/data/remote/pc_api_client.dart';
import 'package:homework_planner/data/sources/college_transport.dart';
import 'package:homework_planner/domain/collected_item.dart';
import 'package:homework_planner/domain/college.dart';
import 'package:homework_planner/domain/pc_settings.dart';
import 'package:homework_planner/l10n/generated/app_localizations.dart';
import 'package:homework_planner/presentation/app_controller.dart';
import 'package:homework_planner/presentation/found_assignments_page.dart';
import 'package:homework_planner/services/collection_service.dart';
import 'package:homework_planner/services/college_detection.dart';
import 'package:homework_planner/services/college_service.dart';
import 'package:homework_planner/services/connection_probe.dart';
import 'package:homework_planner/services/sync_service.dart';
import 'package:homework_planner/services/telegram_import_service.dart';

class _OfflineCollegeTransport implements CollegeTransport {
  @override
  Future<void> clearSession() async {}
  @override
  Future<CollegeResponse> get(Uri url, {required int maxBytes}) =>
      throw StateError('No real LCloud access in the synthetic fixture');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'public HTTPS uses the existing installation and reviews synthetic Qwen output',
    (tester) async {
      final (
        dir,
        db,
        app,
        taskRepo,
        detector,
        proposalTitle,
      ) = (await tester.runAsync(() async {
        final backend = BackendInstallation(
          SecureStorageSecretStore(),
          internal: false,
        );
        final approved = await backend.credentials(const PcSettings());
        expect(approved?.baseUrl, permanentBackend);
        expect(approved?.token.startsWith('installation.'), isTrue);
        expect(backend.approvalPending, isFalse);

        final probe = PcApiClient(
          baseUrl: approved!.baseUri,
          token: approved.token,
          authenticatedHealth: true,
        );
        final status = await probeConnection(probe, DateTime.now());
        probe.close();
        expect(status.isHealthy, isTrue);
        expect(status.llamaReachable, isTrue);
        expect(status.modelName, 'Qwen3.5-9B-Q6_K.gguf');

        final dir = await Directory.systemTemp.createTemp('stage761-public');
        final db = await AppDatabase.open(
          factory: databaseFactory,
          path: '${dir.path}/fixture.db',
        );
        final academic = SqliteAcademicStore(db.db);
        await academic.saveSubject(name: 'Бази даних');
        final sources = SqliteSourceRepository(db.db);
        final outbox = SqliteOutboxRepository(db.db);
        final collected = SqliteCollectedRepository(db.db);
        final taskRepo = SqliteTaskRepository(db.db);
        final repo = SqliteCollegeRepository(db.db);
        final detector = CollegeDetection(
          db.db,
          academic: academic,
          requireAiConsent: true,
        );
        final now = DateTime.now();
        final source = await sources.upsert(
          type: 'website',
          externalId: collegeOrigin.host,
          displayName: 'Synthetic college fixture',
          now: now,
        );
        await sources.setEnabled(source.source.id!, true);
        const target = 'synthetic-course';
        await repo.monitor(const CollegeChoice(target, 'Synthetic course'));
        const work =
            'Бази даних: домашнє завдання — напишіть два SQL-запити і здайте файл до 20.12.2026. Поза навчанням: після пари ідемо за піцою.';
        final page = CollegePage(
          key: 'synthetic-sql',
          url: collegeOrigin.resolve('/synthetic-sql'),
          title: 'SQL',
          description: work,
          subject: 'Бази даних',
        );
        await repo.save(
          sourceId: source.source.id!,
          target: target,
          page: page,
          files: [],
          seenFiles: {},
          now: now,
        );
        await detector.setAiConsent(true);
        final settings = InMemorySettingsStore(const PcSettings());
        PcApiClient api(PcSettings s) => PcApiClient(
          baseUrl: s.baseUri,
          token: s.token,
          authenticatedHealth: true,
        );
        final sync = SyncService(
          settings: settings,
          outbox: outbox,
          tasks: taskRepo,
          apiFactory: api,
          connectionSettings: backend.credentials,
          collegeDetection: detector,
          academic: academic,
        );
        expect(
          await sync.enqueue(
            telegram: [],
            pages: [
              WebPageItem(
                siteId: collegeOrigin.host,
                pageKey: page.key,
                content: work,
                fetchedAt: now,
                keepIdentityLocal: true,
                pageUrl: page.url.toString(),
              ),
            ],
            subjectHints: ['Бази даних'],
          ),
          1,
        );
        final report = await sync.syncPending();
        expect(report.outcome, SyncOutcome.completed);
        expect(await taskRepo.all(), isEmpty);
        final pending = (await detector.remoteReviews()).single;
        final proposalTitle = pending.payload['title'] as String;
        expect(
          '${pending.payload['title']} ${pending.payload['description']}'
              .toLowerCase(),
          contains('sql'),
        );
        expect(pending.payload['deadline'], '2026-12-20');

        final attachments = AttachmentStore.forDatabase(db.db.path);
        final app = AppController(
          settingsStore: settings,
          taskRepo: taskRepo,
          outboxRepo: outbox,
          sync: sync,
          apiFactory: api,
          sourceRepo: sources,
          collectedRepo: collected,
          timetableRepo: InMemoryTimetableRepository(),
          importService: TelegramImportService(
            sources: sources,
            collected: collected,
            attachmentStore: attachments,
          ),
          collectionService: CollectionService(collected: collected),
          academicStore: academic,
          college: CollegeService(
            repository: repo,
            sources: sources,
            transport: _OfflineCollegeTransport(),
            attachments: attachments,
            detection: detector,
          ),
        );
        await app.init();
        return (dir, db, app, taskRepo, detector, proposalTitle);
      }))!;
      addTearDown(() async {
        app.college?.dispose();
        app.dispose();
        await db.close();
        await dir.delete(recursive: true);
      });
      await tester.pumpWidget(
        ChangeNotifierProvider.value(
          value: app,
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: const FoundAssignmentsPage(
              initialSource: AssignmentSource.college,
            ),
          ),
        ),
      );
      Future<void> show(Finder finder) async {
        for (var tries = 0; tries < 40 && finder.evaluate().isEmpty; tries++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 125)),
          );
          await tester.pump(const Duration(milliseconds: 125));
        }
        expect(finder, findsOneWidget);
      }

      final proposal = find.textContaining('Review required');
      final title = find.text(proposalTitle);
      await show(title);
      expect(proposal, findsOneWidget);
      await tester.tap(title.first);
      await tester.pumpAndSettle();
      final confirm = find.widgetWithText(FilledButton, 'Create homework');
      await tester.scrollUntilVisible(
        confirm,
        240,
        scrollable: find
            .descendant(
              of: find.byType(ListView).first,
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      await tester.tap(confirm);
      for (var attempt = 0; attempt < 20; attempt++) {
        await tester.pump(const Duration(milliseconds: 100));
        final saved = await tester.runAsync(taskRepo.all);
        if (saved?.isNotEmpty == true) break;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
      }
      await tester.runAsync(() async {
        final saved = (await taskRepo.all()).single;
        expect(saved.deadline, '2026-12-20');
        expect(saved.sources.single.pageKey, 'synthetic-sql');
        expect(await detector.remoteReviews(), isEmpty);
      });
      debugPrint(
        'STAGE761 verified approved HTTPS, model, asynchronous result, and user confirmation.',
      );
    },
  );
}
