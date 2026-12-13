import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../domain/pc_settings.dart';
import '../../domain/repositories.dart';

/// The transition flag is used only for the internally signed USB Test build.
const internalBackendTransition = bool.fromEnvironment(
  'HOMEWORK_PLANNER_INTERNAL_BACKEND',
);
const _publicVerified = bool.fromEnvironment(
  'HOMEWORK_PLANNER_PUBLIC_BACKEND_VERIFIED',
  defaultValue: true,
);
const _exampleBackend = 'https://api.example.com';
const permanentBackend = String.fromEnvironment(
  'HOMEWORK_PLANNER_BACKEND_URL',
  defaultValue: _exampleBackend,
);

class BackendInstallation {
  BackendInstallation(
    this._secrets, {
    http.Client? client,
    DateTime Function()? now,
    this.internal = internalBackendTransition,
    this.publicEnabled = _publicVerified && permanentBackend != _exampleBackend,
  }) : _client = client ?? http.Client(),
       _now = now ?? DateTime.now;

  final SecretStore _secrets;
  final http.Client _client;
  final DateTime Function() _now;
  final bool internal;
  final bool publicEnabled;
  final _random = Random.secure();
  String? approvalCode;
  bool approvalPending = false;
  bool approvalDenied = false;
  Future<({String id, String refresh})>? _identity;
  Future<PcSettings?>? _request;
  ({Uri endpoint, String bearer, DateTime expires})? _access;

  String _randomHex(int size) => List.generate(
    size,
    (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  Future<({String id, String refresh})> _loadIdentity() async {
    const key = 'backend_installation_v1';
    final stored = await _secrets.read(key);
    if (stored != null &&
        RegExp(r'^[0-9a-f]{32}\.[0-9a-f]{64}$').hasMatch(stored)) {
      return (id: stored.substring(0, 32), refresh: stored.substring(33));
    }
    final identity = (id: _randomHex(16), refresh: _randomHex(32));
    await _secrets.write(key, '${identity.id}.${identity.refresh}');
    return identity;
  }

  Future<({String id, String refresh})> _initialize() async {
    try {
      return await (_identity ??= _loadIdentity());
    } catch (_) {
      _identity = null;
      rethrow;
    }
  }

  /// Retains the original owner of durable website jobs during the transition.
  /// This URL is app-internal and carries credentials exclusively over USB.
  static bool trustedTransition(PcSettings settings) {
    if (!settings.isConfigured) return false;
    final uri = settings.baseUri;
    return uri.scheme == 'http' &&
        uri.host == '127.0.0.1' &&
        uri.port == 18080 &&
        (uri.path.isEmpty || uri.path == '/') &&
        uri.userInfo.isEmpty &&
        !uri.hasQuery &&
        !uri.hasFragment;
  }

  Future<PcSettings?> forWebsiteJobs(PcSettings local) async {
    if (internal && trustedTransition(local)) return local;
    return credentials(local);
  }

  Future<PcSettings?> credentials(PcSettings local) async {
    try {
      await _initialize();
      return await (_request ??= _fetch(local).whenComplete(() {
        _request = null;
      }));
    } catch (_) {
      return null;
    }
  }

  Future<PcSettings?> _fetch(PcSettings local) async {
    final useTransition = internal && trustedTransition(local);
    if (internal ? !useTransition : !publicEnabled) return null;
    final endpoint = useTransition
        ? local.baseUri
        : Uri.parse(permanentBackend);
    if (!useTransition &&
        (endpoint.scheme != 'https' || endpoint.host.isEmpty ||
            endpoint.userInfo.isNotEmpty || endpoint.hasQuery || endpoint.hasFragment ||
            (endpoint.path.isNotEmpty && endpoint.path != '/'))) {
      return null;
    }
    final access = _access;
    if (access != null &&
        access.endpoint == endpoint &&
        access.expires.isAfter(_now().add(const Duration(seconds: 45)))) {
      return local.copyWith(baseUrl: endpoint.toString(), token: access.bearer);
    }

    final identity = await _initialize();
    final marker =
        'backend_enrolled_${sha256.convert(utf8.encode(endpoint.origin))}';
    final proof = useTransition && await _secrets.read(marker) == null;
    final request =
        http.Request(
            'POST',
            endpoint.replace(path: '/api/v1/installations/credential'),
          )
          ..followRedirects = false
          ..headers['Content-Type'] = 'application/json'
          ..body = jsonEncode({'id': identity.id, 'refresh': identity.refresh});
    if (proof) request.headers['Authorization'] = 'Bearer ${local.token}';
    final response = await _client
        .send(request)
        .then(http.Response.fromStream)
        .timeout(const Duration(seconds: 7));
    if (!useTransition && response.statusCode == 202) {
      final reply = jsonDecode(response.body);
      if (reply is Map && reply['status'] == 'pending_approval') {
        approvalPending = true;
        approvalDenied = false;
        approvalCode = identity.id.substring(0, 12).toUpperCase();
      }
      return null;
    }
    if (!useTransition && response.statusCode == 401) {
      approvalPending = false;
      approvalDenied = true;
      approvalCode = identity.id.substring(0, 12).toUpperCase();
      return null;
    }
    if (response.statusCode != 200) return null;
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    final token = body['access_token'];
    final ttl = body['expires_in'];
    if (token is! String ||
        ttl is! int ||
        ttl < 60 ||
        ttl > 900 ||
        !RegExp(r'^installation\.[0-9a-f]{32}\.[0-9a-f]{64}$')
            .hasMatch(token) ||
        !token.startsWith('installation.${identity.id}.')) {
      return null;
    }
    if (useTransition) await _secrets.write(marker, '1');
    approvalPending = false;
    approvalDenied = false;
    approvalCode = null;
    _access = (
      endpoint: endpoint,
      bearer: token,
      expires: _now().add(Duration(seconds: ttl)),
    );
    return local.copyWith(baseUrl: endpoint.toString(), token: token);
  }

  void invalidateAccess() => _access = null;
}
