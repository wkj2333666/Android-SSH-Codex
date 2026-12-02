import 'package:android_ssh_codex/src/t3/ui/widgets/t3_attachment_strip.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _uploading = T3DraftAttachment(
  localId: 'draft-image',
  name: 'preview.png',
  mimeType: 'image/png',
  sizeBytes: 2048,
  isImage: true,
  status: T3DraftAttachmentStatus.uploading,
);

const _ready = T3DraftAttachment(
  localId: 'draft-file',
  name: 'report.pdf',
  mimeType: 'application/pdf',
  sizeBytes: 1572864,
  isImage: false,
  status: T3DraftAttachmentStatus.ready,
);

const _failed = T3DraftAttachment(
  localId: 'draft-failed',
  name: 'notes.txt',
  mimeType: 'text/plain',
  sizeBytes: 64,
  isImage: false,
  status: T3DraftAttachmentStatus.failed,
  error: 'Upload returned HTTP 500.',
);

Future<void> _pumpStrip(
  WidgetTester tester,
  List<T3DraftAttachment> attachments, {
  ValueChanged<String>? onRetry,
  ValueChanged<String>? onRemove,
  double width = 800,
}) =>
    tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: width,
            child: T3AttachmentStrip(
              attachments: attachments,
              onRetry: onRetry ?? (_) {},
              onRemove: onRemove ?? (_) {},
            ),
          ),
        ),
      ),
    ));

void main() {
  testWidgets('shrinks when there are no draft attachments', (tester) async {
    await _pumpStrip(tester, []);

    final child = find.descendant(
      of: find.byType(T3AttachmentStrip),
      matching: find.byType(SizedBox),
    );
    final box = tester.widget<SizedBox>(child);
    expect(box.width, 0);
    expect(box.height, 0);
    expect(find.byType(SingleChildScrollView), findsNothing);
  });

  testWidgets('renders icons, names, sizes and all three draft states',
      (tester) async {
    await _pumpStrip(tester, [_uploading, _ready, _failed]);

    expect(find.byIcon(Icons.image_outlined), findsOneWidget);
    expect(find.byIcon(Icons.attach_file), findsNWidgets(2));
    expect(find.text('preview.png'), findsOneWidget);
    expect(find.text('report.pdf'), findsOneWidget);
    expect(find.text('notes.txt'), findsOneWidget);
    expect(find.text('2.0 KiB'), findsOneWidget);
    expect(find.text('1.5 MiB'), findsOneWidget);
    expect(find.text('64 B'), findsOneWidget);
    final spinner = tester.widget<CircularProgressIndicator>(
      find.byType(CircularProgressIndicator),
    );
    expect(spinner.semanticsLabel, 'Uploading');
    expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
    expect(find.byIcon(Icons.error_outline), findsOneWidget);
    expect(find.byIcon(Icons.refresh), findsOneWidget);

    final errorIcon = find.byIcon(Icons.error_outline);
    await tester.ensureVisible(errorIcon);
    await tester.pump();
    await tester.longPress(errorIcon);
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('Upload returned HTTP 500.'), findsOneWidget);
  });

  testWidgets('retry and remove call back with the selected draft ID',
      (tester) async {
    final retries = <String>[];
    final removals = <String>[];
    await _pumpStrip(
      tester,
      [_uploading, _ready, _failed],
      onRetry: retries.add,
      onRemove: removals.add,
    );

    expect(find.byTooltip('Retry preview.png'), findsNothing);
    expect(find.byTooltip('Retry report.pdf'), findsNothing);
    for (final tooltip in [
      'Retry notes.txt',
      'Remove preview.png',
      'Remove report.pdf',
      'Remove notes.txt',
    ]) {
      final button = find.byTooltip(tooltip);
      await tester.ensureVisible(button);
      await tester.pump();
      await tester.tap(button);
    }

    expect(retries, ['draft-failed']);
    expect(removals, ['draft-image', 'draft-file', 'draft-failed']);
  });

  testWidgets('scrolls to attachments past the viewport width', (tester) async {
    final retries = <String>[];
    await _pumpStrip(tester, [_ready, _failed],
        width: 200, onRetry: retries.add);

    final scrollView = find.byType(SingleChildScrollView);
    final retry = find.byTooltip('Retry notes.txt');
    expect(tester.widget<SingleChildScrollView>(scrollView).scrollDirection,
        Axis.horizontal);
    expect(retry.hitTestable(), findsNothing);
    await tester.drag(scrollView, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(retry.hitTestable(), findsOneWidget);
    await tester.tap(retry);
    expect(retries, ['draft-failed']);
  });
}
