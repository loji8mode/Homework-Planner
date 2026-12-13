import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/domain/evidence.dart';
import 'package:homework_planner/domain/task.dart';

ExtractedTask task(List<SourceRef> sources, {String? deadlineSource}) => ExtractedTask(
      serverTaskId: 't',
      title: 'Практична 4',
      subject: 'Комп мереж',
      deadline: '2026-09-25',
      deadlineSource: deadlineSource,
      confidence: 0.7,
      sources: sources,
    );

const linkSource = SourceRef.website(
  siteId: 'telegram:chat1',
  pageKey: '12#L0',
  pageUrl: 'https://example.com/assignment/4',
  origin: 'telegram_link',
  viaChatId: 'chat1',
  viaMessageId: '12',
);

const fileSource = SourceRef.website(
  siteId: 'telegram:chat1',
  pageKey: '12#F0',
  origin: 'telegram_file',
  filename: 'Практична_4.pdf',
  viaChatId: 'chat1',
  viaMessageId: '12',
);

void main() {
  test('a cited linked page gains its original message as an extra source', () {
    final out = expandParentEvidence([task(const [linkSource])]).single;
    expect(out.sources.map((s) => s.key), ['web|telegram:chat1|12#L0', 'tg|chat1|12']);
    final parent = out.sources.last;
    expect(parent.type, 'telegram');
    expect(parent.chatId, 'chat1');
    expect(parent.messageId, '12');
  });

  test('the same holds for an extracted file', () {
    final out = expandParentEvidence([task(const [fileSource])]).single;
    expect(out.sources.last.key, 'tg|chat1|12');
    expect(out.sources.first.filename, 'Практична_4.pdf');
  });

  test('a message that is already cited is not duplicated', () {
    const direct = SourceRef.telegram(chatId: 'chat1', messageId: '12');
    final out = expandParentEvidence([task(const [direct, linkSource])]).single;
    expect(out.sources.map((s) => s.key), ['tg|chat1|12', 'web|telegram:chat1|12#L0']);
  });

  test('a link and a file from the same message add the message only once', () {
    final out = expandParentEvidence([task(const [linkSource, fileSource])]).single;
    expect(out.sources.where((s) => s.type == 'telegram'), hasLength(1));
    expect(out.sources, hasLength(3));
  });

  test('sources from different messages each get their own parent', () {
    const other = SourceRef.website(
      siteId: 'telegram:chat1',
      pageKey: '30#L0',
      origin: 'telegram_link',
      viaChatId: 'chat1',
      viaMessageId: '30',
    );
    final out = expandParentEvidence([task(const [linkSource, other])]).single;
    expect(out.sources.map((s) => s.key), [
      'web|telegram:chat1|12#L0',
      'web|telegram:chat1|30#L0',
      'tg|chat1|12',
      'tg|chat1|30',
    ]);
  });

  test('tasks with only plain telegram sources or real website pages are returned untouched', () {
    const plain = SourceRef.telegram(chatId: 'chat1', messageId: '1');
    const realSite = SourceRef.website(siteId: 'tfklntu', pageKey: 'lesson-5');
    final a = task(const [plain]);
    final b = task(const [realSite]);
    final out = expandParentEvidence([a, b]);
    expect(identical(out[0], a), isTrue);
    expect(identical(out[1], b), isTrue);
  });

  test('every other field of the task, including deadlineSource, is preserved', () {
    final out = expandParentEvidence([task(const [linkSource], deadlineSource: 'timetable')]).single;
    expect(out.deadlineSource, 'timetable');
    expect(out.deadline, '2026-09-25');
    expect(out.subject, 'Комп мереж');
    expect(out.confidence, 0.7);
    expect(out.serverTaskId, 't');
  });
}
