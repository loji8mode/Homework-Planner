import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/local/memory_repositories.dart';
import 'package:homework_planner/data/sources/link_fetcher.dart';
import 'package:homework_planner/domain/source.dart';
import 'package:homework_planner/services/collection_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response html(String body, {int status = 200, String type = 'text/html; charset=utf-8'}) =>
    http.Response.bytes(utf8.encode(body), status, headers: {'content-type': type});

void main() {
  final now = DateTime(2026, 9, 20, 12, 0);
  late InMemorySourceRepository sources;
  late InMemoryCollectedRepository collected;
  late List<Uri> requested;
  late Map<String, http.Response Function()> pages;
  late CollectionService service;

  setUp(() {
    sources = InMemorySourceRepository();
    collected = InMemoryCollectedRepository(sources);
    requested = [];
    pages = {};
    service = CollectionService(
      collected: collected,
      linkFetcher: LinkFetcher(
        client: MockClient((req) async {
          requested.add(req.url);
          final make = pages[req.url.toString()];
          return make == null ? html('missing', status: 404) : make();
        }),
      ),
      maxLinksPerRun: 2,
      now: () => now,
    );
  });

  Future<MonitoredSource> chat(String id, {bool enabled = true, bool links = true}) async {
    final r = await sources.upsert(type: 'telegram', externalId: id, displayName: id, now: now);
    if (enabled) await sources.setEnabled(r.source.id!, true);
    if (links) await sources.setContentTypes(r.source.id!, links: true);
    return (await sources.all()).firstWhere((s) => s.id == r.source.id);
  }

  Future<void> addLinks(MonitoredSource s, String messageId, List<String> urls, {int minute = 0}) =>
      collected.upsertMessage(
        sourceId: s.id!,
        messageId: messageId,
        sentAt: DateTime(2026, 9, 20, 9, minute),
        now: now,
        text: '',
        links: [for (final u in urls) DetectedLink(u)],
      );

  test('a fetched link becomes resolved with its text and is then batchable', () async {
    final s = await chat('class');
    pages['https://example.com/hw'] = () => html('<p>Практична №4</p><p>Здати завтра</p>');
    await addLinks(s, '1', ['https://example.com/hw']);

    final report = await service.resolvePending();

    expect(report.resolved, 1);
    expect(report.attempted, 1);
    final pending = await collected.pendingForEnabledSources();
    expect(pending.single.kind, ItemKind.link);
    expect(pending.single.text, 'Практична №4\nЗдати завтра');
    expect(pending.single.resolvedAt, now);
  });

  test('outcomes are recorded per link: resolved, unsupported (permanent) and failed (transient)', () async {
    final s = await chat('class');
    service = CollectionService(
      collected: collected,
      linkFetcher: LinkFetcher(
        client: MockClient((req) async {
          switch (req.url.path) {
            case '/ok':
              return html('<p>fine</p>');
            case '/gone':
              return html('gone', status: 410);
            default:
              return html('busy', status: 503);
          }
        }),
      ),
      maxLinksPerRun: 10,
      now: () => now,
    );
    await addLinks(s, '1', ['https://x.test/ok', 'https://x.test/gone', 'https://x.test/busy']);

    final report = await service.resolvePending();

    expect((report.resolved, report.unsupported, report.failed), (1, 1, 1));
    final counts = (await collected.countsBySource())[s.id]!;
    expect((counts.pending, counts.unsupported, counts.failed), (1, 1, 1));
  });

  test('at most maxLinksPerRun links are fetched per run; the rest wait for the next one', () async {
    final s = await chat('class');
    for (final n in [1, 2, 3]) {
      pages['https://example.com/$n'] = () => html('<p>page $n</p>');
    }
    await addLinks(s, '1', ['https://example.com/1'], minute: 1);
    await addLinks(s, '2', ['https://example.com/2'], minute: 2);
    await addLinks(s, '3', ['https://example.com/3'], minute: 3);

    final first = await service.resolvePending();
    expect(first.attempted, 2);
    expect(requested.map((u) => u.path), ['/1', '/2']); // oldest first

    final second = await service.resolvePending();
    expect(second.attempted, 1);
    expect(requested.last.path, '/3');
    expect((await service.resolvePending()).attempted, 0);
  });

  test('a disabled chat, or one with Links switched off, is never fetched', () async {
    final off = await chat('a', links: false);
    final disabled = await chat('b', enabled: false);
    await addLinks(off, '1', ['https://example.com/a']);
    await addLinks(disabled, '1', ['https://example.com/b']);

    final report = await service.resolvePending();

    expect(report.attempted, 0);
    expect(requested, isEmpty); // nothing left the phone
  });

  test('switching Links on later picks up links that were already collected', () async {
    final s = await chat('class', links: false);
    pages['https://example.com/hw'] = () => html('<p>text</p>');
    await addLinks(s, '1', ['https://example.com/hw']);
    expect((await service.resolvePending()).attempted, 0);

    await sources.setContentTypes(s.id!, links: true);
    expect((await service.resolvePending()).resolved, 1);
  });

  group('retrying transient failures', () {
    test('a failed link is not retried immediately, but is once its last attempt is old enough', () async {
      final s = await chat('class');
      var calls = 0;
      var ok = false;
      var clock = now;
      service = CollectionService(
        collected: collected,
        linkFetcher: LinkFetcher(
          client: MockClient((req) async {
            calls++;
            return ok ? html('<p>finally</p>') : html('busy', status: 503);
          }),
        ),
        retryFailedAfter: const Duration(minutes: 30),
        now: () => clock,
      );
      await addLinks(s, '1', ['https://example.com/x']);

      expect((await service.resolvePending()).failed, 1);
      expect(calls, 1);

      clock = now.add(const Duration(minutes: 10)); // too soon
      expect((await service.resolvePending()).attempted, 0);
      expect(calls, 1);

      ok = true;
      clock = now.add(const Duration(minutes: 31)); // old enough
      final report = await service.resolvePending();
      expect(report.resolved, 1);
      expect(calls, 2);
      expect((await collected.pendingForEnabledSources()).single.text, 'finally');
    });

    test('a permanent failure (unsupported) is never retried', () async {
      final s = await chat('class');
      var calls = 0;
      var clock = now;
      service = CollectionService(
        collected: collected,
        linkFetcher: LinkFetcher(
          client: MockClient((req) async {
            calls++;
            return html('not found', status: 404);
          }),
        ),
        now: () => clock,
      );
      await addLinks(s, '1', ['https://example.com/x']);

      expect((await service.resolvePending()).unsupported, 1);
      clock = now.add(const Duration(days: 30));
      expect((await service.resolvePending()).attempted, 0);
      expect(calls, 1);
    });

    test('unresolved links are attempted before failed ones', () async {
      final s = await chat('class');
      var failNext = true;
      var clock = now;
      final order = <String>[];
      service = CollectionService(
        collected: collected,
        linkFetcher: LinkFetcher(
          client: MockClient((req) async {
            order.add(req.url.path);
            if (failNext && req.url.path == '/old') return html('busy', status: 503);
            return html('<p>ok</p>');
          }),
        ),
        maxLinksPerRun: 5,
        now: () => clock,
      );
      await addLinks(s, '1', ['https://example.com/old'], minute: 1);
      await service.resolvePending(); // /old fails

      failNext = false;
      await addLinks(s, '2', ['https://example.com/new'], minute: 2);
      clock = now.add(const Duration(hours: 1));
      order.clear();
      await service.resolvePending();
      expect(order, ['/new', '/old']);
    });
  });
}
