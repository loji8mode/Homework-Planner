import 'dart:async';
import 'dart:convert';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:handy_tdlib_next/client.dart';

const useRebuiltTdLib = bool.fromEnvironment('HOMEWORK_PLANNER_REBUILT_TDLIB');

typedef TelegramJson = Map<String, Object?>;

abstract interface class TelegramClient {
  Stream<TelegramJson> get updates;
  Future<void> start();
  Future<TelegramJson> request(
    String type, [
    TelegramJson arguments = const {},
  ]);
  Future<void> dispose();
}

/// TDLib error messages can include submitted values. Only expose the code
/// and selected, exact server identifiers to the application.
class TelegramClientError implements Exception {
  const TelegramClientError(this.code, [this.reason, this.retryAfterSeconds]);

  final int code;
  final String? reason;
  final int? retryAfterSeconds;
}

final _floodWait = RegExp(r'(?:FLOOD_WAIT_|retry after\s+)(\d+)', caseSensitive: false);

class TdLibClient implements TelegramClient {
  TdLibClient() : _worker = _runTdLib;

  @visibleForTesting
  TdLibClient.withWorker(this._worker);

  // td_receive belongs to TDLib's process-wide client manager. A replacement
  // client must wait for the previous isolate to exit, even when its owner
  // started disposing it without awaiting the result.
  static Future<void> _receiverIdle = Future<void>.value();

  final void Function(SendPort) _worker;
  final _events = StreamController<TelegramJson>.broadcast();
  final _pending = <int, Completer<TelegramJson>>{};
  ReceivePort? _inbox;
  SendPort? _outbox;
  Completer<void>? _receiverDone;
  Future<void>? _disposal;
  bool _disposing = false;
  int _sequence = 0;

  @override
  Stream<TelegramJson> get updates => _events.stream;

  @override
  Future<void> start() async {
    if (_receiverDone != null || _disposing) throw const TelegramClientError(0);
    final previous = _receiverIdle;
    final receiverDone = _receiverDone = Completer<void>();
    _receiverIdle = previous.then((_) => receiverDone.future);
    await previous;
    if (_disposing) {
      receiverDone.complete();
      throw const TelegramClientError(0);
    }

    final inbox = _inbox = ReceivePort();
    final started = Completer<void>();
    inbox.listen((message) {
      if (message is SendPort) {
        if (_disposing) {
          message.send(null);
        } else {
          _outbox = message;
          started.complete();
        }
      } else if (message is TelegramJson) {
        if (_disposing) return;
        final id = message['@extra'];
        if (id is! int) {
          _events.add(message);
          return;
        }
        final pending = _pending.remove(id);
        if (message['@type'] == 'error') {
          final error = message['message'];
          final code = message['code'] as int? ?? 0;
          final wait = code == 429 && error is String ? _floodWait.firstMatch(error) : null;
          pending?.completeError(
            TelegramClientError(
              code,
              const {
                    'API_ID_INVALID',
                    'PHONE_NUMBER_INVALID',
                    'PHONE_NUMBER_BANNED',
                    'PHONE_NUMBER_FLOOD',
                    'PHONE_PASSWORD_FLOOD',
                    'PHONE_CODE_INVALID',
                    'PHONE_CODE_EXPIRED',
                    'EMAIL_INVALID',
                    'EMAIL_VERIFY_EXPIRED',
                    'CODE_INVALID',
                    'SEND_CODE_UNAVAILABLE',
                    'AUTH_RESTART',
                    'AUTH_TOKEN_INVALID',
                    'AUTH_TOKEN_INVALID1',
                    'AUTH_TOKEN_EXPIRED',
                    'AUTH_TOKEN_ALREADY_ACCEPTED',
                    'UPDATE_APP_TO_LOGIN',
                    'API_ID_PUBLISHED_FLOOD',
                    'PASSWORD_HASH_INVALID',
                    'MESSAGE_NOT_FOUND',
                    'Message not found',
                    'CHAT_NOT_FOUND',
                    'Chat not found',
                    'Chat is not accessible',
                    'CHANNEL_PRIVATE',
                    'CHAT_ACCESS_DENIED',
                  }.contains(error)
                  ? error as String
                  : null,
              wait == null ? null : int.tryParse(wait[1]!),
            ),
          );
        } else {
          pending?.complete(message);
        }
      } else {
        _outbox = null;
        receiverDone.complete();
        inbox.close();
        if (!started.isCompleted) {
          started.completeError(const TelegramClientError(0));
        } else if (!_disposing) {
          _events.add(const {'@type': 'clientStopped'});
        }
      }
    });
    try {
      await Isolate.spawn(_worker, inbox.sendPort, onExit: inbox.sendPort);
    } catch (_) {
      inbox.close();
      receiverDone.complete();
      rethrow;
    }
    await started.future.timeout(const Duration(seconds: 10));
  }

  @override
  Future<TelegramJson> request(
    String type, [
    TelegramJson arguments = const {},
  ]) async {
    final port = _outbox;
    if (port == null) throw const TelegramClientError(0);
    final id = ++_sequence;
    final pending = _pending[id] = Completer<TelegramJson>();
    port.send({...arguments, '@type': type, '@extra': id});
    try {
      return await pending.future.timeout(const Duration(seconds: 45));
    } finally {
      _pending.remove(id);
    }
  }

  @override
  Future<void> dispose() => _disposal ??= _dispose();

  Future<void> _dispose() async {
    _disposing = true;
    final worker = _outbox;
    _outbox = null;
    worker?.send(null);
    for (final pending in _pending.values) {
      pending.completeError(const TelegramClientError(0));
    }
    _pending.clear();
    await _receiverDone?.future;
    _inbox?.close();
    await _events.close();
  }
}

Future<void> _runTdLib(SendPort owner) async {
  try {
    await TdPlugin.initialize(useRebuiltTdLib ? 'libtdjson_rebuilt.so' : null);
    final lib = TdPlugin.instance;
    lib.tdExecute('{"@type":"setLogVerbosityLevel","new_verbosity_level":0}');
    if (useRebuiltTdLib) {
      final result = lib.tdExecute('{"@type":"getOption","name":"version"}');
      if (result == null ||
          (jsonDecode(result) as TelegramJson)['value'] != '1.8.70') {
        Isolate.exit();
      }
    }
    final id = lib.tdCreateClientId();
    final inbox = ReceivePort();
    var receiving = true;
    inbox.listen((message) {
      if (message == null) {
        receiving = false;
      } else {
        lib.tdSend(id, jsonEncode(message));
      }
    });
    owner.send(inbox.sendPort);
    // TDLib delivers everything in order through its single receive loop.
    // Block only this isolate, and yield so it can also accept new requests.
    while (receiving) {
      final raw = lib.tdReceive(0.1);
      if (raw != null) {
        final value = jsonDecode(raw) as TelegramJson;
        if (value['@client_id'] == id) owner.send(value);
      }
      await Future<void>.delayed(Duration.zero);
    }
    inbox.close();
  } catch (_) {
    // Do not forward exceptions or raw TDLib payloads from this isolate.
    Isolate.exit();
  }
}
