# Android SSH T3 — Phase 2 Work Packages & Acceptance Criteria

> Status: **FROZEN (Phase 2)**  
> Target T3 Server Baseline: `pingdotgg/t3code@v0.1.13`

---

## Wave A (3 Parallel Independent Worktrees — Zero File Overlap)

### Work Package 7 (`W7`): Queue & Steer Commands + `T3QueuePanel`
- **STRICT FILE WHITELIST**:
  - `lib/src/t3/model/t3_queue_commands.dart`
  - `lib/src/t3/ui/widgets/t3_queue_panel.dart`
  - `test/t3/state/t3_queue_commands_test.dart`
  - `test/t3/ui/widgets/t3_queue_panel_test.dart`
- **Frozen Wire Payloads (`v0.1.13`)**:
  - `T3QueueCommands.promoteToSteer({commandId, threadId, queuedRunId, targetRunId})` →
    `{'type': 'queued-message.promote-to-steer', 'commandId': ..., 'threadId': ..., 'queuedRunId': ..., 'targetRunId': ...}`
  - `T3QueueCommands.cancelQueuedRun({commandId, threadId, runId})` →
    `{'type': 'queued-run.cancel', 'commandId': ..., 'threadId': ..., 'runId': ...}`
  - `T3QueueCommands.editQueuedRun({commandId, threadId, runId, text, modelSelection?, attachments?})` →
    `{'type': 'queued-run.edit', 'commandId': ..., 'threadId': ..., 'runId': ..., 'text': ..., if (modelSelection != null) 'modelSelection': ..., if (attachments != null) 'attachments': ...}`
  - `T3QueueCommands.resumeQueue({commandId, threadId})` →
    `{'type': 'queue.resume', 'commandId': ..., 'threadId': ...}`
- **Projection Helper (`T3QueuedRunView`)**:
  - `T3QueuedRunView.fromProjection(T3ThreadProjection projection)` returns ordered list of queued runs (`run.status == T3RunStatus.queued`, sorted by `queuePosition ?? ordinal`, then `ordinal`), pairing each run with its prompt text from `projection.turnItems` (`T3UserMessageItem` matching `item.runId == run.id`) or `projection.messages`.
- **`T3QueuePanel` Widget**:
  - Inputs: `List<T3QueuedRunView> queuedRuns`, `String? activeRunningRunId` (non-queued active run ID for `Steer now`), `bool queueHeld`, `bool enabled`, callbacks `onPromoteToSteer(queuedRunId, targetRunId)`, `onEdit(queuedRunId, newText)`, `onCancel(queuedRunId)`, `onResumeQueue()`.
  - Renders nothing (`SizedBox.shrink()`) when `queuedRuns.isEmpty && !queueHeld`.
  - Disables buttons while an action is in flight; displays visible inline error text if any callback throws (ZERO silent swallowing!).

---

### Work Package 8 (`W8`): T3 Attachment Uploader + `T3AttachmentStrip`
- **STRICT FILE WHITELIST**:
  - `lib/src/t3/transport/t3_attachment_uploader.dart`
  - `lib/src/t3/ui/widgets/t3_attachment_strip.dart`
  - `test/t3/transport/t3_attachment_uploader_test.dart`
  - `test/t3/ui/widgets/t3_attachment_strip_test.dart`
- **Frozen Wire Contract (`v0.1.13`)**:
  - Limits (exact from `packages/contracts/src/chatAttachment.ts`):
    - Image max size: `10 * 1024 * 1024` (10 MiB); supported MIME types: `image/gif`, `image/jpeg`, `image/png`, `image/webp`.
    - File max size: `50 * 1024 * 1024` (50 MiB); minimum `1` byte.
  - Step 1: Call injected `createUploadUrl(Map<String, Object?> payload)` (RPC `attachments.createUploadUrl`) with:
    `{'type': 'image'|'file', 'name': name, 'mimeType': mimeType, 'sizeBytes': sizeBytes}`.
    Validate response has non-empty string `attachmentId`, string `relativeUrl` matching `^/api/attachments/upload/(?!\.{1,2}$)[\w.-]+$`, and num `expiresAt`.
  - Step 2: HTTP `POST` exact file bytes to `httpBaseUrl.resolve(relativeUrl)` (loopback IPv4 `127.0.0.1` only!) with `Authorization: Bearer <accessToken>` and `Content-Type: <mimeType>`. Non-2xx status throws `T3AttachmentUploadException`.
  - Step 3: Output `T3UploadedAttachment`: `id`, `type` (`'image'` | `'file'`), `name`, `mimeType`, `sizeBytes`, with `toChatAttachmentJson()` returning `{'type': type, 'id': id, 'name': name, 'mimeType': mimeType, 'sizeBytes': sizeBytes}`.
  - Discard pending upload via injected `deleteAttachment(String attachmentId)` (RPC `attachments.delete` with `{'attachmentId': attachmentId}`).
- **`T3AttachmentStrip` Widget**:
  - Pure widget showing list of `T3DraftAttachment` (`localId`, `name`, `mimeType`, `sizeBytes`, `isImage`, `status`: `uploading | ready | failed`, `uploaded`, `error`) with remove button, retry button when `failed`, and visible error tooltip/subtitle.

---

### Work Package 9 (`W9`): SSH Port Forwards & SFTP Downloads Bottom Sheets
- **STRICT FILE WHITELIST**:
  - `lib/src/t3/ui/widgets/t3_port_forwards_sheet.dart`
  - `lib/src/t3/ui/widgets/t3_downloads_sheet.dart`
  - `test/t3/ui/widgets/t3_ports_and_downloads_test.dart`
- **Requirements**:
  - `T3PortForwardsSheet`: drives existing `PortForwardManager` directly (NO `AppController` dependency!). Lists rules for `hostId`, supports Add / Edit / Toggle enable / Delete rule, optional **Discover listening ports** callback (`Future<List<DiscoveredPort>> Function()? onDiscoverPorts`), Copy local address, and Open HTTP URL via injected `Future<void> Function(Uri) onOpenUrl`. Surfaces all rule errors visibly (ZERO silent swallowing!).
  - `T3DownloadsSheet`: drives existing `DownloadQueue` directly (NO `AppController` dependency!). Lists queued/transferring/saving/completed/failed/cancelled entries with progress bar & byte count, Cancel, Retry, Clear finished, and Open saved file (`Future<void> Function(DownloadEntry) onOpenDownload`).

---

## Wave B (`W10` — Starts Right After W7, W8, W9 Merge)
- Wires W7 (`T3QueueCommands` + `T3QueuePanel`), W8 (`T3AttachmentUploader` + `T3AttachmentStrip` + `attachments` RPC & `sendMessage` support + `Attachments.pick`), and W9 (`PortForwardManager` persistence + `T3PortForwardsSheet` + `DownloadQueue`/`SftpDownloadWorker` + `T3DownloadsSheet` + `RemotePortLinkScope`) into `T3RpcService`, `T3AppController`, `T3WorkspaceView`, and `T3ThreadView`.
