class TelegramMonitor {
  const TelegramMonitor({
    required this.sourceId,
    required this.chatId,
    required this.title,
    required this.enabled,
    required this.downloadFiles,
    required this.newestId,
    required this.scanHead,
    required this.scanFrom,
    required this.count,
    this.lastSynced,
    this.error,
  });

  final int sourceId;
  final int chatId;
  final String title;
  final bool enabled;
  final bool downloadFiles;
  final int newestId;
  final int scanHead;
  final int scanFrom;
  final int count;
  final DateTime? lastSynced;
  final String? error;
}

class InboxAttachment {
  const InboxAttachment(
    this.id,
    this.filename,
    this.mimeType,
    this.storageKey,
    this.status,
  );

  final int id;
  final String filename;
  final String? mimeType;
  final String? storageKey;
  final String? status;
}

class InboxMessage {
  const InboxMessage({
    required this.sourceId,
    required this.chatKey,
    required this.chatTitle,
    required this.messageId,
    required this.sentAt,
    required this.text,
    required this.attachments,
    this.replyTo,
    this.replyContext,
    this.edited = false,
  });

  final int sourceId;
  final String chatKey;
  final String chatTitle;
  final String messageId;
  final DateTime sentAt;
  final String text;
  final List<InboxAttachment> attachments;
  final String? replyTo;
  final String? replyContext;
  final bool edited;

  InboxMessage withRetainedAttachment(int id, String key) => InboxMessage(
    sourceId: sourceId,
    chatKey: chatKey,
    chatTitle: chatTitle,
    messageId: messageId,
    sentAt: sentAt,
    text: text,
    replyTo: replyTo,
    replyContext: replyContext,
    edited: edited,
    attachments: [
      for (final file in attachments)
        if (file.id == id)
          InboxAttachment(id, file.filename, file.mimeType, key, null)
        else
          file,
    ],
  );
}

typedef TelegramChange = ({int messageId, int revision, bool deleted});

class NativeTelegramMessage {
  const NativeTelegramMessage({
    required this.id,
    required this.sent,
    required this.edited,
    required this.text,
    this.replyTo,
    this.replyContext,
    this.attachment,
  });

  final int id;
  final int sent;
  final int edited;
  final String text;
  final int? replyTo;
  final String? replyContext;
  final NativeTelegramFile? attachment;
}

class NativeTelegramFile {
  const NativeTelegramFile(
    this.id,
    this.key,
    this.filename,
    this.mimeType,
    this.bytes,
  );

  final int id;
  final String key;
  final String filename;
  final String? mimeType;
  final int bytes;
}
