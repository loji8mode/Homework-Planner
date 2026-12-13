import 'college.dart';
import 'dart:convert';

import 'alias_map.dart';
import 'collected_item.dart';
import 'date_utils.dart';
import 'server_limits.dart';
import 'text_utils.dart';

/// One POST /api/v1/jobs body plus the alias map needed to read its result.
class PlannedBatch {
  const PlannedBatch({required this.request, required this.aliases});

  final Map<String, dynamic> request;
  final AliasMap aliases;
}

DateTime _local(DateTime d) => d.isUtc ? d.toLocal() : d;

class _Entry {
  _Entry.telegram(TelegramItem m, this.text, this.cost)
      : telegram = m,
        page = null,
        time = _local(m.timestamp),
        tie = m.messageId;

  _Entry.page(WebPageItem p, this.text, this.cost)
      : telegram = null,
        page = p,
        time = _local(p.fetchedAt),
        tie = p.pageKey;

  final TelegramItem? telegram;
  final WebPageItem? page;
  final String text;
  final int cost;
  final DateTime time;
  final String tie;

  bool get isTelegram => telegram != null;
  String get dayKey => formatIsoDate(time);
}

/// Turns collected items into API requests. Pure and deterministic.
///
/// Rules (all derived from reading the PC backend):
///  * Sizes are UTF-8 bytes. The server builds its prompt from a budget of
///    ~24 KB and silently drops/truncates the rest, so batches stay well below
///    that ([byteBudget]) instead of relying on the 500/100 item caps.
///  * The PC resolves "tomorrow"/"Friday" against `current_datetime`, not
///    against message timestamps. So items are grouped by the local calendar
///    day they were written/fetched; a batch's `current_datetime` is `now` when
///    that day is today, otherwise the newest item's time. (A backlog synced
///    days later still gets correct relative deadlines.) Telegram and website
///    items of the same day share a batch so the PC can merge across them.
///  * `current_datetime` is LOCAL wall-clock time without offset.
///  * Chat ids and website ids are replaced by per-batch aliases (c1.., w1..).
class BatchPlanner {
  const BatchPlanner({
    this.byteBudget = 16 * 1024,
    this.perItemOverheadBytes = 120,
    this.maxPagesPerBatch = ServerLimits.maxPages,
  });

  final int byteBudget;
  final int maxPagesPerBatch;

  /// Rough size of the "[chat_id=... message_id=... ...]" prefix the server
  /// puts in front of every item; counted against the budget.
  final int perItemOverheadBytes;

  int _metadataCost(List<AttachmentCandidate> attachments) =>
      attachments.fold(0, (total, file) => total + utf8Length(jsonEncode(_metadata(file, 'a99999'))));

  Map<String, String> _metadata(AttachmentCandidate file, String id) {
    final name = file.filename.split(RegExp(r'[/\\]')).last.replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '');
    final mime = file.mimeType;
    return {
      'id': id,
      'filename': name.trim().isEmpty ? 'file' : truncateUtf8(name, 160),
      if (mime != null && RegExp(r'^[\w.+-]{1,40}/[\w.+-]{1,60}$').hasMatch(mime))
        'mime_type': mime,
    };
  }

  List<PlannedBatch> plan({
    required List<TelegramItem> telegram,
    required List<WebPageItem> pages,
    required List<String> subjectHints,
    List<Map<String, Object>>? approvedSubjects,
    required String timezone,
    required DateTime now,
  }) {
    final entries = <_Entry>[];
    for (final m in telegram) {
      if (m.chatId.isEmpty || m.messageId.isEmpty) {
        throw ArgumentError('Telegram item without chat id or message id');
      }
      final overhead = perItemOverheadBytes + _metadataCost(m.attachments);
      final text = truncateUtf8(m.text.trim(), _textLimit(ServerLimits.maxTextBytes, overhead));
      if (text.isEmpty && m.attachments.isEmpty) continue;
      entries.add(_Entry.telegram(m, text, utf8Length(text) + overhead));
    }
    for (final p in pages) {
      if (p.siteId.isEmpty || p.pageKey.isEmpty) {
        throw ArgumentError('Web page item without site id or page key');
      }
      // Preserve legacy page extraction, including its singleton behavior.
      final overhead = perItemOverheadBytes + _metadataCost(p.attachments);
      final limit = p.attachments.isEmpty
          ? ServerLimits.maxContentBytes : _textLimit(ServerLimits.maxContentBytes, overhead);
      final text = truncateUtf8(p.content.trim(), limit);
      if (text.isEmpty && p.attachments.isEmpty) continue;
      entries.add(_Entry.page(p, text, utf8Length(text) + overhead));
    }

    entries.sort((a, b) {
      final d = a.dayKey.compareTo(b.dayKey);
      if (d != 0) return d;
      if (a.isTelegram != b.isTelegram) return a.isTelegram ? -1 : 1;
      final t = a.time.compareTo(b.time);
      if (t != 0) return t;
      return a.tie.compareTo(b.tie);
    });

    final hints = _cleanHints(subjectHints);
    final chunks = <List<_Entry>>[];
    var current = <_Entry>[];
    var bytes = 0;
    var tgCount = 0;
    var pageCount = 0;
    String? currentDay;
    for (final e in entries) {
      final full = current.isNotEmpty &&
          (e.dayKey != currentDay ||
              bytes + e.cost > byteBudget ||
              (e.isTelegram && tgCount >= ServerLimits.maxMessages) ||
              (!e.isTelegram && pageCount >= maxPagesPerBatch));
      if (full) {
        chunks.add(current);
        current = <_Entry>[];
        bytes = 0;
        tgCount = 0;
        pageCount = 0;
      }
      current.add(e);
      currentDay = e.dayKey;
      bytes += e.cost;
      if (e.isTelegram) {
        tgCount++;
      } else {
        pageCount++;
      }
    }
    if (current.isNotEmpty) chunks.add(current);

    return [for (final c in chunks) _build(c, hints, timezone, _local(now), approvedSubjects)];
  }

  int _textLimit(int limit, int overhead) {
    // A single metadata group is atomic even if its overhead exceeds the target.
    if (byteBudget <= overhead) return limit;
    final available = byteBudget - overhead;
    return available < limit ? available : limit;
  }

  List<String> _cleanHints(List<String> raw) {
    final seen = <String>{};
    final out = <String>[];
    for (final h in raw) {
      final t = h.trim();
      if (t.isEmpty || !seen.add(normalizeKey(t))) continue;
      out.add(t);
      if (out.length >= ServerLimits.maxSubjectHints) break;
    }
    return out;
  }

  static bool _isHttpUrl(String? u) =>
      u != null && RegExp(r'^https?://\S+$', caseSensitive: false).hasMatch(u);

  PlannedBatch _build(
    List<_Entry> chunk,
    List<String> hints,
    String timezone,
    DateTime now,
    List<Map<String, Object>>? approvedSubjects,
  ) {
    final telegramEntries = chunk.where((e) => e.isTelegram).toList();
    final pageEntries = chunk.where((e) => !e.isTelegram).toList();

    final chatIds = telegramEntries.map((e) => e.telegram!.chatId).toSet().toList()
      ..sort();
    final chatAlias = <String, String>{
      for (var i = 0; i < chatIds.length; i++) chatIds[i]: 'c${i + 1}',
    };

    final attachments = <String, AttachmentRef>{};
    final sourceTimes = <String, int>{};
    List<Map<String, String>> encodeFiles(List<AttachmentCandidate> files, String parentKey) {
      return [
        for (final file in files)
          (() {
            final id = 'a${attachments.length + 1}';
            final meta = _metadata(file, id);
            attachments[id] = (localId: file.localId, parentKey: parentKey, filename: meta['filename']!);
            return meta;
          })(),
      ];
    }
    final telegramJson = <Map<String, dynamic>>[];
    final messages = <String, Set<String>>{};
    for (final e in telegramEntries) {
      final m = e.telegram!;
      final alias = chatAlias[m.chatId]!;
      final sender = m.sender?.trim();
      final reply = m.replyToMessageId;
      final key = 'tg|${m.chatId}|${m.messageId}';
      sourceTimes[key] = m.timestamp.millisecondsSinceEpoch;
      telegramJson.add({
        'chat_id': alias,
        'message_id': m.messageId,
        if (sender != null && sender.isNotEmpty) 'sender': sender,
        'text': e.text,
        if (m.attachments.isNotEmpty)
          'attachments': encodeFiles(m.attachments, key),
        'timestamp': formatLocalIsoDateTime(e.time),
        if (reply != null && reply.isNotEmpty) 'reply_to_message_id': reply,
      });
      messages.putIfAbsent(alias, () => <String>{}).add(m.messageId);
    }

    final pageJson = <Map<String, dynamic>>[];
    final websites = <String, WebRef>{};
    var n = 0;
    for (final e in pageEntries) {
      final p = e.page!;
      n++;
      final alias = 'w$n';
      websites[alias] = WebRef(
        siteId: p.siteId,
        pageKey: p.pageKey,
        pageUrl: p.pageUrl,
        assignmentId: p.assignmentId,
        origin: p.origin,
        filename: p.filename,
        viaChatId: p.viaChatId,
        viaMessageId: p.viaMessageId,
        collegeAssignment: p.collegeAssignment,
      );
      final assignment = p.assignmentId;
      final key = 'web|${p.siteId}|${p.pageKey}';
      sourceTimes[key] = (p.sourceTimestamp ?? p.fetchedAt).millisecondsSinceEpoch;
      pageJson.add({
        'website_id': alias,
        if (!p.keepIdentityLocal && p.attachments.isEmpty && _isHttpUrl(p.pageUrl)) 'page_url': p.pageUrl,
        if (!p.keepIdentityLocal && assignment != null && assignment.isNotEmpty) 'assignment_id': assignment,
        'content': e.text,
        if (p.attachments.isNotEmpty)
          'attachments': encodeFiles(p.attachments, key),
        'fetched_at': formatLocalIsoDateTime(e.time),
      });
    }

    final today = formatIsoDate(now);
    final ref = chunk.first.dayKey == today
        ? now
        : chunk.map((e) => e.time).reduce((a, b) => a.isAfter(b) ? a : b);

    final request = <String, dynamic>{
      'protocol_version': attachments.isEmpty
          ? ServerLimits.protocolVersion : ServerLimits.attachmentProtocolVersion,
      'current_datetime': formatLocalIsoDateTime(ref),
      'timezone': timezone,
      if (approvedSubjects != null && telegramEntries.isEmpty && pageEntries.isNotEmpty &&
          pageEntries.every((entry) => entry.page!.siteId == collegeOrigin.host))
        'subjects': approvedSubjects
      else if (hints.isNotEmpty) 'subject_hints': hints,
      if (telegramJson.isNotEmpty) 'telegram_messages': telegramJson,
      if (pageJson.isNotEmpty) 'website_pages': pageJson,
    };

    return PlannedBatch(
      request: request,
      aliases: AliasMap(chats: {
        for (final e in chatAlias.entries) e.value: e.key,
      }, messages: messages, websites: websites, attachments: attachments, sourceTimes: sourceTimes),
    );
  }
}
