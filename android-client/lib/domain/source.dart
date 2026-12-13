import 'college.dart';

/// A place the user has chosen to monitor (a Telegram chat; websites will use
/// the same table later). `enabled` is the master switch; the three content
/// toggles below only matter while `enabled` is true.
class MonitoredSource {
  const MonitoredSource({
    this.id,
    required this.type,
    required this.externalId,
    required this.displayName,
    required this.enabled,
    required this.createdAt,
    this.kind,
    this.lastImportedAt,
    this.collectMessages = true,
    this.collectLinks = false,
    this.collectFiles = false,
  });

  final int? id;

  /// 'telegram' (later: 'website').
  final String type;

  /// The identifier the source itself uses (Telegram chat id as exported).
  final String externalId;
  final String displayName;

  /// Telegram chat type such as private_supergroup; informational.
  final String? kind;

  /// Only enabled sources are ever turned into batches for the PC. A source
  /// that is newly discovered is NOT enabled until the user says so.
  final bool enabled;
  final DateTime createdAt;
  final DateTime? lastImportedAt;

  /// Independent content-type switches for this chat. `collectMessages`
  /// defaults on; links and files default off, so importing a chat never
  /// silently starts fetching pages or extracting documents. Disabled types
  /// are never batched, even though the collector still records what it
  /// finds (so switching a type on later needs no re-import).
  final bool collectMessages;
  final bool collectLinks;
  final bool collectFiles;

  /// Non-null/non-omitted arguments replace the current value.
  MonitoredSource copyWith({
    String? displayName,
    String? kind,
    bool? enabled,
    DateTime? lastImportedAt,
    bool? collectMessages,
    bool? collectLinks,
    bool? collectFiles,
  }) =>
      MonitoredSource(
        id: id,
        type: type,
        externalId: externalId,
        displayName: displayName ?? this.displayName,
        kind: kind ?? this.kind,
        enabled: enabled ?? this.enabled,
        createdAt: createdAt,
        lastImportedAt: lastImportedAt ?? this.lastImportedAt,
        collectMessages: collectMessages ?? this.collectMessages,
        collectLinks: collectLinks ?? this.collectLinks,
        collectFiles: collectFiles ?? this.collectFiles,
      );
}

class SourceUpsert {
  const SourceUpsert(this.source, this.created);

  final MonitoredSource source;

  /// True when the source did not exist before this call.
  final bool created;
}

/// What kind of thing one collected item is.
enum ItemKind {
  message,
  link,
  file;

  static ItemKind? parse(Object? v) {
    if (v is! String) return null;
    for (final k in values) {
      if (k.name == v) return k;
    }
    return null;
  }
}

/// Whether a link/file item's content has been fetched/extracted yet.
/// `message` items are always [resolved] the moment they are collected.
///
/// pending    (unused placeholder to keep enum indices stable; not produced)
/// unresolved - a link or file was seen, but its content is not read yet
/// resolved   - `text` is filled in and the item is eligible for batching
/// unsupported - e.g. a file type this app cannot extract text from (never
///               retried automatically)
/// failed     - a fetch/extraction attempt raised an error; may be retried
enum ResolveState {
  unresolved,
  resolved,
  unsupported,
  failed;

  static ResolveState? parse(Object? v) {
    if (v is! String) return null;
    for (final s in values) {
      if (s.name == v) return s;
    }
    return null;
  }
}

/// Life cycle of one collected item once it is [ResolveState.resolved].
///
/// pending   - stored on the phone, not yet part of a batch
/// queued    - part of an outbox batch (job id recorded)
/// processed - its batch has been accepted (result validated and merged)
enum CollectedState {
  pending,
  queued,
  processed;

  static CollectedState? parse(Object? v) {
    if (v is! String) return null;
    for (final s in values) {
      if (s.name == v) return s;
    }
    return null;
  }
}

/// One thing found in a Telegram message: the message's own text, a link
/// mentioned in it, or a file attached to it. Several items can share the
/// same (sourceId, messageId) - a message can contain text AND a link AND a
/// file at once. Together with [itemIndex] that triple identifies one row.
class CollectedItem {
  const CollectedItem({
    this.id,
    required this.sourceId,
    required this.messageId,
    required this.itemIndex,
    required this.kind,
    required this.sentAt,
    required this.resolveState,
    required this.state,
    this.sender,
    this.replyTo,
    this.url,
    this.filename,
    this.mimeType,
    this.caption,
    this.text,
    this.resolvedAt,
    this.resolveError,
    this.jobId,
    this.storageKey,
    this.attachmentContext,
    this.collegePageUrl,
    this.collegeAssignment,
  });

  final int? id;
  final int sourceId;

  /// The real Telegram message id this item belongs to - never an
  /// artificial/composite id, so the original message is always traceable.
  final String messageId;

  /// 0 for the message's own text; 0.. for the Nth link/file found in it.
  final int itemIndex;
  final ItemKind kind;
  final String? sender;
  final DateTime sentAt;
  final String? replyTo;

  /// [ItemKind.link] only: the URL found in the message.
  final String? url;

  /// [ItemKind.file] only: metadata about the attachment.
  final String? filename;
  final String? mimeType;
  final String? caption;

  /// The message's own text ([ItemKind.message]), or the fetched/extracted
  /// text once resolved ([ItemKind.link]/[ItemKind.file]). Null while
  /// unresolved, unsupported, or failed.
  final String? text;
  final ResolveState resolveState;
  final DateTime? resolvedAt;
  final String? resolveError;

  final CollectedState state;
  final int? jobId;

  final String? storageKey;
  final String? attachmentContext;
  final String? collegePageUrl;
  final CollegeAssignment? collegeAssignment;

  bool get isBatchable => resolveState == ResolveState.resolved &&
      (kind == ItemKind.file ? storageKey != null : text != null);
}

class SourceCounts {
  const SourceCounts({
    this.pending = 0,
    this.queued = 0,
    this.processed = 0,
    this.unresolved = 0,
    this.unsupported = 0,
    this.failed = 0,
  });

  /// Batchable and not yet sent.
  final int pending;
  final int queued;
  final int processed;

  /// A link/file seen but not read yet (queued for [CollectionService]).
  final int unresolved;

  /// A link/file this app cannot read (e.g. an unsupported file type).
  final int unsupported;

  /// A fetch/extraction attempt failed; eligible for another attempt.
  final int failed;

  int get total => pending + queued + processed + unresolved + unsupported + failed;
}

class SourceSummary {
  const SourceSummary(this.source, this.counts);

  final MonitoredSource source;
  final SourceCounts counts;
}

class UpsertStats {
  const UpsertStats({this.inserted = 0, this.updated = 0, this.unchanged = 0});

  final int inserted;
  final int updated;
  final int unchanged;
}

/// A link found while parsing a message, before it has been fetched.
class DetectedLink {
  const DetectedLink(this.url);

  final String url;
}

/// A file attached to a message, as the parser found it - not yet read.
class DetectedFile {
  const DetectedFile({required this.path, this.filename, this.mimeType, this.caption});

  /// Path to the file, relative to the export folder (Telegram Desktop's own
  /// `file` field), or null if the export did not include the file itself.
  final String? path;
  final String? filename;
  final String? mimeType;
  final String? caption;
}

/// A file attachment together with the outcome of trying to extract its
/// text. Files are a local disk read - unlike links, which need a network
/// fetch - so extraction happens once, eagerly, during import rather than as
/// a separate later step; this is what actually gets stored.
class ResolvedFile {
  const ResolvedFile({
    required this.resolveState,
    this.filename,
    this.mimeType,
    this.caption,
    this.text,
    this.resolveError,
    this.storageKey,
    this.attachmentContext,
  });

  final String? storageKey;
  final String? attachmentContext;
  final String? filename;
  final String? mimeType;
  final String? caption;

  /// [ResolveState.resolved], [ResolveState.unsupported] or
  /// [ResolveState.failed] - never [ResolveState.unresolved].
  final ResolveState resolveState;
  final String? text;
  final String? resolveError;
}

/// Everything a collector found for one Telegram message: its own text
/// (always present, possibly empty) plus any links/files within it.
class ParsedMessage {
  const ParsedMessage({
    required this.messageId,
    required this.text,
    required this.sentAt,
    this.sender,
    this.replyTo,
    this.links = const [],
    this.files = const [],
  });

  final String messageId;
  final String text;
  final DateTime sentAt;
  final String? sender;
  final String? replyTo;
  final List<DetectedLink> links;
  final List<DetectedFile> files;
}
