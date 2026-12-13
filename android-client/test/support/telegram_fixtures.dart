/// SYNTHETIC fixtures written from the documented shape of Telegram Desktop's
/// "Machine-readable JSON" export. They are not copies of a real export.
const String singleChatExport = r'''
{
 "name": "Клас 10-А",
 "type": "private_supergroup",
 "id": 1234567890,
 "messages": [
  {"id": 1, "type": "service", "date": "2026-09-10T13:00:00", "actor": "Олег", "action": "invite_members", "text": ""},
  {"id": 2, "type": "message", "date": "2026-09-10T14:02:00", "from": "Вчителька Іванова", "from_id": "user1", "text": "Домашнє завдання: параграф 12, номери 3-8. Здати завтра."},
  {"id": 3, "type": "message", "date": "2026-09-10T14:05:00", "from": "Олег", "from_id": "user2", "reply_to_message_id": 2, "text": ["Дякую, ", {"type": "bold", "text": "Марія Іванівна"}, "! Завтра перше?"]},
  {"id": 4, "type": "message", "date": "2026-09-10T14:06:00", "from": "Олег", "from_id": "user2", "photo": "photos/x.jpg", "text": ""},
  {"id": 5, "type": "message", "date": "2026-09-10T14:07:00", "from": null, "from_id": "user9", "text": "від видаленого акаунта"},
  {"id": 6, "type": "message", "date": "not a date", "from": "Олег", "text": "погана дата"},
  {"id": 7, "type": "message", "date": "2026-09-10T14:09:00", "text": ["  ", {"type": "link", "text": "https://school.example/hw"}, "  "]},
  {"type": "message", "date": "2026-09-10T14:10:00", "from": "Олег", "text": "без id"},
  {"id": 9, "type": "poll", "date": "2026-09-10T14:11:00", "text": "?"}
 ]
}
''';

const String fullAccountExport = r'''
{
 "about": "Here is your Telegram data export",
 "personal_information": {"first_name": "A"},
 "chats": {
  "about": "chats",
  "list": [
   {"name": "Клас", "type": "private_supergroup", "id": 1, "messages": [
     {"id": 1, "type": "message", "date": "2026-09-10T10:00:00", "from": "A", "text": "one"}]},
   {"name": "Друзі", "type": "personal_chat", "id": 2, "messages": [
     {"id": 1, "type": "message", "date": "2026-09-10T11:00:00", "from": "B", "text": "two"}]},
   {"name": "Без історії", "type": "private_channel", "id": 3},
   "garbage"
  ]
 }
}
''';

/// A chat with a file attachment, a bare (unmarked) URL in plain text, and a
/// `text_link` entity (displayed text differs from the real URL, given in
/// `href`).
const String filesAndLinksExport = r'''
{
 "name": "Комп'ютерна мережа",
 "type": "private_supergroup",
 "id": 555,
 "messages": [
  {"id": 1, "type": "message", "date": "2026-09-11T09:00:00", "from": "Викладач",
   "file": "files/Практична_2.docx", "file_name": "Практична_2.docx",
   "mime_type": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
   "text": "Практична робота №2"},
  {"id": 2, "type": "message", "date": "2026-09-11T09:05:00", "from": "Викладач",
   "text": "Завдання тут: https://example.com/lab4."},
  {"id": 3, "type": "message", "date": "2026-09-11T09:06:00", "from": "Викладач",
   "text": [{"type": "text_link", "text": "тут", "href": "https://example.com/via-href"}, " дивіться."]},
  {"id": 4, "type": "message", "date": "2026-09-11T09:10:00", "from": "Викладач",
   "photo": "photos/schema.jpg", "text": ""},
  {"id": 5, "type": "message", "date": "2026-09-11T09:11:00", "from": "Викладач",
   "file": "files/notes.ipynb", "file_name": "notes.ipynb",
   "mime_type": "application/octet-stream", "text": ""}
 ]
}
''';
