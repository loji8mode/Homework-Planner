import 'college.dart';

/// What a collector hands to the sync pipeline. Collectors know nothing about
/// the PC API; the BatchPlanner turns these into API requests.
///
/// All DateTimes must be the user's LOCAL time.
class TelegramItem {
  const TelegramItem({
    required this.chatId,
    required this.messageId,
    required this.text,
    required this.timestamp,
    this.sender,
    this.replyToMessageId,
    this.attachments = const [],
  });

  /// Local identifier of the chat. Never sent to the PC as-is (see BatchPlanner).
  final String chatId;
  final String messageId;
  final String text;
  final DateTime timestamp;

  /// Display name only - never a username or phone number.
  final String? sender;
  final String? replyToMessageId;
  final List<AttachmentCandidate> attachments;
}

class WebPageItem {
  const WebPageItem({
    required this.siteId,
    required this.pageKey,
    required this.content,
    required this.fetchedAt,
    this.sourceTimestamp,
    this.pageUrl,
    this.assignmentId,
    this.origin,
    this.filename,
    this.viaChatId,
    this.viaMessageId,
    this.keepIdentityLocal = false,
    this.collegeAssignment,
    this.attachments = const [],
  });

  /// Which configured site this came from (e.g. "tfklntu").
  final String siteId;

  /// Unique per page within the site (e.g. lesson id).
  final String pageKey;
  final String content;
  final DateTime fetchedAt;

  /// When the evidence originated, if different from the fetch time.
  final DateTime? sourceTimestamp;
  final String? pageUrl;
  final String? assignmentId;

  /// Set only when this page did not come from a real educational site but
  /// from something found in a Telegram message: 'telegram_link' (a fetched
  /// page) or 'telegram_file' (extracted document text). Null for a real
  /// website page.
  final String? origin;

  /// [origin] 'telegram_file' only: the original file name.
  final String? filename;

  /// [origin] set: the real Telegram chat/message this was found in, so the
  /// original message stays traceable as evidence alongside the fetched
  /// content. Never sent to the PC - passthrough for the phone's own UI.
  final String? viaChatId;
  final String? viaMessageId;
  final bool keepIdentityLocal;
  final CollegeAssignment? collegeAssignment;
  final List<AttachmentCandidate> attachments;
}

class AttachmentCandidate {
  const AttachmentCandidate(this.localId, {required this.filename, this.mimeType});

  final int localId;
  final String filename;
  final String? mimeType;
}
