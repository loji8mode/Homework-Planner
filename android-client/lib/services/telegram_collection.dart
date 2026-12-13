import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../data/local/attachment_store.dart';
import '../data/local/sqlite_telegram_inbox.dart';
import '../data/sources/telegram_client.dart';
import '../data/sources/telegram_message_parser.dart';
import '../domain/telegram_inbox.dart';
import 'telegram_account.dart';

class TelegramCollection extends ChangeNotifier {
  TelegramCollection({
    required this.account,
    required this.inbox,
    required this.attachments,
    this.onCollected,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    account.addListener(_authorizationChanged);
    _updates = account.messageUpdates.listen(_receive);
  }

  final TelegramAccount account;
  final SqliteTelegramInbox inbox;
  final AttachmentStore attachments;
  final Future<void> Function(int accountId)? onCollected;
  final DateTime Function() _now;
  late final StreamSubscription<TelegramJson> _updates;
  final _selection = <int, TelegramMonitor>{};
  int? accountId;
  String? error;
  bool syncing = false;
  bool _ready = false;
  bool _foreground = true;
  bool _again = false;
  bool _manualDownload = false;
  bool _evaluationHold = false;
  Timer? _periodic;
  Timer? _debounce;
  List<TelegramMonitor> get monitors => [
    for (final monitor in _selection.values)
      if (account.chatListed(monitor.chatId) != false) monitor,
  ];

  Future<void> holdForEvaluation(bool hold) async {
    _evaluationHold = hold;
    if (!hold) return;
    _debounce?.cancel();
    while (syncing || _manualDownload) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  }

  void _authorizationChanged() {
    final ready = account.authorized;
    if (_ready == ready) return;
    _ready = ready;
    if (ready) {
      foreground(_foreground);
    } else {
      _periodic?.cancel();
      _debounce?.cancel();
      accountId = null;
      _selection.clear();
      notifyListeners();
    }
  }

  void foreground(bool active) {
    _foreground = active;
    _periodic?.cancel();
    if (!active || !_ready) return;
    _periodic = Timer.periodic(
      const Duration(minutes: 1),
      (_) => unawaited(refresh()),
    );
    unawaited(refresh());
  }

  Future<void> monitor(TelegramChat chat, bool enabled) =>
      monitorVisible([chat], enabled);

  Future<void> monitorVisible(Iterable<TelegramChat> chats, bool enabled) async {
    final id = accountId;
    if (id == null) return;
    for (final chat in chats) {
      if (accountId != id || !_ready) return;
      if (chat.kind == 'Channel' || account.chatListed(chat.id) == false) {
        continue;
      }
      await inbox.select(id, chat.id, chat.title, enabled);
    }
    await _reload(id);
    if (enabled) unawaited(refresh());
  }

  Future<Uri?> originalLink(InboxMessage message) async {
    final monitor = _selection.values.where((m) => m.sourceId == message.sourceId).firstOrNull;
    final id = int.tryParse(message.messageId);
    if (!_ready || monitor == null || id == null) return null;
    try {
      final data = await account.requestWhenReady('getMessageLink', {
        'chat_id': monitor.chatId,
        'message_id': id,
        'media_timestamp': 0,
        'for_album': false,
        'in_message_thread': false,
      });
      final link = data['link'];
      final uri = link is String ? Uri.tryParse(link) : null;
      return uri != null && uri.scheme == 'https' && uri.host == 't.me' &&
          uri.userInfo.isEmpty && uri.port == 443 ? uri : null;
    } catch (_) {
      return null;
    }
  }

  Future<int> attachmentLimit(int source) async =>
      await inbox.attachmentLimit(source) ?? 0;

  Future<void> setAttachmentLimit(TelegramMonitor monitor, int bytes) async {
    if (accountId == null || _selection[monitor.chatId]?.sourceId != monitor.sourceId) return;
    await inbox.setAttachmentLimit(monitor.sourceId, bytes);
    notifyListeners();
  }

  Future<void> downloadFiles(TelegramMonitor monitor, bool enabled) async {
    final id = accountId;
    if (id == null ||
        _selection[monitor.chatId]?.sourceId != monitor.sourceId) {
      return;
    }
    await inbox.downloadFiles(monitor.sourceId, enabled);
    await _reload(id);
    if (enabled) unawaited(refresh());
  }

  Future<void> _reload(int id) async {
    final monitors = await inbox.monitors(id);
    if (accountId != id) return;
    _selection
      ..clear()
      ..addEntries(monitors.map((m) => MapEntry(m.chatId, m)));
    notifyListeners();
  }

  void _receive(TelegramJson update) {
    final message = update['message'] as TelegramJson?;
    final chatId = message?['chat_id'] ?? update['chat_id'];
    final monitor = _selection[chatId];
    if (monitor == null ||
        !monitor.enabled ||
        account.chatListed(monitor.chatId) == false) {
      return;
    }
    switch (update['@type']) {
      case 'updateMessageEdited':
      case 'updateMessageContent':
        final id = update['message_id'] as int;
        unawaited(_queue(monitor, [id]));
      case 'updateDeleteMessages':
        if (update['is_permanent'] == true && update['from_cache'] != true) {
          unawaited(
            _queue(
              monitor,
              (update['message_ids'] as List).cast<int>(),
              deleted: true,
            ),
          );
        }
      default:
        _schedule();
    }
  }

  Future<void> _queue(
    TelegramMonitor monitor,
    List<int> ids, {
    bool deleted = false,
  }) async {
    try {
      for (final id in ids) {
        await inbox.queueChange(monitor.sourceId, id, deleted: deleted);
      }
      _schedule();
    } catch (_) {
      error = 'Telegram updates could not be recorded. Try refreshing.';
      notifyListeners();
    }
  }

  void _schedule() {
    if (!_foreground || !_ready || _evaluationHold || (_debounce?.isActive ?? false)) return;
    _debounce = Timer(const Duration(seconds: 2), () => unawaited(refresh()));
  }

  Future<void> refresh() async {
    if (!_foreground || !_ready || _evaluationHold) return;
    if (syncing || _manualDownload) {
      _again = true;
      return;
    }
    syncing = true;
    error = null;
    notifyListeners();
    try {
      var id = accountId;
      if (id == null) {
        final profile = await account.requestWhenReady('getMe');
        if (!_ready) return;
        id = profile['id'] as int;
        accountId = id;
        account.setProfile(profile);
      }
      await _reload(id);
      await Future.wait(_selection.keys.map(account.checkChatListing));
      if (accountId != id || !_ready) return;
      for (final monitor in monitors) {
        if (!_active(monitor)) continue;
        try {
          await _scan(monitor);
        } catch (_) {
          if (_active(monitor)) {
            await inbox.error(
              monitor.sourceId,
              'Chat sync was interrupted. Refresh to retry.',
            );
          }
        }
      }
      await _reload(id);
      if (_ready && _foreground) await onCollected?.call(id);
    } catch (_) {
      if (_ready) {
        error = 'Telegram could not sync. Check the connection and refresh.';
      }
    } finally {
      syncing = false;
      notifyListeners();
      if (_again) {
        _again = false;
        _schedule();
      }
    }
  }

  bool _active(TelegramMonitor monitor) =>
      _ready &&
      _foreground &&
      !_evaluationHold &&
      account.chatListed(monitor.chatId) != false &&
      _selection[monitor.chatId]?.sourceId == monitor.sourceId &&
      _selection[monitor.chatId]?.enabled == true;

  Future<void> _scan(TelegramMonitor monitor) async {
    final accountId = this.accountId;
    final start = accountId == null ? null : await inbox.historyStart(accountId);
    final cutoff = start == null ? null : start.millisecondsSinceEpoch ~/ 1000;
    final attemptedDownloads = <int>{};
    final chat = monitor.chatId;
    var from = monitor.scanFrom;
    var head = monitor.scanHead;
    final continuing = from != 0;
    var overlap = continuing ? 0 : 30;
    var finished = false;
    while (_active(monitor)) {
      final response = await account.requestWhenReady('getChatHistory', {
        'chat_id': chat,
        'from_message_id': from,
        'offset': 0,
        'limit': 50,
        'only_local': false,
      });
      final batch = (response['messages'] as List).cast<TelegramJson>();
      final previous = from;
      if (batch.isEmpty) {
        finished = true;
        break;
      }
      for (final raw in batch) {
        if (!_active(monitor)) return;
        final id = raw['id'] as int;
        if (previous != 0 && id >= previous) continue;
        from = id;
        if (!continuing) head = max(head, id);
        final backfill = monitor.newestId == 0;
        final newer = id > monitor.newestId;
        // Apply the initial lookback to the deduplication overlap too.
        // Messages newer than the stored cursor still need to catch up
        // after the app has been away for more than the lookback period.
        if ((cutoff != null && (backfill || !newer) && (raw['date'] as int) < cutoff) ||
            (!newer && overlap <= 0)) {
          finished = true;
          break;
        }
        if (!newer) overlap--;
        await _persist(monitor, raw, attemptedDownloads, skipUnchanged: true);
      }
      if (finished || from == previous) {
        finished = true;
        break;
      }
      await inbox.checkpoint(monitor.sourceId, head: head, from: from);
    }
    if (!_active(monitor)) return;
    // An interrupted scan resumes from its checkpoint. A follow-up refresh
    // catches arrivals from before that resumed scan.
    if (finished) {
      await inbox.finish(monitor.sourceId, max(monitor.newestId, head), _now());
      if (continuing) _again = true;
    } else {
      _again = true;
    }
    for (final change in await inbox.changes(monitor.sourceId)) {
      if (!_active(monitor)) return;
      if (change.deleted) {
        await inbox.remove(monitor.sourceId, change.messageId);
      } else {
        await _readMessage(monitor, change.messageId, attemptedDownloads);
      }
      await inbox.acknowledge(monitor.sourceId, change);
    }
    if (_selection[chat]?.downloadFiles == true) {
      for (final id in await inbox.filesToRetry(monitor.sourceId)) {
        if (!_active(monitor)) return;
        if (!attemptedDownloads.contains(id)) {
          await _readMessage(monitor, id, attemptedDownloads);
        }
      }
    }
  }

  Future<TelegramJson?> _getMessage(int chat, int id) async {
    try {
      return await account.requestWhenReady('getMessage', {
        'chat_id': chat,
        'message_id': id,
      });
    } on TelegramClientError catch (error) {
      if (error.reason == 'MESSAGE_NOT_FOUND' ||
          error.reason == 'Message not found') {
        return null;
      }
      rethrow;
    }
  }

  Future<void> _readMessage(
    TelegramMonitor monitor,
    int id,
    Set<int> attemptedDownloads,
  ) async {
    final raw = await _getMessage(monitor.chatId, id);
    if (!_active(monitor)) return;
    if (raw == null) {
      await inbox.remove(monitor.sourceId, id);
    } else {
      await _persist(monitor, raw, attemptedDownloads);
    }
  }

  Future<void> _persist(
    TelegramMonitor monitor,
    TelegramJson raw,
    Set<int> attemptedDownloads, {
    bool skipUnchanged = false,
  }) async {
    var parsed = parseTelegramMessage(raw);
    if (parsed == null) {
      await inbox.remove(monitor.sourceId, raw['id'] as int);
      return;
    }
    if (skipUnchanged &&
        await inbox.alreadyCollected(monitor.sourceId, parsed)) {
      return;
    }
    final reply = parsed.replyTo;
    if (reply != null && reply > 0) {
      final parent = await _getMessage(monitor.chatId, reply);
      final context = parent == null
          ? null
          : parseTelegramMessage(parent)?.text;
      parsed = parseTelegramMessage(raw, replyContext: context)!;
    }
    if (!_active(monitor)) return;
    final file = parsed.attachment;
    if (file == null) {
      await inbox.put(monitor.sourceId, parsed);
      return;
    }
    var storageKey = await inbox.retainedKey(monitor.sourceId, parsed);
    var status = 'Downloads are off for this chat.';
    var fileState = 'unresolved';
    var attempted = false;
    if (storageKey != null && !await attachments.file(storageKey).exists()) {
      storageKey = null;
    }
    if (storageKey == null &&
        _selection[monitor.chatId]?.downloadFiles == true) {
      final limit = await attachmentLimit(monitor.sourceId);
      if (limit > 0 && (file.bytes <= 0 || file.bytes > limit)) {
        status = 'File size is unknown or exceeds the chat limit.';
        fileState = 'unsupported';
      } else if (attemptedDownloads.add(parsed.id)) {
        attempted = true;
        try {
          storageKey = await _download(file, limit);
          status = 'Download could not be completed.';
          fileState = 'failed';
        } catch (_) {
          status = 'Download could not be completed.';
          fileState = 'failed';
        }
      }
    }
    if (!_active(monitor)) return;
    await inbox.put(
      monitor.sourceId,
      parsed,
      storageKey: storageKey,
      fileStatus: storageKey == null ? status : null,
      fileState: storageKey == null ? fileState : 'resolved',
      attempted: attempted,
    );
  }

  Future<String?> _download(NativeTelegramFile file, int limit) async {
    try {
      final result = await account.requestWhenReady('downloadFile', {
        'file_id': file.id,
        'priority': 1,
        'offset': 0,
        'limit': limit == 0 ? 0 : limit + 1,
        'synchronous': true,
      });
      final local = result['local'] as TelegramJson?;
      final path = local?['path'] as String?;
      if (local?['is_downloading_completed'] != true ||
          path == null ||
          path.isEmpty) {
        return null;
      }
      final root = await Directory(await account.storage.sessionDirectory())
          .resolveSymbolicLinks();
      final actual = await File(path).resolveSymbolicLinks();
      if (!p.isWithin(root, actual) ||
          (limit > 0 && await File(actual).length() > limit)) {
        return null;
      }
      return await attachments.retain(actual, filename: file.filename);
    } on TimeoutException {
      await account.requestWhenReady('cancelDownloadFile', {
        'file_id': file.id,
        'only_if_pending': false,
      });
      return null;
    }
  }

  /// A user-requested download for exactly one collected native message.
  Future<String?> downloadAttachment(
    InboxMessage message,
    int attachmentId,
  ) async {
    final id = accountId;
    final monitor = monitors
        .where((entry) => entry.sourceId == message.sourceId)
        .firstOrNull;
    final messageId = int.tryParse(message.messageId);
    if (syncing ||
        _manualDownload ||
        id == null ||
        monitor == null ||
        !_active(monitor) ||
        messageId == null ||
        !message.attachments.any((file) => file.id == attachmentId)) {
      return null;
    }
    _manualDownload = true;
    try {
      final raw = await _getMessage(monitor.chatId, messageId);
      final file = raw == null ? null : parseTelegramMessage(raw)?.attachment;
      final limit = await attachmentLimit(monitor.sourceId);
      if (file == null ||
          (limit > 0 && (file.bytes <= 0 || file.bytes > limit)) ||
          accountId != id ||
          !_active(monitor)) {
        return null;
      }
      final key = await _download(file, limit);
      if (key == null || accountId != id || !_active(monitor)) return null;
      final saved = await inbox.retainAttachment(
        sourceId: monitor.sourceId,
        messageId: messageId,
        attachmentId: attachmentId,
        assetKey: file.key,
        storageKey: key,
      );
      if (!saved) return null;
      await onCollected?.call(id);
      return key;
    } finally {
      _manualDownload = false;
      if (_again) {
        _again = false;
        _schedule();
      }
    }
  }

  @override
  void dispose() {
    _foreground = false;
    _periodic?.cancel();
    _debounce?.cancel();
    account.removeListener(_authorizationChanged);
    unawaited(_updates.cancel());
    super.dispose();
  }
}
