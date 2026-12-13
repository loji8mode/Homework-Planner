import 'package:integration_test/integration_test.dart';

import '../test/domain/deterministic_homework_followups_test.dart'
    as regression;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  regression.main();
}
