import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:venera/utils/translations.dart';

const String remoteNewerBackupPrefix = 'REMOTE_BACKUP_NEWER:';

const String _tlsMessage =
    'Secure connection (TLS/SSL) failed. Check the server certificate, system clock, proxy, or firewall.';
const String _connectTimeoutMessage =
    'Connection timed out. Check your network, server address, or proxy settings.';
const String _connectFailedMessage =
    'Failed to connect to the server. Check your network connection and server URL.';

final _stackFrameLine = RegExp(r'^#\d+\s');
final _urlCredentials = RegExp(r'://[^/@\s]+@');
final _statusCodePattern = RegExp(r'Invalid Status Code:?\s*(\d+)');
final _networkContextPattern = RegExp(
  r'dioexception|rhttp|socketexception|httpexception|invalid status code|connection |failed host lookup|failed to lookup|dns error|xmlparserexception|xmlexception|handshakeexception|tlsexception',
);

final _dnsPattern = RegExp(
  r'dns error|failed to lookup|failed host lookup|nodename nor servname|name or service not known|no address associated with hostname',
);
final _tlsPattern = RegExp(
  r'handshake|\bcertificate\b|\btls\b|\bssl\b|\bcert\b',
);
final _proxyPattern = RegExp(r'\bproxy\b');
final _invalidUrlPattern = RegExp(
  r'invalid url|unsupported scheme|relative url|builder error|invalid uri',
);
final _refusedPattern = RegExp(r'connection refused|\beconnrefused\b');
final _unreachablePattern = RegExp(
  r'network is unreachable|no route to host|host is unreachable|\benetunreach\b|\behostunreach\b',
);
final _interruptedPattern = RegExp(
  r'connection reset|broken pipe|connection aborted|connection closed|\beof\b',
);
final _timeoutPattern = RegExp(r'timed out|\btimeout\b');
final _xmlPattern = RegExp(r'xmlparserexception|xmlexception');

bool _translationsReady() {
  try {
    AppTranslation.translations;
    return true;
  } on Error catch (e) {
    if (e.toString().contains('has not been initialized')) return false;
    rethrow;
  }
}

/// Translates [key] with optional `@param` substitution, safely falling back to
/// English when [AppTranslation] has not been initialized (e.g. headless/tests).
String trUserError(String key, [Map<String, Object>? params]) {
  if (_translationsReady()) {
    return params == null ? key.tl : key.tlParams(params);
  }
  var text = key;
  if (params != null) {
    for (final entry in params.entries) {
      text = text.replaceFirst('@${entry.key}', entry.value.toString());
    }
  }
  return text;
}

String _compactRawDetail(Object? detail) {
  final raw = (detail ?? '').toString().trim();
  if (raw.isEmpty) return '';
  final lines = raw
      .split('\n')
      .map((line) => line.trim())
      .where(
        (line) =>
            line.isNotEmpty &&
            !_stackFrameLine.hasMatch(line) &&
            line != '<asynchronous suspension>',
      )
      .toList();
  final joined = lines.join('\n');
  if (joined.isEmpty) return '';
  final sanitized = joined.replaceAll(_urlCredentials, '://***@');
  if (sanitized.length <= 2000) return sanitized;
  return '${sanitized.substring(0, 1997)}...';
}

bool _isAlreadyFormatted(String raw) =>
    raw.contains('\n\nRaw error:') ||
    raw.contains('\n\n原始错误：') ||
    raw.contains('\n\n原始錯誤：');

String _withRawDetail(String summary, Object? detail) {
  final compact = _compactRawDetail(detail);
  if (compact.isEmpty) return summary;
  return '$summary\n\n${trUserError('Raw error: @detail', {'detail': compact})}';
}

String? _classifyNetworkDetail(String lowerDetail) {
  if (_dnsPattern.hasMatch(lowerDetail)) {
    return trUserError(
      'Domain name lookup failed (DNS). Check your network connection and server URL.',
    );
  }
  if (_tlsPattern.hasMatch(lowerDetail)) {
    return trUserError(_tlsMessage);
  }
  if (_proxyPattern.hasMatch(lowerDetail)) {
    return trUserError('Proxy connection failed. Check your proxy settings.');
  }
  if (_invalidUrlPattern.hasMatch(lowerDetail)) {
    return trUserError(
      'Invalid server URL. Make sure it starts with http:// or https://.',
    );
  }
  if (_refusedPattern.hasMatch(lowerDetail)) {
    return trUserError(
      'Connection refused. Check whether the server is running and the port is correct.',
    );
  }
  if (_unreachablePattern.hasMatch(lowerDetail)) {
    return trUserError(
      'Network is unreachable. Check your Wi-Fi, mobile data, or proxy settings.',
    );
  }
  if (_interruptedPattern.hasMatch(lowerDetail)) {
    return trUserError(
      'Connection was interrupted. Check your network or proxy stability.',
    );
  }
  if (_timeoutPattern.hasMatch(lowerDetail)) {
    return trUserError(_connectTimeoutMessage);
  }
  if (_xmlPattern.hasMatch(lowerDetail)) {
    return trUserError(
      'Server returned an invalid response (not XML). Check whether the endpoint URL is valid.',
    );
  }
  return null;
}

String _formatHttpStatusCode(int? statusCode) {
  switch (statusCode) {
    case 400:
      return trUserError('Request was rejected as invalid (HTTP 400).');
    case 401:
      return trUserError(
        'Authentication failed (HTTP 401). Check your account, password, or login status.',
      );
    case 403:
      return trUserError(
        'Access denied (HTTP 403). Check permissions, verification, or server restrictions.',
      );
    case 404:
      return trUserError(
        'Resource not found (HTTP 404). Check the URL path or whether the item still exists.',
      );
    case 405:
      return trUserError(
        'Request method not allowed (HTTP 405). Check whether the endpoint URL is valid.',
      );
    case 409:
      return trUserError(
        'Resource conflict (HTTP 409). Make sure the target directory or state is valid.',
      );
    case 412:
      return trUserError(
        'Precondition failed (HTTP 412). The remote resource changed; try again.',
      );
    case 413:
      return trUserError(
        'Request or file is too large for the server (HTTP 413).',
      );
    case 423:
      return trUserError('Resource is locked (HTTP 423). Try again later.');
    case 429:
      return trUserError('Too many requests (HTTP 429). Please wait and try again.');
    default:
      if (statusCode != null && statusCode >= 500) {
        return trUserError(
          'Server error (HTTP @code). Please try again later.',
          {'code': '$statusCode'},
        );
      }
      if (statusCode != null) {
        return trUserError('Server returned HTTP @code.', {'code': '$statusCode'});
      }
      return trUserError('Server returned an invalid response.');
  }
}

Object _dioRawDetail(DioException error) {
  final parts = <String>[];
  if (error.error != null) {
    parts.add(error.error.toString());
  }
  final msg = error.message?.trim() ?? '';
  if (msg.isNotEmpty && !parts.contains(msg)) {
    parts.add(msg);
  }
  final code = error.response?.statusCode;
  final statusMsg = error.response?.statusMessage?.trim() ?? '';
  if (parts.isEmpty) {
    if (code != null) {
      return statusMsg.isEmpty ? 'HTTP $code' : 'HTTP $code $statusMsg';
    }
    return error.toString();
  }
  return parts.join('\n');
}

/// Formats WebDAV, network, and general runtime errors as a brief localized
/// explanation followed by the sanitized original error text.
String formatUserError(Object error) {
  final rawText = error.toString();
  // Preserve structured prefixes required by interactive UI flows.
  if (rawText.startsWith(remoteNewerBackupPrefix) ||
      rawText.startsWith('CloudflareException:')) {
    return rawText;
  }
  if (_isAlreadyFormatted(rawText)) {
    return rawText;
  }
  if (error is String) {
    if (error == 'Invalid WebDAV configuration') {
      return _withRawDetail(
        trUserError(
          'Invalid WebDAV configuration. Check the server URL, username, and password.',
        ),
        error,
      );
    }
    if (error == 'No data file found') {
      return _withRawDetail(
        trUserError('No backup file (.venera) found on the WebDAV server.'),
        error,
      );
    }
  }
  if (error is DioException) {
    final raw = _dioRawDetail(error);
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
        return _withRawDetail(trUserError(_connectTimeoutMessage), raw);
      case DioExceptionType.sendTimeout:
        return _withRawDetail(
          trUserError(
            'Upload timed out. The data may be large or the network is slow.',
          ),
          raw,
        );
      case DioExceptionType.receiveTimeout:
        return _withRawDetail(
          trUserError(
            'Response timed out. The server took too long to respond.',
          ),
          raw,
        );
      case DioExceptionType.cancel:
        return _withRawDetail(trUserError('Request was cancelled.'), raw);
      case DioExceptionType.badCertificate:
        return _withRawDetail(trUserError(_tlsMessage), raw);
      case DioExceptionType.badResponse:
        return _withRawDetail(
          _formatHttpStatusCode(error.response?.statusCode),
          raw,
        );
      case DioExceptionType.connectionError:
      case DioExceptionType.unknown:
        final lower = '${error.error ?? ''} ${error.message ?? ''}'
            .toLowerCase();
        final classified = _classifyNetworkDetail(lower);
        if (classified != null) {
          return _withRawDetail(classified, raw);
        }
        if (error.type == DioExceptionType.connectionError) {
          return _withRawDetail(trUserError(_connectFailedMessage), raw);
        }
        return _withRawDetail(trUserError('Request failed.'), raw);
    }
  }
  if (error is SocketException) {
    final classified = _classifyNetworkDetail(
      '${error.message} ${error.osError?.message ?? ''}'.toLowerCase(),
    );
    return _withRawDetail(
      classified ?? trUserError(_connectFailedMessage),
      error.toString(),
    );
  }
  if (error is TimeoutException) {
    return _withRawDetail(
      trUserError('Operation timed out. Please try again later.'),
      error.toString(),
    );
  }
  if (error is HandshakeException || error is TlsException) {
    return _withRawDetail(trUserError(_tlsMessage), error.toString());
  }
  if (error is FormatException) {
    return _withRawDetail(
      trUserError('Invalid URL or corrupted data format.'),
      error.toString(),
    );
  }
  if (error is FileSystemException) {
    return _withRawDetail(
      trUserError('Failed to read or write local file.'),
      error.toString(),
    );
  }
  final lower = rawText.toLowerCase();
  if (lower.contains('archiveexception')) {
    return _withRawDetail(
      trUserError('Archive or backup file is corrupted or incomplete.'),
      rawText,
    );
  }
  final statusMatch = _statusCodePattern.firstMatch(rawText);
  if (statusMatch != null) {
    final code = int.tryParse(statusMatch.group(1)!);
    return _withRawDetail(_formatHttpStatusCode(code), rawText);
  }
  if (_networkContextPattern.hasMatch(lower)) {
    final classified = _classifyNetworkDetail(lower);
    if (classified != null) {
      return _withRawDetail(classified, rawText);
    }
  }
  return rawText;
}
