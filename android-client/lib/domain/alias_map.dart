import 'college.dart';

/// Reference to one collected web page, kept on the phone.
class WebRef {
  const WebRef({
    required this.siteId,
    required this.pageKey,
    this.pageUrl,
    this.assignmentId,
    this.origin,
    this.filename,
    this.viaChatId,
    this.viaMessageId,
    this.collegeAssignment,
  });

  final String siteId;
  final String pageKey;
  final String? pageUrl;
  final String? assignmentId;

  /// See WebPageItem.origin/filename/viaChatId/viaMessageId - carried through
  /// unchanged so a validated result can rebuild a traceable SourceRef.
  final String? origin;
  final String? filename;
  final String? viaChatId;
  final String? viaMessageId;
  final CollegeAssignment? collegeAssignment;

  Map<String, dynamic> toJson() => {
        'site_id': siteId,
        'page_key': pageKey,
        'page_url': pageUrl,
        'assignment_id': assignmentId,
        'origin': origin,
        'filename': filename,
        'via_chat_id': viaChatId,
        'via_message_id': viaMessageId,
        if (collegeAssignment != null) 'college_assignment': collegeAssignment!.toJson(),
      };

  factory WebRef.fromJson(Map<String, dynamic> j) => WebRef(
        siteId: j['site_id'] as String,
        pageKey: j['page_key'] as String,
        pageUrl: j['page_url'] as String?,
        assignmentId: j['assignment_id'] as String?,
        origin: j['origin'] as String?,
        filename: j['filename'] as String?,
        viaChatId: j['via_chat_id'] as String?,
        viaMessageId: j['via_message_id'] as String?,
        collegeAssignment: j['college_assignment'] is Map<String, dynamic>
            ? CollegeAssignment.fromJson(j['college_assignment'] as Map<String, dynamic>) : null,
      );
}

typedef AttachmentRef = ({int localId, String parentKey, String filename});

/// Maps the short ids sent to the PC (chat "c1", page "w1") back to the real
/// local references, for ONE batch. Stored with the outbox job so a result can
/// be resolved even after an app restart.
///
/// Why aliases: real Telegram chat ids/titles never leave the phone; the model
/// has short ids to copy verbatim; and every website page gets a unique
/// website_id (the server keeps only ONE page per website_id when it fills in
/// page_url/assignment_id, so sharing an id between pages would be wrong).
class AliasMap {
  const AliasMap({
    this.chats = const {},
    this.messages = const {},
    this.websites = const {},
    this.attachments = const {},
    this.sourceTimes = const {},
    this.documentGroup,
  });

  /// alias -> real chat id
  final Map<String, String> chats;

  /// alias -> message ids that were part of the batch
  final Map<String, Set<String>> messages;

  /// alias -> page
  final Map<String, WebRef> websites;
  final Map<String, AttachmentRef> attachments;

  /// Local evidence key to timestamp in epoch milliseconds. Never sent to the PC.
  final Map<String, int> sourceTimes;
  final String? documentGroup;

  bool hasTelegram(String alias, String messageId) =>
      messages[alias]?.contains(messageId) ?? false;

  Map<String, dynamic> toJson() => {
        'chats': chats,
        if (documentGroup != null) 'document_group': documentGroup,
        if (sourceTimes.isNotEmpty) 'source_times': sourceTimes,
        if (attachments.isNotEmpty)
          'attachments': {for (final e in attachments.entries)
            e.key: [e.value.localId, e.value.parentKey, e.value.filename]},
        'messages': {
          for (final e in messages.entries) e.key: e.value.toList(),
        },
        'websites': {
          for (final e in websites.entries) e.key: e.value.toJson(),
        },
      };

  factory AliasMap.fromJson(Map<String, dynamic> j) {
    final chatsRaw = (j['chats'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    final messagesRaw =
        (j['messages'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    final websitesRaw =
        (j['websites'] as Map<String, dynamic>?) ?? <String, dynamic>{};
    return AliasMap(
      documentGroup: j['document_group'] as String?,
      sourceTimes: Map<String, int>.from(j['source_times'] as Map? ?? const {}),
      attachments: {
        for (final e in (j['attachments'] as Map<String, dynamic>? ?? {}).entries)
          e.key: (localId: e.value[0] as int, parentKey: e.value[1] as String, filename: e.value[2] as String),
      },
      chats: {for (final e in chatsRaw.entries) e.key: e.value as String},
      messages: {
        for (final e in messagesRaw.entries)
          e.key: {for (final id in e.value as List<dynamic>) id as String},
      },
      websites: {
        for (final e in websitesRaw.entries)
          e.key: WebRef.fromJson(e.value as Map<String, dynamic>),
      },
    );
  }
}
