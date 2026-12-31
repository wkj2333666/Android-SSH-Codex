import 'dart:convert';
import 'dart:io';

import 'package:android_ssh_codex/src/t3/transport/t3_errors.dart';
import 'package:android_ssh_codex/src/t3/transport/t3_http_auth_client.dart';
import 'package:flutter_test/flutter_test.dart';

const _environment = {
  'environmentId': 'uuid',
  'label': 'wkj-pi',
  'platform': {'os': 'linux', 'arch': 'arm64'},
  'serverVersion': '0.1.13',
  'orchestrationProtocolVersion': 2,
  'capabilities': {},
};

const _token = {
  'access_token': 'access-token',
  'issued_token_type': 'urn:ietf:params:oauth:token-type:access_token',
  'token_type': 'Bearer',
  'expires_in': 3600,
  'scope': 'orchestration:read orchestration:operate',
};

Matcher _authFailure(T3AuthFailureReason reason, [int? status]) =>
    isA<T3AuthException>()
        .having((error) => error.reason, 'reason', reason)
        .having((error) => error.statusCode, 'status code', status);

void main() {
  const client = T3HttpAuthClient();
  late HttpServer server;
  late Uri base;
  late List<Uri> requests;
  late Future<void> Function(HttpRequest) handle;

  setUp(() async {
    requests = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
    server.listen((request) async {
      requests.add(request.uri);
      try {
        await handle(request);
      } finally {
        await request.response.close();
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  test('fetches the pre-auth v2 environment descriptor', () async {
    handle = (request) async {
      expect(request.method, 'GET');
      expect(request.uri.path, '/.well-known/t3/environment');
      expect(request.headers.value(HttpHeaders.authorizationHeader), isNull);
      request.response.write(jsonEncode(_environment));
    };

    final env = await client.fetchEnvironmentDescriptor(base);
    expect(env.environmentId, 'uuid');
    expect(env.label, 'wkj-pi');
    expect(env.serverVersion, '0.1.13');
    expect(env.orchestrationProtocolVersion, 2);
    expect(env.os, 'linux');
    expect(env.arch, 'arm64');
  });

  test('accepts a descriptor without a protocol declaration', () async {
    handle = (request) async {
      final json = Map.of(_environment)..remove('orchestrationProtocolVersion');
      request.response.write(jsonEncode(json));
    };

    final descriptor = await client.fetchEnvironmentDescriptor(base);
    expect(descriptor.orchestrationProtocolVersion, isNull);
  });

  for (final version in [1, '2', null]) {
    test('reports protocol mismatch for declaration $version', () async {
      handle = (request) async {
        request.response.write(jsonEncode({
          ..._environment,
          'orchestrationProtocolVersion': version,
        }));
      };

      await expectLater(
        client.fetchEnvironmentDescriptor(base),
        throwsA(isA<T3ProtocolMismatchException>()
            .having((error) => error.expectedVersion, 'expected version', 2)
            .having((error) => error.actualVersion, 'actual version', version)),
      );
    });
  }

  test('exchanges the credential using the exact URL-encoded form', () async {
    const credential = 'pair +&=用户';
    handle = (request) async {
      expect(request.method, 'POST');
      expect(request.uri.path, '/oauth/token');
      expect(request.headers.value(HttpHeaders.contentTypeHeader),
          'application/x-www-form-urlencoded');
      final body = await utf8.decoder.bind(request).join();
      expect(Uri.splitQueryString(body), {
        'grant_type': 'urn:ietf:params:oauth:grant-type:token-exchange',
        'subject_token': credential,
        'subject_token_type':
            'urn:t3:params:oauth:token-type:environment-bootstrap',
        'requested_token_type': 'urn:ietf:params:oauth:token-type:access_token',
        'client_label': 'Android SSH T3',
        'client_device_type': 'mobile',
        'client_os': 'android',
      });
      request.response.write(jsonEncode(_token));
    };

    final before = DateTime.now().toUtc();
    final token =
        await client.exchangePairingCredential(base, credential: credential);
    expect(token.accessToken, 'access-token');
    expect(token.tokenType, 'Bearer');
    expect(token.expiresInSeconds, 3600);
    expect(token.scope, 'orchestration:read orchestration:operate');
    expect(token.issuedAt.isUtc, isTrue);
    expect(token.issuedAt.isBefore(before), isFalse);
    expect(token.issuedAt.isAfter(DateTime.now().toUtc()), isFalse);
  });

  test('reports OAuth rejection without printing the response body', () async {
    handle = (request) async {
      expect(
          Uri.splitQueryString(
              await utf8.decoder.bind(request).join())['client_label'],
          'My phone');
      request.response
        ..statusCode = 400
        ..write('credential-echo');
    };

    await expectLater(
      client.exchangePairingCredential(
        base,
        credential: 'credential-echo',
        clientLabel: 'My phone',
      ),
      throwsA(allOf(
        _authFailure(T3AuthFailureReason.tokenExchangeFailed, 400),
        predicate<T3AuthException>(
            (error) => !error.toString().contains('credential-echo')),
      )),
    );
  });

  for (final body in [
    '{',
    '[]',
    jsonEncode(Map.of(_token)..remove('access_token')),
    jsonEncode({..._token, 'expires_in': '3600'}),
  ]) {
    test('rejects malformed or incomplete token JSON ($body)', () async {
      handle = (request) async {
        await request.drain<void>();
        request.response.write(body);
      };

      await expectLater(
        client.exchangePairingCredential(base, credential: 'pairing'),
        throwsA(_authFailure(T3AuthFailureReason.invalidResponse)),
      );
    });
  }

  test('mints an RPC ticket using the bearer session', () async {
    handle = (request) async {
      expect(request.method, 'POST');
      expect(request.uri.path, '/api/auth/websocket-ticket/rpc');
      expect(request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer access-token');
      request.response.write(jsonEncode({
        'ticket': 'rpc-ticket',
        'expiresAt': '2026-12-02T07:45:00.000Z',
      }));
    };

    final ticket = await client.issueRpcWebSocketTicket(
      base,
      accessToken: 'access-token',
    );
    expect(ticket.ticket, 'rpc-ticket');
    expect(ticket.expiresAt, DateTime.utc(2026, 12, 2, 7, 45));
    expect(requests, hasLength(1));
  });

  for (final status in [401, 403, 404, 307]) {
    test('RPC ticket HTTP $status fails after exactly one request', () async {
      handle = (request) async {
        request.response
          ..statusCode = status
          ..headers
              .set(HttpHeaders.locationHeader, '/api/auth/websocket-ticket');
      };

      await expectLater(
        client.issueRpcWebSocketTicket(base, accessToken: 'access-token'),
        throwsA(_authFailure(
          status == 401 || status == 403
              ? T3AuthFailureReason.unauthorized
              : T3AuthFailureReason.ticketFailed,
          status,
        )),
      );
      expect(
          requests.map((uri) => uri.path), ['/api/auth/websocket-ticket/rpc']);
    });
  }

  test('rejects a malformed ticket expiration', () async {
    handle = (request) async {
      request.response.write('{"ticket":"rpc-ticket","expiresAt":"tomorrow"}');
    };

    await expectLater(
      client.issueRpcWebSocketTicket(base, accessToken: 'access-token'),
      throwsA(_authFailure(T3AuthFailureReason.invalidResponse)),
    );
  });

  test('builds the v2 SSH WebSocket URL and encodes the ticket', () {
    final uri = client.buildRpcWebSocketUri(
      base.replace(scheme: 'ws'),
      wsTicket: 'ticket +/=',
      clientAppVersion: '1.2.3+test',
    );
    expect(uri.scheme, 'ws');
    expect(uri.host, '127.0.0.1');
    expect(uri.port, base.port);
    expect(uri.path, '/ws');
    expect(uri.queryParameters, {
      'wsTicket': 'ticket +/=',
      'orchestrationProtocol': '2',
      'frameParts': '1',
      'clientSurface': 'mobile',
      'clientDeviceType': 'phone',
      'clientOs': 'android',
      'connectionMethod': 'ssh',
      'clientAppVersion': '1.2.3+test',
    });
  });

  test('defaults the WebSocket URL to the Android app version', () {
    final uri = client.buildRpcWebSocketUri(
      base.replace(scheme: 'ws'),
      wsTicket: 'rpc-ticket',
    );

    expect(t3AndroidClientAppVersion, '0.5.12');
    expect(uri.queryParameters['clientAppVersion'], t3AndroidClientAppVersion);
  });

  test('sends an encoded history URL and the protocol and bearer headers',
      () async {
    const threadId = 'thread/with+%?中';
    const cursor = 'opaque +/=&';
    const page = {
      'snapshotSequence': 42,
      'items': [],
      'nextCursor': null,
      'hasMoreHistory': false,
    };
    handle = (request) async {
      expect(request.method, 'GET');
      expect(request.uri.pathSegments,
          ['api', 'orchestration', 'threads', threadId, 'history']);
      expect(request.headers.value('x-t3-orchestration-protocol'), '2');
      expect(request.headers.value(HttpHeaders.authorizationHeader),
          'Bearer access-token');
      request.response.write(jsonEncode(page));
    };

    expect(
      await client.fetchThreadHistoryPage(
        base,
        accessToken: 'access-token',
        threadId: threadId,
        cursor: cursor,
      ),
      page,
    );
    await client.fetchThreadHistoryPage(
      base,
      accessToken: 'access-token',
      threadId: threadId,
    );
    expect(requests[0].queryParameters, {'cursor': cursor});
    expect(requests[1].hasQuery, isFalse);
  });

  test('history HTTP errors retain status, request URI and response body',
      () async {
    handle = (request) async {
      request.response
        ..statusCode = 503
        ..write('unavailable');
    };

    await expectLater(
      client.fetchThreadHistoryPage(
        base,
        accessToken: 'access-token',
        threadId: 'thread',
      ),
      throwsA(isA<T3HttpException>()
          .having((error) => error.statusCode, 'status', 503)
          .having((error) => error.uri.path, 'path',
              '/api/orchestration/threads/thread/history')
          .having((error) => error.body, 'body', 'unavailable')),
    );
  });
}
