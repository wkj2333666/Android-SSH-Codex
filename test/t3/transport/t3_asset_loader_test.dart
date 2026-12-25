import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:android_ssh_codex/src/t3/transport/t3_asset_loader.dart';
import 'package:flutter_test/flutter_test.dart';

const _assetPath = '/api/assets/signed_token.part-2/preview%20image.png';
const _imageBytes = [0, 137, 255, 10, 128];

TypeMatcher<T3AssetLoadException> _failure(
  T3AssetLoadFailureReason reason, {
  int? statusCode,
}) =>
    isA<T3AssetLoadException>()
        .having((error) => error.reason, 'reason', reason)
        .having((error) => error.statusCode, 'statusCode', statusCode);

final class _StreamingClient extends Fake implements HttpClient {
  _StreamingClient(this.response);

  final HttpClientResponse response;
  late Uri requestedUrl;
  bool forceClosed = false;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    requestedUrl = url;
    return _StreamingRequest(response);
  }

  @override
  void close({bool force = false}) => forceClosed = force;
}

final class _StreamingRequest extends Fake implements HttpClientRequest {
  _StreamingRequest(this.response);

  final HttpClientResponse response;

  @override
  final HttpHeaders headers = _RequestHeaders();

  @override
  bool followRedirects = true;

  @override
  Future<HttpClientResponse> close() async => response;
}

final class _RequestHeaders extends Fake implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}
}

final class _StreamingResponse extends Fake implements HttpClientResponse {
  _StreamingResponse(this.body, {this.contentLength = -1});

  final Stream<List<int>> body;

  @override
  final int contentLength;

  @override
  int get statusCode => HttpStatus.ok;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      body.listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );
}

void main() {
  late HttpServer server;
  late Uri base;
  late T3AssetLoader loader;
  late Future<void> Function(HttpResponse) respond;
  late List<({String method, String path, String? authorization})> requests;
  late List<Map<String, Object?>> mints;

  Future<void> sendImage(HttpResponse response) async {
    response.contentLength = _imageBytes.length;
    response.add(_imageBytes);
    await response.close();
  }

  setUp(() async {
    loader = T3AssetLoader();
    respond = sendImage;
    requests = [];
    mints = [];
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
    server.listen((request) async {
      requests.add((
        method: request.method,
        path: request.uri.toString(),
        authorization: request.headers.value(HttpHeaders.authorizationHeader),
      ));
      await respond(request.response);
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  Future<Uint8List> load({
    Uri? url,
    String token = 'test-token',
    String id = 'attachment-1',
    String? fileName,
    String? mimeType,
    Map<String, Object?> slot = const {'relativeUrl': _assetPath},
    Completer<void>? mintGate,
  }) =>
      loader.loadAttachmentImage(
        httpBaseUrl: url ?? base,
        accessToken: token,
        attachmentId: id,
        fileName: fileName,
        mimeType: mimeType,
        createAssetUrl: (payload) async {
          mints.add(payload);
          if (mintGate != null) {
            await mintGate.future;
          }
          return slot;
        },
      );

  test(
    'mints an inline URL and fetches its bytes with bearer authentication',
    () async {
      loader = T3AssetLoader(maxBytes: _imageBytes.length);
      final bytes = await load(
        url: base.replace(path: '/base/path'),
        fileName: '  preview image.png ',
        mimeType: ' image/png\t',
      );

      expect(bytes, _imageBytes);
      expect(mints, [
        {
          'resource': {
            '_tag': 'attachment',
            'attachmentId': 'attachment-1',
            'fileName': 'preview image.png',
            'mimeType': 'image/png',
            'disposition': 'inline',
          },
        },
      ]);
      expect(requests, [
        (method: 'GET', path: _assetPath, authorization: 'Bearer test-token'),
      ]);
    },
  );

  test(
    'refreshes cache hits, evicts the oldest, and clears cached bytes',
    () async {
      loader = T3AssetLoader(maxCacheEntries: 2);
      final first = await load(id: 'one', fileName: ' ', mimeType: '\t');
      expect(mints.single, {
        'resource': {
          '_tag': 'attachment',
          'attachmentId': 'one',
          'disposition': 'inline',
        },
      });
      final second = await load(id: 'two');
      expect(await load(id: 'one', fileName: 'renamed.png'), same(first));
      await load(id: 'three');
      expect(await load(id: 'one'), same(first));
      expect(requests, hasLength(3));
      final reloadedSecond = await load(id: 'two');
      expect(reloadedSecond, isNot(same(second)));
      expect(requests, hasLength(4));

      loader.clearCache();
      expect(await load(id: 'one'), isNot(same(first)));
      expect(mints, hasLength(5));
      expect(requests, hasLength(5));
    },
  );

  test(
    'keeps different tunnel authorities in separate cache entries',
    () async {
      final first = await load();
      final localhost = base.replace(host: 'localhost');
      final second = await load(url: localhost);
      expect(second, _imageBytes);
      expect(second, isNot(same(first)));
      expect(await load(url: localhost), same(second));
      expect(await load(), same(first));
      expect(mints, hasLength(2));
      expect(requests, hasLength(2));
    },
  );

  test(
    'preserves the IPv6 loopback origin and closes the injected client',
    () async {
      final client = _StreamingClient(
        _StreamingResponse(Stream.value(_imageBytes)),
      );
      loader = T3AssetLoader(httpClientFactory: () => client);
      final ipv6 = Uri.parse('http://[::1]:12345');

      expect(await load(url: ipv6), _imageBytes);
      expect(client.requestedUrl, Uri.parse('$ipv6$_assetPath'));
      expect(client.forceClosed, isTrue);
    },
  );

  test(
    'disables caching at zero capacity while sharing in-flight work',
    () async {
      loader = T3AssetLoader(maxCacheEntries: 0);
      final mintGate = Completer<void>();
      final first = load(mintGate: mintGate);
      final concurrent = load(mintGate: mintGate);
      mintGate.complete();

      final bytes = await first;
      expect(await concurrent, same(bytes));
      expect(mints, hasLength(1));
      expect(requests, hasLength(1));
      expect(await load(), isNot(same(bytes)));
      expect(mints, hasLength(2));
      expect(requests, hasLength(2));
    },
  );

  test(
    'clearing during a download starts a fresh load and only caches its bytes',
    () async {
      final requestStarted = Completer<void>();
      final releaseResponse = Completer<void>();
      respond = (response) async {
        requestStarted.complete();
        await releaseResponse.future;
        await sendImage(response);
      };

      final pending = load();
      await requestStarted.future;
      loader.clearCache();
      final mintGate = Completer<void>();
      final reloading = load(mintGate: mintGate);
      releaseResponse.complete();
      final bytes = await pending;
      expect(mints, hasLength(2));
      expect(requests, hasLength(1));

      respond = sendImage;
      final concurrent = load(mintGate: mintGate);
      mintGate.complete();
      final reloaded = await reloading;
      expect(reloaded, isNot(same(bytes)));
      expect(await concurrent, same(reloaded));
      expect(await load(), same(reloaded));
      expect(mints, hasLength(2));
      expect(requests, hasLength(2));
    },
  );

  test('shares a concurrent failure and mints a fresh URL on retry', () async {
    respond = (response) async {
      response.statusCode = HttpStatus.unauthorized;
      await response.close();
    };
    final mintGate = Completer<void>();
    final matcher = throwsA(
      _failure(
        T3AssetLoadFailureReason.httpError,
        statusCode: HttpStatus.unauthorized,
      ),
    );
    final failures = [
      expectLater(load(mintGate: mintGate), matcher),
      expectLater(load(mintGate: mintGate), matcher),
    ];
    mintGate.complete();
    await Future.wait(failures);
    expect(mints, hasLength(1));
    expect(requests, hasLength(1));

    respond = sendImage;
    final retried = await load();
    expect(retried, _imageBytes);
    expect(await load(), same(retried));
    expect(mints, hasLength(2));
    expect(requests, hasLength(2));
  });

  test('rejects invalid size and cache limits', () {
    expect(() => T3AssetLoader(maxBytes: 0), throwsRangeError);
    expect(() => T3AssetLoader(maxBytes: -1), throwsRangeError);
    expect(() => T3AssetLoader(maxCacheEntries: -1), throwsRangeError);
  });

  test('rejects invalid input before checking the cache or minting', () async {
    await load();
    final invalid = throwsA(_failure(T3AssetLoadFailureReason.invalidInput));
    for (final url in [
      'http://192.0.2.1:12345',
      'http://localhost.example:12345',
      'https://127.0.0.1:12345',
      '/api/assets/token/preview.png',
    ]) {
      await expectLater(load(url: Uri.parse(url)), invalid);
    }
    for (final value in ['', ' \t']) {
      await expectLater(load(token: value), invalid);
      await expectLater(load(id: value), invalid);
    }
    expect(mints, hasLength(1));
    expect(requests, hasLength(1));
  });

  test(
    'rejects malformed and traversal URLs before contacting the tunnel',
    () async {
      for (final relativeUrl in [
        null,
        1,
        '../',
        'https://evil.test$_assetPath',
        '//evil.test$_assetPath',
        '/api/assets/./foo',
        '/api/assets/../foo',
        '/api/assets/tok/../foo',
        '/api/assets/tok/%2e',
        '/api/assets/tok/%2e%2e',
        '/api/assets/tok/.%2E',
        '$_assetPath?query=1',
        '$_assetPath#fragment',
        '$_assetPath\\extra',
        '$_assetPath\n',
        _assetPath + 'x' * (16385 - _assetPath.length),
      ]) {
        await expectLater(
          load(slot: {'relativeUrl': relativeUrl}),
          throwsA(_failure(T3AssetLoadFailureReason.invalidUrl)),
          reason: 'relativeUrl length and syntax must match the asset contract',
        );
      }
      expect(requests, isEmpty);
    },
  );

  test('reports HTTP 404 after a single request', () async {
    respond = (response) async {
      response.statusCode = HttpStatus.notFound;
      await response.close();
    };
    await expectLater(
      load(),
      throwsA(
        _failure(
          T3AssetLoadFailureReason.httpError,
          statusCode: HttpStatus.notFound,
        ),
      ),
    );
    expect(requests, hasLength(1));
  });

  test(
    'reports HTTP 302 without requesting the redirect destination',
    () async {
      respond = (response) async {
        if (requests.last.path == '/redirected') {
          await sendImage(response);
          return;
        }
        await response.redirect(
          Uri.parse('/redirected'),
          status: HttpStatus.found,
        );
      };
      await expectLater(
        load(),
        throwsA(
          _failure(
            T3AssetLoadFailureReason.httpError,
            statusCode: HttpStatus.found,
          ),
        ),
      );
      expect(requests.map((request) => request.path), [_assetPath]);
    },
  );

  test('rejects an oversized content length before reading the body', () async {
    var listened = false;
    final body = Stream<List<int>>.multi((controller) {
      listened = true;
      controller.closeSync();
    });
    final client = _StreamingClient(_StreamingResponse(body, contentLength: 4));
    loader = T3AssetLoader(maxBytes: 3, httpClientFactory: () => client);

    await expectLater(
      load(),
      throwsA(_failure(T3AssetLoadFailureReason.tooLarge)),
    );
    expect(listened, isFalse);
    expect(client.forceClosed, isTrue);
  });

  test('loads a chunked response within the byte limit', () async {
    loader = T3AssetLoader(maxBytes: _imageBytes.length);
    respond = (response) async {
      response.headers.chunkedTransferEncoding = true;
      response.add(_imageBytes);
      await response.close();
    };

    expect(await load(), _imageBytes);
    expect(requests, hasLength(1));
  });

  test('aborts a chunked download once it exceeds the byte limit', () async {
    loader = T3AssetLoader(maxBytes: 3);
    respond = (response) async {
      response.bufferOutput = false;
      response.headers.chunkedTransferEncoding = true;
      response.add([1, 2]);
      response.add([3, 4]);
      await response.close();
    };

    await expectLater(
      load(),
      throwsA(_failure(T3AssetLoadFailureReason.tooLarge)),
    );
    expect(requests, hasLength(1));
  });

  test('rejects a successful response with an empty body', () async {
    respond = (response) async {
      response.contentLength = 0;
      await response.close();
    };
    await expectLater(
      load(),
      throwsA(_failure(T3AssetLoadFailureReason.emptyPayload)),
    );
  });

  test('retains the original cause when minting the asset URL fails', () async {
    final cause = StateError('RPC failed');
    final result = loader.loadAttachmentImage(
      httpBaseUrl: base,
      accessToken: 'test-token',
      attachmentId: 'attachment-1',
      createAssetUrl: (_) async => throw cause,
    );
    await expectLater(
      result,
      throwsA(
        _failure(
          T3AssetLoadFailureReason.httpError,
        ).having((error) => error.cause, 'cause', same(cause)),
      ),
    );
    expect(requests, isEmpty);
  });
}
