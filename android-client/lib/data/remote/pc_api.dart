import 'api_models.dart';

/// The mobile view of the PC's HTTP API. Implemented by PcApiClient; tests use
/// fakes. Every method throws ApiException on failure.
abstract interface class PcApi {
  /// GET /api/v1/health (unauthenticated). Says the server is up; it does NOT
  /// guarantee that the LLM will successfully process a job.
  Future<HealthInfo> health();

  /// Verifies the token without creating anything: an authenticated GET of a
  /// job id that cannot exist answers 404 with the PC's error envelope when the
  /// token is valid and 401 when it is not.
  Future<void> checkToken();

  /// POST /api/v1/jobs. Returns the job id.
  Future<String> submitJob(Map<String, dynamic> request);

  /// GET /api/v1/jobs/{id}.
  Future<JobStatusInfo> jobStatus(String jobId);

  /// GET /api/v1/jobs/{id}/result: the decoded JSON of a completed job.
  /// Not validated here; see ResultValidator.
  Future<Map<String, dynamic>> jobResult(String jobId);

  void close();
}
