import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/sources/telegram_client.dart';
import 'package:integration_test/integration_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('TDLib reports its initial state and closes without login', (
    tester,
  ) async {
    expect(useRebuiltTdLib, isTrue);

    // Exercise the real Android library twice without supplying credentials
    // or initializing a database. The second client checks receiver handoff.
    for (var attempt = 0; attempt < 2; attempt++) {
      final client = TdLibClient();
      try {
        await client.start();
        final states = client.updates
            .where((update) => update['@type'] == 'updateAuthorizationState')
            .map(
              (update) =>
                  (update['authorization_state'] as TelegramJson)['@type'],
            );
        final initial = states.first.timeout(const Duration(seconds: 10));
        final reply = await client.request('getAuthorizationState');
        expect(reply['@type'], 'authorizationStateWaitTdlibParameters');
        expect(await initial, 'authorizationStateWaitTdlibParameters');

        final closed = states
            .firstWhere((state) => state == 'authorizationStateClosed')
            .timeout(const Duration(seconds: 10));
        expect((await client.request('close'))['@type'], 'ok');
        expect(await closed, 'authorizationStateClosed');
      } finally {
        await client.dispose();
      }
    }
  });
}
