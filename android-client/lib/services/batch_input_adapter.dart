import '../domain/collected_item.dart';
import '../domain/source.dart';

/// A collected link's or file's `pageKey` for the wire request: encodes
/// enough to trace it straight back to the Telegram message and item it came
/// from, without needing a database lookup. Never seen by the PC as
/// anything but an opaque string (`website_id` is the actual wire alias;
/// this is only the AliasMap's own bookkeeping, exactly like a real
/// website's lesson-page key today).
String encodeTelegramItemPageKey(String messageId, ItemKind kind, int itemIndex) {
  assert(kind != ItemKind.message, 'only link/file items need a page key');
  final tag = kind == ItemKind.link ? 'L' : 'F';
  return '$messageId#$tag$itemIndex';
}

typedef DecodedPageKey = ({String messageId, ItemKind kind, int itemIndex});

DecodedPageKey? decodeTelegramItemPageKey(String pageKey) {
  final m = RegExp(r'^(.*)#([LF])(\d+)$').firstMatch(pageKey);
  if (m == null) return null;
  return (
    messageId: m.group(1)!,
    kind: m.group(2) == 'L' ? ItemKind.link : ItemKind.file,
    itemIndex: int.parse(m.group(3)!),
  );
}

/// What BatchPlanner needs, built from resolved [CollectedItem]s, plus a way
/// to map each resulting batch back to the item ids it contains (so
/// SyncService can mark exactly those as queued).
class BatchInputs {
  const BatchInputs({
    required this.telegram,
    required this.pages,
    required this.itemIdByTelegramKey,
    required this.itemIdByPageKey,
  });

  final List<TelegramItem> telegram;
  final List<WebPageItem> pages;

  /// "`chatId`|`messageId`" -> collected item id, for [ItemKind.message].
  final Map<String, int> itemIdByTelegramKey;

  /// "`siteId`|`pageKey`" -> collected item id, for [ItemKind.link]/[ItemKind.file].
  final Map<String, int> itemIdByPageKey;
}

/// Turns resolved, batchable [items] into the inputs BatchPlanner already
/// understands. Message items become `telegram_messages`, links and files
/// become `website_pages` (the request shape already has a place for
/// "content with an optional URL"; a content prefix says what kind of thing
/// it is, since the PC's schema itself does not need to know).
///
/// Only [CollectedItem.isBatchable] items are used; anything else is
/// dropped defensively (the caller is expected to have already filtered).
BatchInputs buildBatchInputs(
  List<CollectedItem> items,
  Map<int, String> externalChatIdBySourceId,
) {
  final telegram = <TelegramItem>[];
  final pages = <WebPageItem>[];
  final byTelegramKey = <String, int>{};
  final byPageKey = <String, int>{};

  final files = <(int, String), List<CollectedItem>>{};
  final messages = <(int, String), CollectedItem>{};
  for (final item in items) {
    if (!item.isBatchable || item.id == null ||
        !externalChatIdBySourceId.containsKey(item.sourceId)) {
      continue;
    }
    final key = (item.sourceId, item.messageId);
    if (item.kind == ItemKind.file) {
      files.putIfAbsent(key, () => []).add(item);
    } else if (item.kind == ItemKind.message) {
      messages[key] = item;
    }
  }
  for (final key in {...messages.keys, ...files.keys}) {
    final message = messages[key];
    final attachments = files[key] ?? const <CollectedItem>[];
    final parent = message ?? attachments.first;
    final chatId = externalChatIdBySourceId[parent.sourceId]!;
    if (parent.collegePageUrl != null) {
      if (message == null) continue;
      pages.add(WebPageItem(
        siteId: chatId, pageKey: message.messageId, content: message.text ?? '',
        fetchedAt: message.sentAt, pageUrl: message.collegePageUrl,
        assignmentId: message.collegeAssignment?.id, collegeAssignment: message.collegeAssignment,
        keepIdentityLocal: true,
        attachments: [for (final file in attachments)
          AttachmentCandidate(file.id!, filename: file.filename ?? 'file', mimeType: file.mimeType)],
      ));
      byPageKey['$chatId|${message.messageId}'] = message.id!;
      continue;
    }
    final contexts = {for (final file in attachments) file.attachmentContext ?? ''}..remove('');
    final context = contexts.isEmpty ? message?.text ?? '' : contexts.join('\n');
    telegram.add(TelegramItem(
      chatId: chatId, messageId: parent.messageId, text: context,
      timestamp: parent.sentAt, sender: parent.sender, replyToMessageId: parent.replyTo,
      attachments: [
        for (final file in attachments)
          AttachmentCandidate(file.id!, filename: file.filename ?? 'file', mimeType: file.mimeType),
      ],
    ));
    if (message != null) byTelegramKey['$chatId|${message.messageId}'] = message.id!;
  }
  for (final item in items) {
    if (!item.isBatchable) continue;
    final chatId = externalChatIdBySourceId[item.sourceId];
    if (chatId == null) continue;
    final id = item.id;
    if (id == null) continue;

    switch (item.kind) {
      case ItemKind.message:
      case ItemKind.file:
        break;

      case ItemKind.link:
        final siteId = 'telegram:$chatId';
        final pageKey = encodeTelegramItemPageKey(item.messageId, item.kind, item.itemIndex);
        pages.add(WebPageItem(
          siteId: siteId,
          pageKey: pageKey,
          content: '[Посилання: ${item.url}]\n\n${item.text!}',
          fetchedAt: item.resolvedAt ?? item.sentAt,
          sourceTimestamp: item.sentAt,
          pageUrl: item.url,
          origin: 'telegram_link',
          viaChatId: chatId,
          viaMessageId: item.messageId,
        ));
        byPageKey['$siteId|$pageKey'] = id;

    }
  }

  return BatchInputs(
    telegram: telegram,
    pages: pages,
    itemIdByTelegramKey: byTelegramKey,
    itemIdByPageKey: byPageKey,
  );
}
