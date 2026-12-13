import '../data/remote/api_exception.dart';
import '../data/remote/pc_api.dart';

/// What the app can honestly say about the PC connection.
class ConnectionStatus {
  const ConnectionStatus({
    required this.checkedAt,
    required this.serverReachable,
    required this.message,
    this.tokenAccepted,
    this.modelName,
    this.llamaReachable,
  });

  final DateTime checkedAt;
  final bool serverReachable;

  /// true = accepted, false = rejected (401), null = could not be determined.
  final bool? tokenAccepted;
  final String? modelName;
  final bool? llamaReachable;
  final String message;

  bool get isHealthy => serverReachable && tokenAccepted == true;
}

Future<ConnectionStatus> probeConnection(PcApi api, DateTime now) async {
  String? model;
  bool? llamaReachable;
  try {
    final health = await api.health();
    model = health.modelName;
    llamaReachable = health.llamaReachable;
  } on ApiException catch (e) {
    final rejected = e.kind == ApiFailureKind.unauthorized;
    return ConnectionStatus(
      checkedAt: now,
      serverReachable: rejected,
      tokenAccepted: rejected ? false : null,
      message: e.message,
    );
  }

  try {
    await api.checkToken();
    return ConnectionStatus(
      checkedAt: now,
      serverReachable: true,
      tokenAccepted: true,
      modelName: model,
      llamaReachable: llamaReachable,
      message: 'PC server reachable, token accepted.',
    );
  } on ApiException catch (e) {
    if (e.kind == ApiFailureKind.unauthorized) {
      return ConnectionStatus(
        checkedAt: now,
        serverReachable: true,
        tokenAccepted: false,
        modelName: model,
        llamaReachable: llamaReachable,
        message: 'PC server reachable, but it rejected the token.',
      );
    }
    return ConnectionStatus(
      checkedAt: now,
      serverReachable: true,
      modelName: model,
      llamaReachable: llamaReachable,
      message: 'PC server reachable, token could not be verified: ${e.message}',
    );
  }
}
