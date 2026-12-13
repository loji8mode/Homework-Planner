import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homework_planner/data/remote/api_exception.dart';
import 'package:homework_planner/data/remote/api_models.dart';
import 'package:homework_planner/data/remote/pc_api_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// JSON reply the way the PC sends it: NO charset in Content-Type.
http.Response jsonReply(int status, Map<String, dynamic> body) => http.Response.bytes(
      utf8.encode(jsonEncode(body)),
      status,
      headers: {'content-type': 'application/json'},
    );

Map<String, dynamic> errorBody(String code, String message, {Map<String, dynamic>? details}) => {
      'protocol_version': '1.0.0',
      'error': {
        'code': code,
        'message': message,
        'details': ?details,
      },
    };

PcApiClient clientFor(
  Future<http.Response> Function(http.Request) handler, {
  String base = 'http://pc.test:8080',
  String token = 'tok',
  Duration timeout = const Duration(seconds: 5),
}) =>
    PcApiClient(
      baseUrl: Uri.parse(base),
      token: token,
      httpClient: MockClient(handler),
      requestTimeout: timeout,
    );

Future<ApiException> failure(Future<void> Function() call) async {
  try {
    await call();
  } on ApiException catch (e) {
    return e;
  }
  throw TestFailure('expected an ApiException');
}

void main() {
  group('request serialization', () {
    test('POST /api/v1/jobs: URL, headers and a UTF-8 body with Content-Length', () async {
      late http.Request seen;
      final client = clientFor((req) async {
        seen = req;
        return jsonReply(202, {'protocol_version': '1.0.0', 'job_id': 'job-1', 'status': 'queued'});
      }, base: 'https://pc.example.com/prefix/', token: ' tok\n');

      final request = {
        'protocol_version': '1.0.0',
        'current_datetime': '2026-09-20T18:30:00',
        'timezone': 'Europe/Kyiv',
        'telegram_messages': [
          {'chat_id': 'c1', 'message_id': '1', 'text': 'Математика: параграф 12 😀', 'timestamp': '2026-09-20T10:00:00'},
        ],
      };
      final id = await client.submitJob(request);

      expect(id, 'job-1');
      expect(seen.method, 'POST');
      expect(seen.url.toString(), 'https://pc.example.com/prefix/api/v1/jobs');
      expect(seen.headers['authorization'], 'Bearer tok'); // token sanitised
      expect(seen.headers['content-type'], contains('application/json'));
      expect(jsonDecode(utf8.decode(seen.bodyBytes)), request); // Cyrillic + emoji intact
      final expectedBytes = utf8.encode(jsonEncode(request)).length;
      expect(seen.bodyBytes.length, expectedBytes);
      expect(seen.contentLength, expectedBytes);
      expect(expectedBytes, greaterThan(jsonEncode(request).length)); // bytes != characters
    });

    test('refuses a body over 2 MiB locally, without calling the server', () async {
      var calls = 0;
      final client = clientFor((req) async {
        calls++;
        return jsonReply(202, {});
      });
      final huge = {'blob': 'x' * (2 * 1024 * 1024 + 10)};
      final e = await failure(() => client.submitJob(huge));
      expect(e.kind, ApiFailureKind.payloadTooLarge);
      expect(calls, 0);
    });

    test('GET requests carry the bearer token; health does not', () async {
      final seen = <http.Request>[];
      final client = clientFor((req) async {
        seen.add(req);
        if (req.url.path.endsWith('/health')) {
          return jsonReply(200, {
            'protocol_version': '1.0.0',
            'status': 'ok',
            'model_name': 'qwen',
            'llama_reachable': true,
          });
        }
        return jsonReply(200, {'protocol_version': '1.0.0', 'job_id': 'j', 'status': 'queued'});
      });

      final health = await client.health();
      await client.jobStatus('j');

      expect(health.modelName, 'qwen');
      expect(seen[0].headers.containsKey('authorization'), isFalse);
      expect(seen[1].headers['authorization'], 'Bearer tok');
      expect(seen[1].url.path, '/api/v1/jobs/j');
    });
  });

  group('response parsing', () {
    test('job status: queued, processing, completed', () async {
      for (final s in ['queued', 'processing', 'completed']) {
        final client = clientFor((req) async =>
            jsonReply(200, {'protocol_version': '1.0.0', 'job_id': 'j1', 'status': s}));
        final info = await client.jobStatus('j1');
        expect(info.state.name, s);
        expect(info.errorCode, isNull);
      }
    });

    test('job status: failed carries the error code and message', () async {
      final client = clientFor((req) async => jsonReply(200, {
            'protocol_version': '1.0.0',
            'job_id': 'j1',
            'status': 'failed',
            'error': {'code': 'llm_unavailable', 'message': 'llama-server is down'},
          }));
      final info = await client.jobStatus('j1');
      expect(info.state, JobState.failed);
      expect(info.errorCode, 'llm_unavailable');
      expect(info.errorMessage, 'llama-server is down');
    });

    test('a status reply for another job or with an unknown status is invalid', () async {
      var client = clientFor((req) async =>
          jsonReply(200, {'protocol_version': '1.0.0', 'job_id': 'other', 'status': 'queued'}));
      expect((await failure(() => client.jobStatus('j1'))).kind, ApiFailureKind.invalidResponse);

      client = clientFor((req) async =>
          jsonReply(200, {'protocol_version': '1.0.0', 'job_id': 'j1', 'status': 'weird'}));
      expect((await failure(() => client.jobStatus('j1'))).kind, ApiFailureKind.invalidResponse);
    });

    test('result JSON is decoded as UTF-8 even without a charset header', () async {
      final client = clientFor((req) async => jsonReply(200, {
            'protocol_version': '1.0.0',
            'job_id': 'j1',
            'status': 'completed',
            'tasks': [
              {'title': 'Математика: параграф 12'}
            ],
          }));
      final json = await client.jobResult('j1');
      expect(((json['tasks'] as List<dynamic>).first as Map<String, dynamic>)['title'],
          'Математика: параграф 12');
    });

    test('a non-JSON or protocol-less 200 reply is invalid (wrong URL?)', () async {
      var client = clientFor((req) async => http.Response('<html>hi</html>', 200));
      expect((await failure(() => client.jobStatus('j'))).kind, ApiFailureKind.invalidResponse);

      client = clientFor((req) async => jsonReply(200, {'job_id': 'j', 'status': 'queued'}));
      expect((await failure(() => client.jobStatus('j'))).kind, ApiFailureKind.invalidResponse);
    });

    test('an unsupported protocol major version is rejected', () async {
      final client = clientFor((req) async =>
          jsonReply(200, {'protocol_version': '2.0.0', 'job_id': 'j', 'status': 'queued'}));
      expect((await failure(() => client.jobStatus('j'))).kind, ApiFailureKind.protocolMismatch);
    });

    test('job creation without a job_id is invalid', () async {
      final client = clientFor((req) async => jsonReply(202, {'protocol_version': '1.0.0'}));
      expect((await failure(() => client.submitJob({'a': 1}))).kind, ApiFailureKind.invalidResponse);
    });
  });

  group('error mapping', () {
    Future<ApiException> statusError(int status, {Map<String, dynamic>? body}) {
      final client = clientFor((req) async => body == null
          ? http.Response('<html>gateway</html>', status)
          : jsonReply(status, body));
      return failure(() => client.jobStatus('j'));
    }

    test('401 unauthorized', () async {
      final e = await statusError(401, body: errorBody('unauthorized', 'bad token'));
      expect(e.kind, ApiFailureKind.unauthorized);
      expect(e.errorCode, 'unauthorized');
      expect(e.isTransient, isFalse);
    });

    test('400 invalid_request keeps the validation messages', () async {
      final client = clientFor((req) async => jsonReply(
            400,
            errorBody('invalid_request', 'Request validation failed',
                details: {'errors': ['telegram_messages[0].text is required', 'timezone is required']}),
          ));
      final e = await failure(() => client.submitJob({'x': 1}));
      expect(e.kind, ApiFailureKind.invalidRequest);
      expect(e.details, ['telegram_messages[0].text is required', 'timezone is required']);
      expect(e.isTransient, isFalse);
    });

    test('413, 429, 404, 409, 422', () async {
      expect((await statusError(413, body: errorBody('payload_too_large', 'x'))).kind, ApiFailureKind.payloadTooLarge);
      final busy = await statusError(429, body: errorBody('queue_full', 'x'));
      expect(busy.kind, ApiFailureKind.queueFull);
      expect(busy.isTransient, isTrue);
      expect((await statusError(404, body: errorBody('not_found', 'x'))).kind, ApiFailureKind.notFound);
      expect((await statusError(409, body: errorBody('invalid_request', 'not done'))).kind, ApiFailureKind.notReady);
      final failed = await statusError(422, body: errorBody('llm_timeout', 'timed out'));
      expect(failed.kind, ApiFailureKind.jobFailed);
      expect(failed.errorCode, 'llm_timeout');
    });

    test('5xx with an HTML body (tunnel/gateway down) is a transient server error', () async {
      for (final status in [500, 502, 503, 504, 530]) {
        final e = await statusError(status);
        expect(e.kind, ApiFailureKind.serverError, reason: 'HTTP $status');
        expect(e.isTransient, isTrue);
        expect(e.httpStatus, status);
      }
    });
  });

  group('network failures', () {
    test('connection errors are transient network failures', () async {
      var client = clientFor((req) async => throw http.ClientException('connection refused'));
      var e = await failure(() => client.health());
      expect(e.kind, ApiFailureKind.network);
      expect(e.isTransient, isTrue);

      client = clientFor((req) async => throw const SocketException('unreachable'));
      e = await failure(() => client.jobStatus('j'));
      expect(e.kind, ApiFailureKind.network);
    });

    test('a server that never answers times out', () async {
      final client = clientFor(
        (req) => Completer<http.Response>().future,
        timeout: const Duration(milliseconds: 50),
      );
      final e = await failure(() => client.jobStatus('j'));
      expect(e.kind, ApiFailureKind.timeout);
      expect(e.isTransient, isTrue);
    });
  });

  group('token check', () {
    test('404 with the PC error envelope means the token is valid', () async {
      final client = clientFor((req) async => jsonReply(404, errorBody('not_found', 'no such job')));
      await client.checkToken(); // completes
    });

    test('401 means the token is rejected', () async {
      final client = clientFor((req) async => jsonReply(401, errorBody('unauthorized', 'nope')));
      expect((await failure(() => client.checkToken())).kind, ApiFailureKind.unauthorized);
    });

    test('a 404 that is not the PC (plain web server) does not prove anything', () async {
      final client = clientFor((req) async => http.Response('<h1>404</h1>', 404));
      expect((await failure(() => client.checkToken())).kind, ApiFailureKind.invalidResponse);
    });

    test('an unreachable server surfaces its failure', () async {
      final client = clientFor((req) async => http.Response('bad gateway', 502));
      expect((await failure(() => client.checkToken())).kind, ApiFailureKind.serverError);
    });
  });

  group('health', () {
    test('a status other than ok is invalid', () async {
      final client = clientFor((req) async =>
          jsonReply(200, {'protocol_version': '1.0.0', 'status': 'degraded'}));
      expect((await failure(() => client.health())).kind, ApiFailureKind.invalidResponse);
    });
  });
}
