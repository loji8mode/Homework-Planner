import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../domain/text_utils.dart';

enum FetchOutcome { ok, unsupported, failed }

class FetchResult {
  const FetchResult.ok(this.text)
      : outcome = FetchOutcome.ok,
        error = null;
  const FetchResult.unsupported(this.error)
      : outcome = FetchOutcome.unsupported,
        text = null;
  const FetchResult.failed(this.error)
      : outcome = FetchOutcome.failed,
        text = null;

  final FetchOutcome outcome;
  final String? text;
  final String? error;

  bool get isOk => outcome == FetchOutcome.ok;
}

/// Fetches a link found in a Telegram message and extracts its readable
/// text. Deliberately narrow: HTML/plain-text pages only, size-capped, no
/// JavaScript execution, no following of further links, no cookies or
/// credentials sent (this is a plain unauthenticated GET - nothing from the
/// phone's stored website credentials, which belong to a different, later
/// connector, is ever used here).
class LinkFetcher {
  LinkFetcher({
    http.Client? client,
    this.timeout = const Duration(seconds: 15),
    this.maxResponseBytes = 2 * 1024 * 1024,
    this.maxTextBytes = 20000,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null;

  final Duration timeout;
  final int maxResponseBytes;

  /// Extracted text is capped here too (matching the PC's own per-page
  /// content limit), so a huge page does not eat the whole batch budget.
  final int maxTextBytes;
  final http.Client _client;
  final bool _ownsClient;

  Future<FetchResult> fetch(String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
      return const FetchResult.unsupported('Not a fetchable http(s) URL.');
    }
    final http.Response res;
    try {
      res = await _client
          .get(uri, headers: const {'Accept': 'text/html, text/plain'})
          .timeout(timeout);
    } on TimeoutException {
      return const FetchResult.failed('Timed out fetching the page.');
    } on http.ClientException catch (e) {
      return FetchResult.failed('Network error: ${e.message}');
    } catch (e) {
      return FetchResult.failed('Could not fetch the page: $e');
    }

    final status = res.statusCode;
    if (status == 408 || status == 429) {
      // Timeout / rate limit: worth trying again later.
      return FetchResult.failed('The page answered with HTTP $status.');
    }
    if (status >= 400 && status < 500) {
      // Not found, forbidden, gone...: retrying will not help.
      return FetchResult.unsupported('The page answered with HTTP $status.');
    }
    if (status < 200 || status >= 300) {
      return FetchResult.failed('The page answered with HTTP $status.');
    }
    final bytes = res.bodyBytes;
    if (bytes.length > maxResponseBytes) {
      return FetchResult.unsupported(
        'Page is ${(bytes.length / 1024).round()} KB; the limit is '
        '${maxResponseBytes ~/ 1024} KB.',
      );
    }
    final contentType = (res.headers['content-type'] ?? '').toLowerCase();
    if (contentType.isNotEmpty &&
        !contentType.contains('text/html') &&
        !contentType.contains('text/plain') &&
        !contentType.contains('application/xhtml')) {
      return FetchResult.unsupported('Unsupported content type: $contentType');
    }

    final body = utf8.decode(bytes, allowMalformed: true);
    final text = contentType.contains('text/plain') ? body : extractTextFromHtml(body);
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      return const FetchResult.unsupported('No readable text found on the page.');
    }
    return FetchResult.ok(truncateUtf8(trimmed, maxTextBytes));
  }

  void close() {
    if (_ownsClient) _client.close();
  }
}

final RegExp _scriptOrStyle =
    RegExp(r'<(script|style)[^>]*>.*?</\1>', caseSensitive: false, dotAll: true);
final RegExp _comment = RegExp(r'<!--.*?-->', dotAll: true);
final RegExp _lineBreakTag = RegExp(r'<br\s*/?>', caseSensitive: false);
final RegExp _blockCloseTag =
    RegExp(r'</(p|div|li|h[1-6]|tr|table)>', caseSensitive: false);
final RegExp _anyTag = RegExp(r'<[^>]+>');
final RegExp _blankRuns = RegExp(r'[ \t]+');

/// Turns an HTML page into plain text: drops `<script>`/`<style>`/comments
/// entirely, turns line/paragraph/block boundaries into newlines, strips
/// every other tag, and decodes entities. A deliberately simple reader (no
/// DOM, no readability heuristics) - good enough to hand a page of homework
/// text to the LLM, not a general web-scraping tool. Pure and testable
/// without a network call.
String extractTextFromHtml(String html) {
  var s = html;
  s = s.replaceAll(_scriptOrStyle, ' ');
  s = s.replaceAll(_comment, ' ');
  s = s.replaceAll(_lineBreakTag, '\n');
  s = s.replaceAll(_blockCloseTag, '\n');
  s = s.replaceAll(_anyTag, ' ');
  s = unescapeEntities(s);
  s = s.replaceAll(_blankRuns, ' ');
  final lines = s.split('\n').map((l) => l.trim()).where((l) => l.isNotEmpty);
  return lines.join('\n').trim();
}
