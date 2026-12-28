import 'dart:convert';
import 'dart:io';

import 't3_errors.dart';

const t3AndroidClientAppVersion = '0.5.10';

const _protocolVersion = 2;
const _protocolHeader = 'x-t3-orchestration-protocol';

final class T3EnvironmentDescriptor {
  const T3EnvironmentDescriptor({
    required this.environmentId,
    required this.label,
    required this.serverVersion,
    required this.orchestrationProtocolVersion,
    required this.os,
    required this.arch,
  });

  final String environmentId;
  final String label;
  final String serverVersion;
  final int? orchestrationProtocolVersion;
  final String os;
  final String arch;
}

final class T3AccessToken {
  const T3AccessToken({
    required this.accessToken,
    required this.tokenType,
    required this.expiresInSeconds,
    required this.scope,
    required this.issuedAt,
  });

  final String accessToken;
  final String tokenType;
  final int expiresInSeconds;
  final String scope;
  final DateTime issuedAt;
}

final class T3WebSocketTicket {
  const T3WebSocketTicket({required this.ticket, required this.expiresAt});

  final String ticket;
  final DateTime expiresAt;
}

final class T3HttpAuthClient {
  const T3HttpAuthClient();

  Future<T3EnvironmentDescriptor> fetchEnvironmentDescriptor(
    Uri httpBaseUrl,
  ) async {
    final json = await _request(
      'GET',
      httpBaseUrl.resolve('/.well-known/t3/environment'),
    );
    final version = json['orchestrationProtocolVersion'];
    if (json.containsKey('orchestrationProtocolVersion') &&
        (version is! int || version != _protocolVersion)) {
      throw T3ProtocolMismatchException(
        expectedVersion: _protocolVersion,
        actualVersion: version,
        message: 'Expected T3 orchestration protocol $_protocolVersion, '
            'received $version.',
      );
    }
    final platform = json['platform'];
    if (platform is! Map<String, Object?>) {
      throw _invalidResponse('Expected a T3 environment platform object.');
    }
    return T3EnvironmentDescriptor(
      environmentId: _requiredString(json, 'environmentId'),
      label: _requiredString(json, 'label'),
      serverVersion: _requiredString(json, 'serverVersion'),
      orchestrationProtocolVersion: version as int?,
      os: _requiredString(platform, 'os'),
      arch: _requiredString(platform, 'arch'),
    );
  }

  Future<T3AccessToken> exchangePairingCredential(
    Uri httpBaseUrl, {
    required String credential,
    String clientLabel = 'Android SSH T3',
  }) async {
    final json = await _request(
      'POST',
      httpBaseUrl.resolve('/oauth/token'),
      form: {
        'grant_type': 'urn:ietf:params:oauth:grant-type:token-exchange',
        'subject_token': credential,
        'subject_token_type':
            'urn:t3:params:oauth:token-type:environment-bootstrap',
        'requested_token_type': 'urn:ietf:params:oauth:token-type:access_token',
        'client_label': clientLabel,
        'client_device_type': 'mobile',
        'client_os': 'android',
      },
      authFailure: T3AuthFailureReason.tokenExchangeFailed,
    );
    final tokenType = json['token_type'];
    final expiresIn = json['expires_in'];
    final scope = json['scope'];
    if (tokenType != 'Bearer' ||
        expiresIn is! int ||
        expiresIn < 0 ||
        scope is! String) {
      throw _invalidResponse('Invalid T3 access token metadata.');
    }
    return T3AccessToken(
      accessToken: _requiredString(json, 'access_token'),
      tokenType: 'Bearer',
      expiresInSeconds: expiresIn,
      scope: scope,
      issuedAt: DateTime.now().toUtc(),
    );
  }

  Future<T3WebSocketTicket> issueRpcWebSocketTicket(
    Uri httpBaseUrl, {
    required String accessToken,
  }) async {
    final json = await _request(
      'POST',
      httpBaseUrl.resolve('/api/auth/websocket-ticket/rpc'),
      bearer: accessToken,
      authFailure: T3AuthFailureReason.ticketFailed,
    );
    final ticket = _requiredString(json, 'ticket');
    final expiresAt = DateTime.tryParse(_requiredString(json, 'expiresAt'));
    if (expiresAt == null) {
      throw _invalidResponse('Invalid T3 WebSocket ticket expiration.');
    }
    return T3WebSocketTicket(ticket: ticket, expiresAt: expiresAt);
  }

  Uri buildRpcWebSocketUri(
    Uri wsBaseUrl, {
    required String wsTicket,
    String clientAppVersion = t3AndroidClientAppVersion,
  }) =>
      wsBaseUrl.resolve('/ws').replace(queryParameters: {
        'wsTicket': wsTicket,
        'orchestrationProtocol': '$_protocolVersion',
        'frameParts': '1',
        'clientSurface': 'mobile',
        'clientDeviceType': 'phone',
        'clientOs': 'android',
        'connectionMethod': 'ssh',
        'clientAppVersion': clientAppVersion,
      });

  Future<Map<String, Object?>> fetchThreadHistoryPage(
    Uri httpBaseUrl, {
    required String accessToken,
    required String threadId,
    String? cursor,
  }) =>
      _request(
        'GET',
        httpBaseUrl.resolve('/').replace(
          pathSegments: [
            'api',
            'orchestration',
            'threads',
            threadId,
            'history'
          ],
          queryParameters: cursor == null ? null : {'cursor': cursor},
        ),
        bearer: accessToken,
        protocolHeader: true,
      );

  static Future<Map<String, Object?>> _request(
    String method,
    Uri uri, {
    Map<String, String>? form,
    String? bearer,
    bool protocolHeader = false,
    T3AuthFailureReason? authFailure,
  }) async {
    if (uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        uri.userInfo.isNotEmpty) {
      throw T3HttpException(
        uri: uri,
        message: 'T3 HTTP requests require an IPv4 loopback tunnel URL.',
      );
    }
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    final operation = '$method ${uri.path}';
    try {
      final request = await client.openUrl(method, uri);
      request.followRedirects = false;
      if (bearer != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      }
      if (protocolHeader) {
        request.headers.set(_protocolHeader, _protocolVersion);
      }
      if (form != null) {
        request.headers.set(
          HttpHeaders.contentTypeHeader,
          'application/x-www-form-urlencoded',
        );
        final body = Uri(queryParameters: form).query;
        request.contentLength = body.length;
        request.write(body);
      }
      final response = await request.close();
      final status = response.statusCode;
      if (status != HttpStatus.ok) {
        final message = 'T3 $operation returned HTTP $status.';
        if (authFailure != null) {
          throw T3AuthException(
            reason: authFailure == T3AuthFailureReason.ticketFailed &&
                    (status == HttpStatus.unauthorized ||
                        status == HttpStatus.forbidden)
                ? T3AuthFailureReason.unauthorized
                : authFailure,
            message: message,
            statusCode: status,
          );
        }
        throw T3HttpException(
          statusCode: status,
          uri: uri,
          message: message,
          body: await const Utf8Decoder(allowMalformed: true)
              .bind(response)
              .join(),
        );
      }
      final Object? json = jsonDecode(await utf8.decoder.bind(response).join());
      if (json is! Map<String, Object?>) {
        throw _invalidResponse('T3 $operation expected a JSON object.');
      }
      return json;
    } on FormatException {
      throw _invalidResponse('T3 $operation returned malformed JSON.');
    } on IOException catch (error) {
      final message = 'T3 $operation failed (${error.runtimeType}).';
      if (authFailure != null) {
        throw T3AuthException(reason: authFailure, message: message);
      }
      throw T3HttpException(uri: uri, message: message);
    } finally {
      client.close(force: true);
    }
  }

  static String _requiredString(Map<String, Object?> json, String field) {
    final value = json[field];
    if (value is! String || value.trim().isEmpty) {
      throw _invalidResponse('Missing or invalid T3 response field $field.');
    }
    return value;
  }

  static T3AuthException _invalidResponse(String message) => T3AuthException(
      reason: T3AuthFailureReason.invalidResponse, message: message);
}
