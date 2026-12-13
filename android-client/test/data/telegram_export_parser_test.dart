import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/sources/telegram_export_parser.dart';

import '../support/telegram_fixtures.dart';

void main() {
  group('single-chat export', () {
    late ExportParseResult result;
    late ParsedChat chat;

    setUp(() {
      result = TelegramExportParser.parse(singleChatExport);
      chat = result.chats.single;
    });

    test('chat identity comes from the export', () {
      expect(chat.externalId, '1234567890');
      expect(chat.name, 'Клас 10-А');
      expect(chat.kind, 'private_supergroup');
    });

    test('keeps real messages (text, link-only, or both) and nothing else', () {
      expect(chat.messages.map((m) => m.messageId), ['2', '3', '5', '7']);
      expect(result.totalMessages, 4);
    });

    test('records why messages were skipped', () {
      expect(result.skipped, {
        'service message': 1,
        'no text, link or file (media, sticker, ...)': 1,
        'missing or invalid date': 1,
        'message without id': 1,
        'unsupported message type': 1,
      });
    });

    test('plain text, sender and local timestamp', () {
      final m = chat.messages[0];
      expect(m.text, 'Домашнє завдання: параграф 12, номери 3-8. Здати завтра.');
      expect(m.sender, 'Вчителька Іванова');
      expect(m.sentAt, DateTime(2026, 9, 10, 14, 2));
      expect(m.replyTo, isNull);
      expect(m.links, isEmpty);
      expect(m.files, isEmpty);
    });

    test('text made of strings and entities is concatenated; replies are kept', () {
      final m = chat.messages[1];
      expect(m.text, 'Дякую, Марія Іванівна! Завтра перше?');
      expect(m.replyTo, '2');
      expect(m.sender, 'Олег');
      expect(m.links, isEmpty); // a "bold" entity is not a link
    });

    test('a deleted account has no sender', () {
      expect(chat.messages[2].text, 'від видаленого акаунта');
      expect(chat.messages[2].sender, isNull);
    });

    test('a message that is only a link entity keeps the text AND records the link once', () {
      final m = chat.messages[3];
      expect(m.text, 'https://school.example/hw');
      expect(m.links, hasLength(1)); // the entity and the bare-URL scan agree on the same URL
      expect(m.links.single.url, 'https://school.example/hw');
    });

    test('countSince counts messages inside a window', () {
      expect(chat.countSince(DateTime(2026, 9, 10, 14, 6)), 2); // 14:07 and 14:09
      expect(chat.countSince(DateTime(2026, 9, 11)), 0);
      expect(chat.countSince(DateTime(2026, 1, 1)), 4);
    });
  });

  group('whole-account export', () {
    test('every chat with a history is returned; others are ignored', () {
      final result = TelegramExportParser.parse(fullAccountExport);
      expect(result.chats.map((c) => c.name), ['Клас', 'Друзі']);
      expect(result.chats.map((c) => c.externalId), ['1', '2']);
      // The same message id in two chats stays two separate messages.
      expect(result.chats[0].messages.single.messageId, '1');
      expect(result.chats[1].messages.single.messageId, '1');
      expect(result.totalMessages, 2);
    });
  });

  group('links and files', () {
    late ExportParseResult result;
    late ParsedChat chat;

    setUp(() {
      result = TelegramExportParser.parse(filesAndLinksExport);
      chat = result.chats.single;
    });

    test('a message that is only a file (with a caption) is kept, not skipped', () {
      final m = chat.messages.firstWhere((m) => m.messageId == '1');
      expect(m.text, 'Практична робота №2'); // the caption
      expect(m.files, hasLength(1));
      final f = m.files.single;
      expect(f.path, 'files/Практична_2.docx');
      expect(f.filename, 'Практична_2.docx');
      expect(f.mimeType, contains('wordprocessingml'));
      expect(f.caption, 'Практична робота №2');
      expect(m.links, isEmpty);
    });

    test('a bare, unmarked URL in plain text is detected and trailing punctuation is trimmed', () {
      final m = chat.messages.firstWhere((m) => m.messageId == '2');
      expect(m.links, hasLength(1));
      expect(m.links.single.url, 'https://example.com/lab4'); // trailing "." removed
      expect(m.text, 'Завдання тут: https://example.com/lab4.'); // the message text itself is untouched
    });

    test('a text_link entity uses href, not the displayed text', () {
      final m = chat.messages.firstWhere((m) => m.messageId == '3');
      expect(m.links, hasLength(1));
      expect(m.links.single.url, 'https://example.com/via-href');
      expect(m.text, 'тут дивіться.');
    });

    test('a bare photo (no file field) is still skipped', () {
      expect(chat.messages.any((m) => m.messageId == '4'), isFalse);
      expect(result.skipped['no text, link or file (media, sticker, ...)'], 1);
    });

    test('a file of an unrecognised type is still RECORDED - format support is decided later', () {
      final m = chat.messages.firstWhere((m) => m.messageId == '5');
      expect(m.files.single.filename, 'notes.ipynb');
      expect(m.files.single.mimeType, 'application/octet-stream');
    });

    test('result-level totals count links and files across all messages', () {
      expect(result.totalMessages, 4); // id 4 (bare photo) was dropped
      expect(result.totalLinks, 2);
      expect(result.totalFiles, 2);
    });
  });

  group('tolerance', () {
    test('a chat without an id falls back to its name; without a name it is "Unnamed chat"', () {
      const noId = '{"name": "Без ідентифікатора", "messages": ['
          '{"id": 1, "type": "message", "date": "2026-09-10T10:00:00", "text": "x"}]}';
      expect(TelegramExportParser.parse(noId).chats.single.externalId, 'name:Без ідентифікатора');

      const noName = '{"id": 5, "messages": ['
          '{"id": 1, "type": "message", "date": "2026-09-10T10:00:00", "text": "x"}]}';
      expect(TelegramExportParser.parse(noName).chats.single.name, 'Unnamed chat');
    });

    test('a message without a type is treated as a message', () {
      const json = '{"id": 1, "name": "n", "messages": ['
          '{"id": 1, "date": "2026-09-10T10:00:00", "text": "x"}]}';
      expect(TelegramExportParser.parse(json).totalMessages, 1);
    });

    test('a UTC date is converted to local time', () {
      const json = '{"id": 1, "name": "n", "messages": ['
          '{"id": 1, "type": "message", "date": "2026-09-10T10:00:00Z", "text": "x"}]}';
      final m = TelegramExportParser.parse(json).chats.single.messages.single;
      expect(m.sentAt, DateTime.utc(2026, 9, 10, 10).toLocal());
    });

    test('a chat with an empty message list is kept with zero messages', () {
      const json = '{"id": 1, "name": "n", "messages": []}';
      final result = TelegramExportParser.parse(json);
      expect(result.chats.single.messages, isEmpty);
      expect(result.skipped, isEmpty);
    });

    test('a numeric message id is stringified', () {
      const json = '{"id": 1, "name": "n", "messages": ['
          '{"id": 42, "type": "message", "date": "2026-09-10T10:00:00", "text": "x"}]}';
      expect(TelegramExportParser.parse(json).chats.single.messages.single.messageId, '42');
    });
  });

  group('unusable files', () {
    void expectRejected(String input, String messageContains) {
      expect(
        () => TelegramExportParser.parse(input),
        throwsA(isA<ImportFormatException>()
            .having((e) => e.message, 'message', contains(messageContains))),
      );
    }

    test('not JSON', () => expectRejected('this is not json', 'not valid JSON'));
    test('JSON that is not an object', () => expectRejected('[1, 2, 3]', 'expected an object'));
    test('an object that is not an export', () => expectRejected('{"foo": 1}', 'does not look like'));
  });
}
