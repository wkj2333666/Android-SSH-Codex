import 'dart:io';

enum T3AttachmentUploadStep { validation, mint, upload, discard }

final class T3AttachmentUploadException implements Exception {
  const T3AttachmentUploadException({
    required this.step,
    required this.message,
    this.statusCode,
  });

  final T3AttachmentUploadStep step;
  final String message;
  final int? statusCode;

  @override
  String toString() => 'T3AttachmentUploadException(${step.name}): $message';
}

final class T3UploadedAttachment {
  const T3UploadedAttachment({
    required this.id,
    required this.type,
    required this.name,
    required this.mimeType,
    required this.sizeBytes,
  });

  final String id;
  final String type;
  final String name;
  final String mimeType;
  final int sizeBytes;

  Map<String, Object?> toChatAttachmentJson() => {
        'type': type,
        'id': id,
        'name': name,
        'mimeType': mimeType,
        'sizeBytes': sizeBytes,
      };
}

final class T3AttachmentUploader {
  const T3AttachmentUploader();

  static const maxImageBytes = 10 * 1024 * 1024;
  static const maxFileBytes = 50 * 1024 * 1024;
  static const supportedImageMimeTypes = {
    'image/gif',
    'image/jpeg',
    'image/png',
    'image/webp',
  };

  static final _uploadPath =
      RegExp(r'^/api/attachments/upload/(?!\.{1,2}$)[\w.-]+$');

  Future<T3UploadedAttachment> upload({
    required Uri httpBaseUrl,
    required String accessToken,
    required String name,
    required String mimeType,
    required List<int> bytes,
    required bool isImage,
    required Future<Map<String, Object?>> Function(Map<String, Object?>)
        createUploadUrl,
    Future<void> Function(String attachmentId)? deleteAttachment,
  }) async {
    final sizeBytes = bytes.length;
    _validate(httpBaseUrl, name, mimeType, sizeBytes, isImage);
    final type = isImage ? 'image' : 'file';

    final Map<String, Object?> slot;
    try {
      slot = await createUploadUrl({
        'type': type,
        'name': name,
        'mimeType': mimeType,
        'sizeBytes': sizeBytes,
      });
    } catch (error) {
      throw T3AttachmentUploadException(
        step: T3AttachmentUploadStep.mint,
        message: 'Could not create a T3 attachment upload slot: $error',
      );
    }

    final attachmentId = slot['attachmentId'];
    if (attachmentId is! String || attachmentId.trim().isEmpty) {
      throw const T3AttachmentUploadException(
        step: T3AttachmentUploadStep.mint,
        message: 'Invalid attachmentId in the T3 upload slot.',
      );
    }

    try {
      final relativeUrl = slot['relativeUrl'];
      if (relativeUrl is! String ||
          _uploadPath.firstMatch(relativeUrl)?.end != relativeUrl.length) {
        throw const T3AttachmentUploadException(
          step: T3AttachmentUploadStep.mint,
          message: 'Invalid relativeUrl in the T3 upload slot.',
        );
      }
      if (slot['expiresAt'] is! num) {
        throw const T3AttachmentUploadException(
          step: T3AttachmentUploadStep.mint,
          message: 'Invalid expiresAt in the T3 upload slot.',
        );
      }
      await _postUpload(
        httpBaseUrl.resolve(relativeUrl),
        accessToken: accessToken,
        mimeType: mimeType,
        bytes: bytes,
        sizeBytes: sizeBytes,
      );
    } on T3AttachmentUploadException catch (error) {
      if (deleteAttachment != null) {
        try {
          await discard(
            attachmentId: attachmentId,
            deleteAttachment: deleteAttachment,
          );
        } on T3AttachmentUploadException catch (discardError) {
          throw T3AttachmentUploadException(
            step: error.step,
            statusCode: error.statusCode,
            message: '${error.message} ${discardError.message}',
          );
        }
      }
      rethrow;
    }

    return T3UploadedAttachment(
      id: attachmentId,
      type: type,
      name: name,
      mimeType: mimeType,
      sizeBytes: sizeBytes,
    );
  }

  Future<void> discard({
    required String attachmentId,
    required Future<void> Function(String) deleteAttachment,
  }) async {
    try {
      await deleteAttachment(attachmentId);
    } catch (error) {
      throw T3AttachmentUploadException(
        step: T3AttachmentUploadStep.discard,
        message: 'Could not discard the T3 attachment: $error',
      );
    }
  }

  static void _validate(
    Uri httpBaseUrl,
    String name,
    String mimeType,
    int sizeBytes,
    bool isImage,
  ) {
    if (httpBaseUrl.scheme != 'http' ||
        httpBaseUrl.host != '127.0.0.1' ||
        !httpBaseUrl.hasPort ||
        httpBaseUrl.port < 1 ||
        httpBaseUrl.port > 65535 ||
        httpBaseUrl.userInfo.isNotEmpty ||
        (httpBaseUrl.path.isNotEmpty && httpBaseUrl.path != '/') ||
        httpBaseUrl.hasQuery ||
        httpBaseUrl.hasFragment) {
      throw const T3AttachmentUploadException(
        step: T3AttachmentUploadStep.validation,
        message: 'T3 attachment uploads require an IPv4 loopback tunnel URL.',
      );
    }
    if (name.trim().isEmpty || name.length > 255) {
      throw const T3AttachmentUploadException(
        step: T3AttachmentUploadStep.validation,
        message: 'Attachment names must contain 1 to 255 characters.',
      );
    }
    if (mimeType.trim().isEmpty || mimeType.length > 100) {
      throw const T3AttachmentUploadException(
        step: T3AttachmentUploadStep.validation,
        message: 'Attachment MIME types must contain 1 to 100 characters.',
      );
    }
    if (isImage && !supportedImageMimeTypes.contains(mimeType)) {
      throw const T3AttachmentUploadException(
        step: T3AttachmentUploadStep.validation,
        message: 'Unsupported T3 attachment image MIME type.',
      );
    }
    final maxBytes = isImage ? maxImageBytes : maxFileBytes;
    if (sizeBytes < 1 || sizeBytes > maxBytes) {
      throw T3AttachmentUploadException(
        step: T3AttachmentUploadStep.validation,
        message: 'Attachment size must be between 1 and $maxBytes bytes.',
      );
    }
  }

  static Future<void> _postUpload(
    Uri url, {
    required String accessToken,
    required String mimeType,
    required List<int> bytes,
    required int sizeBytes,
  }) async {
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    try {
      final request = await client.postUrl(url);
      request.followRedirects = false;
      request.headers
          .set(HttpHeaders.authorizationHeader, 'Bearer $accessToken');
      request.headers.set(HttpHeaders.contentTypeHeader, mimeType);
      request.contentLength = sizeBytes;
      request.add(bytes);
      final response = await request.close();
      final statusCode = response.statusCode;
      if (statusCode < 200 || statusCode >= 300) {
        throw T3AttachmentUploadException(
          step: T3AttachmentUploadStep.upload,
          statusCode: statusCode,
          message: 'T3 attachment upload returned HTTP $statusCode.',
        );
      }
      await response.drain<void>();
    } on T3AttachmentUploadException {
      rethrow;
    } catch (error) {
      throw T3AttachmentUploadException(
        step: T3AttachmentUploadStep.upload,
        message: 'T3 attachment upload failed (${error.runtimeType}).',
      );
    } finally {
      client.close(force: true);
    }
  }
}
