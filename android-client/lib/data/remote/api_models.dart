enum JobState {
  queued,
  processing,
  completed,
  failed;

  static JobState? parse(Object? v) {
    if (v is! String) return null;
    for (final s in values) {
      if (s.name == v) return s;
    }
    return null;
  }
}

class JobStatusInfo {
  const JobStatusInfo({
    required this.jobId,
    required this.state,
    this.errorCode,
    this.errorMessage,
  });

  final String jobId;
  final JobState state;

  /// Present when [state] is failed: llm_unavailable, llm_timeout,
  /// llm_invalid_output, internal_error, ...
  final String? errorCode;
  final String? errorMessage;
}

class HealthInfo {
  const HealthInfo({required this.protocolVersion, this.modelName, this.llamaReachable});

  final bool? llamaReachable;

  final String protocolVersion;
  final String? modelName;
}
