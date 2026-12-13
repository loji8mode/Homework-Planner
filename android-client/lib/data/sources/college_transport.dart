import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import '../../domain/college.dart';

abstract interface class CollegeTransport {
  Future<CollegeResponse> get(Uri url, {required int maxBytes});
  Future<void> clearSession();
}

abstract interface class CollegeAttachmentTransport
    implements CollegeTransport {
  Future<CollegeResponse> download(Uri url, File destination);
}

class CollegeResponse {
  const CollegeResponse(
    this.url,
    this.bytes, {
    this.mimeType,
    this.contentDisposition,
  });
  final Uri url;
  final Uint8List bytes;
  final String? mimeType;
  final String? contentDisposition;

  String get text => utf8.decode(bytes, allowMalformed: true);
}

/// HTTPS requests go directly from the device to the college. Cookies live
/// in the app's native WebView store. They are never placed in SQLite, outbox
/// metadata, diagnostic events or the PC client's headers.
class AndroidCollegeTransport implements CollegeAttachmentTransport {
  static const _session = MethodChannel('homework_planner/college_session');

  @override
  Future<void> clearSession() => _session.invokeMethod<void>('clear');

  @override
  Future<CollegeResponse> get(Uri url, {required int maxBytes}) =>
      _get(url, maxBytes: maxBytes);

  @override
  Future<CollegeResponse> download(Uri url, File destination) =>
      _get(url, maxBytes: 2 * 1024 * 1024, destination: destination);

  Future<CollegeResponse> _get(
    Uri url, {
    required int maxBytes,
    File? destination,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      // Keep the HTTP identity consistent with the browser that established
      // the college session.
      client.userAgent = await _session.invokeMethod<String>('userAgent');
      var current = url;
      for (var redirects = 0; redirects <= 4; redirects++) {
        if (!isCollegeUrl(current)) {
          throw const CollegeException(
            'The college redirected outside its HTTPS site. Request blocked.',
          );
        }
        final args = {'url': current.toString()};
        final cookies = await _session.invokeMethod<String>('read', args);
        if (cookies == null || cookies.isEmpty) {
          throw const CollegeException(
            'Sign in to the college website first.',
            expired: true,
          );
        }
        final request = await client
            .getUrl(current)
            .timeout(const Duration(seconds: 20));
        request.followRedirects = false;
        request.headers.set(HttpHeaders.cookieHeader, cookies);
        request.headers.set(HttpHeaders.acceptHeader, '*/*');
        final response = await request.close().timeout(
          const Duration(seconds: 25),
        );
        for (final value
            in response.headers[HttpHeaders.setCookieHeader] ??
                const <String>[]) {
          await _session.invokeMethod<void>('write', {...args, 'value': value});
        }
        if (const {301, 302, 303, 307, 308}.contains(response.statusCode)) {
          final next = response.headers.value(HttpHeaders.locationHeader);
          if (next == null) break;
          current = current.resolve(next);
          // Stop before opening a cross-origin redirect or supplying cookies.
          if (!isCollegeUrl(current)) {
            throw const CollegeException(
              'The college redirected outside its HTTPS site. Request blocked.',
            );
          }
          await response.drain<void>().timeout(const Duration(seconds: 10));
          continue;
        }
        if (response.statusCode == 401 || response.statusCode == 403) {
          throw const CollegeException(
            'The college denied access. Sign in again or check access to this page.',
            expired: true,
          );
        }
        if (response.statusCode != 200) {
          throw CollegeException(
            'College request failed (HTTP ${response.statusCode}).',
          );
        }
        final mime = response.headers.contentType?.mimeType;
        final disposition = response.headers.value('content-disposition');
        final content = response.timeout(const Duration(seconds: 25));
        if (destination != null &&
            mime != 'text/html' &&
            mime != 'application/xhtml+xml') {
          await content.pipe(destination.openWrite());
          return CollegeResponse(
            current,
            Uint8List(0),
            mimeType: mime,
            contentDisposition: disposition,
          );
        }
        if (response.contentLength > maxBytes) {
          throw const CollegeException(
            'The college resource exceeds the download limit.',
          );
        }
        final bytes = BytesBuilder(copy: false);
        await for (final chunk in content) {
          if (bytes.length + chunk.length > maxBytes) {
            throw const CollegeException(
              'The college resource exceeds the download limit.',
            );
          }
          bytes.add(chunk);
        }
        return CollegeResponse(
          current,
          bytes.takeBytes(),
          mimeType: mime,
          contentDisposition: disposition,
        );
      }
      throw const CollegeException('The college returned too many redirects.');
    } on SocketException {
      throw const CollegeException('Could not connect to the college website.');
    } on TimeoutException {
      throw const CollegeException(
        'The college website took too long to respond.',
      );
    } on PlatformException {
      throw const CollegeException(
        'The phone could not access the college session.',
      );
    } on HandshakeException {
      throw const CollegeException(
        'The college HTTPS connection could not be verified.',
      );
    } on HttpException {
      throw const CollegeException(
        'The college HTTP response could not be read.',
      );
    } finally {
      client.close(force: true);
    }
  }
}
