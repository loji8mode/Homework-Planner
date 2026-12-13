// GENERATED FROM pc_server/tests/data/sample_telegram_noisy.json - the fixture
// the PC backend itself was verified with. Kept verbatim; dates are re-based to
// "today" by SampleDataset so deadlines look realistic when the app runs.
const String sampleTelegramNoisyJson = r'''
{
  "protocol_version": "1.0.0",
  "current_datetime": "2026-09-10T18:30:00",
  "timezone": "Europe/Kyiv",
  "subject_hints": ["Математика", "Фізика", "Історія"],
  "telegram_messages": [
    {
      "chat_id": "class-10a",
      "message_id": "1001",
      "sender": "Олег",
      "text": "хто дивився новий сезон, це просто топ 😂",
      "timestamp": "2026-09-10T14:02:00"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1002",
      "sender": "Вчителька Іванова",
      "text": "Домашнє завдання з математики: параграф 12, номери 3-8. Здати завтра.",
      "timestamp": "2026-09-10T14:10:00"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1003",
      "sender": "Марія",
      "text": "а хто зна яке дз з математики?",
      "timestamp": "2026-09-10T14:20:00"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1004",
      "sender": "Олег",
      "text": "параграф 12 номери 3-8, здати завтра, вище писали ж",
      "timestamp": "2026-09-10T14:21:00",
      "reply_to_message_id": "1003"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1005",
      "sender": "Марія",
      "text": "дякую 🙏",
      "timestamp": "2026-09-10T14:22:00",
      "reply_to_message_id": "1004"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1006",
      "sender": "Ігор",
      "text": "хтось йде на футбол після пар?",
      "timestamp": "2026-09-10T15:00:00"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1007",
      "sender": "Вчитель Петренко",
      "text": "З фізики — те саме, що казав на минулій парі, до понеділка.",
      "timestamp": "2026-09-10T15:30:00"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1008",
      "sender": "Настя",
      "text": "а що саме він казав на тій парі про фізику, я хворіла",
      "timestamp": "2026-09-10T15:35:00"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1009",
      "sender": "Дмитро",
      "text": "розв'язати задачі 1-5 з розділу 'Кінематика', там же і казав",
      "timestamp": "2026-09-10T15:40:00",
      "reply_to_message_id": "1008"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1010",
      "sender": "Вчителька Ковальчук",
      "text": "З історії — нагадування: есе про Другу світову війну, здати до п'ятниці. Тема на вибір.",
      "timestamp": "2026-09-10T16:00:00"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1011",
      "sender": "Марія",
      "text": "а перенесли дедлайн з есе? хтось казав, що можна пізніше",
      "timestamp": "2026-09-10T16:05:00"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1012",
      "sender": "Ігор",
      "text": "хз, я такого не чув, по мені так до п'ятниці і є",
      "timestamp": "2026-09-10T16:06:00",
      "reply_to_message_id": "1011"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1013",
      "sender": "Олег",
      "text": "гг втретє сьогодні дощ almost forgot my umbrella lol",
      "timestamp": "2026-09-10T17:00:00"
    },
    {
      "chat_id": "class-10a",
      "message_id": "1014",
      "sender": "Вчителька Іванова",
      "text": "Нагадую ще раз: математика, параграф 12, номери 3-8, здати завтра.",
      "timestamp": "2026-09-10T17:45:00"
    }
  ],
  "website_pages": [
    {
      "website_id": "school-portal",
      "page_url": "https://school-portal.example.edu/assignments/history-essay-ww2",
      "assignment_id": "hist-essay-ww2",
      "content": "Assignment: Write a 1500-word essay on any topic related to World War II. Due Friday. Submit via the portal upload form.",
      "fetched_at": "2026-09-10T18:00:00"
    }
  ]
}
''';
