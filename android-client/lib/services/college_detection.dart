import '../domain/academic_recognition.dart';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite_common/sqlite_api.dart';

import '../data/local/sqlite_task_repository.dart';
import '../data/local/sqlite_college_repository.dart';
import '../data/local/sqlite_academic_store.dart';
import '../data/local/sqlite_timetable_repository.dart';
import '../domain/timetable.dart';
import '../domain/schedule_deadline.dart';
import '../data/remote/result_validator.dart';
import '../domain/alias_map.dart';
import '../domain/academic_plan.dart';
import '../domain/college.dart';
import '../domain/college_homework.dart';
import '../domain/date_utils.dart';
import '../domain/deterministic_homework.dart';
import '../domain/task_merger.dart';
import '../domain/task.dart';

class CollegeDetection {
  CollegeDetection(this._db, {this.academic, this.requireAiConsent = false});

  final bool requireAiConsent;

  final SqliteAcademicStore? academic;

  final Database _db;
  static const _setting = 'college_processing_mode';
  static const _engine = CollegeHomework();
  static const _validator = ResultValidator();
  static const _merger = TaskMerger();

  Future<CollegeProcessingMode> _mode(DatabaseExecutor db) async {
    final rows = await db.query(
      'kv',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [_setting],
    );
    return CollegeProcessingMode.values.firstWhere(
      (mode) => mode.name == rows.firstOrNull?['value'],
      orElse: () => CollegeProcessingMode.qwen,
    );
  }

  Future<CollegeProcessingMode> mode() => _mode(_db);

  Future<void> setMode(CollegeProcessingMode mode) => _db.insert('kv', {
    'key': _setting,
    'value': mode.name,
  }, conflictAlgorithm: ConflictAlgorithm.replace);

  String _consentKey(String scope) => 'college_ai_consent:$scope';

  Future<bool> aiConsent() async {
    final scope = await SqliteCollegeRepository.session(_db);
    if (scope.paused) return false;
    final rows = await _db.query(
      'kv',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: [_consentKey(scope.prefix)],
    );
    return rows.firstOrNull?['value'] == '1';
  }

  Future<void> setAiConsent(bool enabled) async {
    await _db.transaction((txn) async {
      final scope = await SqliteCollegeRepository.session(txn);
      if (scope.paused) return;
      await txn.insert('kv', {
        'key': _consentKey(scope.prefix),
        'value': enabled ? '1' : '0',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<Set<String>?> qwenPages() async {
    final scope = await SqliteCollegeRepository.session(_db);
    if (scope.paused) return {};
    if (requireAiConsent) {
      if (!await aiConsent()) return {};
      return {
        for (final row in await _db.rawQuery("""
          SELECT p.page_key FROM college_pages p
          WHERE p.assignment_id IS NULL
          AND ${SqliteCollegeRepository.scopeFilter('p.page_key', scope.prefix)}
          AND EXISTS (SELECT 1 FROM college_page_monitors pm
            JOIN college_monitors m USING(target) WHERE pm.page_key = p.page_key AND m.enabled = 1)
        """))
          row['page_key'] as String,
      };
    }
    final mode = await this.mode();
    if (mode == CollegeProcessingMode.qwen) {
      if (scope.prefix.isEmpty) return null;
      return {
        for (final row in await _db.query(
          'college_pages',
          columns: ['page_key'],
          where: SqliteCollegeRepository.scopeFilter('page_key', scope.prefix),
        ))
          row['page_key'] as String,
      };
    }
    if (mode == CollegeProcessingMode.deterministic) return {};
    return {
      for (final row in await _db.rawQuery('''
        SELECT d.page_key FROM college_detection d JOIN college_pages p USING(page_key)
        WHERE d.state = 'review' AND d.fingerprint = p.fingerprint
        AND ${SqliteCollegeRepository.scopeFilter('d.page_key', scope.prefix)}
        AND EXISTS (SELECT 1 FROM college_page_monitors pm
          JOIN college_monitors m USING(target) WHERE pm.page_key = d.page_key AND m.enabled = 1)
      '''))
        row['page_key'] as String,
    };
  }

  /// Classifies only changed pages from current monitored selections. Each
  /// checkpoint and any local task mutation commit together.
  Future<int> process() async {
    var changed = 0;
    while (true) {
      final (scanned, saved) = await _db.transaction((txn) async {
        final scope = await SqliteCollegeRepository.session(txn);
        if (scope.paused ||
            (!requireAiConsent &&
                await _mode(txn) == CollegeProcessingMode.qwen)) {
          return (0, 0);
        }
        final rows = await txn.rawQuery(
          '''
          SELECT p.*, d.state AS old_state, d.task_id, (
            SELECT MAX(i.sent_at) FROM collected_items i JOIN sources s ON s.id = i.source_id
            WHERE s.type = 'website' AND s.external_id = ? AND i.message_id = p.page_key AND i.kind = 'message'
          ) AS evidence_time FROM college_pages p
          LEFT JOIN college_detection d USING(page_key)
          WHERE (d.page_key IS NULL OR d.fingerprint <> p.fingerprint)
          AND ${SqliteCollegeRepository.scopeFilter('p.page_key', scope.prefix)}
          AND (${requireAiConsent ? 'p.assignment_id IS NOT NULL' : '1 = 1'})
          AND EXISTS (SELECT 1 FROM college_page_monitors pm
            JOIN college_monitors m USING(target) WHERE pm.page_key = p.page_key AND m.enabled = 1)
          AND EXISTS (SELECT 1 FROM sources s WHERE s.type = 'website'
            AND s.external_id = ? AND s.enabled = 1 AND s.collect_messages = 1)
          ORDER BY p.page_key LIMIT 40
        ''',
          [collegeOrigin.host, collegeOrigin.host],
        );
        var saved = 0;
        for (final row in rows) {
          final page = _page(row);
          final timestamp = row['evidence_time'] as int?;
          final finding = _engine.classify(
            page,
            reference: timestamp == null
                ? null
                : DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true),
          );
          final files = finding != null
              ? await _files(txn, page.key)
              : const <String, AttachmentRef>{};
          var taskId = row['task_id'] as int?;
          var state = switch (finding?.confidence) {
            HomeworkConfidence.high => 'accepted',
            HomeworkConfidence.medium => 'review',
            _ => 'ignored',
          };
          if (state == 'accepted') {
            taskId = await _save(
              txn,
              page,
              files,
              authoritative: true,
              sourceTimestamp: timestamp,
            );
            saved++;
          } else if (state == 'review' && row['old_state'] == 'accepted') {
            state = 'revised';
          } else if (state == 'review' &&
              const {'rejected', 'dismissed'}.contains(row['old_state'])) {
            state = row['old_state'] as String;
          }
          await txn.insert('college_detection', {
            'page_key': page.key,
            'fingerprint': row['fingerprint'],
            'state': state,
            'task_id': taskId,
            'payload': jsonEncode({
              'version': 1,
              'method': 'college-rules',
              'source': page.key,
              'url': page.url.toString(),
              'title': page.title,
              'subject': finding?.subject ?? page.subject,
              'description': page.description,
              'deadline': finding?.deadline,
              'deadline_time': finding?.time,
              'resources': jsonDecode(row['resources_json'] as String),
              'confidence': finding?.confidence.name,
              'rules': finding?.rules ?? const [],
              'uncertainty': finding?.uncertainty ?? const [],
              'attachment_ids': [for (final ref in files.values) ref.localId],
            }),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        return (rows.length, saved);
      });
      changed += saved;
      if (scanned < 40) return changed;
      await Future<void>.delayed(Duration.zero);
    }
  }

  static String _remotePrefix(String scope) =>
      'college_remote_review:${scope.isEmpty ? 'initial:' : scope}';

  Future<void> recordRemoteReviews(List<ExtractedTask> proposed) async {
    await _db.transaction((txn) async {
      final scope = await SqliteCollegeRepository.session(txn);
      if (scope.paused) return;
      final permission = await txn.query(
        'kv',
        columns: ['value'],
        where: 'key=?',
        whereArgs: [_consentKey(scope.prefix)],
      );
      if (permission.firstOrNull?['value'] != '1') return;
      for (final task in proposed) {
        final pages = {
          for (final ref in task.sources)
            if (ref.type == 'website' &&
                ref.siteId == collegeOrigin.host &&
                ref.pageKey != null)
              ref.pageKey!,
        }.toList()..sort();
        if (pages.isEmpty) continue;
        final current = await _remotePages(txn, scope.prefix, pages);
        if (current == null) continue;
        final verified = task.academicEvidence;
        final kind = verified?.kind;
        if (kind != null && !kind.reviewable) continue;
        final work = academicWorkIdentity(task.title, verified?.workId);
        final identity = verified == null
            ? [pages, subjectKey(task.title)]
            : [pages, task.subjectId, kind!.wire, work.isEmpty ? academicWorkKey(task.title) : work];
        final fingerprint = sha256.convert(utf8.encode(jsonEncode(identity)));
        var key = '${_remotePrefix(scope.prefix)}$fingerprint';
        var previous = await txn.query('kv', where: 'key=?', whereArgs: [key]);
        // A later chunk can name the subject that an earlier fragment did not.
        if (verified != null && previous.isEmpty) {
          final possibles = await txn.query('kv',where:'key GLOB ?',whereArgs:['${_remotePrefix(scope.prefix)}*']);
          for (final row in possibles) {
            final value = jsonDecode(row['value'] as String) as Map;
            if (value['academic_kind'] != kind?.wire || jsonEncode(value['pages'])!=jsonEncode(pages)) continue;
            if (value['subject_id']!=null && task.subjectId!=null && value['subject_id']!=task.subjectId) continue;
            final priorWork = academicWorkIdentity(value['title'] as String,value['work_id'] as String?);
            if (academicWorkKey(value['title'] as String)==academicWorkKey(task.title) ||
                work.isNotEmpty && priorWork==work) {
              key=row['key'] as String;
              previous=[row];
              break;
            }
          }
        }
        final prior = previous.isEmpty ? null :
            (jsonDecode(previous.single['value'] as String) as Map).cast<String,dynamic>();
        final fingerprints = current.map((row) => row['fingerprint']).toList();
        final sameVersion = prior != null && jsonEncode(prior['fingerprints']) == jsonEncode(fingerprints);
        if (prior != null && prior['state'] != 'pending') continue;
        final oldDescription = (sameVersion ? prior['description'] as String? : null) ?? '';
        final description = [
          ...oldDescription.split('\n'), ...(task.description ?? '').split('\n'),
        ].where((line) => line.trim().isNotEmpty).toSet().join('\n');
        final oldDeadline = sameVersion ? prior['deadline'] as String? : null;
        final conflicting = (sameVersion && prior['deadline_conflict'] == true) ||
            oldDeadline != null && task.deadline != null && oldDeadline != task.deadline;
        final deadline = conflicting ? null : task.deadline ?? oldDeadline;
        final evidence = {
          if (sameVersion) ...(prior['recognition_evidence'] as List? ?? const []).whereType<String>(),
          ...?verified?.spans,
        }.take(30).toList();
        await txn.insert('kv', {
          'key': key,
          'value': jsonEncode({
            'title': task.title,
            'description': description,
            'subject_id': task.subjectId ?? (sameVersion ? prior['subject_id'] : null),
            'subject': task.subject ?? (sameVersion ? prior['subject'] : null),
            'deadline': deadline,
            'deadline_source': deadline == null ? null : task.deadlineSource ?? prior?['deadline_source'],
            'reference': task.scheduleReference,
            'intent': task.scheduleIntent?.name,
            'confidence': task.confidence,
            'pages': pages,
            'fingerprints': fingerprints,
            if (kind != null) 'academic_kind': kind.wire,
            if (verified?.existingId != null) 'existing_id': verified!.existingId,
            if (verified?.workId != null) 'work_id': verified!.workId,
            if (verified?.workType != null) 'work_type': verified!.workType,
            if (evidence.isNotEmpty) 'recognition_evidence': evidence,
            if (conflicting) 'deadline_conflict': true,
            if (verified?.uncertain == true) 'uncertain_deadline': true,
            'state': 'pending',
          }),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
  }

  static Future<List<Map<String, Object?>>?> _remotePages(
    DatabaseExecutor db,
    String scope,
    List<String> pages,
  ) async {
    final result = <Map<String, Object?>>[];
    for (final key in pages) {
      final matches = await db.rawQuery(
        """
        SELECT p.* FROM college_pages p WHERE p.page_key = ?
        AND ${SqliteCollegeRepository.scopeFilter('p.page_key', scope)}
        AND EXISTS (SELECT 1 FROM college_page_monitors pm JOIN college_monitors m USING(target)
          WHERE pm.page_key=p.page_key AND m.enabled=1)
      """,
        [key],
      );
      if (matches.isEmpty) return null;
      result.add(matches.single);
    }
    return result;
  }

  static bool _sameRemotePages(
    Map<String, dynamic> payload,
    List<Map<String, Object?>>? current,
  ) =>
      current != null &&
      jsonEncode(current.map((page) => page['fingerprint']).toList()) ==
          jsonEncode(payload['fingerprints']);

  Future<
    List<({String key, Map<String, dynamic> payload, List<String> evidence})>
  >
  remoteReviews() async {
    final scope = await SqliteCollegeRepository.session(_db);
    final results =
        <({String key, Map<String, dynamic> payload, List<String> evidence})>[];
    if (scope.paused) return results;
    for (final row in await _db.query(
      'kv',
      where: 'key GLOB ?',
      whereArgs: ['${_remotePrefix(scope.prefix)}*'],
      orderBy: 'rowid DESC',
    )) {
      final payload = (jsonDecode(row['value'] as String) as Map)
          .cast<String, dynamic>();
      if (payload['state'] != 'pending') continue;
      final current = await _remotePages(
        _db,
        scope.prefix,
        (payload['pages'] as List).cast<String>(),
      );
      if (!_sameRemotePages(payload, current)) continue;
      results.add((
        key: row['key'] as String,
        payload: payload,
        evidence: [
          for (final page in current!) ...[
            page['url'] as String,
            page['description'] as String,
          ],
        ],
      ));
      if (results.length >= 100) break;
    }
    return results;
  }

  Future<bool> decideRemote(
    String key,
    String decision, {
    String? title,
    String? description,
    String? deadline,
    ({int? id})? subjectChoice,
    bool applyExplicitDeadline = false,
  }) => _db.transaction((txn) async {
    final scope = await SqliteCollegeRepository.session(txn);
    if (scope.paused ||
        !key.startsWith(_remotePrefix(scope.prefix)) ||
        !const {'accepted', 'dismissed', 'rejected'}.contains(decision)) {
      return false;
    }
    final rows = await txn.query('kv', where: 'key=?', whereArgs: [key]);
    if (rows.isEmpty) return false;
    final payload = (jsonDecode(rows.single['value'] as String) as Map)
        .cast<String, dynamic>();
    if (payload['state'] != 'pending') return false;
    final current = await _remotePages(
      txn,
      scope.prefix,
      (payload['pages'] as List).cast<String>(),
    );
    if (!_sameRemotePages(payload, current)) return false;
    if (decision == 'accepted') {
      final recognitionKind = AcademicRecognitionKind.read(payload['academic_kind']);
      final isChange = recognitionKind != null && recognitionKind != AcademicRecognitionKind.assignment;
      final target = int.tryParse((payload['existing_id'] as String? ?? '').replaceFirst('task_', ''));
      if (isChange && target == null) return false;
      if ((!isChange && (title == null || title.trim().isEmpty)) ||
          (deadline != null && parseIsoDate(deadline) == null)) {
        return false;
      }
      final registry = await SqliteAcademicStore.readRegistry(txn);
      final selected =
          registry.byId[subjectChoice == null
              ? payload['subject_id']
              : subjectChoice.id];
      final sources = <SourceRef>[];
      for (final page in current!) {
        final pageKey = page['page_key'] as String;
        final pageUrl = page['url'] as String;
        sources.add(
          SourceRef.website(
            siteId: collegeOrigin.host,
            pageKey: pageKey,
            pageUrl: pageUrl,
          ),
        );
        for (final file in (await _files(txn, pageKey)).values) {
          sources.add(
            SourceRef.website(
              siteId: collegeOrigin.host,
              pageKey: pageKey,
              pageUrl: pageUrl,
              filename: file.filename,
              attachmentId: file.localId,
            ),
          );
        }
      }
      int? match;
      final pageKeys = sources.where((ref)=>ref.siteId==collegeOrigin.host).map((ref)=>ref.key).toSet();
      if (isChange) {
        final matches = await txn.query('task_sources',columns:['source_key'],where:'task_id=?',whereArgs:[target]);
        if (!matches.any((row)=>pageKeys.contains(row['source_key']))) return false;
        match = target;
      } else {
        final identity = academicWorkKey(title);
        final candidates = <int>{};
        for (final source in sources.toSet()) {
          final existing = await txn.rawQuery(
            'SELECT t.id,t.title,t.subject_id FROM tasks t JOIN task_sources s ON s.task_id=t.id WHERE s.source_key=?',
            [source.key]);
          for (final row in existing) {
            if (academicWorkKey(row['title'] as String?) == identity &&
                (selected == null || selected.id == row['subject_id'])) candidates.add(row['id'] as int);
          }
        }
        if (candidates.isEmpty && selected != null && deadline != null) {
          final existing = await txn.query('tasks',columns:['id','title'],
            where:'subject_id=? AND deadline=?',whereArgs:[selected.id,deadline],limit:40);
          for (final row in existing) {
            if (academicWorkKey(row['title'] as String?) == identity) candidates.add(row['id'] as int);
          }
        }
        if (candidates.length == 1) match=candidates.single;
      }
      if (match != null) {
        await SqliteTaskRepository.addEvidence(txn, match, sources);
        if (isChange && applyExplicitDeadline && payload['deadline_source']=='explicit' &&
            payload['deadline'] is String && parseIsoDate(payload['deadline'] as String)!=null) {
          await txn.update('tasks',{'deadline':payload['deadline'],'deadline_source':'manual'},where:'id=?',whereArgs:[match]);
        }
        if (recognitionKind == AcademicRecognitionKind.requirements) {
          final previous = await txn.query('tasks',columns:['description'],where:'id=?',whereArgs:[match]);
          final body = previous.firstOrNull?['description'] as String? ?? '';
          final note = (payload['description'] as String? ?? '').trim();
          if (note.isNotEmpty && !body.contains(note)) {
            await txn.update('tasks',{'description':[if(body.isNotEmpty) body, note].join('\n\n')},
              where:'id=?',whereArgs:[match]);
          }
        }
        payload['state']=decision;
        await txn.update('kv',{'value':jsonEncode(payload)},where:'key=?',whereArgs:[key]);
        return true;
      }
      final now = DateTime.now();
      await SqliteTaskRepository.saveOne(
        txn,
        StoredTask(
          id: null,
          serverTaskId: key,
          title: title!.trim(),
          description: description,
          deadline: deadline,
          subject: selected?.name,
          subjectId: selected?.id,
          subjectManual: subjectChoice != null,
          scheduleReference: payload['reference'] as int?,
          scheduleIntent: decodeScheduleIntent(payload['intent']),
          deadlineSource: deadline != payload['deadline']
              ? 'manual'
              : payload['deadline_source'] as String?,
          confidence: (payload['confidence'] as num).toDouble(),
          sources: sources,
          firstSeenAt: now,
          lastSeenAt: now,
          serverStatus: ServerTaskStatus.open,
        ),
      );
    }
    payload['state'] = decision;
    await txn.update(
      'kv',
      {'value': jsonEncode(payload)},
      where: 'key=?',
      whereArgs: [key],
    );
    return true;
  });

  Future<List<Map<String, Object?>>> reviews() async {
    final scope = await SqliteCollegeRepository.session(_db);
    return _db.rawQuery('''
    SELECT d.* FROM college_detection d JOIN college_pages p USING(page_key)
    WHERE d.state IN ('review', 'revised') AND d.fingerprint = p.fingerprint
    AND ${SqliteCollegeRepository.scopeFilter('d.page_key', scope.prefix)}
    AND EXISTS (SELECT 1 FROM college_page_monitors pm JOIN college_monitors m USING(target)
      WHERE pm.page_key = d.page_key AND m.enabled = 1)
    ORDER BY d.page_key LIMIT 100
  ''');
  }

  Future<bool> decide(
    String key,
    String fingerprint,
    String decision, {
    String? title,
    String? subject,
    ({int? id})? subjectChoice,
    String? description,
    String? deadline,
  }) => _db.transaction((txn) async {
    final scope = await SqliteCollegeRepository.session(txn);
    if (scope.prefix.isEmpty
        ? key.startsWith('profile-')
        : !key.startsWith(scope.prefix)) {
      return false;
    }
    if (!const {'accepted', 'dismissed', 'rejected'}.contains(decision)) {
      return false;
    }
    final rows = await txn.rawQuery(
      '''
      SELECT p.*, d.task_id, d.payload AS review_payload, (
        SELECT MAX(i.sent_at) FROM collected_items i JOIN sources s ON s.id = i.source_id
        WHERE s.type = 'website' AND s.external_id = ? AND i.message_id = p.page_key AND i.kind = 'message'
      ) AS evidence_time FROM college_pages p JOIN college_detection d USING(page_key)
      WHERE p.page_key = ? AND p.fingerprint = ? AND d.fingerprint = p.fingerprint
      AND d.state IN ('review', 'revised')
    ''',
      [collegeOrigin.host, key, fingerprint],
    );
    if (rows.isEmpty) return false;
    var taskId = rows.single['task_id'] as int?;
    if (decision == 'accepted' && taskId == null) {
      final original = _page(rows.single);
      if (title == null ||
          title.trim().isEmpty ||
          (deadline != null && parseIsoDate(deadline) == null)) {
        return false;
      }
      final proposed =
          jsonDecode(rows.single['review_payload'] as String) as Map;
      final time = deadline == null
          ? null
          : deadline == proposed['deadline']
          ? proposed['deadline_time'] as String?
          : deadline == original.deadline
          ? original.deadlineTime
          : null;
      taskId = await _save(
        txn,
        CollegePage(
          key: original.key,
          url: original.url,
          title: title,
          subject: subject,
          description: description ?? '',
          deadline: deadline,
          deadlineTime: time,
        ),
        await _files(txn, original.key),
        authoritative: false,
        sourceTimestamp: rows.single['evidence_time'] as int?,
        subjectChoice: subjectChoice,
        originalDeadlineText: '${original.title}\n${original.description}',
      );
    }
    await txn.update(
      'college_detection',
      {'state': decision, 'task_id': taskId},
      where: 'page_key = ?',
      whereArgs: [key],
    );
    return true;
  });

  CollegePage _page(Map<String, Object?> row) => CollegePage(
    key: row['page_key'] as String,
    url: Uri.parse(row['url'] as String),
    title: row['title'] as String,
    description: row['description'] as String,
    subject: row['subject'] as String?,
    assignmentId: row['assignment_id'] as String?,
    deadline: row['deadline'] as String?,
    deadlineTime: row['deadline_time'] as String?,
  );

  Future<Map<String, AttachmentRef>> _files(
    Transaction txn,
    String page,
  ) async => {
    for (final row in await txn.rawQuery(
      '''
      SELECT i.id, i.filename FROM collected_items i JOIN sources s ON s.id = i.source_id
      WHERE s.type = 'website' AND s.external_id = ? AND s.collect_files = 1 AND i.message_id = ?
      AND i.kind = 'file' AND i.resolve_state = 'resolved' AND i.storage_key IS NOT NULL ORDER BY i.id
    ''',
      [collegeOrigin.host, page],
    ))
      'f${row['id']}': (
        localId: row['id'] as int,
        parentKey: 'web|${collegeOrigin.host}|$page',
        filename: (row['filename'] as String?) ?? 'Attachment',
      ),
  };

  Future<int> _save(
    Transaction txn,
    CollegePage page,
    Map<String, AttachmentRef> files, {
    required bool authoritative,
    String? originalDeadlineText,
    int? sourceTimestamp,
    ({int? id})? subjectChoice,
  }) async {
    final key = 'web|${collegeOrigin.host}|${page.key}';
    final now = DateTime.now();
    final description = [
      page.description,
      if (page.deadlineTime != null) 'Due time: ${page.deadlineTime}',
    ].where((line) => line.isNotEmpty).join('\n\n');
    final id =
        'lcloud:${page.assignmentId == null ? page.key : collegeProfile(page.key) + page.assignmentId!}';
    final assignment = authoritative
        ? CollegeAssignment(
            page.assignmentId!,
            page.title,
            page.subject,
            description,
            page.deadline,
          )
        : null;
    final validated = _validator
        .validate(
          {
            'protocol_version': '1.1.0',
            'job_id': id,
            'status': 'completed',
            'tasks': [
              {
                'task_id': id,
                'title': page.title,
                'subject': page.subject,
                'description': description,
                'deadline': page.deadline,
                'confidence': 1,
                'sources': [
                  {'source_type': 'website', 'website_id': 'w1'},
                ],
                if (files.isNotEmpty) 'attachment_ids': files.keys.toList(),
              },
            ],
          },
          expectedJobId: id,
          aliases: AliasMap(
            websites: {
              'w1': WebRef(
                siteId: collegeOrigin.host,
                pageKey: page.key,
                pageUrl: page.url.toString(),
                assignmentId: page.assignmentId,
                collegeAssignment: assignment,
              ),
            },
            attachments: files,
          ),
        )
        .single;
    final registry = academic == null
        ? null
        : await SqliteAcademicStore.readRegistry(txn);
    var mapped = validated;
    if (registry != null) {
      final plan = await SqliteAcademicStore.readPlan(txn);
      final timezone =
          (await txn.query(
                'kv',
                where: "key = 'timezone'",
              )).firstOrNull?['value']
              as String? ??
          'Europe/Kyiv';
      final reference = sourceTimestamp == null
          ? null
          : timetableLocalTime(
              DateTime.fromMillisecondsSinceEpoch(sourceTimestamp),
              timezone,
            );
      mapped = withAcademicIdentity(
        validated,
        subjectChoice == null
            ? registry
                  .match(
                    page.subject,
                    sources: academicSourceKeys(validated.sources),
                  )
                  ?.id
            : registry.byId[subjectChoice.id]?.id,
        plan: plan,
        anchor: await SqliteTimetableRepository.readAnchor(txn),
        evidenceTime: reference,
        originalOnly: originalDeadlineText != null,
        originalIntent: originalDeadlineText == null
            ? null
            : readScheduleIntent(originalDeadlineText),
      );
    }
    final existing = await SqliteTaskRepository.byEvidence(txn, key);
    if (!authoritative && existing != null) return existing.id!;
    final taskId = await SqliteTaskRepository.saveOne(
      txn,
      _merger
          .merge(existing: [?existing], incoming: [mapped], now: now)
          .changed
          .single,
    );
    if (subjectChoice != null || !authoritative && page.deadline != null) {
      await txn.update(
        'tasks',
        {
          if (subjectChoice != null) 'subject_manual': 1,
          if (!authoritative && page.deadline != null)
            'deadline_source': 'manual',
        },
        where: 'id = ?',
        whereArgs: [taskId],
      );
    }
    return taskId;
  }
}
