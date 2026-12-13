import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/sources/sample_dataset.dart';
import 'package:homework_planner/domain/alias_map.dart';
import 'package:homework_planner/domain/batch_planner.dart';
import 'package:homework_planner/domain/collected_item.dart';
import 'package:homework_planner/domain/text_utils.dart';

import '../support/fakes.dart';

WebPageItem page(
  String key,
  DateTime at, {
  String site = 'school-portal',
  String content = 'Assignment: essay. Due Friday.',
  String? url,
  String? assignment,
}) => WebPageItem(
  siteId: site,
  pageKey: key,
  content: content,
  fetchedAt: at,
  pageUrl: url,
  assignmentId: assignment,
);

void main() {
  const planner = BatchPlanner();
  final now = DateTime(2026, 9, 20, 18, 30, 0);

  List<PlannedBatch> plan({
    List<TelegramItem> telegram = const [],
    List<WebPageItem> pages = const [],
    List<String> hints = const [],
    BatchPlanner p = planner,
  }) => p.plan(
    telegram: telegram,
    pages: pages,
    subjectHints: hints,
    timezone: 'Europe/Kyiv',
    now: now,
  );

  group('request shape', () {
    test('one day, both sources: one batch with local time and aliases', () {
      final batches = plan(
        telegram: [
          tg('1002', 'Математика: параграф 12', DateTime(2026, 9, 20, 10, 0)),
          tg('7', 'hello', DateTime(2026, 9, 20, 10, 5), chat: 'other-chat'),
        ],
        pages: [page('hist', DateTime(2026, 9, 20, 11, 0))],
        hints: ['Математика'],
      );

      expect(batches, hasLength(1));
      final r = batches.single.request;
      expect(r['protocol_version'], '1.0.0');
      expect(
        r['current_datetime'],
        '2026-09-20T18:30:00',
      ); // now: local, no offset
      expect(r['timezone'], 'Europe/Kyiv');
      expect(r['subject_hints'], ['Математика']);

      final messages = (r['telegram_messages'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(messages.map((m) => m['chat_id']), ['c1', 'c2']);
      expect(messages.first['message_id'], '1002');
      expect(messages.first['timestamp'], '2026-09-20T10:00:00');
      // Real chat ids never leave the phone.
      expect(r.toString().contains('class-10a'), isFalse);
      expect(r.toString().contains('other-chat'), isFalse);

      final a = batches.single.aliases;
      expect(a.chats, {'c1': 'class-10a', 'c2': 'other-chat'});
      expect(a.hasTelegram('c1', '1002'), isTrue);
      expect(a.hasTelegram('c1', '9999'), isFalse);
      expect(a.hasTelegram('c2', '1002'), isFalse);
      expect(a.websites['w1']!.pageKey, 'hist');
    });

    test('two pages of the same site get distinct website ids', () {
      final batches = plan(
        pages: [
          page('lesson-1', DateTime(2026, 9, 20, 10, 0)),
          page('lesson-2', DateTime(2026, 9, 20, 11, 0)),
        ],
      );
      final pages = (batches.single.request['website_pages'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(pages.map((p) => p['website_id']), ['w1', 'w2']);
      expect(batches.single.aliases.websites['w1']!.pageKey, 'lesson-1');
      expect(batches.single.aliases.websites['w2']!.pageKey, 'lesson-2');
    });

    test('only fields known to request.schema.json are emitted', () {
      final batches = plan(
        telegram: [tg('1', 'text', DateTime(2026, 9, 20, 9, 0), replyTo: '0')],
        pages: [
          page(
            'p',
            DateTime(2026, 9, 20, 9, 0),
            url: 'https://x.example/a',
            assignment: 'a1',
          ),
        ],
        hints: ['Фізика'],
      );
      final r = batches.single.request;
      expect(
        r.keys.toSet().difference({
          'protocol_version',
          'current_datetime',
          'timezone',
          'subject_hints',
          'telegram_messages',
          'website_pages',
        }),
        isEmpty,
      );
      final m =
          (r['telegram_messages'] as List<dynamic>).first
              as Map<String, dynamic>;
      expect(
        m.keys.toSet().difference({
          'chat_id',
          'message_id',
          'sender',
          'text',
          'timestamp',
          'reply_to_message_id',
        }),
        isEmpty,
      );
      final p =
          (r['website_pages'] as List<dynamic>).first as Map<String, dynamic>;
      expect(
        p.keys.toSet().difference({
          'website_id',
          'page_url',
          'assignment_id',
          'content',
          'fetched_at',
        }),
        isEmpty,
      );
      expect(p['page_url'], 'https://x.example/a');
      expect(p['assignment_id'], 'a1');
      expect(m['reply_to_message_id'], '0');
    });

    test('omits null/blank optionals and non-http page urls', () {
      final batches = plan(
        telegram: [tg('1', 'text', DateTime(2026, 9, 20, 9, 0), sender: null)],
        pages: [page('p', DateTime(2026, 9, 20, 9, 0), url: 'ftp://x/y')],
      );
      final m =
          (batches.single.request['telegram_messages'] as List<dynamic>).first
              as Map<String, dynamic>;
      expect(m.containsKey('sender'), isFalse);
      expect(m.containsKey('reply_to_message_id'), isFalse);
      final p =
          (batches.single.request['website_pages'] as List<dynamic>).first
              as Map<String, dynamic>;
      expect(p.containsKey('page_url'), isFalse);
      expect(p.containsKey('assignment_id'), isFalse);
      expect(batches.single.request.containsKey('subject_hints'), isFalse);
    });

    test('drops blank items and returns no batch when nothing is left', () {
      expect(
        plan(telegram: [tg('1', '   \n', DateTime(2026, 9, 20, 9, 0))]),
        isEmpty,
      );
      expect(plan(), isEmpty);
    });

    test('rejects items without identifiers (a collector bug)', () {
      expect(
        () => plan(telegram: [tg('', 'x', DateTime(2026, 9, 20))]),
        throwsArgumentError,
      );
      expect(
        () => plan(pages: [page('', DateTime(2026, 9, 20))]),
        throwsArgumentError,
      );
    });

    test('subject hints are trimmed, de-duplicated case-insensitively, capped at 50', () {
      final b = plan(
        telegram: [tg('1', 'x', DateTime(2026, 9, 20, 9, 0))],
        hints: ['Математика', ' математика ', 'Фізика', ''],
      );
      expect(b.single.request['subject_hints'], ['Математика', 'Фізика']);

      final many = plan(
        telegram: [tg('1', 'x', DateTime(2026, 9, 20, 9, 0))],
        hints: [for (var i = 0; i < 60; i++) 'Subject $i'],
      );
      expect(
        (many.single.request['subject_hints'] as List<dynamic>).length,
        50,
      );
    });
  });

  group('reference time (relative deadlines)', () {
    test('groups by local day; a past day uses its newest item time', () {
      final batches = plan(
        telegram: [
          tg('1', 'вчора рано', DateTime(2026, 9, 19, 10, 0)),
          tg('2', 'вчора пізно', DateTime(2026, 9, 19, 22, 15)),
          tg('3', 'сьогодні', DateTime(2026, 9, 20, 9, 0)),
        ],
      );
      expect(batches, hasLength(2));
      expect(batches[0].request['current_datetime'], '2026-09-19T22:15:00');
      expect(
        (batches[0].request['telegram_messages'] as List<dynamic>).length,
        2,
      );
      expect(batches[1].request['current_datetime'], '2026-09-20T18:30:00');
    });

    test('items of one day share a batch across sources', () {
      final batches = plan(
        telegram: [tg('1', 'a', DateTime(2026, 9, 19, 10, 0))],
        pages: [page('p', DateTime(2026, 9, 19, 12, 0))],
      );
      expect(batches, hasLength(1));
      expect(batches.single.request['current_datetime'], '2026-09-19T12:00:00');
    });
  });

  group('size limits (UTF-8 bytes)', () {
    test(
      'a long Cyrillic message is cut to 4000 BYTES, not 4000 characters',
      () {
        final b = plan(
          telegram: [tg('1', 'я' * 3000, DateTime(2026, 9, 20, 9, 0))],
        );
        final text =
            ((b.single.request['telegram_messages'] as List<dynamic>).first
                    as Map<String, dynamic>)['text']
                as String;
        expect(utf8Length(text), 4000);
        expect(text.length, 2000);
      },
    );

    test('website content is cut to 20000 bytes', () {
      final b = plan(
        pages: [page('p', DateTime(2026, 9, 20, 9, 0), content: 'ю' * 15000)],
      );
      final content =
          ((b.single.request['website_pages'] as List<dynamic>).first
                  as Map<String, dynamic>)['content']
              as String;
      expect(utf8Length(content), 20000);
    });

    test('batches are split by bytes: 5 x 4000-byte messages do not fit one 16 KB batch', () {
      // 5 x 3000 characters would be only 15,600 "characters" but 20,600 bytes.
      final b = plan(
        telegram: [
          for (var i = 1; i <= 5; i++)
            tg('$i', 'я' * 3000, DateTime(2026, 9, 20, 9, i)),
        ],
      );
      expect(b, hasLength(2));
      expect((b[0].request['telegram_messages'] as List<dynamic>).length, 3);
      expect((b[1].request['telegram_messages'] as List<dynamic>).length, 2);
    });

    test('never more than 500 messages in one request', () {
      const big = BatchPlanner(
        byteBudget: 100 * 1024 * 1024,
        perItemOverheadBytes: 0,
      );
      final b = plan(
        p: big,
        telegram: [
          for (var i = 0; i < 600; i++)
            tg(
              '$i',
              'x',
              DateTime(2026, 9, 20, 9, 0).add(Duration(seconds: i)),
            ),
        ],
      );
      expect(
        b.map((x) => (x.request['telegram_messages'] as List<dynamic>).length),
        [500, 100],
      );
    });
  });

  group('alias map', () {
    test(
      'public batches split at the API page size without discarding materials',
      () {
        final today = DateTime(2026, 12, 13);
        final batches = const BatchPlanner(maxPagesPerBatch: 8).plan(
          telegram: [],
          pages: [
            for (var i = 0; i < 19; i++)
              WebPageItem(
                siteId: 'course',
                pageKey: 'page-$i',
                content: 'Lesson $i',
                fetchedAt: today,
              ),
          ],
          subjectHints: [],
          timezone: 'Europe/Kyiv',
          now: today,
        );
        expect(batches.map((batch) => batch.aliases.websites.length), [
          8,
          8,
          3,
        ]);
        expect(
          batches.expand(
            (batch) =>
                batch.aliases.websites.values.map((page) => page.pageKey),
          ),
          unorderedEquals([for (var i = 0; i < 19; i++) 'page-$i']),
        );
      },
    );

    test('survives a JSON round trip', () {
      final b = plan(
        telegram: [tg('1', 'x', DateTime(2026, 9, 20, 9, 0))],
        pages: [
          page(
            'p',
            DateTime(2026, 9, 20, 9, 0),
            url: 'https://x.example',
            assignment: 'a',
          ),
        ],
      );
      final copy = AliasMap.fromJson(b.single.aliases.toJson());
      expect(copy.chats, b.single.aliases.chats);
      expect(copy.hasTelegram('c1', '1'), isTrue);
      expect(copy.websites['w1']!.assignmentId, 'a');
      expect(copy.websites['w1']!.pageUrl, 'https://x.example');
    });
  });

  group('sample dataset', () {
    test('is re-dated so the fixture day becomes today', () {
      final data = SampleDataset.load(now: DateTime(2026, 9, 20, 9, 0));
      expect(data.telegram, hasLength(14));
      expect(data.pages, hasLength(1));
      expect(data.subjectHints, ['Математика', 'Фізика', 'Історія']);
      expect(data.telegram.first.timestamp, DateTime(2026, 9, 20, 14, 2));
      expect(data.telegram.every((m) => m.timestamp.day == 20), isTrue);
      expect(data.pages.single.fetchedAt.day, 20);
      expect(data.pages.single.pageKey, 'hist-essay-ww2');
    });

    test('goes through the planner as a single batch', () {
      final data = SampleDataset.load(now: now);
      final b = plan(
        telegram: data.telegram,
        pages: data.pages,
        hints: data.subjectHints,
      );
      expect(b, hasLength(1));
      final r = b.single.request;
      expect((r['telegram_messages'] as List<dynamic>).length, 14);
      expect((r['website_pages'] as List<dynamic>).length, 1);
      expect(r['current_datetime'], '2026-09-20T18:30:00');
    });
  });
}
