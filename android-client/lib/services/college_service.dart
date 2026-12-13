import 'dart:io';

import 'package:flutter/foundation.dart';

import '../data/local/attachment_store.dart';
import '../data/local/sqlite_college_repository.dart';
import '../data/sources/college_transport.dart';
import '../data/sources/lcloud_parser.dart';
import '../domain/college.dart';
import '../domain/repositories.dart';
import '../domain/source_connection.dart';
import '../domain/text_utils.dart';
import 'college_detection.dart';

class CollegeService extends ChangeNotifier {
  CollegeService({
    required this.repository,
    required this.sources,
    required this.transport,
    required this.attachments,
    this.detection,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final SqliteCollegeRepository repository;
  final SourceRepository sources;
  final CollegeTransport transport;
  final AttachmentStore attachments;
  final CollegeDetection? detection;
  final DateTime Function() _now;
  final _parser = const LcloudParser();
  bool _refreshing = false;
  bool _authorizing = false;
  SourceConnection status = SourceConnection.disconnected;
  DateTime? lastSuccessfulSync;
  ({int pages, int changed, int files, List<String> notices})? lastRefresh;
  bool get working => _refreshing || _authorizing;

  void _setStatus(SourceConnection next) {
    status = next;
    notifyListeners();
  }

  Future<void> probe({bool afterSignIn = false}) async {
    if (working) return;
    _authorizing = true;
    final previous = status;
    try {
      final session = await SqliteCollegeRepository.session(repository.db);
      lastSuccessfulSync = await repository.lastSync();
      if (session.paused && !afterSignIn) {
        _setStatus(lastSuccessfulSync == null ? SourceConnection.disconnected : SourceConnection.expired);
        return;
      }
      _setStatus(SourceConnection.connecting);
      _parser.assignments(await _html(_assignmentsUrl(1, null)));
      if (session.paused && (await repository.monitors()).isNotEmpty) {
        // The site does not provide a stable user ID here. An explicitly
        // restored session must not take ownership of another user's courses.
        await repository.disconnect();
        lastSuccessfulSync = null;
        lastRefresh = null;
      }
      await repository.resume();
      _setStatus(SourceConnection.connected);
    } on CollegeException catch (error) {
      if (error.expired) {
        if (previous == SourceConnection.connected || lastSuccessfulSync != null || sessionExpiredWhen(error)) {
          await repository.pause();
          _setStatus(SourceConnection.expired);
        } else {
          _setStatus(afterSignIn ? SourceConnection.authorizationRequired : SourceConnection.disconnected);
        }
      } else {
        _setStatus(SourceConnection.unavailable);
      }
    } catch (_) {
      _setStatus(SourceConnection.error);
    } finally {
      _authorizing = false;
      notifyListeners();
    }
  }

  bool sessionExpiredWhen(CollegeException error) =>
      error.expired && error.message.startsWith('The college denied');

  Future<void> logout() async {
    if (working) return;
    _authorizing = true;
    _setStatus(SourceConnection.connecting);
    try {
      // Retire the collection scope before clearing cookies so an interruption
      // between the two stores cannot attach old material to the next login.
      await repository.disconnect();
      await transport.clearSession();
      lastSuccessfulSync = null;
      lastRefresh = null;
      _setStatus(SourceConnection.disconnected);
    } catch (_) {
      _setStatus(SourceConnection.error);
    } finally {
      _authorizing = false;
      notifyListeners();
    }
  }

  Future<String> _html(Uri url) async =>
      (await transport.get(url, maxBytes: 2 * 1024 * 1024)).text;

  // The read-only endpoint and pagination/filter keys were observed when
  // opening "Завдання для виконання", filtering and clicking load more.
  Uri _assignmentsUrl(int page, String? subject) => collegeOrigin.replace(
    path: '/',
    queryParameters: {
      'do': 'nav_plan',
      'answer': 'json',
      'func': 'task_to_do',
      if (page > 1) 'page': '$page',
      if (subject != null || page > 1) 'predmet_id': subject ?? '',
    },
  );

  Future<T> _authorizedRead<T>(Future<T> Function() work) async {
    try {
      return await work();
    } on CollegeException catch (error) {
      if (error.expired) {
        await repository.pause();
        _setStatus(SourceConnection.expired);
      }
      rethrow;
    }
  }

  Future<List<CollegeChoice>> catalog() => _authorizedRead(() async {
    final url = collegeOrigin.resolve('/ebook');
    final choices = _parser.catalog(await _html(url), url);
    final tasks = _parser.assignments(await _html(_assignmentsUrl(1, null)));
    return [
      const CollegeChoice('assigned', 'All assigned work'),
      for (final choice in tasks.subjects)
        CollegeChoice(choice.target, 'Assigned work · ${choice.label}'),
      ...choices,
    ];
  });

  Future<List<CollegeChoice>> browse(CollegeChoice choice) => _authorizedRead(() async {
    final url = collegeOrigin.resolve(choice.target);
    final canonical = LcloudParser.target(url);
    if (canonical != choice.target) return const [];
    final body = await _html(url);
    if (choice.target.startsWith('/plan/')) {
      return _parser.catalog(body, url, subjectsOnly: true);
    }
    return choice.target.startsWith('/ebook/')
        ? _parser.lessons(body, url)
        : const [];
  });

  Future<({int pages, int changed, int files, List<String> notices})>
  refresh() async {
    if (_refreshing) {
      throw const CollegeException('College refresh is already running.');
    }
    final previousStatus = status;
    _refreshing = true;
    _setStatus(SourceConnection.synchronizing);
    try {
      if ((await SqliteCollegeRepository.session(repository.db)).paused) {
        throw const CollegeException('Sign in to the college website first.', expired: true);
      }
      final monitors = (await repository.monitors())
          .where((m) => m.enabled)
          .toList();
      if (monitors.isEmpty) {
        _setStatus(previousStatus);
        return (pages: 0, changed: 0, files: 0, notices: <String>[]);
      }
      final now = _now();
      final site = await sources.upsert(
        type: 'website',
        externalId: collegeOrigin.host,
        displayName: 'College website',
        kind: 'lcloud',
        now: now,
      );
      final sourceId = site.source.id!;
      if (site.created) {
        await sources.setContentTypes(sourceId, files: true);
        await sources.setEnabled(sourceId, true);
      }
      final htmlCache = <Uri, Future<String>>{};
      Future<String> cached(Uri uri) =>
          htmlCache.putIfAbsent(uri, () => _html(uri));
      final assignmentCache = <Uri, ({List<CollegePage> pages, bool end})>{};
      final lessonCache = <String, CollegePage>{};
      final processed = <String>{};
      final notices = <String>[];
      var changed = 0;
      var fileCount = 0;
      var expired = false;
      final fetchedFiles = <String, CollegeFile>{};
      for (final monitor in monitors) {
        final target = monitor.choice.target;
        final messages = <String>{};
        var complete = true;
        final pages = <String, CollegePage>{};
        try {
          Future<void> assigned(
            String? subject, {
            Set<String>? allowedSubjects,
          }) async {
            final seen = <String>{};
            for (var n = 1; ; n++) {
              final url = _assignmentsUrl(n, subject);
              var list = assignmentCache[url];
              if (list == null) {
                final parsed = _parser.assignments(await _html(url));
                list = (pages: parsed.pages, end: parsed.end);
                assignmentCache[url] = list;
              }
              var advanced = false;
              for (final page in list.pages) {
                if (seen.add(page.key)) advanced = true;
                if (allowedSubjects == null ||
                    allowedSubjects.contains(normalizeKey(page.subject ?? ''))) {
                  pages[page.key] = page;
                }
              }
              if (list.end) return;
              if (!advanced) {
                complete = false;
                messages.add('The college returned a repeated or empty assignment page.');
                return;
              }
            }
          }

          if (target == 'assigned' ||
              RegExp(r'^assigned:[1-9][0-9]*$').hasMatch(target)) {
            await assigned(
              target == 'assigned' ? null : target.split(':').last,
            );
          } else {
            final url = collegeOrigin.resolve(target);
            if (LcloudParser.target(url) != target) {
              throw const CollegeException(
                'This college selection is no longer recognized.',
              );
            }
            final lessons = <String, CollegeChoice>{};
            if (target.startsWith('/lesson?')) {
              lessons[target] = monitor.choice;
            } else {
              final subjects = target.startsWith('/plan/')
                  ? _parser.catalog(await cached(url), url, subjectsOnly: true)
                  : [monitor.choice];
              for (final subject in subjects) {
                final subjectUrl = collegeOrigin.resolve(subject.target);
                for (final lesson in _parser.lessons(
                  await cached(subjectUrl),
                  subjectUrl,
                )) {
                  lessons.putIfAbsent(lesson.target, () => lesson);
                }
              }
              await assigned(
                null,
                allowedSubjects: {
                  for (final subject in subjects)
                    normalizeKey(subject.label),
                },
              );
            }
            for (final lesson in lessons.values) {
              try {
                final uri = collegeOrigin.resolve(lesson.target);
                final page = lessonCache[lesson.target] ??=
                    _parser.lesson(await _html(uri), uri);
                pages[page.key] = page;
              } on CollegeException catch (e) {
                if (e.expired) rethrow;
                complete = false;
                messages.add(e.message);
              }
            }
          }

          for (final page in pages.values) {
            final seenFiles = <String>{};
            final files = <CollegeFile>[];
            for (final resource in page.resources.where((r) => r.download)) {
              final identity = _resourceIdentity(resource);
              if (!seenFiles.add(identity)) continue;
              final prior = fetchedFiles[identity];
              if (prior != null) {
                files.add(prior);
                continue;
              }
              try {
                final file = await _download(resource, identity);
                files.add(file);
                fetchedFiles[identity] = file;
                fileCount++;
              } on CollegeException catch (e) {
                if (e.expired) rethrow;
                messages.add(e.message);
              }
            }
            final scopedPage = await repository.scopePage(page);
            if (await repository.save(
              sourceId: sourceId,
              target: target,
              page: scopedPage,
              files: files,
              seenFiles: seenFiles,
              now: now,
            )) {
              changed++;
            }
            processed.add(page.key);
          }
          if (complete) {
            final scope = await SqliteCollegeRepository.session(repository.db);
            await repository.replaceMembership(target, pages.keys.map((key) => scope.prefix + key).toSet());
          }
        } on CollegeException catch (e) {
          expired = e.expired;
          messages.add(e.message);
        }
        final message = messages.isEmpty ? null : messages.join(' ');
        if (message != null) notices.add(message);
        await repository.checked(target, now, message);
        if (expired) break;
      }
      if (expired) {
        await repository.pause();
      } else {
        await detection?.process();
      }
      if (!expired && (notices.isEmpty || processed.isNotEmpty)) {
        await repository.recordSync(now);
        lastSuccessfulSync = now;
      }
      final result = (pages: processed.length, changed: changed, files: fileCount, notices: notices);
      lastRefresh = result;
      _setStatus(expired ? SourceConnection.expired : notices.isEmpty || processed.isNotEmpty
          ? SourceConnection.connected : SourceConnection.error);
      return result;
    } on CollegeException catch (e) {
      if (e.expired) await repository.pause();
      _setStatus(e.expired ? SourceConnection.expired : SourceConnection.error);
      rethrow;
    } catch (_) {
      _setStatus(SourceConnection.error);
      rethrow;
    } finally {
      _refreshing = false;
      notifyListeners();
    }
  }

  // Retain only known numeric resource identifiers. Session/signature query
  // parameters are neither persisted nor used as file identity.
  static String _resourceIdentity(CollegeResource resource) {
    final u = resource.url;
    final numeric = <String, String>{};
    for (final key in ['id', 'file_id', 'attachment_id']) {
      final value = u.queryParameters[key];
      if (value != null && RegExp(r'^[0-9]+$').hasMatch(value)) {
        numeric[key] = value;
      }
    }
    return Uri.https(
      u.host,
      u.path,
      numeric.isEmpty ? null : numeric,
    ).toString();
  }

  Future<CollegeFile> _download(
    CollegeResource resource,
    String identity,
  ) async {
    final dir = await Directory.systemTemp.createTemp('college-file-');
    try {
      final staged = File('${dir.path}/download');
      final source = transport;
      final response = source is CollegeAttachmentTransport
          ? await source.download(resource.url, staged)
          : await source.get(resource.url, maxBytes: 20 * 1024 * 1024);
      if (response.mimeType == 'text/html' ||
          response.mimeType == 'application/xhtml+xml') {
        if (RegExp(
          r'type\s*=\s*["\x27]?password',
          caseSensitive: false,
        ).hasMatch(response.text)) {
          throw const CollegeException(
            'College sign-in has expired. Sign in again.',
            expired: true,
          );
        }
        throw const CollegeException(
          'A college attachment returned a page instead of a file.',
        );
      }
      if (source is! CollegeAttachmentTransport) {
        await staged.writeAsBytes(response.bytes, flush: true);
      }
      if (!await staged.exists() || await staged.length() == 0) {
        throw const CollegeException('A college attachment was empty.');
      }
      final header = response.contentDisposition ?? '';
      final disposition = RegExp(
        r'filename="([^"]+)"|filename=([^;]+)',
        caseSensitive: false,
      ).firstMatch(header);
      final suggested =
          disposition?.group(1) ??
          disposition?.group(2)?.trim() ??
          response.url.pathSegments.lastOrNull ??
          resource.label;
      final name = suggested
          .split(RegExp(r'[/\\]'))
          .last
          .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), '')
          .trim();
      final filename = name.isEmpty ? 'College attachment' : name;
      final key = await attachments.retain(staged.path, filename: filename);
      return (
        identity: identity,
        filename: filename,
        mime: response.mimeType,
        storageKey: key,
      );
    } on FileSystemException {
      throw const CollegeException(
        'The original attachment could not be saved on this device.',
      );
    } finally {
      await dir.delete(recursive: true);
    }
  }
}
