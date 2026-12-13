import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/source.dart';
import 'package:homework_planner/services/batch_input_adapter.dart';

final sent = DateTime(2026, 9, 20, 10, 0);
final resolvedAt = DateTime(2026, 9, 20, 11, 30);

CollectedItem item({
  required int id,
  required ItemKind kind,
  int sourceId = 1,
  String messageId = '12',
  int index = 0,
  String? text,
  String? url,
  String? filename,
  ResolveState resolveState = ResolveState.resolved,
  DateTime? at,
}) =>
    CollectedItem(
      id: id,
      sourceId: sourceId,
      messageId: messageId,
      itemIndex: index,
      kind: kind,
      sentAt: sent,
      sender: 'Викладач',
      replyTo: kind == ItemKind.message ? '3' : null,
      url: url,
      filename: filename,
      text: text,
      storageKey: kind == ItemKind.file && resolveState == ResolveState.resolved ? 'fixture' : null,
      resolveState: resolveState,
      resolvedAt: at,
      state: CollectedState.pending,
    );

void main() {
  group('page key codec', () {
    test('encodes the message id, kind and index', () {
      expect(encodeTelegramItemPageKey('12', ItemKind.link, 0), '12#L0');
      expect(encodeTelegramItemPageKey('12', ItemKind.file, 3), '12#F3');
    });

    test('decode is the exact inverse', () {
      final link = decodeTelegramItemPageKey('12#L0')!;
      expect((link.messageId, link.kind, link.itemIndex), ('12', ItemKind.link, 0));
      final file = decodeTelegramItemPageKey('987654#F12')!;
      expect((file.messageId, file.kind, file.itemIndex), ('987654', ItemKind.file, 12));
    });

    test('a message id that itself contains "#" still round-trips', () {
      final key = encodeTelegramItemPageKey('a#b', ItemKind.file, 1);
      final decoded = decodeTelegramItemPageKey(key)!;
      expect(decoded.messageId, 'a#b');
      expect(decoded.kind, ItemKind.file);
      expect(decoded.itemIndex, 1);
    });

    test('anything else does not decode', () {
      for (final bad in ['1002', '12#X3', '12#L', '12#', '#L1x', '']) {
        expect(decodeTelegramItemPageKey(bad), isNull, reason: bad);
      }
    });
  });

  group('buildBatchInputs', () {
    final chats = {1: 'class-10a', 2: 'friends'};

    test('a message becomes a telegram_message with its real identifiers', () {
      final inputs = buildBatchInputs(
        [item(id: 5, kind: ItemKind.message, text: 'Домашнє завдання')],
        chats,
      );
      expect(inputs.pages, isEmpty);
      final m = inputs.telegram.single;
      expect(m.chatId, 'class-10a');
      expect(m.messageId, '12');
      expect(m.text, 'Домашнє завдання');
      expect(m.timestamp, sent);
      expect(m.sender, 'Викладач');
      expect(m.replyToMessageId, '3');
      expect(inputs.itemIdByTelegramKey, {'class-10a|12': 5});
    });

    test('a fetched link becomes a website page with a labelled body and full traceability', () {
      final inputs = buildBatchInputs(
        [
          item(
            id: 6,
            kind: ItemKind.link,
            url: 'https://example.com/assignment/4',
            text: 'Практична №4. Здати до п\u2019ятниці.',
            at: resolvedAt,
          ),
        ],
        chats,
      );
      expect(inputs.telegram, isEmpty);
      final p = inputs.pages.single;
      expect(p.siteId, 'telegram:class-10a');
      expect(p.pageKey, '12#L0');
      expect(p.pageUrl, 'https://example.com/assignment/4');
      expect(
        p.content,
        '[Посилання: https://example.com/assignment/4]\n\nПрактична №4. Здати до п\u2019ятниці.',
      );
      expect(p.fetchedAt, resolvedAt);
      expect(p.origin, 'telegram_link');
      expect(p.viaChatId, 'class-10a');
      expect(p.viaMessageId, '12');
      expect(p.filename, isNull);
      expect(inputs.itemIdByPageKey, {'telegram:class-10a|12#L0': 6});
    });

    test('a file is metadata on its message and its extracted body is discarded', () {
      final inputs = buildBatchInputs(
        [
          item(
            id: 7,
            kind: ItemKind.file,
            index: 1,
            filename: 'Практична_2.docx',
            text: 'Завдання: описати мережу.',
          ),
        ],
        chats,
      );
      expect(inputs.pages, isEmpty);
      final message = inputs.telegram.single;
      expect(message.messageId, '12');
      expect(message.text, isEmpty);
      expect(message.attachments.single.filename, 'Практична_2.docx');
      expect(message.attachments.single.localId, 7);
      expect(message.timestamp, sent);
    });

    test('a file without a name is labelled generically', () {
      final inputs = buildBatchInputs([item(id: 8, kind: ItemKind.file, text: 'x')], chats);
      expect(inputs.telegram.single.attachments.single.filename, 'file');
    });

    test('several items from one message stay distinct and traceable', () {
      final inputs = buildBatchInputs(
        [
          item(id: 1, kind: ItemKind.message, text: 'див. посилання та файл'),
          item(id: 2, kind: ItemKind.link, index: 0, url: 'https://a', text: 'A'),
          item(id: 3, kind: ItemKind.link, index: 1, url: 'https://b', text: 'B'),
          item(id: 4, kind: ItemKind.file, index: 0, filename: 'f.txt', text: 'F'),
        ],
        chats,
      );
      expect(inputs.telegram, hasLength(1));
      expect(inputs.pages.map((p) => p.pageKey), ['12#L0', '12#L1']);
      expect(inputs.pages.every((p) => p.viaMessageId == '12'), isTrue);
      expect(inputs.itemIdByPageKey.values.toSet(), {2, 3});
      expect(inputs.telegram.single.attachments.single.localId, 4);
    });

    test('items that are not batchable, or whose source is unknown, are dropped', () {
      final inputs = buildBatchInputs(
        [
          item(id: 1, kind: ItemKind.link, url: 'https://a'), // unresolved: no text
          item(id: 2, kind: ItemKind.file, filename: 'x.bin', resolveState: ResolveState.unsupported),
          item(id: 3, kind: ItemKind.link, url: 'https://b', resolveState: ResolveState.failed),
          item(id: 4, kind: ItemKind.message, text: 'ok', sourceId: 99), // unknown source
          item(id: 5, kind: ItemKind.message, text: 'kept'),
        ],
        chats,
      );
      expect(inputs.telegram.map((m) => m.text), ['kept']);
      expect(inputs.pages, isEmpty);
    });

    test('the same message id in two different chats stays two separate entries', () {
      final inputs = buildBatchInputs(
        [
          item(id: 1, kind: ItemKind.message, text: 'a', sourceId: 1),
          item(id: 2, kind: ItemKind.message, text: 'b', sourceId: 2),
        ],
        chats,
      );
      expect(inputs.itemIdByTelegramKey, {'class-10a|12': 1, 'friends|12': 2});
    });
  });
}
