import 'package:homework_planner/data/sources/telegram_client.dart';
import 'package:homework_planner/domain/telegram_evaluation.dart';
import 'package:homework_planner/domain/timetable.dart';

final evaluationTime = DateTime.utc(2026, 11, 11, 12);
final evaluationSeconds = evaluationTime.millisecondsSinceEpoch ~/ 1000;
final evaluationSettings = EvaluationSettings(
  timezone: 'Europe/Kyiv',
  timetable: const [
    TimetableSlot(
      weekday: 1,
      startMinutes: 600,
      subject: 'Фізика',
      weeks: LessonWeeks.even,
    ),
  ],
  anchor: WeekAnchor(DateTime.utc(2026, 11, 9), WeekParity.odd),
);

TelegramJson sampleMessage(
  int id,
  String text, {
  int chat = -1201,
  int daysAgo = 1,
  int? reply,
  bool file = false,
  bool edited = false,
  bool protected = false,
}) => {
  'id': id,
  'chat_id': chat,
  'date': evaluationSeconds - daysAgo * 86400 + id,
  'edit_date': edited ? evaluationSeconds - 20 : 0,
  'can_be_saved': !protected,
  if (reply != null)
    'reply_to': {
      '@type': 'messageReplyToMessage',
      'chat_id': chat,
      'message_id': reply,
    },
  'content': file
      ? {
          '@type': 'messageDocument',
          'caption': {'text': text},
          'document': {
            'file_name': 'fixture-lab.pdf',
            'mime_type': 'application/pdf',
            'document': {
              'id': 12,
              'size': 2048,
              'remote': {'unique_id': 'fixture'},
            },
          },
        }
      : {
          '@type': 'messageText',
          'text': {'text': text},
        },
};

final evaluationPages = {
  0: [
    sampleMessage(106, 'Fictional social discussion'),
    sampleMessage(
      105,
      'English homework: submit exercise 8 by Friday.',
      edited: true,
    ),
    sampleMessage(104, 'Ось файл', reply: 103, file: true),
    sampleMessage(103, 'Фізика: виконати лабораторну №4 до наступної пари.'),
  ],
  103: [
    sampleMessage(103, 'Фізика: виконати лабораторну №4 до наступної пари.'),
    sampleMessage(
      102,
      'Фізика: зробіть вправу 6 до середи. Англійська: вправу 7 до п’ятниці.',
      daysAgo: 11,
    ),
    sampleMessage(
      101,
      'Private fixture excluded by TDLib',
      daysAgo: 11,
      protected: true,
    ),
  ],
  101: [
    sampleMessage(100, 'Fictional historical discussion', daysAgo: 23),
    sampleMessage(99, 'Outside the window', daysAgo: 31),
  ],
};
