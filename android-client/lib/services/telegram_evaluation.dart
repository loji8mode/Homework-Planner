import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

import '../data/local/telegram_evaluation_store.dart';
import '../data/sources/telegram_client.dart';
import '../data/sources/telegram_message_parser.dart';
import '../domain/telegram_evaluation.dart';

typedef EvaluationHistory = Future<TelegramJson> Function(
  int chat,
  int cursor,
  int limit,
);

/// Holds a read-only Telegram transport and a separate evaluation store.
class TelegramEvaluation extends ChangeNotifier {
  TelegramEvaluation({
    required this.store,
    required this.history,
    required this.enabledChats,
    required this.activeAccount,
    required this.holdLiveCollection,
    required this.protectReview,
    DateTime Function()? now,
    this.requestInterval = const Duration(milliseconds: 400),
  }) : _now = now ?? DateTime.now;

  final TelegramEvaluationStore store;
  final EvaluationHistory history;
  final Future<Map<int, int>> Function(int account) enabledChats;
  final int? Function() activeAccount;
  final Future<void> Function(bool hold) holdLiveCollection;
  final Future<void> Function(bool protect) protectReview;
  final DateTime Function() _now;
  final Duration requestInterval;

  // Bounds keep a very active chat from consuming disproportionate storage
  // and working memory. Coverage reports distinguish these from the cutoff.
  static const _messageLimit = 4000;
  static const _byteLimit = 12 * 1024 * 1024;
  static const _pageLimit = 240;
  bool busy = false;
  bool _pause = false;
  String? status;

  void pause() => _pause = true;

  Future<int?> start(int account, EvaluationSettings settings) =>
      _begin(account, () async {
        final chats = await enabledChats(account);
        if (chats.isEmpty || activeAccount() != account) {
          status = 'No enabled chats are available for evaluation.';
          return null;
        }
        return store.create(
          account,
          _now().millisecondsSinceEpoch ~/ 1000,
          chats,
          settings,
        );
      });

  Future<int?> replay(int account, int baseline) =>
      _begin(account, () => store.copyFrozenHistory(account, baseline));

  Future<int?> _begin(int account, Future<int?> Function() create) async {
    if (busy || activeAccount() != account) return null;
    busy = true;
    status = null;
    _pause = false;
    notifyListeners();
    int? run;
    try {
      run = await create();
      if (run == null) return null;
      await _collect(account, run);
      return run;
    } catch (_) {
      status =
          'The evaluation is paused. You can resume from its saved checkpoint.';
      return run;
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  Future<void> resume(int account, int id) async {
    if (busy || activeAccount() != account) return;
    busy = true;
    status = null;
    _pause = false;
    notifyListeners();
    try {
      await _collect(account, id);
    } catch (_) {
      status =
          'The evaluation is paused. You can resume from its saved checkpoint.';
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  bool _active(int account) => !_pause && activeAccount() == account;

  Future<void> _collect(int account, int id) async {
    final run = await store.run(account, id);
    if (run == null || run['finished'] != null) return;
    if (run['algorithm'] != TelegramEvaluationStore.algorithm) {
      status =
          'This run uses an older extractor. Its saved results are preserved.';
      return;
    }
    final retryAt = run['retry_at'] as int?;
    if (retryAt != null && retryAt > _now().millisecondsSinceEpoch) {
      status = 'Telegram asked the app to wait before making more requests.';
      return;
    }
    final settings = EvaluationSettings.fromJson(
      jsonDecode(run['settings'] as String) as Map<String, dynamic>,
    );
    final cutoff = run['cutoff'] as int;
    final start = run['start'] as int;
    try {
      await holdLiveCollection(true);
      await store.state(id, 'collecting');
      for (final scope in await store.chats(id)) {
        if (scope['frozen'] == 1) continue;
        if (!_active(account)) {
          await store.state(id, 'paused');
          return;
        }
        final chat = scope['chat'] as int;
        final source = scope['source'] as int;
        var cursor = scope['cursor'] as int;
        var pages = scope['pages'] as int;
        var scanned = scope['scanned'] as int;
        var storedBytes = scope['stored_bytes'] as int;
        var coverage = scope['coverage'] as String;
        while (coverage == 'collecting') {
          if (!_active(account)) {
            await store.state(id, 'paused');
            return;
          }
          if ((await enabledChats(account))[chat] != source) {
            coverage = 'disabled';
            await store.setCoverage(id, chat, coverage);
            break;
          }
          if (!_active(account)) {
            await store.state(id, 'paused');
            return;
          }
          final watch = Stopwatch()..start();
          TelegramJson response;
          try {
            response = await history(chat, cursor, 75);
            // Retry an inclusive, cursor-only page once with more room.
            final raw = (response['messages'] as List).cast<TelegramJson>();
            if (cursor > 0 &&
                raw.isNotEmpty &&
                raw.every((message) => (message['id'] as int) >= cursor)) {
              await Future<void>.delayed(requestInterval);
              if (_active(account) &&
                  (await enabledChats(account))[chat] == source) {
                response = await history(chat, cursor, 100);
              }
            }
          } on TelegramClientError catch (error) {
            if (const {403, 404}.contains(error.code) ||
                error.code == 400 &&
                    const {
                      'CHAT_NOT_FOUND',
                      'Chat not found',
                      'CHANNEL_PRIVATE',
                      'CHAT_ACCESS_DENIED',
                    }.contains(error.reason)) {
              coverage = 'inaccessible';
              await store.setCoverage(id, chat, coverage);
              break;
            }
            await store.addElapsed(id, watch.elapsedMilliseconds);
            if (error.code == 429) {
              final wait = (error.retryAfterSeconds ?? 120).clamp(
                120,
                86400 * 365,
              );
              await store.state(
                id,
                'rateLimited',
                retryAt: _now()
                    .add(Duration(seconds: wait))
                    .millisecondsSinceEpoch,
              );
              status =
                  'Telegram limited history requests. The retry time is saved.';
              return;
            }
            rethrow;
          }
          if (!_active(account)) {
            await store.state(id, 'paused');
            return;
          }
          if ((await enabledChats(account))[chat] != source) {
            coverage = 'disabled';
            await store.setCoverage(id, chat, coverage);
            break;
          }
          final batch = (response['messages'] as List).cast<TelegramJson>();
          final older = [
            for (final raw in batch)
              if (raw['chat_id'] == chat &&
                  raw['id'] is int &&
                  (cursor == 0 || (raw['id'] as int) < cursor))
                raw,
          ]..sort((a, b) => (b['id'] as int).compareTo(a['id'] as int));
          final retained = <EvaluationMessage>[];
          int? oldest, newest;
          var count = 0, bytes = 0;
          if (batch.isEmpty) coverage = 'availableEnd';
          if (batch.isNotEmpty && older.isEmpty) coverage = 'cursorStalled';
          final pageIds = <int>{};
          for (final raw in older) {
            final messageId = raw['id'] as int;
            if (!pageIds.add(messageId)) continue;
            final date = raw['date'] as int;
            if (date < cutoff) {
              coverage = 'cutoffReached';
              break;
            }
            cursor = messageId;
            if (date > start) continue;
            final message = parseTelegramMessage(raw);
            if (message != null) {
              final file = message.attachment;
              final snapshot = EvaluationMessage(
                id: message.id,
                sent: message.sent,
                edited: message.edited,
                body: message.text,
                reply: message.replyTo,
                filename: file?.filename,
                mime: file?.mimeType,
                bytes: file?.bytes,
              );
              final size = utf8.encode(jsonEncode(snapshot.toJson())).length;
              if (storedBytes + bytes + size > _byteLimit) {
                coverage = 'deviceLimit';
                break;
              }
              retained.add(snapshot);
              bytes += size;
            }
            count++;
            oldest = date;
            newest ??= date;
            if (scanned + count >= _messageLimit) {
              coverage = 'deviceLimit';
              break;
            }
          }
          if (++pages >= _pageLimit && coverage == 'collecting') {
            coverage = 'deviceLimit';
          }
          await Future<void>.delayed(requestInterval);
          if (!_active(account)) {
            await store.state(id, 'paused');
            return;
          }
          await store.page(
            run: id,
            account: account,
            chat: chat,
            cursor: cursor,
            scanned: count,
            storedBytes: bytes,
            elapsedMs: watch.elapsedMilliseconds,
            coverage: coverage,
            messages: retained,
            oldest: oldest,
            newest: newest,
          );
          scanned += count;
          storedBytes += bytes;
          notifyListeners();
        }
        if (!_active(account)) {
          await store.state(id, 'paused');
          return;
        }
        final savedMessages = await store.messages(id, chat);
        final watch = Stopwatch()..start();
        final examples = await _replay(
          savedMessages,
          settings,
          source,
          cutoff,
          '$start:${scope['ordinal']}',
        );
        final micros = watch.elapsedMicroseconds;
        int? rss;
        try {
          final value = ProcessInfo.maxRss;
          if (value > 0) rss = value;
        } on UnsupportedError {
          // This measurement is optional on the host platform.
        }
        if (!_active(account)) {
          await store.state(id, 'paused');
          return;
        }
        await store.freeze(id, chat, examples, micros, rss);
        await store.addElapsed(id, watch.elapsedMilliseconds);
        notifyListeners();
      }
      await store.state(
        id,
        'complete',
        finished: _now().millisecondsSinceEpoch,
      );
    } catch (_) {
      await store.state(id, 'paused');
      rethrow;
    } finally {
      await holdLiveCollection(false);
    }
  }
}

Future<List<EvaluationExample>> _replay(
  List<EvaluationMessage> messages,
  EvaluationSettings settings,
  int source,
  int cutoff,
  String seed,
) => Isolate.run(
  () => evaluateTelegramChat(messages, settings, source, cutoff, seed),
);
