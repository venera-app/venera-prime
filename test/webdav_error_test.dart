import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:venera/network/app_dio.dart';
import 'package:venera/network/cloudflare.dart';
import 'package:venera/utils/data_sync.dart';
import 'package:venera/utils/error_message.dart';
import 'package:venera/utils/io.dart';

DioException _dioError(
  DioExceptionType type, {
  Object? error,
  String? message,
  int? statusCode,
  String? statusMessage,
}) {
  final options = RequestOptions(path: 'https://api.example.com/resource');
  return DioException(
    requestOptions: options,
    type: type,
    error: error,
    message: message,
    response: statusCode == null
        ? null
        : Response(
            requestOptions: options,
            statusCode: statusCode,
            statusMessage: statusMessage,
          ),
  );
}

void main() {
  test('preserves interactive prefixes and prevents double wrapping', () {
    const newer = '${DataSync.remoteNewerPrefix}v10 > local v9';
    expect(formatUserError(newer), newer);

    final cfe = CloudflareException('https://example.com/challenge');
    expect(formatUserError(cfe), cfe.toString());
    expect(
      formatUserError('CloudflareException: https://example.com/a'),
      'CloudflareException: https://example.com/a',
    );

    final once = formatUserError(
      _dioError(DioExceptionType.badResponse, statusCode: 401),
    );
    expect(formatUserError(once), once);
  });

  test('formats sentinel errors and AppDio status strings with raw text', () {
    final invalid = formatUserError('Invalid WebDAV configuration');
    expect(invalid, contains('Invalid WebDAV configuration'));
    expect(invalid, contains('Raw error: Invalid WebDAV configuration'));

    final missing = formatUserError('No data file found');
    expect(missing, contains('No backup file (.venera) found'));
    expect(missing, contains('Raw error: No data file found'));

    final status404 = formatUserError(
      'Invalid Status Code: 404. Not found.',
    );
    expect(status404, contains('Resource not found (HTTP 404)'));
    expect(status404, contains('Raw error: Invalid Status Code: 404. Not found.'));

    final status403 = formatUserError(
      'Invalid Status Code: 403. No permission to access the resource.',
    );
    expect(status403, contains('Access denied (HTTP 403)'));
    expect(status403, contains('Raw error: Invalid Status Code: 403.'));

    final status400NoColon = formatUserError(
      'Invalid Status Code 400: Bad Request',
    );
    expect(status400NoColon, contains('HTTP 400'));
    expect(
      status400NoColon,
      contains('Raw error: Invalid Status Code 400: Bad Request'),
    );
  });

  test('formats DioExceptionType cases and always retains raw error', () {
    final conn = formatUserError(
      _dioError(DioExceptionType.connectionTimeout, message: 'connect 15s'),
    );
    expect(conn, contains('Connection timed out'));
    expect(conn, contains('Raw error: connect 15s'));

    final send = formatUserError(
      _dioError(DioExceptionType.sendTimeout, message: 'send 60s'),
    );
    expect(send, contains('Upload timed out'));
    expect(send, contains('Raw error: send 60s'));

    final recv = formatUserError(
      _dioError(DioExceptionType.receiveTimeout, message: 'recv 60s'),
    );
    expect(recv, contains('Response timed out'));
    expect(recv, contains('Raw error: recv 60s'));

    final cancel = formatUserError(
      _dioError(DioExceptionType.cancel, message: 'user aborted'),
    );
    expect(cancel, contains('Request was cancelled'));
    expect(cancel, contains('Raw error: user aborted'));

    final cert = formatUserError(
      _dioError(DioExceptionType.badCertificate, message: 'expired cert'),
    );
    expect(cert, contains('TLS/SSL'));
    expect(cert, contains('Raw error: expired cert'));
  });

  test('formats HTTP status codes and includes raw status text', () {
    final expected = <int, String>{
      400: 'HTTP 400',
      401: 'Authentication failed (HTTP 401)',
      403: 'Access denied (HTTP 403)',
      404: 'Resource not found (HTTP 404)',
      405: 'method not allowed (HTTP 405)',
      409: 'conflict (HTTP 409)',
      412: 'Precondition failed (HTTP 412)',
      413: 'too large for the server (HTTP 413)',
      423: 'locked (HTTP 423)',
      429: 'Too many requests (HTTP 429)',
      502: 'Server error (HTTP 502)',
      418: 'Server returned HTTP 418',
    };
    expected.forEach((code, needle) {
      final result = formatUserError(
        _dioError(
          DioExceptionType.badResponse,
          statusCode: code,
          statusMessage: 'Status-$code',
        ),
      );
      expect(result, contains(needle));
      expect(result, contains('Raw error: HTTP $code Status-$code'));
    });
  });

  test('classifies Rhttp/network causes, redacts credentials, avoids false positives', () {
    final dns = formatUserError(
      _dioError(
        DioExceptionType.unknown,
        error:
            '[RhttpConnectionException] Connection error. URL: https://user:secret@dav.example.com/ (dns error: failed to lookup address information: No address associated with hostname)\n#0 DioMixin.fetch (package:dio/src/dio_mixin.dart:523:7)\n<asynchronous suspension>',
      ),
    );
    expect(dns, contains('DNS'));
    expect(dns, contains('Raw error:'));
    expect(dns, contains('https://***@dav.example.com/'));
    expect(dns, isNot(contains('secret')));
    expect(dns, isNot(contains('#0 DioMixin.fetch')));

    // Plain non-network errors must NOT be misclassified as TLS/EOF/proxy/timeout.
    expect(
      formatUserError('a certain field is missing'),
      'a certain field is missing',
    );
    expect(
      formatUserError('TypeError: typeof value is undefined'),
      'TypeError: typeof value is undefined',
    );
    expect(
      formatUserError('Custom proxy setting note'),
      'Custom proxy setting note',
    );
    expect(
      formatUserError('Script timeout config value'),
      'Script timeout config value',
    );

    expect(
      formatUserError(
        _dioError(
          DioExceptionType.unknown,
          error: 'Connection terminated during handshake',
        ),
      ),
      contains('TLS/SSL'),
    );
    expect(
      formatUserError(
        _dioError(
          DioExceptionType.connectionError,
          error: 'Connection refused (os error 111)',
        ),
      ),
      contains('Connection refused'),
    );
    expect(
      formatUserError(
        _dioError(DioExceptionType.unknown, error: 'Network is unreachable'),
      ),
      contains('Network is unreachable'),
    );
    expect(
      formatUserError(
        _dioError(DioExceptionType.unknown, error: 'Connection reset by peer'),
      ),
      contains('interrupted'),
    );
    expect(
      formatUserError(
        _dioError(DioExceptionType.unknown, error: 'proxy auth required'),
      ),
      contains('Proxy connection failed'),
    );
    expect(
      formatUserError(
        _dioError(
          DioExceptionType.unknown,
          error: 'XmlParserException: Expected root element',
        ),
      ),
      contains('not XML'),
    );
    expect(
      formatUserError(
        _dioError(DioExceptionType.unknown, error: 'builder error: invalid url'),
      ),
      contains('Invalid server URL'),
    );
  });

  test('formats non-Dio exceptions and preserves long raw details up to 2000 chars', () {
    final sock = formatUserError(
      const SocketException('Failed host lookup: example'),
    );
    expect(sock, contains('DNS'));
    expect(sock, contains('Raw error: SocketException: Failed host lookup'));

    expect(formatUserError(TimeoutException('slow')), contains('Operation timed out'));
    expect(formatUserError(const HandshakeException('bad cert')), contains('TLS/SSL'));
    expect(
      formatUserError(const FormatException('Unexpected character')),
      contains('corrupted data format'),
    );
    expect(
      formatUserError(const FileSystemException('Permission denied')),
      contains('local file'),
    );
    expect(
      formatUserError('ArchiveException: Invalid zip header'),
      contains('corrupted or incomplete'),
    );

    final medium = 'm' * 600;
    final mediumResult = formatUserError(
      _dioError(DioExceptionType.unknown, error: medium),
    );
    expect(mediumResult, contains(medium));

    final huge = formatUserError(
      _dioError(DioExceptionType.unknown, error: 'x' * 2500),
    );
    expect(huge, contains('Raw error:'));
    expect(huge, contains('...'));
    expect(huge.length, lessThan(2100));
  });
}
