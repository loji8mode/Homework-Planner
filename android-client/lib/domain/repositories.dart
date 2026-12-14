import 'alias_map.dart';
import 'pc_settings.dart';
import 'source.dart';
import 'task.dart';

abstract interface class TaskRepository {
  Future<List<StoredTask>> all();
  Future<StoredTask?> byId(int id);

  /// Inserts tasks whose id is null and updates the others (including their
  /// sources). Never deletes anything.
  Future<void> save(List<StoredTask> tasks);

  /// Sets or clears the user's completion mark.
  Future<void> setCompleted(int id, DateTime? completedAt);
  Future<void> setPersonalStatus(int id, TaskPersonalStatus status);
}

/// Life cycle of one batch waiting to be processed by the PC.
///
/// pending   - stored on the phone, not (or no longer) known to the server
/// submitted - server accepted it; waiting for / fetching the result
/// done      - result validated and merged into the tasks
/// failed    - needs the user's attention; will not be retried automatically
enum OutboxState { pending, submitted, done, failed }

class OutboxJob {
  const OutboxJob({
    this.id,
    required this.state,
    required this.request,
    required this.aliases,
    required this.createdAt,
    required this.updatedAt,
    this.serverJobId,
    this.attempts = 0,
    this.lastErrorCode,
    this.lastErrorMessage,
  });

  final int? id;
  final OutboxState state;

  /// The exact JSON body for POST /api/v1/jobs. Kept until the result is
  /// accepted because the server does not persist inputs.
  final Map<String, dynamic> request;
  final AliasMap aliases;
  final String? serverJobId;

  /// Counted failures (not every retry counts; see SyncService).
  final int attempts;
  final String? lastErrorCode;
  final String? lastErrorMessage;
  final DateTime createdAt;
  final DateTime updatedAt;

  int get telegramCount =>
      (request['telegram_messages'] as List<dynamic>?)?.length ?? 0;
  int get pageCount =>
      (request['website_pages'] as List<dynamic>?)?.length ?? 0;

  OutboxJob copyWith({
    int? id,
    OutboxState? state,
    String? serverJobId,
    bool clearServerJobId = false,
    int? attempts,
    String? lastErrorCode,
    String? lastErrorMessage,
    bool clearError = false,
    DateTime? updatedAt,
  }) =>
      OutboxJob(
        id: id ?? this.id,
        state: state ?? this.state,
        request: request,
        aliases: aliases,
        serverJobId: clearServerJobId ? null : (serverJobId ?? this.serverJobId),
        attempts: attempts ?? this.attempts,
        lastErrorCode: clearError ? null : (lastErrorCode ?? this.lastErrorCode),
        lastErrorMessage:
            clearError ? null : (lastErrorMessage ?? this.lastErrorMessage),
        createdAt: createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
      );
}

abstract interface class OutboxRepository {
  /// Returns the job with its new id.
  Future<OutboxJob> add(OutboxJob job);
  Future<void> update(OutboxJob job);

  /// Jobs in state pending or submitted, oldest first.
  Future<List<OutboxJob>> unfinished();
  Future<List<OutboxJob>> forDocument(String group);

  /// Newest first.
  Future<List<OutboxJob>> recent({int limit = 20});
}

abstract interface class SettingsStore {
  Future<PcSettings> load();
  Future<void> save(PcSettings settings);
}

/// Storage for secrets (the API token now; website credentials later).
abstract interface class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

abstract interface class SourceRepository {
  Future<List<MonitoredSource>> all();

  /// Inserts the source (DISABLED, messages ON, links/files OFF) if
  /// (type, externalId) is new; otherwise refreshes its name/kind/import
  /// time and leaves `enabled` and the content-type toggles as the user set
  /// them.
  Future<SourceUpsert> upsert({
    required String type,
    required String externalId,
    required String displayName,
    required DateTime now,
    String? kind,
  });

  Future<void> setEnabled(int id, bool enabled);

  /// Sets one or more content-type toggles; an omitted argument is left
  /// unchanged.
  Future<void> setContentTypes(int id, {bool? messages, bool? links, bool? files});
}

/// Messages, links and files collected from monitored sources, kept on the
/// phone. A link or file starts [ResolveState.unresolved] and only becomes
/// eligible for batching once something (see CollectionService) has fetched
/// or extracted its text.
abstract interface class CollectedRepository {
  /// Records what a collector found for one message: its own text (stored
  /// only when it has any - a message that is only a link or a file has no
  /// message item, just its link/file items) plus any links/files found
  /// within it. A new item becomes
  /// unresolved/pending; an unchanged one is left alone; a changed one (the
  /// message was edited, or the same link/file position now has different
  /// content) resets to unresolved/pending so it is fetched and sent again.
  ///
  /// [files] are already-extracted (or already-failed) - see [ResolvedFile] -
  /// because extracting a local attachment is fast enough to do at import
  /// time, unlike a link, which needs a real network fetch and so is left
  /// [ResolveState.unresolved] for [CollectionService] to pick up later.
  Future<UpsertStats> upsertMessage({
    required int sourceId,
    required String messageId,
    required DateTime sentAt,
    required DateTime now,
    required String text,
    String? sender,
    String? replyTo,
    List<DetectedLink> links = const [],
    List<ResolvedFile> files = const [],
  });

  /// Items of [kind] that still need fetching/extracting, belonging to
  /// ENABLED sources that also have that content type switched on: every
  /// unresolved one, plus - only when [retryFailedBefore] is given - failed
  /// ones whose last attempt was at or before that time (transient failures
  /// such as a timeout deserve another try; a permanent "unsupported" never
  /// comes back). Unresolved items come first, then oldest first, at most
  /// [limit] - for CollectionService.
  Future<List<CollectedItem>> unresolvedForEnabledSources({
    required ItemKind kind,
    int limit = 20,
    DateTime? retryFailedBefore,
  });

  Future<void> markResolved(int itemId, {required String text, required DateTime resolvedAt});
  Future<void> markUnsupported(int itemId, {required String reason, required DateTime resolvedAt});
  Future<void> markFailed(int itemId, {required String error, required DateTime resolvedAt});

  /// Batchable items (resolved, pending) of ENABLED sources with the
  /// matching content type switched on, oldest first.
  Future<List<CollectedItem>> pendingForEnabledSources();

  Future<void> markQueued(List<int> itemIds, int jobId);

  /// Marks every item that belongs to [jobId] as processed.
  Future<void> markJobProcessed(int jobId);

  /// Counts per source id.
  Future<Map<int, SourceCounts>> countsBySource();
}
