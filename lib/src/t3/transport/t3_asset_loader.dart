import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

// package:http is supplied by a locked transitive dependency.
// ignore: depend_on_referenced_packages
import 'package:http/http.dart' as http;
// ignore: depend_on_referenced_packages
import 'package:http/io_client.dart';

enum T3AssetLoadFailureReason {
  invalidInput,
  invalidUrl,
  httpError,
  tooLarge,
  emptyPayload,
}

final class T3AssetLoadException implements Exception {
  const T3AssetLoadException({
    required this.reason,
    required this.message,
    this.statusCode,
    this.cause,
  });

  final T3AssetLoadFailureReason reason;
  final String message;
  final int? statusCode;
  final Object? cause;

  @override
  String toString() => 'T3AssetLoadException(${reason.name}): $message';
}

final class T3AssetLoader {
  T3AssetLoader({
    http.Client Function()? httpClientFactory,
    int maxBytes = 10 * 1024 * 1024,
    int maxCacheEntries = 32,
  })  : _httpClientFactory = httpClientFactory ?? _createClient,
        _maxBytes = maxBytes,
        _maxCacheEntries = maxCacheEntries {
    if (maxBytes <= 0) {
      throw RangeError.range(maxBytes, 1, null, 'maxBytes');
    }
    if (maxCacheEntries < 0) {
      throw RangeError.range(maxCacheEntries, 0, null, 'maxCacheEntries');
    }
  }

  static final _assetPath = RegExp(
    r'^/api/assets/(?!\.{1,2}/)[\w.-]+/(?!(?:\.|%2[eE]){1,2}$)[^/\\?#\s]+$',
  );
  static const _loopbackHosts = {'127.0.0.1', 'localhost', '::1'};
  static const _maxRelativeUrlLength = 16384;

  final http.Client Function() _httpClientFactory;
  final int _maxBytes;
  final int _maxCacheEntries;
  final _cache = <(String, String), Uint8List>{};
  final _inFlight = <(String, String), Future<Uint8List>>{};
  int _cacheGeneration = 0;

  Future<Uint8List> loadAttachmentImage({
    required Uri httpBaseUrl,
    required String accessToken,
    required String attachmentId,
    String? fileName,
    String? mimeType,
    required Future<Map<String, Object?>> Function(Map<String, Object?>)
        createAssetUrl,
  }) async {
    if (httpBaseUrl.scheme != 'http' ||
        !_loopbackHosts.contains(httpBaseUrl.host)) {
      throw const T3AssetLoadException(
        reason: T3AssetLoadFailureReason.invalidInput,
        message: 'T3 asset loads require a loopback HTTP tunnel URL.',
      );
    }
    if (accessToken.trim().isEmpty || attachmentId.trim().isEmpty) {
      throw const T3AssetLoadException(
        reason: T3AssetLoadFailureReason.invalidInput,
        message: 'T3 asset loads require an access token and attachment ID.',
      );
    }

    final key = (httpBaseUrl.authority, attachmentId);
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      return cached;
    }
    final pending = _inFlight[key];
    if (pending != null) {
      return pending;
    }

    final generation = _cacheGeneration;
    final trimmedName = fileName?.trim();
    final trimmedMimeType = mimeType?.trim();
    // Register the load before invoking the supplied RPC callback.
    final load = Future<Uint8List>.microtask(() async {
      final Map<String, Object?> slot;
      try {
        slot = await createAssetUrl({
          'resource': {
            '_tag': 'attachment',
            'attachmentId': attachmentId,
            if (trimmedName != null && trimmedName.isNotEmpty)
              'fileName': trimmedName,
            if (trimmedMimeType != null && trimmedMimeType.isNotEmpty)
              'mimeType': trimmedMimeType,
            'disposition': 'inline',
          },
        });
      } catch (error) {
        throw T3AssetLoadException(
          reason: T3AssetLoadFailureReason.httpError,
          message: 'Could not create a T3 attachment asset URL.',
          cause: error,
        );
      }
      final url = _resolveAssetUrl(httpBaseUrl, slot['relativeUrl']);
      return _download(url, accessToken);
    });
    _inFlight[key] = load;

    try {
      final bytes = await load;
      if (_maxCacheEntries > 0 && generation == _cacheGeneration) {
        _cache[key] = bytes;
        if (_cache.length > _maxCacheEntries) {
          _cache.remove(_cache.keys.first);
        }
      }
      return bytes;
    } finally {
      unawaited(_inFlight.remove(key));
    }
  }

  void clearCache() {
    _cacheGeneration++;
    _cache.clear();
  }

  static Uri _resolveAssetUrl(Uri base, Object? relativeUrl) {
    if (relativeUrl is! String ||
        relativeUrl.length > _maxRelativeUrlLength ||
        _assetPath.firstMatch(relativeUrl)?.end != relativeUrl.length) {
      throw const T3AssetLoadException(
        reason: T3AssetLoadFailureReason.invalidUrl,
        message: 'Invalid relativeUrl in the T3 attachment asset response.',
      );
    }
    final url = base.resolve(relativeUrl);
    if (url.scheme != base.scheme ||
        url.host != base.host ||
        url.port != base.port) {
      throw const T3AssetLoadException(
        reason: T3AssetLoadFailureReason.invalidUrl,
        message: 'The T3 attachment asset URL must stay on the tunnel origin.',
      );
    }
    return url;
  }

  Future<Uint8List> _download(Uri url, String accessToken) async {
    http.Client? client;
    try {
      client = _httpClientFactory();
      final request = http.Request('GET', url)
        ..followRedirects = false
        ..headers[HttpHeaders.authorizationHeader] = 'Bearer $accessToken';
      final response = await client.send(request);
      if (response.statusCode != HttpStatus.ok) {
        throw T3AssetLoadException(
          reason: T3AssetLoadFailureReason.httpError,
          statusCode: response.statusCode,
          message: 'T3 attachment asset returned HTTP ${response.statusCode}.',
        );
      }
      final contentLength = response.contentLength;
      if (contentLength != null && contentLength > _maxBytes) {
        throw _tooLarge();
      }

      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response.stream) {
        if (bytes.length + chunk.length > _maxBytes) {
          throw _tooLarge();
        }
        bytes.add(chunk);
      }
      if (bytes.isEmpty) {
        throw const T3AssetLoadException(
          reason: T3AssetLoadFailureReason.emptyPayload,
          message: 'The T3 attachment asset is empty.',
        );
      }
      return bytes.takeBytes();
    } on T3AssetLoadException {
      rethrow;
    } catch (error) {
      throw T3AssetLoadException(
        reason: T3AssetLoadFailureReason.httpError,
        message: 'Could not download the T3 attachment asset.',
        cause: error,
      );
    } finally {
      client?.close();
    }
  }

  T3AssetLoadException _tooLarge() => T3AssetLoadException(
        reason: T3AssetLoadFailureReason.tooLarge,
        message: 'The T3 attachment asset exceeds the $_maxBytes-byte limit.',
      );

  static http.Client _createClient() =>
      IOClient(HttpClient()..findProxy = (_) => 'DIRECT');
}
