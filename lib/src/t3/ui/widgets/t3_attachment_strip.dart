import 'package:flutter/material.dart';

import '../../transport/t3_attachment_uploader.dart';

enum T3DraftAttachmentStatus { uploading, ready, failed }

final class T3DraftAttachment {
  const T3DraftAttachment({
    required this.localId,
    required this.name,
    required this.mimeType,
    required this.sizeBytes,
    required this.isImage,
    required this.status,
    this.uploaded,
    this.error,
  });

  final String localId;
  final String name;
  final String mimeType;
  final int sizeBytes;
  final bool isImage;
  final T3DraftAttachmentStatus status;
  final T3UploadedAttachment? uploaded;
  final String? error;
}

class T3AttachmentStrip extends StatelessWidget {
  const T3AttachmentStrip({
    super.key,
    required this.attachments,
    required this.onRetry,
    required this.onRemove,
  });

  final List<T3DraftAttachment> attachments;
  final ValueChanged<String> onRetry;
  final ValueChanged<String> onRemove;

  @override
  Widget build(BuildContext context) {
    if (attachments.isEmpty) return const SizedBox.shrink();

    final theme = Theme.of(context);
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final attachment in attachments)
            Padding(
              key: ValueKey(attachment.localId),
              padding: const EdgeInsetsDirectional.only(end: 8),
              child: Material(
                color: theme.colorScheme.surfaceContainerLow,
                shape: StadiumBorder(
                  side: BorderSide(color: theme.colorScheme.outlineVariant),
                ),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        attachment.isImage
                            ? Icons.image_outlined
                            : Icons.attach_file,
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 160),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(attachment.name,
                                overflow: TextOverflow.ellipsis, maxLines: 1),
                            Text(
                              _formatSize(attachment.sizeBytes),
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      _statusIndicator(context, attachment),
                      if (attachment.status == T3DraftAttachmentStatus.failed)
                        IconButton(
                          tooltip: 'Retry ${attachment.name}',
                          iconSize: 18,
                          onPressed: () => onRetry(attachment.localId),
                          icon: const Icon(Icons.refresh),
                        ),
                      IconButton(
                        tooltip: 'Remove ${attachment.name}',
                        iconSize: 18,
                        onPressed: () => onRemove(attachment.localId),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  static Widget _statusIndicator(
    BuildContext context,
    T3DraftAttachment attachment,
  ) =>
      switch (attachment.status) {
        T3DraftAttachmentStatus.uploading => const SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              semanticsLabel: 'Uploading',
            ),
          ),
        T3DraftAttachmentStatus.ready => const Tooltip(
            message: 'Ready',
            child: Icon(Icons.check_circle_outline, size: 18),
          ),
        T3DraftAttachmentStatus.failed => Tooltip(
            message: attachment.error ?? 'Upload failed',
            child: Icon(
              Icons.error_outline,
              size: 18,
              color: Theme.of(context).colorScheme.error,
            ),
          ),
      };

  static String _formatSize(int bytes) {
    const kibibyte = 1024;
    const mebibyte = kibibyte * 1024;
    if (bytes < kibibyte) return '$bytes B';
    if (bytes < mebibyte) return '${(bytes / kibibyte).toStringAsFixed(1)} KiB';
    return '${(bytes / mebibyte).toStringAsFixed(1)} MiB';
  }
}
