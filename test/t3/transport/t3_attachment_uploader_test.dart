import 'dart:io';
import 'dart:typed_data';

import 'package:android_ssh_codex/src/t3/transport/t3_attachment_uploader.dart';
import 'package:flutter_test/flutter_test.dart';

const _uploadPath = '/api/attachments/upload/pending_1.part-2';
const _slot = {
  'attachmentId': 'attachment-1',
  'relativeUrl': _uploadPath,
  'expiresAt': 1796198400000,
};

Matcher _failure(T3AttachmentUploadStep step, {int? statusCode}) =>
    isA<T3AttachmentUploadException>()
        .having((error) => error.step, 'step', step)
        .having((error) => error.statusCode, 'statusCode', statusCode);

void main() {
  const uploader = T3AttachmentUploader();
  late HttpServer server;
  late Uri base;
  late int status;
  late List<
      ({
        String method,
        String url,
        String? authorization,
        String? contentType,
        int contentLength,
        List<int> bytes,
      })> requests;
  late List<Map<String, Object?>> mints;

  setUp(() async {
    requests = [];
    mints = [];
    status = HttpStatus.ok;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri(scheme: 'http', host: '127.0.0.1', port: server.port);
    server.listen((request) async {
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in request) {
        bytes.add(chunk);
      }
      requests.add((
        method: request.method,
        url: request.uri.toString(),
        authorization: request.headers.value(HttpHeaders.authorizationHeader),
        contentType: request.headers.value(HttpHeaders.contentTypeHeader),
        contentLength: request.contentLength,
        bytes: bytes.takeBytes(),
      ));
      request.response.statusCode = status;
      if (status == HttpStatus.seeOther) {
        request.response.headers.set(HttpHeaders.locationHeader, '/redirected');
      }
      await request.response.close();
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  Future<T3UploadedAttachment> upload({
    Uri? url,
    String name = 'preview.png',
    String mimeType = 'image/png',
    List<int> bytes = const [0, 137, 255, 10, 0, 128],
    bool isImage = true,
    Map<String, Object?> slot = _slot,
    Future<Map<String, Object?>> Function(Map<String, Object?>)?
        createUploadUrl,
    Future<void> Function(String)? deleteAttachment,
  }) =>
      uploader.upload(
        httpBaseUrl: url ?? base,
        accessToken: 'test-token',
        name: name,
        mimeType: mimeType,
        bytes: bytes,
        isImage: isImage,
        createUploadUrl: createUploadUrl ??
            (payload) async {
              mints.add(payload);
              return slot;
            },
        deleteAttachment: deleteAttachment,
      );

  for (final (type, name, mimeType, successStatus) in [
    ('image', 'preview.png', 'image/png', HttpStatus.ok),
    ('file', 'report.bin', 'application/octet-stream', HttpStatus.noContent),
  ]) {
    test('uploads a $type using the v0.1.13 RPC and HTTP contract', () async {
      status = successStatus;
      const bytes = [0, 137, 255, 10, 0, 128];
      final deleted = <String>[];
      final result = await upload(
        name: name,
        mimeType: mimeType,
        bytes: bytes,
        isImage: type == 'image',
        deleteAttachment: (id) async => deleted.add(id),
      );

      final metadata = {
        'type': type,
        'name': name,
        'mimeType': mimeType,
        'sizeBytes': bytes.length,
      };
      expect(mints, [metadata]);
      expect(result.id, 'attachment-1');
      expect(result.toChatAttachmentJson(), {...metadata, 'id': result.id});
      expect(requests, hasLength(1));
      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.url, _uploadPath);
      expect(request.authorization, 'Bearer test-token');
      expect(request.contentType, mimeType);
      expect(request.contentLength, bytes.length);
      expect(request.bytes, bytes);
      expect(deleted, isEmpty);
    });
  }

  test('enforces image and file size limits before minting', () async {
    expect(T3AttachmentUploader.maxImageBytes, 10 * 1024 * 1024);
    expect(T3AttachmentUploader.maxFileBytes, 50 * 1024 * 1024);
    expect(T3AttachmentUploader.supportedImageMimeTypes, {
      'image/gif',
      'image/jpeg',
      'image/png',
      'image/webp',
    });

    for (final (isImage, size) in [
      (true, 0),
      (false, 0),
      (true, T3AttachmentUploader.maxImageBytes + 1),
      (false, T3AttachmentUploader.maxFileBytes + 1),
    ]) {
      await expectLater(
        upload(isImage: isImage, bytes: Uint8List(size)),
        throwsA(_failure(T3AttachmentUploadStep.validation)),
      );
    }
    expect(mints, isEmpty);
    expect(requests, isEmpty);
  });

  test('rejects invalid names and MIME types before minting', () async {
    for (final name in ['', '   ', 'a' * 256]) {
      await expectLater(
        upload(name: name),
        throwsA(_failure(T3AttachmentUploadStep.validation)),
      );
    }
    for (final mimeType in ['', '   ', 'a' * 101]) {
      await expectLater(
        upload(mimeType: mimeType, isImage: false),
        throwsA(_failure(T3AttachmentUploadStep.validation)),
      );
    }
    await expectLater(
      upload(mimeType: 'image/svg+xml'),
      throwsA(_failure(T3AttachmentUploadStep.validation)),
    );
    expect(mints, isEmpty);
    expect(requests, isEmpty);
  });

  test('requires a loopback IPv4 HTTP tunnel URL before minting', () async {
    for (final url in [
      'http://192.0.2.1:12345',
      'http://localhost:12345',
      'http://[::1]:12345',
      'https://127.0.0.1:12345',
      'http://127.0.0.1',
      'http://127.0.0.1:0',
      'http://user@127.0.0.1:12345',
    ]) {
      await expectLater(
        upload(url: Uri.parse(url)),
        throwsA(_failure(T3AttachmentUploadStep.validation)),
      );
    }
    expect(mints, isEmpty);
    expect(requests, isEmpty);
  });

  test('rejects unsafe relativeUrl values before sending HTTP', () async {
    for (final relativeUrl in [
      '/api/attachments/upload/.',
      '/api/attachments/upload/..',
      '/api/attachments/upload/../escape',
      '/api/attachments/upload/%2E%2E',
      'http://127.0.0.1:12345$_uploadPath',
      '//example.test$_uploadPath',
      '$_uploadPath?query=1',
      '$_uploadPath#fragment',
      '$_uploadPath\n',
      1,
    ]) {
      await expectLater(
        upload(slot: {..._slot, 'relativeUrl': relativeUrl}),
        throwsA(_failure(T3AttachmentUploadStep.mint)),
      );
    }
    expect(requests, isEmpty);
  });

  test('rejects invalid attachmentId and expiresAt before sending HTTP',
      () async {
    for (final (key, value) in [
      ('attachmentId', null),
      ('attachmentId', ''),
      ('attachmentId', 1),
      ('expiresAt', null),
      ('expiresAt', '1796198400000'),
    ]) {
      await expectLater(
        upload(slot: {..._slot, key: value}),
        throwsA(_failure(T3AttachmentUploadStep.mint)),
      );
    }
    expect(requests, isEmpty);
  });

  test('reports callback failures at mint without sending HTTP', () async {
    await expectLater(
      upload(createUploadUrl: (_) async => throw StateError('RPC rejected')),
      throwsA(_failure(T3AttachmentUploadStep.mint)),
    );
    expect(requests, isEmpty);
  });

  for (final failedStatus in [
    HttpStatus.seeOther,
    HttpStatus.unauthorized,
    HttpStatus.internalServerError,
  ]) {
    test('reports HTTP $failedStatus after one request', () async {
      status = failedStatus;
      await expectLater(
        upload(),
        throwsA(_failure(T3AttachmentUploadStep.upload, statusCode: status)),
      );
      expect(requests.map((request) => request.url), [_uploadPath]);
    });
  }

  test('discards a minted slot when the HTTP upload fails', () async {
    status = HttpStatus.unauthorized;
    final deleted = <String>[];
    await expectLater(
      upload(deleteAttachment: (id) async => deleted.add(id)),
      throwsA(_failure(T3AttachmentUploadStep.upload, statusCode: status)),
    );
    expect(deleted, ['attachment-1']);
  });

  test('discards a malformed slot when its attachmentId is available',
      () async {
    final deleted = <String>[];
    await expectLater(
      upload(
        slot: {..._slot, 'expiresAt': null},
        deleteAttachment: (id) async => deleted.add(id),
      ),
      throwsA(_failure(T3AttachmentUploadStep.mint)),
    );
    expect(deleted, ['attachment-1']);
    expect(requests, isEmpty);
  });

  test('reports cleanup failure alongside the original upload failure',
      () async {
    status = HttpStatus.internalServerError;
    await expectLater(
      upload(deleteAttachment: (_) async => throw StateError('Delete failed')),
      throwsA(allOf(
        _failure(T3AttachmentUploadStep.upload, statusCode: status),
        isA<T3AttachmentUploadException>().having(
          (error) => error.message,
          'message',
          allOf(contains('HTTP 500'), contains('Delete failed')),
        ),
      )),
    );
  });

  test('discards by attachment ID and reports delete failures', () async {
    final deleted = <String>[];
    await uploader.discard(
      attachmentId: 'attachment-1',
      deleteAttachment: (id) async => deleted.add(id),
    );
    expect(deleted, ['attachment-1']);
    await expectLater(
      uploader.discard(
        attachmentId: 'attachment-1',
        deleteAttachment: (_) async => throw StateError('Delete failed'),
      ),
      throwsA(_failure(T3AttachmentUploadStep.discard)),
    );
  });
}
