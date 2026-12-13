import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/sources/telegram_client.dart';

void _controlledWorker(SendPort owner) {
  final requests = ReceivePort();
  ReceivePort? release;
  requests.listen((value) {
    if (value == null) {
      if (release == null) requests.close();
      return;
    }
    final request = value as TelegramJson;
    final gate = release = ReceivePort();
    gate.listen((_) {
      gate.close();
      requests.close();
    });
    owner.send({
      '@type': 'ok',
      '@extra': request['@extra'],
      'gate': gate.sendPort,
    });
  });
  owner.send(requests.sendPort);
}

void main() {
  test(
    'replacement TDLib worker starts only after the receiver exits',
    () async {
      final first = TdLibClient.withWorker(_controlledWorker);
      final second = TdLibClient.withWorker(_controlledWorker);
      await first.start();
      final gate = (await first.request('hold'))['gate']! as SendPort;

      final disposed = first.dispose();
      var replacementStarted = false;
      final starting = second.start().then((_) => replacementStarted = true);
      try {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(replacementStarted, isFalse);
      } finally {
        gate.send(null);
        await disposed;
        await starting;
        await second.dispose();
      }
    },
  );

  test('disposing a queued TDLib worker preserves receiver order', () async {
    final first = TdLibClient.withWorker(_controlledWorker);
    final cancelled = TdLibClient.withWorker(_controlledWorker);
    final replacement = TdLibClient.withWorker(_controlledWorker);
    await first.start();
    final gate = (await first.request('hold'))['gate']! as SendPort;

    final disposed = first.dispose();
    final cancelledStart = expectLater(
      cancelled.start(),
      throwsA(isA<TelegramClientError>()),
    );
    final cancelledDisposal = cancelled.dispose();
    var replacementStarted = false;
    final starting = replacement.start().then((_) => replacementStarted = true);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(replacementStarted, isFalse);
    } finally {
      gate.send(null);
      await Future.wait([disposed, cancelledStart, cancelledDisposal]);
      await starting;
      await replacement.dispose();
    }
  });
}
