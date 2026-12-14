import '../../domain/pc_settings.dart';
import '../../domain/repositories.dart';
import '../../domain/source.dart';
import '../../domain/task.dart';
import '../../domain/timetable.dart';

/// Pure-Dart in-memory implementations. Used by unit tests and by
/// tool/live_smoke.dart so the real sync pipeline can run without a database.

class InMemoryTaskRepository implements TaskRepository {
  final List<StoredTask> _tasks = [];
  int _nextId = 1;

  @override
  Future<List<StoredTask>> all() async => List<StoredTask>.of(_tasks);

  @override
  Future<StoredTask?> byId(int id) async {
    for (final t in _tasks) {
      if (t.id == id) return t;
    }
    return null;
  }

  @override
  Future<void> save(List<StoredTask> tasks) async {
    for (final t in tasks) {
      if (t.id == null) {
        _tasks.add(t.copyWith(id: _nextId++));
      } else {
        final i = _tasks.indexWhere((x) => x.id == t.id);
        if (i >= 0) {
          final current = _tasks[i];
          _tasks[i] = t
              .copyWith(
                personalStatus: current.personalStatus,
                recordType: current.recordType,
              )
              .withCompletedAt(current.completedAt);
        } else {
          _tasks.add(t);
        }
      }
    }
  }

  @override
  Future<void> setCompleted(int id, DateTime? completedAt) async {
    final i = _tasks.indexWhere((x) => x.id == id);
    if (i >= 0) _tasks[i] = _tasks[i].withCompletedAt(completedAt);
  }

  @override
  Future<void> setPersonalStatus(int id, TaskPersonalStatus status) async {
    final i = _tasks.indexWhere((x) => x.id == id);
    if (i >= 0) _tasks[i] = _tasks[i].copyWith(personalStatus: status);
  }
}

class InMemoryOutboxRepository implements OutboxRepository {
  final List<OutboxJob> _jobs = [];
  int _nextId = 1;

  @override
  Future<OutboxJob> add(OutboxJob job) async {
    final stored = job.copyWith(id: _nextId++);
    _jobs.add(stored);
    return stored;
  }

  @override
  Future<void> update(OutboxJob job) async {
    final i = _jobs.indexWhere((x) => x.id == job.id);
    if (i >= 0) _jobs[i] = job;
  }

  @override
  Future<List<OutboxJob>> unfinished() async => [
        for (final j in _jobs)
          if (j.state == OutboxState.pending || j.state == OutboxState.submitted) j,
      ];

  @override
  Future<List<OutboxJob>> forDocument(String group) async => _jobs.where((job) => job.aliases.documentGroup == group).toList();

  @override
  Future<List<OutboxJob>> recent({int limit = 20}) async =>
      _jobs.reversed.take(limit).toList();
}

class InMemorySettingsStore implements SettingsStore {
  InMemorySettingsStore([PcSettings initial = const PcSettings()])
      : _settings = initial;

  PcSettings _settings;

  @override
  Future<PcSettings> load() async => _settings;

  @override
  Future<void> save(PcSettings settings) async => _settings = settings;
}

class InMemorySecretStore implements SecretStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;

  @override
  Future<void> delete(String key) async => _values.remove(key);
}

class InMemorySourceRepository implements SourceRepository {
  final List<MonitoredSource> _items = [];
  int _nextId = 1;

  @override
  Future<List<MonitoredSource>> all() async => List<MonitoredSource>.of(_items);

  @override
  Future<SourceUpsert> upsert({
    required String type,
    required String externalId,
    required String displayName,
    required DateTime now,
    String? kind,
  }) async {
    final i = _items.indexWhere((s) => s.type == type && s.externalId == externalId);
    if (i == -1) {
      final created = MonitoredSource(
        id: _nextId++,
        type: type,
        externalId: externalId,
        displayName: displayName,
        kind: kind,
        enabled: false,
        createdAt: now,
        lastImportedAt: now,
      );
      _items.add(created);
      return SourceUpsert(created, true);
    }
    _items[i] = _items[i].copyWith(
      displayName: displayName,
      kind: kind,
      lastImportedAt: now,
    );
    return SourceUpsert(_items[i], false);
  }

  @override
  Future<void> setEnabled(int id, bool enabled) async {
    final i = _items.indexWhere((s) => s.id == id);
    if (i >= 0) _items[i] = _items[i].copyWith(enabled: enabled);
  }

  @override
  Future<void> setContentTypes(
    int id, {
    bool? messages,
    bool? links,
    bool? files,
  }) async {
    final i = _items.indexWhere((s) => s.id == id);
    if (i >= 0) {
      _items[i] = _items[i].copyWith(
        collectMessages: messages,
        collectLinks: links,
        collectFiles: files,
      );
    }
  }
}

class _Row {
  _Row({
    required this.id,
    required this.sourceId,
    required this.messageId,
    required this.itemIndex,
    required this.kind,
    required this.sentAt,
    this.sender,
    this.replyTo,
    this.url,
    this.filename,
    this.mimeType,
    this.caption,
    this.storageKey,
    this.attachmentContext,
    this.text,
    this.resolveState = ResolveState.resolved,
    this.resolvedAt,
    this.resolveError,
  });

  final int id;
  final int sourceId;
  final String messageId;
  final int itemIndex;
  final ItemKind kind;
  DateTime sentAt;
  String? sender;
  String? replyTo;
  String? url;
  String? filename;
  String? mimeType;
  String? caption;
  String? storageKey;
  String? attachmentContext;
  String? text;
  ResolveState resolveState;
  DateTime? resolvedAt;
  String? resolveError;
  CollectedState state = CollectedState.pending;
  int? jobId;

  String get identity => switch (kind) {
        ItemKind.message => text ?? '',
        ItemKind.link => url ?? '',
        ItemKind.file => '$filename|$mimeType|$caption|${resolveState.name}|$text|$resolveError|$storageKey|$attachmentContext|$replyTo',
      };

  CollectedItem toItem() => CollectedItem(
        id: id,
        sourceId: sourceId,
        messageId: messageId,
        itemIndex: itemIndex,
        kind: kind,
        sender: sender,
        sentAt: sentAt,
        replyTo: replyTo,
        url: url,
        filename: filename,
        mimeType: mimeType,
        caption: caption,
        storageKey: storageKey,
        attachmentContext: attachmentContext,
        text: text,
        resolveState: resolveState,
        resolvedAt: resolvedAt,
        resolveError: resolveError,
        state: state,
        jobId: jobId,
      );
}

class InMemoryCollectedRepository implements CollectedRepository {
  InMemoryCollectedRepository(this._sources);

  final InMemorySourceRepository _sources;
  final List<_Row> _rows = [];
  int _nextId = 1;

  Future<MonitoredSource?> _source(int id) async {
    for (final s in await _sources.all()) {
      if (s.id == id) return s;
    }
    return null;
  }

  _Row? _find(int sourceId, String messageId, ItemKind kind, int itemIndex) {
    for (final r in _rows) {
      if (r.sourceId == sourceId &&
          r.messageId == messageId &&
          r.kind == kind &&
          r.itemIndex == itemIndex) {
        return r;
      }
    }
    return null;
  }

  @override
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
  }) async {
    final source = await _source(sourceId);
    if (source == null) throw StateError('unknown source $sourceId');
    var inserted = 0;
    var updated = 0;
    var unchanged = 0;

    void upsertOne({
      required int itemIndex,
      required ItemKind kind,
      required String identity,
      required void Function(_Row row) apply,
      required _Row Function() create,
    }) {
      final existing = _find(sourceId, messageId, kind, itemIndex);
      if (existing == null) {
        _rows.add(create());
        inserted++;
        return;
      }
      if (existing.identity == identity) {
        unchanged++;
        return;
      }
      apply(existing);
      existing
        ..sender = sender
        ..replyTo = replyTo
        ..sentAt = sentAt
        ..state = CollectedState.pending
        ..jobId = null;
      updated++;
    }

    // A message with no text of its own (only a link or a file) has nothing
    // to send as a message; its link/file items carry the content.
    if (text.trim().isNotEmpty) {
      upsertOne(
        itemIndex: 0,
        kind: ItemKind.message,
        identity: text,
        apply: (r) => r.text = text,
        create: () => _Row(
          id: _nextId++,
          sourceId: sourceId,
          messageId: messageId,
          itemIndex: 0,
          kind: ItemKind.message,
          sentAt: sentAt,
          sender: sender,
          replyTo: replyTo,
          text: text,
          resolveState: ResolveState.resolved,
        ),
      );
    }

    for (var i = 0; i < links.length; i++) {
      final l = links[i];
      upsertOne(
        itemIndex: i,
        kind: ItemKind.link,
        identity: l.url,
        apply: (r) {
          r
            ..url = l.url
            ..text = null
            ..resolveState = ResolveState.unresolved
            ..resolvedAt = null
            ..resolveError = null;
        },
        create: () => _Row(
          id: _nextId++,
          sourceId: sourceId,
          messageId: messageId,
          itemIndex: i,
          kind: ItemKind.link,
          sentAt: sentAt,
          sender: sender,
          replyTo: replyTo,
          url: l.url,
          resolveState: ResolveState.unresolved,
        ),
      );
    }

    for (var i = 0; i < files.length; i++) {
      final f = files[i];
      final identity =
          '${f.filename}|${f.mimeType}|${f.caption}|${f.resolveState.name}|${f.text}|${f.resolveError}|${f.storageKey}|${f.attachmentContext}|$replyTo';
      upsertOne(
        itemIndex: i,
        kind: ItemKind.file,
        identity: identity,
        apply: (r) {
          r
            ..filename = f.filename
            ..mimeType = f.mimeType
            ..caption = f.caption
            ..storageKey = f.storageKey
            ..attachmentContext = f.attachmentContext
            ..text = f.text
            ..resolveState = f.resolveState
            ..resolvedAt = now
            ..resolveError = f.resolveError;
        },
        create: () => _Row(
          id: _nextId++,
          sourceId: sourceId,
          messageId: messageId,
          itemIndex: i,
          kind: ItemKind.file,
          sentAt: sentAt,
          sender: sender,
          replyTo: replyTo,
          filename: f.filename,
          mimeType: f.mimeType,
          caption: f.caption,
          storageKey: f.storageKey,
          attachmentContext: f.attachmentContext,
          text: f.text,
          resolveState: f.resolveState,
          resolvedAt: now,
          resolveError: f.resolveError,
        ),
      );
    }

    return UpsertStats(inserted: inserted, updated: updated, unchanged: unchanged);
  }

  @override
  Future<List<CollectedItem>> unresolvedForEnabledSources({
    required ItemKind kind,
    int limit = 20,
    DateTime? retryFailedBefore,
  }) async {
    final enabled = {
      for (final s in await _sources.all())
        if (s.enabled &&
            s.type == 'telegram' &&
            (kind == ItemKind.link ? s.collectLinks : s.collectFiles))
          s.id!,
    };
    bool wanted(_Row r) {
      if (r.kind != kind || !enabled.contains(r.sourceId)) return false;
      if (r.resolveState == ResolveState.unresolved) return true;
      final cutoff = retryFailedBefore;
      final at = r.resolvedAt;
      return r.resolveState == ResolveState.failed &&
          cutoff != null &&
          at != null &&
          !at.isAfter(cutoff);
    }

    final matches = _rows.where(wanted).toList()
      ..sort((a, b) {
        final failedFirst = (a.resolveState == ResolveState.failed ? 1 : 0)
            .compareTo(b.resolveState == ResolveState.failed ? 1 : 0);
        if (failedFirst != 0) return failedFirst;
        final t = a.sentAt.compareTo(b.sentAt);
        return t != 0 ? t : a.id.compareTo(b.id);
      });
    return [for (final r in matches.take(limit)) r.toItem()];
  }

  @override
  Future<void> markResolved(int itemId, {required String text, required DateTime resolvedAt}) async {
    for (final r in _rows) {
      if (r.id == itemId) {
        r
          ..text = text
          ..resolveState = ResolveState.resolved
          ..resolvedAt = resolvedAt
          ..resolveError = null;
      }
    }
  }

  @override
  Future<void> markUnsupported(int itemId, {required String reason, required DateTime resolvedAt}) async {
    for (final r in _rows) {
      if (r.id == itemId) {
        r
          ..resolveState = ResolveState.unsupported
          ..resolvedAt = resolvedAt
          ..resolveError = reason;
      }
    }
  }

  @override
  Future<void> markFailed(int itemId, {required String error, required DateTime resolvedAt}) async {
    for (final r in _rows) {
      if (r.id == itemId) {
        r
          ..resolveState = ResolveState.failed
          ..resolvedAt = resolvedAt
          ..resolveError = error;
      }
    }
  }

  @override
  Future<List<CollectedItem>> pendingForEnabledSources() async {
    final enabledOf = <int, MonitoredSource>{
      for (final s in await _sources.all())
        if (s.enabled && s.type == 'telegram') s.id!: s,
    };
    bool wanted(_Row r) {
      final s = enabledOf[r.sourceId];
      if (s == null || r.state != CollectedState.pending || r.resolveState != ResolveState.resolved) {
        return false;
      }
      return switch (r.kind) {
        ItemKind.message => s.collectMessages,
        ItemKind.link => s.collectLinks,
        ItemKind.file => s.collectFiles && r.storageKey != null,
      };
    }

    final matches = _rows.where(wanted).toList()
      ..sort((a, b) {
        final t = a.sentAt.compareTo(b.sentAt);
        return t != 0 ? t : a.id.compareTo(b.id);
      });
    return [for (final r in matches) r.toItem()];
  }

  @override
  Future<void> markQueued(List<int> itemIds, int jobId) async {
    final ids = itemIds.toSet();
    for (final r in _rows) {
      if (ids.contains(r.id)) {
        r
          ..state = CollectedState.queued
          ..jobId = jobId;
      }
    }
  }

  @override
  Future<void> markJobProcessed(int jobId) async {
    for (final r in _rows) {
      if (r.jobId == jobId) r.state = CollectedState.processed;
    }
  }

  @override
  Future<Map<int, SourceCounts>> countsBySource() async {
    final acc = <int, Map<String, int>>{};
    for (final r in _rows) {
      final bucket = acc.putIfAbsent(r.sourceId, () => {});
      final key = r.resolveState == ResolveState.resolved ? r.state.name : r.resolveState.name;
      bucket[key] = (bucket[key] ?? 0) + 1;
    }
    return {
      for (final e in acc.entries)
        e.key: SourceCounts(
          pending: e.value['pending'] ?? 0,
          queued: e.value['queued'] ?? 0,
          processed: e.value['processed'] ?? 0,
          unresolved: e.value['unresolved'] ?? 0,
          unsupported: e.value['unsupported'] ?? 0,
          failed: e.value['failed'] ?? 0,
        ),
    };
  }
}

class InMemoryTimetableRepository implements TimetableRepository {
  final List<TimetableSlot> _slots = [];
  WeekAnchor? _anchor;

  @override
  Future<WeekAnchor?> loadAnchor() async => _anchor;

  @override
  Future<void> saveAnchor(WeekAnchor? anchor) async {
    _anchor = anchor;
  }
  int _nextId = 1;

  @override
  Future<List<TimetableSlot>> all() async {
    final list = List<TimetableSlot>.of(_slots);
    list.sort((a, b) {
      final w = a.weekday.compareTo(b.weekday);
      return w != 0 ? w : a.startMinutes.compareTo(b.startMinutes);
    });
    return list;
  }

  @override
  Future<TimetableSlot> save(TimetableSlot slot) async {
    if (slot.id == null) {
      final created = TimetableSlot(
        id: _nextId++,
        weekday: slot.weekday,
        startMinutes: slot.startMinutes,
        subject: slot.subject,
        weeks: slot.weeks,
      );
      _slots.add(created);
      return created;
    }
    final i = _slots.indexWhere((s) => s.id == slot.id);
    if (i >= 0) _slots[i] = slot;
    return slot;
  }

  @override
  Future<void> delete(int id) async => _slots.removeWhere((s) => s.id == id);
}
