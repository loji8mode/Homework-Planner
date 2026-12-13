import 'dart:convert';

import '../../domain/collected_item.dart';
import 'sample_data_json.dart';

class SampleData {
  const SampleData({
    required this.telegram,
    required this.pages,
    required this.subjectHints,
  });

  final List<TelegramItem> telegram;
  final List<WebPageItem> pages;
  final List<String> subjectHints;
}

/// The controlled test dataset of milestone 1: the noisy Ukrainian class-chat
/// fixture the PC backend was verified with. It is only a stand-in for the
/// collectors (which come later); it enters the pipeline through the same
/// [CollectedItem]s a real collector would produce.
abstract final class SampleDataset {
  /// The fixture is dated 2026-09-10. All timestamps are shifted by whole days
  /// so the fixture's "day" becomes today, which keeps phrases like
  /// "завтра" and "до п'ятниці" meaningful whenever the app is run.
  static SampleData load({required DateTime now}) {
    final json = jsonDecode(sampleTelegramNoisyJson) as Map<String, dynamic>;
    final base = DateTime.parse(json['current_datetime'] as String);
    final delta = DateTime.utc(now.year, now.month, now.day)
        .difference(DateTime.utc(base.year, base.month, base.day))
        .inDays;

    DateTime shift(String iso) {
      final d = DateTime.parse(iso);
      return DateTime(d.year, d.month, d.day + delta, d.hour, d.minute, d.second);
    }

    final telegram = <TelegramItem>[];
    for (final raw in json['telegram_messages'] as List<dynamic>) {
      final m = raw as Map<String, dynamic>;
      telegram.add(TelegramItem(
        chatId: m['chat_id'] as String,
        messageId: m['message_id'] as String,
        sender: m['sender'] as String?,
        text: m['text'] as String,
        timestamp: shift(m['timestamp'] as String),
        replyToMessageId: m['reply_to_message_id'] as String?,
      ));
    }

    final pages = <WebPageItem>[];
    for (final raw in (json['website_pages'] as List<dynamic>? ?? const [])) {
      final p = raw as Map<String, dynamic>;
      final siteId = p['website_id'] as String;
      pages.add(WebPageItem(
        siteId: siteId,
        pageKey: (p['assignment_id'] as String?) ?? siteId,
        pageUrl: p['page_url'] as String?,
        assignmentId: p['assignment_id'] as String?,
        content: p['content'] as String,
        fetchedAt: shift(p['fetched_at'] as String),
      ));
    }

    return SampleData(
      telegram: telegram,
      pages: pages,
      subjectHints: [
        for (final h in (json['subject_hints'] as List<dynamic>? ?? const [])) h as String,
      ],
    );
  }
}
