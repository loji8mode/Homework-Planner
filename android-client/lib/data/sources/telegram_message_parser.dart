import '../../domain/telegram_inbox.dart';
import '../../domain/text_utils.dart';
import 'telegram_client.dart';

NativeTelegramMessage? parseTelegramMessage(
  TelegramJson message, {
  String? replyContext,
}) {
  final content = message['content'] as TelegramJson?;
  final id = message['id'];
  final date = message['date'];
  if (id is! int ||
      id <= 0 ||
      date is! int ||
      date <= 0 ||
      content == null ||
      message['can_be_saved'] != true ||
      message['sending_state'] != null ||
      message['scheduling_state'] != null ||
      message['self_destruct_type'] != null ||
      (message['auto_delete_in'] as num? ?? 0) > 0 ||
      message['is_channel_post'] == true ||
      content['is_secret'] == true) {
    return null;
  }
  final text = telegramBody(message);
  final file = _file(content);
  if (text.trim().isEmpty && file == null) return null;
  return NativeTelegramMessage(
    id: id,
    sent: date,
    edited: message['edit_date'] as int? ?? 0,
    text: truncateUtf8(text, 32 * 1024),
    replyTo: sameChatReply(message),
    replyContext: replyContext == null
        ? null
        : truncateUtf8(replyContext, 2000),
    attachment: file,
  );
}

String telegramBody(TelegramJson message) {
  final content = message['content'] as TelegramJson?;
  final formatted = (content?['text'] ?? content?['caption']) as TelegramJson?;
  return formatted?['text'] as String? ?? '';
}

int? sameChatReply(TelegramJson message) {
  final reply = message['reply_to'] as TelegramJson?;
  if (reply?['@type'] != 'messageReplyToMessage' ||
      reply?['chat_id'] != message['chat_id']) {
    return null;
  }
  return reply?['message_id'] as int?;
}

NativeTelegramFile? _file(TelegramJson content) {
  final (
    assetField,
    fileField,
    defaultName,
    defaultMime,
  ) = switch (content['@type']) {
    'messageDocument' => (
      'document',
      'document',
      'Document',
      'application/octet-stream',
    ),
    'messageAudio' => ('audio', 'audio', 'Audio.mp3', 'audio/mpeg'),
    'messageVideo' => ('video', 'video', 'Video.mp4', 'video/mp4'),
    'messageAnimation' => (
      'animation',
      'animation',
      'Animation.mp4',
      'video/mp4',
    ),
    'messageVoiceNote' => (
      'voice_note',
      'voice',
      'Voice message.ogg',
      'audio/ogg',
    ),
    'messageVideoNote' => (
      'video_note',
      'video',
      'Video message.mp4',
      'video/mp4',
    ),
    'messagePhoto' => ('photo', 'photo', 'Photo.jpg', 'image/jpeg'),
    _ => (null, null, '', ''),
  };
  if (assetField == null) return null;
  final asset = content[assetField] as TelegramJson?;
  final sizes = asset?['sizes'] as List?;
  final photoSize = sizes?.lastOrNull as TelegramJson?;
  final file =
      (sizes != null ? (photoSize?['photo']) : (asset?[fileField]))
          as TelegramJson?;
  final id = file?['id'] as int?;
  if (id == null || id <= 0) return null;
  final remote = file?['remote'] as TelegramJson?;
  final unique = remote?['unique_id'] as String?;
  final filename = (asset?['file_name'] as String? ?? '')
      .split(RegExp(r'[/\\]'))
      .last
      .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
      .trim();
  final mime = asset?['mime_type'] as String?;
  final size = file?['size'] as int? ?? 0;
  return NativeTelegramFile(
    id,
    unique == null || unique.isEmpty ? 'local:$id' : 'remote:$unique',
    filename.isEmpty ? defaultName : truncateUtf8(filename, 255),
    mime == null || mime.isEmpty ? defaultMime : mime,
    size > 0 ? size : file?['expected_size'] as int? ?? 0,
  );
}
