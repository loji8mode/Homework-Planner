import 'dart:convert';

import 'package:html/dom.dart';
import 'package:html/parser.dart' as html;

import '../../domain/college.dart';
import '../../domain/date_utils.dart';

final _subjectPath = RegExp(r'^/ebook/[0-9]+/?$');
final _coursePath = RegExp(r'^/plan/[0-9]+/course/[0-9]+/?$');
// Live lesson routes use a four-part opaque selector separated by pipes.
final _lessonId = RegExp(r'^[A-Za-z0-9]{1,24}(?:\|[A-Za-z0-9]{1,24}){3}$');
final _assignmentId = RegExp(r'^task([0-9]+)$');
final _fileExtension = RegExp(
  r'\.(pdf|docx?|xlsx?|pptx?|txt|odt|ods|odp|csv|zip|rar|7z|png|jpe?g)$',
  caseSensitive: false,
);

/// Numeric IDs come from links and cards returned by the site.
class LcloudParser {
  const LcloudParser();

  Document _document(String body) {
    final doc = html.parse(body);
    if (doc.querySelector('input[type=password]') != null) {
      throw const CollegeException(
        'College sign-in has expired. Sign in again.',
        expired: true,
      );
    }
    return doc;
  }

  static String? target(Uri uri) {
    if (!isCollegeUrl(uri)) return null;
    final path = uri.path.replaceFirst(RegExp(r'/$'), '');
    if (_subjectPath.hasMatch(path) || _coursePath.hasMatch(path)) return path;
    final theme = uri.queryParameters['thema_id'];
    if (path == '/lesson' && theme != null && _lessonId.hasMatch(theme)) {
      return Uri(
        path: '/lesson',
        queryParameters: {'thema_id': theme},
      ).toString();
    }
    return null;
  }

  List<CollegeChoice> catalog(
    String body,
    Uri base, {
    bool subjectsOnly = false,
  }) {
    final doc = _document(body);
    final out = <String, CollegeChoice>{};
    for (final a in doc.querySelectorAll(
      'h5.card-title a[href], a[href*="/course/"]',
    )) {
      final key = target(base.resolve(a.attributes['href']!));
      if (key == null || key.startsWith('/lesson')) continue;
      if (subjectsOnly && !_subjectPath.hasMatch(key)) continue;
      final label = _clean(a);
      if (label.isNotEmpty) {
        out.putIfAbsent(key, () => CollegeChoice(key, label));
      }
    }
    if (out.isEmpty) {
      throw const CollegeException(
        'No course or subject links found. The college catalog layout may have changed.',
      );
    }
    return out.values.toList();
  }

  List<CollegeChoice> lessons(String body, Uri base) {
    final doc = _document(body);
    final out = <String, CollegeChoice>{};
    for (final a in doc.querySelectorAll('a[href]')) {
      final key = target(base.resolve(a.attributes['href']!));
      if (key == null || !key.startsWith('/lesson?')) continue;
      final label = _clean(a);
      if (label.isNotEmpty) {
        out.putIfAbsent(key, () => CollegeChoice(key, label));
      }
    }
    return out.values.toList();
  }

  CollegePage lesson(String body, Uri url) {
    final key = target(url);
    if (key == null || !key.startsWith('/lesson?')) {
      throw const CollegeException(
        'The college did not return the selected lesson.',
      );
    }
    final doc = _document(body);
    final material = <Element>[];
    for (final card in doc.querySelectorAll('.card-body')) {
      final header = card
          .querySelector('.card-title')
          ?.text
          .trim()
          .toLowerCase();
      if (header != null &&
          (header.contains('матеріал') ||
              header.contains('завдан') ||
              header.contains('робота'))) {
        material.add(card);
      }
    }
    if (material.isEmpty) {
      throw const CollegeException(
        'No lesson material or work section found. This page may have changed.',
      );
    }
    final title = _clean(doc.querySelector('h1.text-center, h2.text-center'));
    final subject = _clean(doc.querySelector('.breadcrumb a[href^="/ebook/"]'));
    return CollegePage(
      key: key,
      url: collegeOrigin.resolve(key),
      title: title.isEmpty ? 'Матеріали заняття' : title,
      subject: subject.isEmpty ? null : subject,
      description: material.map(_clean).where((s) => s.isNotEmpty).join('\n'),
      resources: _resources(material, url),
    );
  }

  /// Observed response of the site's read-only "Завдання для виконання" tab.
  ({List<CollegePage> pages, List<CollegeChoice> subjects, bool end})
  assignments(String body) {
    Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      _document(body); // Recognizes a login page before reporting layout drift.
      throw const CollegeException(
        'The college assignment list is not in the expected format.',
      );
    }
    if (decoded is! Map ||
        decoded['text'] is! String ||
        decoded['list_end'] is! bool) {
      throw const CollegeException(
        'The college assignment response has changed.',
      );
    }
    final markup = decoded['text'] as String;
    final fragment = _document(markup);
    final subjects = <CollegeChoice>[];
    for (final button in fragment.querySelectorAll(
      'button.filter_by_predmet[data-pid]',
    )) {
      final id = button.attributes['data-pid']!;
      final label = _clean(button);
      if (RegExp(r'^[1-9][0-9]*$').hasMatch(id) && label.isNotEmpty) {
        subjects.add(CollegeChoice('assigned:$id', label));
      }
    }
    final pages = <CollegePage>[];
    final taskUrl = collegeOrigin.resolve('/task');
    for (final card in fragment.querySelectorAll('li.task-todo-card')) {
      final id = _assignmentId.firstMatch(card.id)?.group(1);
      final title = _clean(card.querySelector('.task_text'));
      final desc = card.querySelector('.task_full_text');
      if (id == null || title.isEmpty || desc == null) {
        throw const CollegeException(
          'An assignment card could not be parsed. Its layout may have changed.',
        );
      }
      final subject = _clean(card.querySelector('.task_predmet'));
      final due = _due(_clean(card.querySelector('.task-todo-meta .task_date')));
      pages.add(
        CollegePage(
          key: 'task:$id',
          url: taskUrl.replace(fragment: card.id),
          title: title,
          subject: subject.isEmpty ? null : subject,
          description: _clean(desc),
          assignmentId: id,
          deadline: due?.$1,
          deadlineTime: due?.$2,
          resources: _resources([
            desc,
            ...card.querySelectorAll(
              '.task-todo-context, .card-body > a[href]',
            ),
          ], taskUrl),
        ),
      );
    }
    final emptyList =
        fragment.querySelector('#my_add_task')?.text.trim().isEmpty == true;
    if (pages.isEmpty &&
        !emptyList &&
        markup.trim().isNotEmpty &&
        subjects.isEmpty &&
        !RegExp(
          r'немає|відсутн|завдань не|не знайдено',
          caseSensitive: false,
        ).hasMatch(fragment.body?.text ?? '')) {
      throw const CollegeException(
        'No recognizable assignment cards were returned.',
      );
    }
    return (pages: pages, subjects: subjects, end: decoded['list_end'] as bool);
  }

  (String, String?)? _due(String value) {
    final m = RegExp(
      r'^до\s+(\d{2})\.(\d{2})\.(\d{4})(?:\s+((?:[01]\d|2[0-3]):[0-5]\d))?(?:\s|$)',
      caseSensitive: false,
    ).firstMatch(value);
    if (m == null) return null;
    final date = [m[3], m[2], m[1]].join('-');
    return parseIsoDate(date) == null ? null : (date, m[4]);
  }

  static String _clean(Element? el) {
    if (el == null) return '';
    final copy = el.clone(true);
    for (final node in copy.querySelectorAll(
      'script,style,form,input,button,iframe,[hidden]',
    )) {
      node.remove();
    }
    final buffer = StringBuffer();
    void visit(Node node) {
      if (node is Text) {
        buffer.write(node.data);
      } else {
        final block =
            node is Element &&
            const {
              'p',
              'div',
              'li',
              'br',
              'h1',
              'h2',
              'h3',
              'h4',
              'h5',
              'h6',
              'tr',
            }.contains(node.localName);
        if (block) buffer.writeln();
        node.nodes.forEach(visit);
        if (block) buffer.writeln();
      }
    }

    visit(copy);
    // URLs remain local evidence.
    return buffer
        .toString()
        .replaceAll(
          RegExp(r'https?://[^\s<>"\]]+', caseSensitive: false),
          '[посилання]',
        )
        .split('\n')
        .map((line) => line.replaceAll(RegExp(r'\s+'), ' ').trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
  }

  List<CollegeResource> _resources(List<Element> areas, Uri base) {
    final out = <Uri, CollegeResource>{};
    for (final area in areas) {
      final anchors = [
        if (area.localName == 'a') area,
        ...area.querySelectorAll('a[href]'),
      ];
      for (final a in anchors) {
        if (a.classes.contains('task_add_done')) continue;
        final raw = a.attributes['href'];
        if (raw == null || raw.startsWith('#')) continue;
        final uri = base.resolve(raw);
        if (uri.scheme != 'https' || uri.userInfo.isNotEmpty) continue;
        final label = _clean(a);
        final download =
            isCollegeUrl(uri) &&
            (_fileExtension.hasMatch(uri.path) ||
                a.attributes.containsKey('download'));
        out.putIfAbsent(
          uri,
          () => CollegeResource(
            label: label.isEmpty
                ? uri.pathSegments.lastOrNull ?? 'Ресурс'
                : label,
            url: uri,
            download: download,
          ),
        );
      }
    }
    return out.values.toList();
  }
}
