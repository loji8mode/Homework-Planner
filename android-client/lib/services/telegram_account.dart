import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../data/sources/telegram_client.dart';
import 'telegram_auth_delivery.dart';

enum TelegramAuth {
  missing,
  connecting,
  phone,
  code,
  email,
  emailCode,
  qr,
  password,
  ready,
  registration,
  premiumPurchase,
  unsupported,
  offline,
}

class TelegramChat {
  const TelegramChat(this.id, this.title, this.kind, {this.avatarPath});

  final int id;
  final String title;
  final String kind;
  final String? avatarPath;
}

abstract interface class TelegramStorage {
  Future<String?> readConfig();
  Future<void> writeConfig(String value);
  Future<void> deleteConfig();
  Future<String> sessionDirectory();
  Future<void> deleteSession();
  Future<void> protectScreen(bool protect);
}

class AndroidTelegramStorage implements TelegramStorage {
  static const _channel = MethodChannel('homework_planner/telegram');

  Future<String> evaluationDirectory() async =>
      (await _channel.invokeMethod<String>('evaluationDirectory'))!;

  Future<void> protectEvaluation(bool protect) =>
      _channel.invokeMethod<void>('protectEvaluation', protect);

  @override
  Future<String?> readConfig() => _channel.invokeMethod('readConfig');
  @override
  Future<void> writeConfig(String value) =>
      _channel.invokeMethod('writeConfig', value);
  @override
  Future<void> deleteConfig() => _channel.invokeMethod('deleteConfig');
  @override
  Future<String> sessionDirectory() async => (await _channel
      .invokeMethod<String>('sessionDirectory', useRebuiltTdLib))!;
  @override
  Future<void> deleteSession() => _channel.invokeMethod('deleteSession');
  @override
  Future<void> protectScreen(bool protect) =>
      _channel.invokeMethod('protectScreen', protect);
}

class TelegramAccount extends ChangeNotifier {
  TelegramAccount({
    required this.storage,
    required this.clientFactory,
    this.authTrace,
  });

  final TelegramStorage storage;
  final TelegramClient Function() clientFactory;
  final void Function(String)? authTrace;
  TelegramClient? _client;
  StreamSubscription<TelegramJson>? _subscription;
  Completer<void>? _closed;
  bool _resetting = false;
  final _chats = <int, TelegramChat>{};
  final _chatLists = <int, Set<String>>{};
  final _explicitChatLists = <int>{};
  final _exhausted = <String>{};
  static const _browsableLists = {'chatListMain', 'chatListArchive'};
  final _messageUpdates = StreamController<TelegramJson>.broadcast();
  Stream<TelegramJson> get messageUpdates => _messageUpdates.stream;

  TelegramAuth state = TelegramAuth.missing;
  bool configured = false;
  bool disconnecting = false;
  bool signedOut = false;
  String? displayName;
  String? avatarPath;
  bool get authorized => state == TelegramAuth.ready && !disconnecting;
  bool busy = false;
  String? error;
  TelegramAuthDelivery? delivery;
  String? get codeDelivery => delivery?.method.instruction;
  String? codeNumberEnding;
  String? qrLink;
  Uri? fragmentUri;
  String? authDiagnostic;
  int? lastAuthErrorCode;
  DateTime? _resendAfter;
  bool get canRequestAnotherCode =>
      state == TelegramAuth.emailCode || _resendAfter != null;

  List<TelegramChat> get chats => [
    for (final chat in _chats.values)
      if (chatListed(chat.id) == true) chat,
  ]..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));

  /// Null until TDLib has reported this chat's membership.
  bool? chatListed(int id) => _chatLists[id]?.isNotEmpty;

  bool archived(int chatId) =>
      _chatLists[chatId]?.contains('chatListArchive') == true;

  void setProfile(TelegramJson profile) {
    final name = [profile['first_name'], profile['last_name']]
        .whereType<String>()
        .where((part) => part.trim().isNotEmpty)
        .join(' ');
    final next = name.isEmpty ? null : name;
    final path = _localAvatar(profile['profile_photo']);
    if (displayName == next && avatarPath == path) return;
    displayName = next;
    avatarPath = path;
    notifyListeners();
  }

  static String? _localAvatar(Object? photo) {
    final local = photo is Map && photo['small'] is Map
        ? (photo['small'] as Map)['local']
        : null;
    if (local is! Map || local['is_downloading_completed'] != true) return null;
    final path = local['path'];
    return path is String && path.isNotEmpty ? path : null;
  }

  bool get hasMoreChats => _exhausted.length < 2;

  static int? apiId(String input) {
    final value = input.trim();
    final id = int.tryParse(value);
    if (!RegExp(r'^[0-9]+$').hasMatch(value) ||
        id == null ||
        id < 1 ||
        id > 0x7fffffff) {
      return null;
    }
    return id;
  }

  static bool validHash(String input) =>
      RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(input.trim());

  Future<void> connect() => _operate(() async {
    signedOut = false;
    if (state == TelegramAuth.offline && _client != null) {
      await _closeClient('close');
    }
    await _connect();
  });

  Future<void> _connect() async {
    if (_client != null) return;
    final config = await storage.readConfig();
    configured = config != null;
    if (config == null) {
      state = TelegramAuth.missing;
      return;
    }
    TelegramJson? stored = jsonDecode(config) as TelegramJson;
    final directory = await storage.sessionDirectory();
    final client = _client = clientFactory();
    _closed = Completer<void>();
    state = TelegramAuth.connecting;
    var sawAuthorizationUpdate = false;
    void handleAuthorization(TelegramJson authorization) {
      if (authorization['@type'] == 'authorizationStateWaitTdlibParameters') {
        final parameters = stored;
        stored = null;
        if (!_resetting && parameters != null) {
          unawaited(_initialize(client, parameters, directory));
        }
      } else {
        _onAuthorization(authorization);
      }
    }

    _subscription = client.updates.listen((event) {
      if (event['@type'] == 'clientStopped') {
        state = TelegramAuth.offline;
        error = 'TDLib stopped. Try connecting again.';
        unawaited(_release());
        notifyListeners();
        return;
      }
      if (event['@type'] != 'updateAuthorizationState') {
        if (const {
              'updateNewMessage',
              'updateMessageSendSucceeded',
              'updateMessageEdited',
              'updateMessageContent',
              'updateDeleteMessages',
            }.contains(event['@type']) &&
            !_resetting) {
          _messageUpdates.add(event);
        }
        _onChatUpdate(event);
        return;
      }
      sawAuthorizationUpdate = true;
      handleAuthorization(event['authorization_state'] as TelegramJson);
    });
    try {
      await client.start();
      final result = await client.request('getAuthorizationState');
      // A snapshot can be older than an authorization update already handled.
      if (!sawAuthorizationUpdate && _client == client) {
        handleAuthorization(result);
      }
    } catch (_) {
      await _release();
      state = TelegramAuth.offline;
      rethrow;
    }
  }

  Future<void> _initialize(
    TelegramClient client,
    TelegramJson config,
    String dir,
  ) async {
    try {
      await client.request('setTdlibParameters', {
        'use_test_dc': false,
        'database_directory': dir,
        'files_directory': dir,
        'database_encryption_key': config['key'],
        'use_message_database': true,
        'use_chat_info_database': true,
        'use_file_database': true,
        'use_secret_chats': false,
        'api_id': config['id'],
        'api_hash': config['hash'],
        'system_language_code': 'en',
        'device_model': 'Homework Planner on Android',
        'application_version': '1.0',
      });
    } catch (failure) {
      if (_client != client || _resetting) return;
      state = TelegramAuth.offline;
      _recordAuthFailure(failure, operation: 'setTdlibParameters');
      error = _failureText(
        failure,
        'Telegram could not initialize. Check your API credentials.',
      );
      notifyListeners();
    }
  }

  void _onAuthorization(TelegramJson authorization) {
    final value = authorization['@type'];
    if (value == 'authorizationStateClosed') {
      final closed = _closed;
      if (closed != null && !closed.isCompleted) closed.complete();
      if (!_resetting) unawaited(_release());
    }
    if (_resetting) return;
    final info = authorization['code_info'] as TelegramJson?;
    final phone = info?['phone_number'];
    codeNumberEnding = value == 'authorizationStateWaitCode' && phone is String
        ? RegExp(r'[0-9]{2}$').firstMatch(phone)?.group(0)
        : null;
    delivery = switch (value) {
      'authorizationStateWaitCode' => TelegramAuthDelivery.phone(info),
      'authorizationStateWaitEmailCode' => TelegramAuthDelivery.email(info),
      _ => null,
    };
    _resendAfter = delivery?.next != null
        ? DateTime.now().add(Duration(seconds: delivery?.timeoutSeconds ?? 0))
        : null;
    qrLink = value == 'authorizationStateWaitOtherDeviceConfirmation'
        ? _qrUri(authorization['link'])
        : null;
    final type = info?['type'];
    fragmentUri =
        delivery?.method == TelegramDeliveryMethod.fragment &&
            type is TelegramJson
        ? _fragmentUri(type['url'])
        : null;
    state = switch (value) {
      'authorizationStateWaitPhoneNumber' => TelegramAuth.phone,
      'authorizationStateWaitCode' => TelegramAuth.code,
      'authorizationStateWaitEmailAddress' => TelegramAuth.email,
      'authorizationStateWaitEmailCode' => TelegramAuth.emailCode,
      'authorizationStateWaitOtherDeviceConfirmation' => TelegramAuth.qr,
      'authorizationStateWaitPassword' => TelegramAuth.password,
      'authorizationStateReady' => TelegramAuth.ready,
      'authorizationStateWaitRegistration' => TelegramAuth.registration,
      'authorizationStateWaitPremiumPurchase' => TelegramAuth.premiumPurchase,
      'authorizationStateClosed' => TelegramAuth.offline,
      'authorizationStateLoggingOut' ||
      'authorizationStateClosing' => TelegramAuth.connecting,
      _ => TelegramAuth.unsupported,
    };
    authDiagnostic =
        'state=${state.name}${delivery == null ? '' : ' ${delivery!.diagnostic}'}';
    authTrace?.call(authDiagnostic!);
    notifyListeners();
  }

  static String? _qrUri(Object? value) =>
      value is String &&
          value.length <= 1024 &&
          RegExp(r'^tg://login\?token=[a-zA-Z0-9_-]+={0,2}$').hasMatch(value)
      ? value
      : null;

  static Uri? _fragmentUri(Object? value) {
    final uri = value is String ? Uri.tryParse(value) : null;
    return uri != null &&
            uri.scheme == 'https' &&
            uri.host == 'fragment.com' &&
            uri.userInfo.isEmpty &&
            uri.port == 443
        ? uri
        : null;
  }

  Future<void> loadChats() => _operate(() async {
    final client = _client;
    if (client == null || state != TelegramAuth.ready) return;
    for (final list in _browsableLists) {
      if (_exhausted.contains(list)) continue;
      try {
        await client.request('loadChats', {
          'chat_list': {'@type': list},
          'limit': 50,
        });
      } on TelegramClientError catch (failure) {
        if (failure.code != 404) rethrow;
        _exhausted.add(list);
      }
    }
  });

  Future<void> checkChatListing(int id) async {
    final client = _client;
    if (client == null ||
        state != TelegramAuth.ready ||
        _resetting ||
        _chatLists.containsKey(id)) {
      return;
    }
    bool stillUnknown() =>
        _client == client &&
        state == TelegramAuth.ready &&
        !_resetting &&
        !_chatLists.containsKey(id);
    try {
      final chat = await client.request('getChat', {'chat_id': id});
      if (stillUnknown() && chat['id'] == id) {
        _onChatUpdate({'@type': 'updateNewChat', 'chat': chat});
      }
    } on TelegramClientError catch (failure) {
      if (stillUnknown() &&
          (failure.code == 404 ||
              const {
                'CHAT_NOT_FOUND',
                'Chat not found',
                'Chat is not accessible',
              }.contains(failure.reason))) {
        _chatLists[id] = {};
        notifyListeners();
      }
    } on TimeoutException {
      // Retry on the next refresh if the local lookup timed out.
    }
  }

  Future<TelegramJson> requestWhenReady(
    String type, [
    TelegramJson arguments = const {},
  ]) {
    final client = _client;
    if (client == null || state != TelegramAuth.ready || _resetting) {
      throw const TelegramClientError(0);
    }
    return client.request(type, arguments);
  }

  void _onChatUpdate(TelegramJson event) {
    switch (event['@type']) {
      case 'updateNewChat':
        final chat = event['chat'] as TelegramJson;
        final id = chat['id'] as int;
        final type = chat['type'] as TelegramJson;
        final kind = switch (type['@type']) {
          'chatTypePrivate' => 'Private chat',
          'chatTypeBasicGroup' => 'Group',
          'chatTypeSupergroup' =>
            type['is_channel'] == true ? 'Channel' : 'Group',
          _ => null,
        };
        if (kind == null) return;
        _chats[id] = TelegramChat(id, chat['title'] as String, kind, avatarPath: _localAvatar(chat['photo']));
        if (chat['chat_lists'] case final List lists) {
          _explicitChatLists.add(id);
          _chatLists[id] = {
            for (final entry in lists.cast<TelegramJson>())
              if (entry['@type'] case final String list
                  when _browsableLists.contains(list))
                list,
          };
        } else if (!_explicitChatLists.contains(id)) {
          _setPositions(id, chat['positions'] as List);
        }
      case 'updateChatTitle':
        final id = event['chat_id'] as int;
        final existing = _chats[id];
        if (existing == null) return;
        _chats[id] = TelegramChat(id, event['title'] as String, existing.kind, avatarPath: existing.avatarPath);
      case 'updateChatPhoto':
        final id = event['chat_id'] as int;
        final existing = _chats[id];
        if (existing == null) return;
        _chats[id] = TelegramChat(id, existing.title, existing.kind, avatarPath: _localAvatar(event['photo']));
      case 'updateChatPosition':
        final id = event['chat_id'] as int;
        if (!_chats.containsKey(id) || _explicitChatLists.contains(id)) return;
        final position = event['position'] as TelegramJson;
        final list = (position['list'] as TelegramJson)['@type'];
        if (list is! String || !_browsableLists.contains(list)) return;
        final positions = _chatLists.putIfAbsent(id, () => {});
        if (_zeroOrder(position)) {
          positions.remove(list);
        } else {
          positions.add(list);
        }
      case 'updateChatAddedToList':
      case 'updateChatRemovedFromList':
        final id = event['chat_id'] as int;
        if (!_chats.containsKey(id)) return;
        final list = (event['chat_list'] as TelegramJson)['@type'];
        if (list is! String || !_browsableLists.contains(list)) return;
        final lists = _chatLists.putIfAbsent(id, () => {});
        if (event['@type'] == 'updateChatAddedToList') {
          lists.add(list);
        } else {
          lists.remove(list);
        }
      case 'updateChatLastMessage':
      case 'updateChatDraftMessage':
        final id = event['chat_id'] as int;
        if (!_chats.containsKey(id) || _explicitChatLists.contains(id)) return;
        _setPositions(id, event['positions'] as List);
      default:
        return;
    }
    if (state == TelegramAuth.ready && !_resetting) notifyListeners();
  }

  void _setPositions(int id, List positions) {
    _chatLists[id] = {
      for (final position in positions.cast<TelegramJson>())
        if (!_zeroOrder(position))
          if ((position['list'] as TelegramJson)['@type'] case final String list
              when _browsableLists.contains(list))
            list,
    };
  }

  static bool _zeroOrder(TelegramJson position) =>
      position['order'] == '0' || position['order'] == 0;

  Future<void> save(String id, String hash) => _operate(() async {
    final numericId = apiId(id);
    if (numericId == null || !validHash(hash)) {
      error = 'Enter a positive numeric API ID and a 32-character hexadecimal API hash.';
      return;
    }
    if (configured) await _resetSession();
    final random = Random.secure();
    await storage.writeConfig(
      jsonEncode({
        'id': numericId,
        'hash': hash.trim(),
        'key': base64Encode(List.generate(32, (_) => random.nextInt(256))),
      }),
    );
    configured = true;
    await _connect();
  });

  Future<void> delete() => _operate(() async {
    await _resetSession();
    await storage.deleteConfig();
    configured = false;
    state = TelegramAuth.missing;
  });

  /// Closes this app's TDLib authorization only. API configuration is kept.
  Future<void> logout() => _operate(() async {
    if (!authorized) return;
    await _finishAuthorization();
  });

  Future<void> cancelAuthorization({bool restart = false}) => _operate(() async {
    if (authorized || !configured) return;
    await _finishAuthorization();
    if (restart) {
      signedOut = false;
      await _connect();
    }
  });

  Future<void> _finishAuthorization() async {
    disconnecting = true;
    notifyListeners();
    try {
      await _resetSession();
      signedOut = true;
      qrLink = null;
      fragmentUri = null;
      delivery = null;
      codeNumberEnding = null;
      _resendAfter = null;
      authDiagnostic = null;
    } finally {
      disconnecting = false;
    }
  }

  Future<void> _resetSession() async {
    if (_client != null) {
      await _closeClient(state == TelegramAuth.ready ? 'logOut' : 'close');
    }
    state = TelegramAuth.offline;
    await storage.deleteSession();
  }

  Future<void> _closeClient(String method) async {
    final client = _client!;
    _resetting = true;
    try {
      final closed = _closed!;
      await client.request(method);
      await closed.future.timeout(const Duration(seconds: 20));
      await _release();
      state = TelegramAuth.offline;
    } finally {
      _resetting = false;
    }
  }

  Future<void> _release() async {
    final subscription = _subscription;
    final client = _client;
    _client = null;
    _subscription = null;
    displayName = null;
    avatarPath = null;
    _chats.clear();
    _chatLists.clear();
    _explicitChatLists.clear();
    _exhausted.clear();
    await subscription?.cancel();
    await client?.dispose();
  }

  Future<void> requestPhoneCode(String value) => _operate(() async {
    if (state == TelegramAuth.phone || state == TelegramAuth.code) {
      await _sendPhone(value);
    }
  });

  Future<void> requestQrSignIn() => _operate(() async {
    if (state == TelegramAuth.phone || state == TelegramAuth.code) {
      await _client?.request('requestQrCodeAuthentication', {
        'other_user_ids': <int>[],
      });
    }
  });

  Future<void> _sendPhone(String value) async {
    await _client?.request('setAuthenticationPhoneNumber', {
      'phone_number': value.trim(),
    });
  }

  Future<void> submit(String value) => _operate(() async {
    final client = _client;
    if (client == null) return;
    switch (state) {
      case TelegramAuth.phone:
        await _sendPhone(value);
      case TelegramAuth.code:
        await client.request('checkAuthenticationCode', {'code': value.trim()});
      case TelegramAuth.email:
        await client.request('setAuthenticationEmailAddress', {
          'email_address': value.trim(),
        });
      case TelegramAuth.emailCode:
        await client.request('checkAuthenticationEmailCode', {
          'code': {
            '@type': 'emailAddressAuthenticationCode',
            'code': value.trim(),
          },
        });
      case TelegramAuth.password:
        await client.request('checkAuthenticationPassword', {
          'password': value,
        });
      default:
        return;
    }
  });

  Future<void> resendCode() => _operate(() async {
    if (!canRequestAnotherCode) return;
    final after = _resendAfter;
    if (after != null && DateTime.now().isBefore(after)) {
      final seconds = (after.difference(DateTime.now()).inMilliseconds / 1000)
          .ceil();
      error = 'Telegram permits another request in $seconds seconds.';
      return;
    }
    await _client?.request('resendAuthenticationCode', {
      'reason': {'@type': 'resendCodeReasonUserRequest'},
    });
  });

  Future<void> _operate(Future<void> Function() action) async {
    if (busy) return;
    busy = true;
    error = null;
    lastAuthErrorCode = null;
    notifyListeners();
    try {
      await action();
    } catch (failure) {
      _recordAuthFailure(failure);
      error = _failureText(
        failure,
        'Telegram could not complete this action. Try again.',
      );
    } finally {
      busy = false;
      notifyListeners();
    }
  }

  void _recordAuthFailure(Object failure, {String? operation}) {
    final context =
        'state=${state.name}${operation == null ? '' : ' operation=$operation'}';
    if (failure is TelegramClientError) {
      lastAuthErrorCode = failure.code;
      authTrace?.call('$context error_code=${failure.code}');
    } else if (failure is TimeoutException) {
      authTrace?.call('$context request_timeout');
    }
  }

  static String _failureText(Object failure, String fallback) {
    if (failure is! TelegramClientError) return fallback;
    return switch (failure.reason) {
      'API_ID_INVALID' =>
        'Telegram rejected the API ID or hash. Check both values.',
      'PHONE_NUMBER_INVALID' =>
        'Enter a valid phone number with the country code.',
      'PHONE_NUMBER_BANNED' => 'Telegram rejected this phone number.',
      'PHONE_NUMBER_FLOOD' || 'PHONE_PASSWORD_FLOOD' => 'Telegram is limiting attempts for this number. Wait before trying again.',
      'SEND_CODE_UNAVAILABLE' =>
        'Telegram did not offer a code delivery method for this attempt.',
      'AUTH_RESTART' => 'Telegram restarted sign-in. Enter the number again.',
      'AUTH_TOKEN_INVALID' ||
      'AUTH_TOKEN_INVALID1' ||
      'AUTH_TOKEN_EXPIRED' ||
      'AUTH_TOKEN_ALREADY_ACCEPTED' =>
        'Telegram returned ${failure.reason}. Use the latest QR code on this screen.',
      'UPDATE_APP_TO_LOGIN' => 'Telegram rejected this client version. Homework Planner needs an updated Telegram library.',
      'API_ID_PUBLISHED_FLOOD' => 'Telegram restricted these API credentials. Check that they belong to your own application.',
      'PHONE_CODE_INVALID' => 'The Telegram login code was incorrect.',
      'PHONE_CODE_EXPIRED' => 'The login code expired. Request a new code.',
      'EMAIL_INVALID' => 'Telegram rejected this email address.',
      'EMAIL_VERIFY_EXPIRED' => 'The email verification code expired.',
      'CODE_INVALID' => 'Telegram rejected the verification code.',
      'PASSWORD_HASH_INVALID' =>
        'The two-step verification password was incorrect.',
      _ when failure.code == 429 =>
        'Telegram asked the app to slow down. Try again later.',
      _ => fallback,
    };
  }
}
