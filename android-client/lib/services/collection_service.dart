import '../data/sources/link_fetcher.dart';
import '../domain/repositories.dart';
import '../domain/source.dart';

class CollectionReport {
  const CollectionReport({this.resolved = 0, this.unsupported = 0, this.failed = 0});

  final int resolved;
  final int unsupported;
  final int failed;

  int get attempted => resolved + unsupported + failed;
}

/// Fetches the links found in monitored messages, so they can be batched to
/// the PC as real content instead of a bare URL. A deliberate, separate step
/// from import: unlike a local file (extracted eagerly, see
/// TelegramImportService), a link needs a real network call, so it is rate
/// limited here (a capped number per run) rather than run unbounded during
/// import or blocking every sync.
///
/// Only enabled sources with "Links" switched on ever reach this - see
/// CollectedRepository.unresolvedForEnabledSources.
class CollectionService {
  CollectionService({
    required this.collected,
    this.websiteSources,
    LinkFetcher? linkFetcher,
    this.maxLinksPerRun = 10,
    this.retryFailedAfter = const Duration(minutes: 30),
    DateTime Function()? now,
  })  : _fetcher = linkFetcher ?? LinkFetcher(),
        _ownsFetcher = linkFetcher == null,
        _now = now ?? DateTime.now;

  final CollectedRepository collected;
  final SourceRepository? websiteSources;
  final int maxLinksPerRun;

  /// A link whose fetch failed (network error, timeout, 5xx) is tried again
  /// once its last attempt is at least this old.
  final Duration retryFailedAfter;
  final LinkFetcher _fetcher;
  final bool _ownsFetcher;
  final DateTime Function() _now;

  Future<CollectionReport> resolvePending() async {
    final items = await collected.unresolvedForEnabledSources(
      kind: ItemKind.link,
      limit: maxLinksPerRun,
      retryFailedBefore: _now().subtract(retryFailedAfter),
    );
    var resolved = 0;
    var unsupported = 0;
    var failed = 0;
    final sites = await websiteSources?.all();
    final websiteIds = sites?.where((s) => s.type == 'website').map((s) => s.id).toSet();
    for (final item in items) {
      if (websiteIds != null && !websiteIds.contains(item.sourceId)) continue;
      final id = item.id;
      final url = item.url;
      if (id == null || url == null) continue; // defensive; cannot happen
      final result = await _fetcher.fetch(url);
      switch (result.outcome) {
        case FetchOutcome.ok:
          await collected.markResolved(id, text: result.text!, resolvedAt: _now());
          resolved++;
        case FetchOutcome.unsupported:
          await collected.markUnsupported(id, reason: result.error!, resolvedAt: _now());
          unsupported++;
        case FetchOutcome.failed:
          await collected.markFailed(id, error: result.error!, resolvedAt: _now());
          failed++;
      }
    }
    return CollectionReport(resolved: resolved, unsupported: unsupported, failed: failed);
  }

  void close() {
    if (_ownsFetcher) _fetcher.close();
  }
}
