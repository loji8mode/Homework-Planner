import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/sources/link_fetcher.dart';
import 'package:homework_planner/domain/text_utils.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

http.Response page(
  String body, {
  int status = 200,
  String? contentType = 'text/html; charset=utf-8',
  List<int>? bytes,
}) =>
    http.Response.bytes(
      bytes ?? utf8.encode(body),
      status,
      headers: {'content-type': ?contentType},
    );

LinkFetcher fetcherFor(
  Future<http.Response> Function(http.Request) handler, {
  Duration timeout = const Duration(seconds: 5),
  int maxResponseBytes = 2 * 1024 * 1024,
  int maxTextBytes = 20000,
}) =>
    LinkFetcher(
      client: MockClient(handler),
      timeout: timeout,
      maxResponseBytes: maxResponseBytes,
      maxTextBytes: maxTextBytes,
    );

void main() {
  group('extractTextFromHtml', () {
    test('drops script, style and comments; keeps block structure and decodes entities', () {
      const html = '<html><head><style>.x{color:red}</style>'
          '<script>var a = "<p>no</p>";</script></head>'
          '<body><!-- hidden --><h1>Практична №4</h1>'
          '<p>Завдання: <b>описати</b> мережу.</p>'
          '<p>Здати до&nbsp;п&#8217;ятниці &amp; далі.</p></body></html>';
      expect(
        extractTextFromHtml(html),
        'Практична №4\nЗавдання: описати мережу.\nЗдати до п\u2019ятниці & далі.',
      );
    });

    test('list items and <br> become separate lines', () {
      expect(
        extractTextFromHtml('<ul><li>One</li><li>Two<br/>Three</li></ul>'),
        'One\nTwo\nThree',
      );
    });

    test('tag names are matched case-insensitively', () {
      expect(
        extractTextFromHtml('<SCRIPT>bad()</SCRIPT><P>Text</P><P>More</P>'),
        'Text\nMore',
      );
    });

    test('a page with no text gives an empty string', () {
      expect(extractTextFromHtml('<html><body><script>x()</script><img src="a.png"></body></html>'), '');
      expect(extractTextFromHtml(''), '');
    });

    test('an unknown or unterminated entity is left as written', () {
      expect(extractTextFromHtml('<p>AT&T and &unknown; stay</p>'), 'AT&T and &unknown; stay');
    });
  });

  group('LinkFetcher.fetch', () {
    test('fetches an HTML page and returns its readable text', () async {
      final f = fetcherFor((_) async => page('<html><body><p>Практична №4</p><p>Здати завтра</p></body></html>'));
      final r = await f.fetch('https://example.com/assignment/4');
      expect(r.outcome, FetchOutcome.ok);
      expect(r.text, 'Практична №4\nЗдати завтра');
    });

    test('sends a plain unauthenticated GET: no cookies, no authorization', () async {
      late http.Request seen;
      final f = fetcherFor((req) async {
        seen = req;
        return page('<p>x</p>');
      });
      await f.fetch('https://example.com/a?b=1');
      expect(seen.method, 'GET');
      expect(seen.url.toString(), 'https://example.com/a?b=1');
      expect(seen.headers.keys.map((k) => k.toLowerCase()), isNot(contains('authorization')));
      expect(seen.headers.keys.map((k) => k.toLowerCase()), isNot(contains('cookie')));
    });

    test('plain text is returned as it is, trimmed', () async {
      final f = fetcherFor((_) async => page('  Здати до п\u2019ятниці.\n', contentType: 'text/plain; charset=utf-8'));
      final r = await f.fetch('https://example.com/a.txt');
      expect(r.outcome, FetchOutcome.ok);
      expect(r.text, 'Здати до п\u2019ятниці.');
    });

    test('a missing Content-Type is treated as HTML', () async {
      final f = fetcherFor((_) async => page('<p>Hello</p>', contentType: null));
      expect((await f.fetch('https://example.com')).text, 'Hello');
    });

    test('malformed UTF-8 does not crash the fetch', () async {
      final f = fetcherFor((_) async => page('', bytes: [0x3C, 0x70, 0x3E, 0xFF, 0xFE, 0x41, 0x3C, 0x2F, 0x70, 0x3E]));
      final r = await f.fetch('https://example.com');
      expect(r.outcome, FetchOutcome.ok);
      expect(r.text, contains('A'));
    });

    test('extracted text is capped at maxTextBytes without splitting a character', () async {
      final f = fetcherFor((_) async => page('<p>${'я' * 100}</p>'), maxTextBytes: 50);
      final r = await f.fetch('https://example.com');
      expect(r.outcome, FetchOutcome.ok);
      expect(utf8Length(r.text!), 50);
      expect(r.text, 'я' * 25);
    });

    test('HTTP 404, 403 and 410 are permanent: unsupported, not retried', () async {
      for (final status in [404, 403, 410]) {
        final f = fetcherFor((_) async => page('nope', status: status));
        final r = await f.fetch('https://example.com');
        expect(r.outcome, FetchOutcome.unsupported, reason: 'HTTP $status');
        expect(r.error, contains('$status'));
      }
    });

    test('HTTP 5xx, 408 and 429 are transient: failed (eligible for a retry)', () async {
      for (final status in [500, 502, 503, 408, 429]) {
        final f = fetcherFor((_) async => page('busy', status: status));
        final r = await f.fetch('https://example.com');
        expect(r.outcome, FetchOutcome.failed, reason: 'HTTP $status');
      }
    });

    test('a content type that is not text is unsupported', () async {
      final f = fetcherFor((_) async => page('%PDF-1.7', contentType: 'application/pdf'));
      final r = await f.fetch('https://example.com/a.pdf');
      expect(r.outcome, FetchOutcome.unsupported);
      expect(r.error, contains('application/pdf'));
    });

    test('a response over the size limit is unsupported', () async {
      final f = fetcherFor((_) async => page('<p>${'x' * 5000}</p>'), maxResponseBytes: 1000);
      final r = await f.fetch('https://example.com');
      expect(r.outcome, FetchOutcome.unsupported);
    });

    test('a page with no readable text is unsupported', () async {
      final f = fetcherFor((_) async => page('<html><script>only()</script></html>'));
      expect((await f.fetch('https://example.com')).outcome, FetchOutcome.unsupported);
    });

    test('a network error is a transient failure', () async {
      final f = fetcherFor((_) async => throw http.ClientException('connection refused'));
      final r = await f.fetch('https://example.com');
      expect(r.outcome, FetchOutcome.failed);
      expect(r.error, contains('connection refused'));
    });

    test('a server that never answers times out as a transient failure', () async {
      final f = fetcherFor(
        (_) => Completer<http.Response>().future,
        timeout: const Duration(milliseconds: 50),
      );
      final r = await f.fetch('https://example.com');
      expect(r.outcome, FetchOutcome.failed);
      expect(r.error, contains('Timed out'));
    });

    test('anything that is not an http(s) URL is rejected without a request', () async {
      var calls = 0;
      final f = fetcherFor((_) async {
        calls++;
        return page('x');
      });
      for (final url in ['ftp://example.com/a', 'mailto:a@b.c', 'not a url', 'https://', '', 'javascript:alert(1)']) {
        expect((await f.fetch(url)).outcome, FetchOutcome.unsupported, reason: url);
      }
      expect(calls, 0);
    });
  });
}
