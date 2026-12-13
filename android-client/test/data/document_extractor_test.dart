import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/sources/document_extractor.dart';

/// A real, minimal, valid .docx (built with Python's zipfile module, not by
/// hand), so the archive+XML path is exercised against genuine zip/OOXML
/// structure rather than a guess at the format. Its three paragraphs are
/// asserted exactly below.
const String _sampleDocxBase64 =
    'UEsDBBQAAAAIAKAxN10XmADX6wAAALIBAAATAAAAW0NvbnRlbnRfVHlwZXNdLnhtbH1QyU4DMQy98xWRr2gmAweEUKc9sByBQ/kAK/HMRM2mOC3t3+NpoQdUONpvs99itQ9e7aiwS7GHm7YDRdEk6+LYw8f6pbkHxRWjRZ8i9XAghtXyarE+ZGIl4sg9TLXmB63ZTBSQ25QpCjKkErDKWEad0WxwJH3bdXfapFgp1qbOHiBmTzTg1lf1vJf96ZJCnkE9nphzWA+Ys3cGq+B6F+2vmOY7ohXlkcOTy3wtBNCXI2bo74Qf4ZuUU5wl9Y6lvmIQmv5MxWqbzDaItP3f58KlaRicobN+dsslGWKW1oNvz0hAF88f6GPlyy9QSwMEFAAAAAgAoDE3XT+t/vqvAAAALAEAAAsAAABfcmVscy8ucmVsc43POw7CMAwA0J1TRN5pWgaEUEMXhNQVlQNEiZtWNB/F4dPbk4EBKgZG/57tunnaid0x0uidgKoogaFTXo/OCLh0p/UOGCXptJy8QwEzEjSHVX3GSaY8Q8MYiGXEkYAhpbDnnNSAVlLhA7pc6X20MuUwGh6kukqDfFOWWx4/DVigrNUCYqsrYN0c8B/c9/2o8OjVzaJLP3YsOrIso8Ek4OGj5vqdLjILPJ/Dv548vABQSwMEFAAAAAgAoDE3XTAUIlIyAQAA5gEAABEAAAB3b3JkL2RvY3VtZW50LnhtbIWRTU7DMBCF95zC8p64IIRQ1KQ7TgAHcBPTVmpsyw4t3RXKz7K7VKy4QkANQoikVxhfoSdhDFQVqBKbN5rx6L3PdrtzlQ3JSBg7UDKiB0GLEiETlQ5kL6LnZ6f7J5TYnMuUD5UUEZ0ISzvxXnscpiq5zITMCTpIG44j2s9zHTJmk77IuA2UFhLPLpTJeI6t6bGxMqk2KhHWYkA2ZIet1jHL+EDSGC27Kp34qr0YL3kMT24KJby7G3hzD1BDSXDQwDM0OCrJ+rY4ajO/6dV8qf5j4hFDq3mCF9BGWGFGgsawQN8XWKLWULt5SH75bAkaWGH2NZSegWCZujtXYFN5LDfDfkbgAyoEq+DVFcF/QLzLfrwXPv/bdwnNLoCu2eyu1tNHN8flGnHud8ewzSuy7Q/Fn1BLAQIUAxQAAAAIAKAxN10XmADX6wAAALIBAAATAAAAAAAAAAAAAACAAQAAAABbQ29udGVudF9UeXBlc10ueG1sUEsBAhQDFAAAAAgAoDE3XT+t/vqvAAAALAEAAAsAAAAAAAAAAAAAAIABHAEAAF9yZWxzLy5yZWxzUEsBAhQDFAAAAAgAoDE3XTAUIlIyAQAA5gEAABEAAAAAAAAAAAAAAIAB9AEAAHdvcmQvZG9jdW1lbnQueG1sUEsFBgAAAAADAAMAuQAAAFUDAAAAAA==';

void main() {
  late List<int> docxBytes;
  setUpAll(() {
    docxBytes = base64.decode(_sampleDocxBase64);
  });

  group('extractTxtBytes', () {
    test('decodes UTF-8 text, including Cyrillic and emoji', () {
      final bytes = utf8.encode('Здати до п\u2019ятниці \u{1F600}');
      final result = DocumentExtractor.extractTxtBytes(bytes);
      expect(result.outcome, ExtractOutcome.ok);
      expect(result.text, 'Здати до п\u2019ятниці \u{1F600}');
    });

    test('falls back to Latin-1 for non-UTF-8 bytes instead of failing', () {
      final result = DocumentExtractor.extractTxtBytes([0xE9, 0x20, 0x61]); // invalid UTF-8
      expect(result.outcome, ExtractOutcome.ok);
      expect(result.text, isNotNull);
    });
  });

  group('extractTextFromWordDocumentXml (pure, no zip involved)', () {
    test('paragraphs become newlines, runs are concatenated', () {
      const xml = '<w:document xmlns:w="ns"><w:body>'
          '<w:p><w:r><w:t>Перший рядок</w:t></w:r></w:p>'
          '<w:p><w:r><w:t>Другий</w:t></w:r><w:r><w:t> рядок</w:t></w:r></w:p>'
          '</w:body></w:document>';
      expect(extractTextFromWordDocumentXml(xml).trim(), 'Перший рядок\nДругий рядок');
    });

    test('w:tab becomes a tab, w:br becomes a newline, inside one run boundary', () {
      const xml = '<w:p><w:r><w:tab/><w:t>A</w:t></w:r><w:r><w:br/><w:t>B</w:t></w:r></w:p>';
      expect(extractTextFromWordDocumentXml(xml), '\n\tA\nB');
    });

    test('xml:space="preserve" and other attributes on w:t do not break run detection', () {
      const xml = '<w:p><w:r><w:t xml:space="preserve">Завдання: </w:t></w:r>'
          '<w:r><w:t>опис.</w:t></w:r></w:p>';
      expect(extractTextFromWordDocumentXml(xml), '\nЗавдання: опис.');
    });

    test('a self-closing w:t (no content) contributes nothing, not a crash', () {
      const xml = '<w:p><w:r><w:t/><w:t>text</w:t></w:r></w:p>';
      expect(extractTextFromWordDocumentXml(xml), '\ntext');
    });

    test('entities are decoded: named and numeric', () {
      const xml = '<w:p><w:r><w:t>A &amp; B &#8217; &#x2014; done</w:t></w:r></w:p>';
      expect(extractTextFromWordDocumentXml(xml), '\nA & B \u2019 \u2014 done');
    });

    test('text outside any w:t run is ignored (e.g. bookmark names, rPr content)', () {
      const xml = '<w:p><w:bookmarkStart w:name="here"/>ignored'
          '<w:r><w:rPr><w:b/></w:rPr><w:t>kept</w:t></w:r></w:p>';
      expect(extractTextFromWordDocumentXml(xml), '\nkept');
    });
  });

  group('extractDocxBytes (real zip + XML)', () {
    test('extracts the exact text of a real minimal .docx', () {
      final result = DocumentExtractor.extractDocxBytes(docxBytes);
      expect(result.outcome, ExtractOutcome.ok);
      expect(
        result.text,
        'Практична робота №4\n'
        'Завдання: описати архітектуру мережі.\n'
        '\tЗдати до\nп\u2019ятниці.',
      );
    });

    test('a plain non-zip file fails, not crashes', () {
      final result = DocumentExtractor.extractDocxBytes(utf8.encode('not a zip'));
      expect(result.outcome, ExtractOutcome.failed);
      expect(result.error, isNotNull);
    });

    test('a zip without word/document.xml fails with a clear reason', () {
      // A validly-encoded but empty zip (PK end-of-central-directory only).
      final emptyZip = [0x50, 0x4B, 0x05, 0x06, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0];
      final result = DocumentExtractor.extractDocxBytes(emptyZip);
      expect(result.outcome, ExtractOutcome.failed);
      expect(result.error, contains('document.xml'));
    });
  });

  group('extractFile (routing by mime type / extension, and real disk I/O)', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('hp_extract_'));
    tearDown(() => dir.deleteSync(recursive: true));

    Future<String> write(String name, List<int> bytes) async {
      final f = File('${dir.path}/$name');
      await f.writeAsBytes(bytes);
      return f.path;
    }

    test('a .txt file is read from disk correctly', () async {
      final path = await write('note.txt', utf8.encode('Здати завтра.'));
      final result = await DocumentExtractor.extractFile(path, mimeType: 'text/plain');
      expect(result.outcome, ExtractOutcome.ok);
      expect(result.text, 'Здати завтра.');
    });

    test('extension is used when the mime type is missing', () async {
      final path = await write('note.txt', utf8.encode('x'));
      final result = await DocumentExtractor.extractFile(path);
      expect(result.outcome, ExtractOutcome.ok);
    });

    test('a real .docx file read from disk extracts correctly end to end', () async {
      final path = await write('report.docx', docxBytes);
      final result = await DocumentExtractor.extractFile(
        path,
        mimeType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      );
      expect(result.outcome, ExtractOutcome.ok);
      expect(result.text, contains('Практична робота №4'));
    });

    test('PDF is reported as unsupported, not attempted', () async {
      final path = await write('doc.pdf', [0x25, 0x50, 0x44, 0x46]); // "%PDF"
      final result = await DocumentExtractor.extractFile(path, mimeType: 'application/pdf');
      expect(result.outcome, ExtractOutcome.unsupported);
    });

    test('an unknown format is unsupported', () async {
      final path = await write('data.bin', [1, 2, 3]);
      final result = await DocumentExtractor.extractFile(path);
      expect(result.outcome, ExtractOutcome.unsupported);
    });

    test('a file over the size cap is unsupported without being read', () async {
      final path = await write('big.txt', List.filled(DocumentExtractor.maxBytes + 1, 65));
      final result = await DocumentExtractor.extractFile(path, mimeType: 'text/plain');
      expect(result.outcome, ExtractOutcome.unsupported);
    });

    test('a missing file fails with a readable message', () async {
      final result = await DocumentExtractor.extractFile('${dir.path}/missing.txt', mimeType: 'text/plain');
      expect(result.outcome, ExtractOutcome.failed);
      expect(result.error, contains('Cannot read'));
    });
  });
}
