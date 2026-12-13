import '../domain/college.dart';
import '../domain/academic_plan.dart';
import 'homework_dashboard.dart';

typedef HomeworkSubjectOption = ({String id, String? name, int count});

/// An in-memory view of subject identities. Tasks keep their original text.
class HomeworkSubjects {
  HomeworkSubjects(
    Iterable<HomeworkEntry> entries, {
    Iterable<CollegeSubjectLink> college = const [],
    SubjectRegistry? registry,
    Iterable<String> timetable = const [],
  }) {
    if (registry != null) {
      for (final subject in registry.active) {
        _names[subject.wireId] = subject.name;
        _registered[subject.wireId] = subject;
      }
      for (final entry in entries) {
        final subject = registry.byId[entry.task.subjectId];
        final id = subject?.wireId ?? unknown;
        _assignments[entry] = id;
        _names.putIfAbsent(id, () => subject?.name);
        if (subject != null) _registered[id] = subject;
      }
      return;
    }
    final pageSubjects = <String, Set<String>>{};
    final aliases = <String, Set<String>>{};
    for (final link in college) {
      final id = 'college:${link.id}';
      _names[id] = link.name;
      _addAlias(aliases, link.name, id);
      if (link.pageKey case final page?) {
        pageSubjects.putIfAbsent(page, () => {}).add(id);
      }
    }

    // Index evidence first so older names still lead to a renamed subject.
    for (final entry in entries) {
      final ids = <String>{};
      final ebookIds = <String>{};
      for (final source in entry.task.sources) {
        if (source.type != 'website' || source.origin != null) continue;
        final url = Uri.tryParse(source.pageUrl ?? '');
        final collegeUrl = url != null && isCollegeUrl(url);
        if (source.siteId != collegeOrigin.host && !collegeUrl) continue;
        ids.addAll(pageSubjects[source.pageKey] ?? const {});
        if (collegeUrl && _ebookSubject.hasMatch(url.path)) {
          ebookIds.add('college:${url.path.replaceFirst(RegExp(r'/$'), '')}');
        }
      }
      final candidates = ids.isEmpty ? ebookIds : ids;
      final name = entry.task.subject?.trim();
      final named = aliases[entry.subjectKey] ?? const {};
      final exact = candidates.intersection(named);
      final id = candidates.length == 1
          ? candidates.single
          : (exact.length == 1 ? exact.single : null);
      if (id != null &&
          (_names.containsKey(id) || entry.subjectKey.isNotEmpty)) {
        _assignments[entry] = id;
        _names.putIfAbsent(id, () => name);
        if (name != null) _addAlias(aliases, name, id);
      }
    }

    String? resolve(String key) {
      final ids = aliases[key];
      return ids != null && ids.length == 1 ? ids.single : null;
    }

    for (final name in timetable) {
      final key = homeworkSubjectKey(name);
      if (key.isNotEmpty) {
        _names.putIfAbsent(resolve(key) ?? 'name:$key', () => name);
      }
    }
    for (final entry in entries) {
      final key = entry.subjectKey;
      final id = _assignments.putIfAbsent(
        entry,
        () => key.isEmpty ? unknown : (resolve(key) ?? 'name:$key'),
      );
      _names.putIfAbsent(id, () => entry.task.subject?.trim());
    }
  }

  static const unknown = 'unknown';
  static final _ebookSubject = RegExp(r'^/ebook/[0-9]+/?$');
  final _registered = <String, AcademicSubject>{};
  final _assignments = <HomeworkEntry, String>{};
  final _names = <String, String?>{};

  static void _addAlias(
    Map<String, Set<String>> aliases,
    String name,
    String id,
  ) {
    final key = homeworkSubjectKey(name);
    if (key.isNotEmpty) aliases.putIfAbsent(key, () => {}).add(id);
  }

  bool matches(HomeworkEntry entry, Set<String> selected) =>
      selected.isEmpty || selected.contains(_assignments[entry]);

  bool optionMatches(HomeworkSubjectOption option, String query, String unknownLabel) =>
      _registered[option.id]?.matches(query) ??
      homeworkSubjectKey(option.name ?? unknownLabel).contains(query);

  String? nameOf(String id) => id == unknown ? null : _names[id];

  List<HomeworkSubjectOption> options(Iterable<HomeworkEntry> relevant) {
    final counts = <String, int>{};
    for (final entry in relevant) {
      final id = _assignments[entry];
      if (id != null) {
        counts.update(id, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    final options = [
      for (final MapEntry(key: id, value: name) in _names.entries)
        (id: id, name: id == unknown ? null : name, count: counts[id] ?? 0),
    ];
    options.sort((a, b) {
      if (a.id == unknown) return b.id == unknown ? 0 : 1;
      if (b.id == unknown) return -1;
      final byName = homeworkSubjectKey(a.name ?? '')
          .compareTo(homeworkSubjectKey(b.name ?? ''));
      return byName == 0 ? a.id.compareTo(b.id) : byName;
    });
    return options;
  }
}
