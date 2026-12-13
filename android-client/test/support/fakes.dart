import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/remote/api_models.dart';
import 'package:homework_planner/data/remote/pc_api.dart';
import 'package:homework_planner/domain/collected_item.dart';
import 'package:homework_planner/domain/pc_settings.dart';
import 'package:homework_planner/domain/source.dart';
import 'package:homework_planner/domain/timetable.dart';
import 'package:homework_planner/services/sync_service.dart';

const PcSettings testSettings =
    PcSettings(baseUrl: 'http://pc.test:8080', token: 'test-token');

TelegramItem tg(
  String id,
  String text,
  DateTime at, {
  String chat = 'class-10a',
  String? sender = 'Вчителька Іванова',
  String? replyTo,
}) =>
    TelegramItem(
      chatId: chat,
      messageId: id,
      text: text,
      timestamp: at,
      sender: sender,
      replyToMessageId: replyTo,
    );

Map<String, dynamic> taskJson({
  required String id,
  required String title,
  required List<Map<String, dynamic>> sources,
  String? subject,
  String? description,
  String? deadline,
  String? priority = 'high',
  String? status = 'open',
  Object confidence = 0.5,
}) =>
    {
      'task_id': id,
      'subject': subject,
      'title': title,
      'description': description,
      'deadline': deadline,
      'priority': priority,
      'status': status,
      'confidence': confidence,
      'sources': sources,
    };

/// A telegram source pointing at message [index] of the submitted [request]
/// (using the aliases the request contains, exactly as the PC would).
Map<String, dynamic> tgSource(Map<String, dynamic> request, [int index = 0]) {
  final m = (request['telegram_messages'] as List<dynamic>)[index]
      as Map<String, dynamic>;
  return {
    'source_type': 'telegram',
    'chat_id': m['chat_id'],
    'message_id': m['message_id'],
    'website_id': null,
    'page_url': null,
    'assignment_id': null,
  };
}

Map<String, dynamic> webSource(Map<String, dynamic> request, [int index = 0]) {
  final p = (request['website_pages'] as List<dynamic>)[index]
      as Map<String, dynamic>;
  return {
    'source_type': 'website',
    'chat_id': null,
    'message_id': null,
    'website_id': p['website_id'],
    'page_url': p['page_url'],
    'assignment_id': p['assignment_id'],
  };
}

Map<String, dynamic> resultEnvelope(
  String jobId,
  List<Map<String, dynamic>> tasks,
) =>
    {
      'protocol_version': '1.0.0',
      'job_id': jobId,
      'status': 'completed',
      'tasks': tasks,
      'generated_at': '2026-09-20T12:00:00',
    };

/// A PcApi whose behaviour each test scripts with closures. By default every
/// job is accepted and immediately completed with one task built from the
/// request that created it.
class ScriptedApi implements PcApi {
  final List<Map<String, dynamic>> submitted = [];
  final Map<String, Map<String, dynamic>> requestsByJob = {};
  int statusCalls = 0;
  int resultCalls = 0;
  int closeCalls = 0;

  Future<String> Function(Map<String, dynamic> request, int n)? submitHandler;
  Future<JobStatusInfo> Function(String jobId, int call)? statusHandler;
  Future<Map<String, dynamic>> Function(String jobId, int call)? resultHandler;

  @override
  Future<HealthInfo> health() async =>
      const HealthInfo(protocolVersion: '1.0.0', modelName: 'test-model');

  @override
  Future<void> checkToken() async {}

  @override
  Future<String> submitJob(Map<String, dynamic> request) async {
    submitted.add(request);
    final n = submitted.length;
    final handler = submitHandler;
    final id = handler != null ? await handler(request, n) : 'job-$n';
    requestsByJob[id] = request;
    return id;
  }

  @override
  Future<JobStatusInfo> jobStatus(String jobId) async {
    statusCalls++;
    final handler = statusHandler;
    if (handler != null) return handler(jobId, statusCalls);
    return JobStatusInfo(jobId: jobId, state: JobState.completed);
  }

  @override
  Future<Map<String, dynamic>> jobResult(String jobId) async {
    resultCalls++;
    final handler = resultHandler;
    if (handler != null) return handler(jobId, resultCalls);
    return defaultResult(jobId);
  }

  Map<String, dynamic> defaultResult(String jobId) {
    final request = requestsByJob[jobId]!;
    return resultEnvelope(jobId, [
      taskJson(
        id: 't-$jobId',
        subject: 'Математика',
        title: 'Параграф 12, номери 3-8',
        deadline: '2026-09-21',
        sources: [tgSource(request)],
      ),
    ]);
  }

  @override
  void close() => closeCalls++;
}

/// A SyncService wired to in-memory storage, a scripted API and a fake clock
/// (sleeping advances the clock instantly, so polling tests run in no time).
class Harness {
  Harness({
    SyncPolicy policy = const SyncPolicy(),
    PcSettings settings = testSettings,
    ScriptedApi? api,
    TimetableRepository? timetable,
  })  : api = api ?? ScriptedApi(),
        settingsStore = InMemorySettingsStore(settings) {
    service = SyncService(
      allowSyntheticTelegram: true,
      settings: settingsStore,
      outbox: outbox,
      tasks: tasks,
      collected: collected,
      sourceRepo: sources,
      timetable: timetable,
      apiFactory: (_) {
        factoryCalls++;
        return this.api;
      },
      policy: policy,
      now: () => clock,
      sleep: (d) async {
        slept.add(d);
        clock = clock.add(d);
      },
    );
  }

  final ScriptedApi api;
  final InMemorySettingsStore settingsStore;
  final InMemoryTaskRepository tasks = InMemoryTaskRepository();
  final InMemoryOutboxRepository outbox = InMemoryOutboxRepository();
  final InMemorySourceRepository sources = InMemorySourceRepository();
  late final InMemoryCollectedRepository collected =
      InMemoryCollectedRepository(sources);
  late final SyncService service;

  DateTime clock = DateTime(2026, 9, 20, 12, 0, 0);
  final List<Duration> slept = [];
  int factoryCalls = 0;

  /// Two messages about the same homework, written "today" (per [clock]).
  Future<int> enqueueToday([List<TelegramItem>? items]) => service.enqueue(
        telegram: items ??
            [
              tg('1002', 'Домашнє завдання з математики: параграф 12, номери 3-8. Здати завтра.',
                  DateTime(2026, 9, 20, 10, 0)),
              tg('1004', 'параграф 12 номери 3-8, здати завтра', DateTime(2026, 9, 20, 10, 5)),
            ],
        pages: const [],
        subjectHints: const ['Математика', 'Фізика'],
      );

  /// Stores collected messages for a Telegram chat (enabled unless told
  /// otherwise). Only the "Messages" content type is switched on here; use
  /// [enableLinks]/[enableFiles] for link/file-focused tests.
  Future<MonitoredSource> addSource(
    String chatId,
    List<TelegramItem> messages, {
    bool enabled = true,
  }) async {
    final r = await sources.upsert(
      type: 'telegram',
      externalId: chatId,
      displayName: chatId,
      now: clock,
    );
    final id = r.source.id!;
    if (enabled) await sources.setEnabled(id, true);
    for (final m in messages) {
      await collected.upsertMessage(
        sourceId: id,
        messageId: m.messageId,
        sentAt: m.timestamp,
        now: clock,
        text: m.text,
        sender: m.sender,
        replyTo: m.replyToMessageId,
      );
    }
    return (await sources.all()).firstWhere((s) => s.id == id);
  }

  Future<void> enableLinks(MonitoredSource source) =>
      sources.setContentTypes(source.id!, links: true);

  Future<void> enableFiles(MonitoredSource source) =>
      sources.setContentTypes(source.id!, files: true);

  /// Records an unresolved link within a message of [source] (the message's
  /// own text is empty, matching "a message that is only a link").
  Future<void> addLink(MonitoredSource source, String messageId, String url, DateTime sentAt) =>
      collected.upsertMessage(
        sourceId: source.id!,
        messageId: messageId,
        sentAt: sentAt,
        now: clock,
        text: '',
        links: [DetectedLink(url)],
      );

  /// Records an already-extracted file attachment within a message of
  /// [source] (skips CollectionService entirely, matching how a local file
  /// is resolved eagerly at import time).
  Future<void> addResolvedFile(
    MonitoredSource source,
    String messageId,
    DateTime sentAt, {
    required String filename,
    required String text,
  }) =>
      collected.upsertMessage(
        sourceId: source.id!,
        messageId: messageId,
        sentAt: sentAt,
        now: clock,
        text: '',
        files: [
          ResolvedFile(filename: filename, resolveState: ResolveState.resolved, text: text),
        ],
      );
}
