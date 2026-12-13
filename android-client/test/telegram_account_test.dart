import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/sources/telegram_client.dart';
import 'package:homework_planner/presentation/telegram_page.dart';
import 'package:homework_planner/services/telegram_account.dart';
import 'package:homework_planner/services/telegram_auth_delivery.dart';

const _fakeHash = '00112233445566778899aabbccddeeff';

class _MemoryStorage implements TelegramStorage {
  String? value;
  int sessionResets = 0;
  bool protected = false;

  @override
  Future<String?> readConfig() async => value;
  @override
  Future<void> writeConfig(String value) async => this.value = value;
  @override
  Future<void> deleteConfig() async => value = null;
  @override
  Future<String> sessionDirectory() async => 'fake-private-directory';
  @override
  Future<void> deleteSession() async => sessionResets++;
  @override
  Future<void> protectScreen(bool protect) async => protected = protect;
}

class _FakeClient implements TelegramClient {
  _FakeClient({this.alreadySignedIn = false, this.initialStateUpdate = true});

  final bool alreadySignedIn;
  final bool initialStateUpdate;
  final events = StreamController<TelegramJson>.broadcast(sync: true);
  final requests = <(String, TelegramJson)>[];
  String? fail;
  Completer<void>? phoneRequestGate;
  bool disposed = false;
  bool _listed = false;

  @override
  Stream<TelegramJson> get updates => events.stream;
  @override
  Future<void> start() async {}
  @override
  Future<void> dispose() async {
    disposed = true;
    unawaited(events.close());
  }

  void auth(String suffix, [TelegramJson data = const {}]) => events.add({
    '@type': 'updateAuthorizationState',
    'authorization_state': {'@type': 'authorizationState$suffix', ...data},
  });

  @override
  Future<TelegramJson> request(
    String type, [
    TelegramJson arguments = const {},
  ]) async {
    requests.add((type, arguments));
    if (fail == type) {
      throw TelegramClientError(
        400,
        type == 'setAuthenticationPhoneNumber'
            ? 'PHONE_NUMBER_INVALID'
            : 'API_ID_INVALID',
      );
    }
    switch (type) {
      case 'getAuthorizationState':
        if (initialStateUpdate) auth('WaitTdlibParameters');
        return {'@type': 'authorizationStateWaitTdlibParameters'};
      case 'setTdlibParameters':
        scheduleMicrotask(
          () => auth(alreadySignedIn ? 'Ready' : 'WaitPhoneNumber'),
        );
      case 'setAuthenticationPhoneNumber':
        await phoneRequestGate?.future;
        auth('WaitCode', {
          'code_info': {
            'type': {'@type': 'authenticationCodeTypeTelegramMessage'},
            'phone_number': arguments['phone_number'],
          },
        });
      case 'checkAuthenticationCode':
        auth('WaitPassword');
      case 'checkAuthenticationPassword':
        auth('Ready');
      case 'loadChats':
        if ((arguments['chat_list'] as TelegramJson)['@type'] ==
                'chatListArchive' ||
            _listed) {
          throw const TelegramClientError(404);
        }
        _listed = true;
        events.add({
          '@type': 'updateNewChat',
          'chat': {
            'id': -123,
            'title': 'Study group',
            'type': {'@type': 'chatTypeBasicGroup'},
            'positions': [
              {
                'list': {'@type': 'chatListMain'},
                'order': '13',
              },
            ],
          },
        });
      case 'close':
      case 'logOut':
        auth('Closed');
    }
    return {'@type': 'ok'};
  }
}

void main() {
  test('logout clears TDLib session and permits a different sign-in with the same application keys', () async {
    final storage = _MemoryStorage();
    final first = _FakeClient(alreadySignedIn: true);
    final second = _FakeClient();
    final sessions = [first, second].iterator;
    final account = TelegramAccount(storage: storage, clientFactory: () {
      sessions.moveNext();
      return sessions.current;
    });
    addTearDown(account.dispose);
    await account.save('42', _fakeHash);
    expect(account.authorized, isTrue);
    final previousConfig = storage.value;
    await account.logout();
    expect(first.requests.map((request) => request.$1), contains('logOut'));
    expect(account.authorized, isFalse);
    expect(account.signedOut, isTrue);
    expect(storage.value, previousConfig);
    expect(storage.sessionResets, 1);
    await account.connect();
    expect(account.state, TelegramAuth.phone);
    expect(second.requests.map((request) => request.$1), contains('setTdlibParameters'));
    await account.cancelAuthorization();
    expect(second.requests.map((request) => request.$1), contains('close'));
    expect(second.requests.map((request) => request.$1), isNot(contains('logOut')));
    expect(storage.value, previousConfig);
  });

  test('explicit Telegram list membership overrides positions', () async {
    final client = _FakeClient(alreadySignedIn: true);
    final account = TelegramAccount(
      storage: _MemoryStorage(),
      clientFactory: () => client,
    );
    addTearDown(account.dispose);
    await account.save('42', _fakeHash);
    const main = {'@type': 'chatListMain'};
    const archive = {'@type': 'chatListArchive'};
    const position = {'list': main, 'order': '123'};
    client.events.add({
      '@type': 'updateNewChat',
      'chat': {
        'id': -123,
        'title': 'Study group',
        'type': {'@type': 'chatTypeBasicGroup'},
        'chat_lists': [main],
        'positions': [],
      },
    });
    expect(account.chats.single.title, 'Study group');

    client.events.add({
      '@type': 'updateChatRemovedFromList',
      'chat_id': -123,
      'chat_list': main,
    });
    client.events.add({
      '@type': 'updateChatLastMessage',
      'chat_id': -123,
      'positions': [position],
    });
    expect(account.chatListed(-123), isFalse);
    expect(account.chats, isEmpty);

    client.events.add({
      '@type': 'updateChatAddedToList',
      'chat_id': -123,
      'chat_list': archive,
    });
    expect(account.chats.single.title, 'Study group');
  });

  test('position-only chat updates still remove older TDLib entries', () async {
    final client = _FakeClient(alreadySignedIn: true);
    final account = TelegramAccount(
      storage: _MemoryStorage(),
      clientFactory: () => client,
    );
    addTearDown(account.dispose);
    await account.save('42', _fakeHash);
    await account.loadChats();
    expect(account.chats.single.id, -123);
    client.events.add({
      '@type': 'updateChatPosition',
      'chat_id': -123,
      'position': {
        'list': {'@type': 'chatListMain'},
        'order': '0',
      },
    });
    expect(account.chatListed(-123), isFalse);
    expect(account.chats, isEmpty);
  });

  test(
    'initializes once when the initial authorization state is a reply',
    () async {
      final client = _FakeClient(initialStateUpdate: false);
      final account = TelegramAccount(
        storage: _MemoryStorage(),
        clientFactory: () => client,
      );

      await account.save('42', _fakeHash);
      await Future<void>.delayed(Duration.zero);
      expect(account.state, TelegramAuth.phone);
      client.auth('WaitTdlibParameters');
      final parameters = client.requests
          .where((request) => request.$1 == 'setTdlibParameters')
          .single
          .$2;
      expect(parameters['use_test_dc'], isFalse);
      expect(
        client.requests.any(
          (request) => request.$1 == 'setAuthenticationPhoneNumber',
        ),
        isFalse,
      );
      await account.delete();
    },
  );

  test(
    'ignores a second phone submission while the first is pending',
    () async {
      final gate = Completer<void>();
      final client = _FakeClient()..phoneRequestGate = gate;
      final account = TelegramAccount(
        storage: _MemoryStorage(),
        clientFactory: () => client,
      );
      await account.save('42', _fakeHash);
      expect(
        client.requests.where((request) => request.$1 == 'setTdlibParameters'),
        hasLength(1),
      );

      final first = account.requestPhoneCode('+10000000001');
      await account.requestPhoneCode('+10000000002');
      expect(account.busy, isTrue);
      gate.complete();
      await first;

      final request = client.requests
          .where((request) => request.$1 == 'setAuthenticationPhoneNumber')
          .single;
      expect(request.$2, {'phone_number': '+10000000001'});
      expect(account.state, TelegramAuth.code);
      await account.delete();
    },
  );

  test(
    'reports exact delivery metadata without requesting an unavailable resend',
    () async {
      final client = _FakeClient();
      final trace = <String>[];
      final account = TelegramAccount(
        storage: _MemoryStorage(),
        clientFactory: () => client,
        authTrace: trace.add,
      );
      await account.save('42', _fakeHash);
      client.auth('WaitCode', {
        'code_info': {
          'phone_number': '+10000000001',
          'type': {
            '@type': 'authenticationCodeTypeTelegramMessage',
            'length': 5,
          },
          'timeout': 0,
        },
      });
      expect(account.delivery?.method, TelegramDeliveryMethod.telegramMessage);
      expect(account.delivery?.next, isNull);
      expect(account.delivery?.timeoutSeconds, 0);
      expect(
        trace.last,
        contains(
          'type=authenticationCodeTypeTelegramMessage next_type=none timeout=0',
        ),
      );
      expect(trace.last.contains('+10000000001'), isFalse);
      final calls = client.requests.length;
      await account.resendCode();
      expect(client.requests.length, calls);
      client.auth('WaitCode', {
        'code_info': {
          'type': {'@type': 'authenticationCodeTypeTelegramMessage'},
          'next_type': {'@type': 'authenticationCodeTypeSmsWord'},
          'timeout': 60,
        },
      });
      expect(account.delivery?.next, TelegramDeliveryMethod.smsWord);
      await account.resendCode();
      expect(account.error, contains('seconds'));
      expect(client.requests.length, calls);
    },
  );

  test(
    'handles email code entry and an explicitly requested email resend',
    () async {
      final client = _FakeClient();
      final account = TelegramAccount(
        storage: _MemoryStorage(),
        clientFactory: () => client,
      );
      await account.save('42', _fakeHash);
      client.auth('WaitEmailAddress');
      await account.submit('fixture@example.invalid');
      expect(client.requests.last.$1, 'setAuthenticationEmailAddress');
      client.auth('WaitEmailCode', {
        'code_info': {
          'email_address_pattern': 'f***@example.invalid',
          'length': 6,
        },
      });
      expect(account.delivery?.method, TelegramDeliveryMethod.email);
      expect(account.delivery?.codeLength, 6);
      expect(account.authDiagnostic, isNot(contains('example.invalid')));
      await account.resendCode();
      expect(client.requests.last.$1, 'resendAuthenticationCode');
      await account.submit('111111');
      expect(client.requests.last.$1, 'checkAuthenticationEmailCode');
      expect(client.requests.last.$2['code'], {
        '@type': 'emailAddressAuthenticationCode',
        'code': '111111',
      });
    },
  );

  test(
    'keeps QR optional and leaves its login link out of diagnostics',
    () async {
      final client = _FakeClient();
      final account = TelegramAccount(
        storage: _MemoryStorage(),
        clientFactory: () => client,
      );
      await account.save('42', _fakeHash);
      expect(account.state, TelegramAuth.phone);
      await account.requestQrSignIn();
      expect(client.requests.last.$1, 'requestQrCodeAuthentication');
      client.auth('WaitOtherDeviceConfirmation', {
        'link': 'tg://login?token=test-token',
      });
      expect(account.state, TelegramAuth.qr);
      expect(account.qrLink, isNotNull);
      expect(account.authDiagnostic, isNot(contains('test-token')));
      final requests = client.requests.length;
      client.auth('WaitOtherDeviceConfirmation', {
        'link': 'tg://login?token=rotated-token',
      });
      expect(account.qrLink, endsWith('rotated-token'));
      expect(client.requests.length, requests);
      client.auth('WaitPassword');
      expect(account.state, TelegramAuth.password);
      expect(account.qrLink, isNull);
      await account.submit('fixture-password');
      expect(client.requests.last.$1, 'checkAuthenticationPassword');
      expect(account.state, TelegramAuth.ready);
      client.auth('Ready');
      expect(account.qrLink, isNull);
    },
  );

  testWidgets('QR login renders a refreshed code and survives app switching', (
    tester,
  ) async {
    final client = _FakeClient();
    final account = TelegramAccount(
      storage: _MemoryStorage(),
      clientFactory: () => client,
    );
    await account.save('42', _fakeHash);
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(
      MaterialApp(home: TelegramAccountPage(account: account)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Log in with QR code'));
    await tester.pumpAndSettle();
    expect(client.requests.last.$1, 'requestQrCodeAuthentication');
    client.auth('WaitOtherDeviceConfirmation', {
      'link': 'tg://login?token=first-fixture',
    });
    await tester.pumpAndSettle();
    final qr = find.bySemanticsLabel('Telegram sign-in QR code');
    expect(qr, findsOneWidget);
    final painter = find
        .descendant(of: qr, matching: find.byType(CustomPaint))
        .first;
    final first = tester.widget<CustomPaint>(painter).painter;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    client.auth('WaitOtherDeviceConfirmation', {
      'link': 'tg://login?token=second-fixture',
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(qr, findsOneWidget);
    expect(tester.widget<CustomPaint>(painter).painter, isNot(same(first)));
    expect(
      client.requests
          .where((request) => request.$1 == 'requestQrCodeAuthentication')
          .length,
      1,
    );
    client.auth('Ready');
    await tester.pumpAndSettle();
    expect(qr, findsNothing);
    expect(find.text('Signed in to Telegram.'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets(
    'searches for a country and submits a local number with its dialing code',
    (tester) async {
      final storage = _MemoryStorage();
      final client = _FakeClient();
      final account = TelegramAccount(
        storage: storage,
        clientFactory: () => client,
      );
      await account.save('42', _fakeHash);
      await tester.pumpWidget(
        MaterialApp(home: TelegramAccountPage(account: account)),
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.widgetWithIcon(OutlinedButton, Icons.public));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Search').last,
        'United Kingdom',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('United Kingdom').last);
      await tester.pumpAndSettle();
      expect(find.text('United Kingdom (+44)'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone number'),
        '07700900123',
      );
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(client.requests.last.$1, 'setAuthenticationPhoneNumber');
      expect(client.requests.last.$2['phone_number'], '+447700900123');
      expect(tester.takeException(), isNull);
      expect(
        find.textContaining('Check the Telegram service chat'),
        findsOneWidget,
      );
      await tester.tap(find.text('Use a different number'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Phone number'),
        '+12025550123',
      );
      client.fail = 'setAuthenticationPhoneNumber';
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('Phone number'), findsOneWidget);
      expect(find.text('Verification code'), findsNothing);
      expect(
        find.text('Enter a valid phone number with the country code.'),
        findsOneWidget,
      );
      client.fail = null;
      final requestsBeforeRetry = client.requests.length;
      await tester.ensureVisible(find.text('Continue'));
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(client.requests.length, requestsBeforeRetry + 1);
      expect(account.error, isNull);
      expect(tester.takeException(), isNull);
      expect(client.requests.last.$2['phone_number'], '+12025550123');
      expect(find.text('Verification code'), findsOneWidget);
      expect(find.textContaining('number ending in 23'), findsOneWidget);
    },
  );

  test('credential validation rejects invalid input before touching storage or TDLib', () async {
    final storage = _MemoryStorage();
    final account = TelegramAccount(
      storage: storage,
      clientFactory: () => throw StateError('not expected'),
    );
    expect(TelegramAccount.apiId('42'), 42);
    for (final value in ['0', '-2', '+1', '4.5', '999999999999', '0x10']) {
      expect(TelegramAccount.apiId(value), isNull);
    }
    await account.save('4', 'invalid');
    expect(account.error, contains('32-character'));
    expect(storage.value, isNull);
  });

  test('starts TDLib with stored credentials, then signs in with a code and password', () async {
    final storage = _MemoryStorage();
    final client = _FakeClient();
    final account = TelegramAccount(
      storage: storage,
      clientFactory: () => client,
    );
    await account.save('42', _fakeHash);
    expect(account.state, TelegramAuth.phone);
    final parameters = client.requests
        .singleWhere((r) => r.$1 == 'setTdlibParameters')
        .$2;
    expect(parameters['api_id'], 42);
    expect(parameters['api_hash'], _fakeHash);
    expect(parameters['use_secret_chats'], false);
    expect(
      base64Decode(parameters['database_encryption_key']! as String),
      hasLength(32),
    );
    await account.submit('+10000000000');
    expect(account.state, TelegramAuth.code);
    await account.submit('00001');
    expect(account.state, TelegramAuth.password);
    await account.submit('fake-password');
    expect(account.state, TelegramAuth.ready);
    await account.loadChats();
    expect(account.chats.single.title, 'Study group');
    expect(account.hasMoreChats, isTrue);
    await account.loadChats();
    expect(account.hasMoreChats, isFalse);
    expect(account.chats, hasLength(1));
    await account.delete();
    expect(client.requests.last.$1, 'logOut');
    expect(client.disposed, isTrue);
    expect(storage.sessionResets, 1);
    expect(storage.value, isNull);
    expect(account.chats, isEmpty);
    expect(account.state, TelegramAuth.missing);
  });

  test(
    'restores a session and replaces credentials only after logging out',
    () async {
      final storage = _MemoryStorage()
        ..value = jsonEncode({
          'id': 42,
          'hash': _fakeHash,
          'key': 'fake-encryption-key',
        });
      final restored = _FakeClient(alreadySignedIn: true);
      final replacement = _FakeClient();
      final clients = [restored, replacement];
      final account = TelegramAccount(
        storage: storage,
        clientFactory: () => clients.removeAt(0),
      );
      await account.connect();
      expect(account.state, TelegramAuth.ready);
      await account.save('43', _fakeHash);
      expect(restored.requests.last.$1, 'logOut');
      expect(restored.disposed, isTrue);
      expect(storage.sessionResets, 1);
      expect(account.state, TelegramAuth.phone);
      expect(jsonDecode(storage.value!)['id'], 43);
      await account.delete();
      expect(replacement.requests.last.$1, 'close');
    },
  );

  test(
    'rejected API credentials produce a fixed diagnostic and can be replaced',
    () async {
      final storage = _MemoryStorage();
      final invalid = _FakeClient()..fail = 'setTdlibParameters';
      final valid = _FakeClient();
      final clients = [invalid, valid];
      final trace = <String>[];
      final account = TelegramAccount(
        storage: storage,
        clientFactory: () => clients.removeAt(0),
        authTrace: trace.add,
      );
      await account.save('42', _fakeHash);
      expect(account.state, TelegramAuth.offline);
      expect(account.lastAuthErrorCode, 400);
      expect(
        trace.last,
        'state=offline operation=setTdlibParameters error_code=400',
      );
      expect(
        account.error,
        'Telegram rejected the API ID or hash. Check both values.',
      );
      await account.save('43', _fakeHash);
      expect(invalid.disposed, isTrue);
      expect(account.error, isNull);
      expect(account.state, TelegramAuth.phone);
      await account.delete();
    },
  );

  testWidgets(
    'configuration masks the hash and never repopulates saved credentials',
    (tester) async {
      final storage = _MemoryStorage();
      final client = _FakeClient();
      final account = TelegramAccount(
        storage: storage,
        clientFactory: () => client,
      );
      await tester.pumpWidget(
        MaterialApp(home: TelegramAccountPage(account: account)),
      );
      expect(storage.protected, isTrue);
      await tester.tap(find.text('Telegram API configuration').last);
      await tester.pumpAndSettle();
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.first, '42');
      await tester.enterText(fields.last, _fakeHash);
      final hash = find.byType(EditableText).last;
      expect(tester.widget<EditableText>(hash).obscureText, isTrue);
      await tester.tap(find.byTooltip('Show API hash'));
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(hash).obscureText, isFalse);
      await tester.tap(find.text('Save credentials'));
      await tester.pumpAndSettle();
      expect(fields, findsNothing);
      expect(find.text(_fakeHash), findsNothing);
      await tester.tap(find.text('Replace credentials'));
      await tester.pumpAndSettle();
      expect(tester.widget<EditableText>(hash).controller.text, isEmpty);
      expect(tester.widget<EditableText>(hash).obscureText, isTrue);
      await tester.tap(find.text('Cancel replacement'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete credentials'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('The keys and local Telegram session will be removed'),
        findsOneWidget,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(account.configured, isTrue);
    },
  );
}
