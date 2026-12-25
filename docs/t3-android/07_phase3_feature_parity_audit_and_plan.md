# Android SSH T3 — Phase 3 Feature Parity Audit & Execution Plan

- **Baseline**: `origin/main` (`v0.5.5`, commit `1d6c909`)
- **Server Target**: `t3code v0.1.17` Effect v4 RPC contracts
- **Governance**: Orchestrator specifies & audits; all business code implemented by Codex (`gpt-6.2-sol`, `reasoningEffort: high`, `serviceTier: default`, `cyberAccessProgram: standard`) in isolated worktrees.
- **Four Red Lines (Mandatory for every work package)**:
  1. **Zero silent fallbacks / swallowed errors**: every RPC, HTTP, or state error must surface to the caller or inline UI — never silently return defaults or drop errors.
  2. **Zero defensive bloat**: parse strictly against v0.1.17 schemas via `T3Wire`; no speculative legacy compatibility shims unless explicitly specified.
  3. **Zero scope creep**: modify ONLY the files in your work package whitelist. Never edit Android SSH Codex app files.
  4. **Hard test evidence**: `dart format --output=none --set-exit-if-changed`, `flutter analyze`, and targeted + full `flutter test` with negative-path coverage.

---

## 1. Audited Feature Gaps (15 Gaps)

### Group A — Interactive Turn Items, Message Attachments & Subagent Navigation
1. **Chat attachments not rendered in timeline**: `T3UserMessageItem` and `T3AssistantMessageItem` decode `attachments`, but `T3TurnItemTile` ignores them. Need authenticated asset loading via `assets.createUrl` (`_tag: "attachment"`, `disposition: "inline"`) + inline image thumbnails and file chips inside `TimelineMessageBubble`.
2. **Interactive & navigation turn items fall through to `T3UnknownTurnItem`**:
   - `secret_request`: cannot answer `request_secret` cards (sudo passwords, tokens, multi-field secrets) via `secrets.answerRequest`.
   - `feedback_request`: cannot view or approve/decline agent feedback cards via `agentFeedback.answerRequest`.
   - `link_request` & `handoff_request`: fall through as "Unsupported turn item" instead of rendering status, details, and Web UI fallback when pending.
   - `fork` & `thread_created`: fall through as "Unsupported turn item" instead of rendering tappable links to `targetThreadId`.
3. **Subagent child threads not navigable**: `T3SubagentItem` only shows static `Thread <id>` text; tapping must open `childThreadId`.
4. **Proposed Plan has no "Implement plan" action**: `T3ProposedPlanItem` renders markdown only; lacks an action to switch to `default` interaction mode and dispatch an implementation message referencing `sourcePlanRef: { threadId, planId }`.

### Group B — Composer, Streaming & Diff Capabilities
5. **No Send Mode picker (`Auto` / `Steer` / `Queue`)**: `T3Commands.dispatchMessage` hardcodes `start_immediately` + `auto`. v0.1.17 supports `deliveryIntent: "auto" | "steer" | "restart"` and `explicitQueue: true` + `dispatchMode: { type: "queue_after_active" }` or `{ type: "steer_active", targetRunId }`.
6. **No Prompt Suggestions (composer predictions)**: server exposes `orchestration.subscribePromptSuggestion({ threadId })` emitting `null | { runId, text }`.
7. **No Live Command Output Streaming**: server exposes `orchestration.subscribeCommandOutput({ threadId, itemId })` emitting `{ kind: "replace" | "append", text, truncated, running }`. Expanded running `T3CommandExecutionItem` tiles currently show stale/empty output until completion.
8. **No Thread Diff Viewer**: server exposes `orchestration.getFullThreadDiff({ threadId, toTurnCount, ignoreWhitespace? })` and `orchestration.getTurnDiff`. Also `T3ThreadProjection` omits `checkpoints` (needed for `toTurnCount` and `checkpoint.rollback`).
9. **No Per-Thread Draft Persistence & No `ComposerKeyboardShortcuts`**: switching threads discards unsent text; hardware Enter / Tab shortcuts are not wired.

### Group C — Thread & Project Management
10. **Missing Thread Lifecycle Actions**:
    - Delete thread (`thread.delete`)
    - Archived threads browser (`orchestration.getArchivedShellSnapshot`) + Unarchive (`thread.unarchive`) + Delete
    - Settle / Unsettle (`thread.settle`, `thread.unsettle` with `reason: "user"`)
    - Fork thread (`thread.fork` with `sourcePoint: { type: "latest_stable" }`)
    - Unread indicator dot in thread list + automatic `thread.visit` (`visitedAt`, `opened: true`) on opening + `thread.mark-unread`
    - Pull-to-refresh on workspace thread list
11. **Missing Project Management**: no UI or RPC for creating (`projects.createNew` / `projects.mutate` `project.create`), renaming/pinning/archiving (`project.update`), or deleting (`project.delete`) projects.
12. **Checkpoint projection & rollback command**: `T3ThreadProjection` omits `checkpoints`, and `T3Commands` omits `checkpoint.rollback`.

### Group D — Mobile Reliability & Shared Codex Capabilities
13. **No Background/Foreground Lifecycle (`ConnectionLifecycle`) or Network Switch Recovery (`ConnectionNetwork`)**: returning from background or switching Wi-Fi/5G does not immediately probe/reconnect T3 SSH+RPC.
14. **Incomplete `RemoteFileActions` in `T3App`**: only `download` is wired; `previewVideo`, `previewDocument`, `previewVisualization`, `documentWorkingDirectory`, and `cancelDownload` are omitted.
15. **No Diagnostics Export/Clear Action in `T3App`**: T3 records diagnostics events but exposes no UI menu to export/clear them on Android.
16. **Broken T3 Download Save & Unconfigurable Download Location**:
    - **Critical Bug**: `T3AppController._publishQueuedDownload` creates temp staging dirs prefixed `t3-download-`, whereas ALL 5 native Android validators (`PublicDownloads.kt`, `AttachmentDownloads.kt`, `VideoPreviewActivity.kt`, `PdfPageService.kt`, `BrowserPreviewActivity.kt`) require `codex-download-` — causing T3 file downloads to fail on real Android devices!
    - **Hardcoded `Downloads/RemoteCodex`**: `PublicDownloads.kt`, `AttachmentDownloads.kt`, and `PublicDownloadStorage.location` hardcode `Downloads/RemoteCodex` even when running as `Android SSH T3`.
    - **Missing Download Location UI**: `T3DownloadsSheet` neither displays the download folder, nor offers "Open downloads folder", nor allows changing the save subfolder under `Downloads/` (e.g. `Downloads/RemoteT3`, `Downloads`, or a custom subfolder), nor offers per-item "Show in Downloads".

---

## 2. Work Package Plan (3 Waves, Zero File Overlap per Wave)

### Wave 1 (3 Parallel Independent Worktrees)

#### WP-1A (`W14`): Protocol Models, Commands, Reducers & RPCs
- **File Whitelist**:
  - `lib/src/t3/model/t3_commands.dart`
  - `lib/src/t3/model/t3_turn_item.dart`
  - `lib/src/t3/model/t3_thread_models.dart`
  - `lib/src/t3/rpc/t3_rpc_service.dart`
  - `lib/src/t3/state/t3_thread_reducer.dart`
  - `test/t3/state/t3_models_and_commands_test.dart`
  - `test/t3/state/t3_thread_reducer_test.dart`
  - `test/t3/rpc/t3_rpc_service_test.dart`
- **Wire Contracts (v0.1.17)**:
  - **`T3TurnItem` sealed subtypes**:
    - `T3SecretRequestItem` (`type: 'secret_request'`): `label` (non-empty), `reason` (string), `url?` (nullable string), `placeholder?` (nullable string), `delivery?` (`'file'` or null), `fields` (`List<T3SecretRequestField>` where each has `name`, `label`, `placeholder?`, `secret` bool default `true`, `optional` bool default `false`), `secretStatus` (`'pending'|'saved'|'declined'|'cancelled'`).
    - `T3LinkRequestItem` (`type: 'link_request'`): `url?`, `reason` (string), `environmentId?`, `label?`, `hint?`, `requestedAccess?`, `linkStatus` (`'pending'|'linked'|'declined'|'cancelled'|'failed'`), `linkedEnvironmentId?`, `linkedLabel?`, `failure?`.
    - `T3FeedbackRequestItem` (`type: 'feedback_request'`): `preview` (`Map<String, Object?>` with validated `kind`, `subject`, `expected`, `actual`, `workaround`), `hasConversationTrace` (`bool`: `json['conversationTrace'] != null`), `feedbackStatus` (`'pending'|'sent'|'declined'|'cancelled'`).
    - `T3HandoffRequestItem` (`type: 'handoff_request'`): `environmentId?`, `label?`, `projectId?`, `continuationPrompt?`, `handoffStatus` (`'pending'|'accepted'|'declined'|'cancelled'`), `acceptedEnvironmentId?`, `acceptedLabel?`, `failure?`.
    - `T3ForkItem` (`type: 'fork'`): `sourceType` (`source['type']`: `'run'|'node'|'provider_thread'`), `targetThreadId` (non-empty string).
    - `T3ThreadCreatedItem` (`type: 'thread_created'`): `targetThreadId`, `targetRunId?`, `targetProviderInstanceId`, `targetModel`.
  - **`T3ThreadModels`**:
    - `enum T3SendMode { auto, steer, queue }`
    - `T3Checkpoint`: `id`, `threadId`, `scopeId`, `runId?`, `ordinalWithinScope` (int >= 0), `appRunOrdinal?` (int >= 1), `status` (`'ready'|'missing'|'error'|'stale'`), `fileCount` (`files.length`), `capturedAt` (DateTime).
    - `T3ThreadProjection`: add `checkpoints` (`List<T3Checkpoint>`, optional on wire defaulting to `const []` so legacy fixtures keep decoding), add `copyWith(checkpoints: ...)`, and getter `int get latestReadyCheckpointTurnCount` (max `ordinalWithinScope` across `checkpoints` where `status == 'ready'`, or `0` if none).
    - `T3ThreadDiff` & `T3RepositoryDiff`: decode `ThreadTurnDiff` (`threadId`, `fromTurnCount`, `toTurnCount`, `diff`, `repositories`: `[{name, repositoryPath, relativePath, diff}]`).
    - `T3CommandOutputFrame`: decode `{kind: 'replace'|'append', text: String, truncated: bool, running: bool}`.
    - `T3PromptSuggestion`: decode `{runId: String, text: String}`.
  - **`T3ThreadReducer`**: handle `'checkpoint.captured'` event by decoding `T3Checkpoint.fromJson(event.object('payload').json)` and upserting into `projection.checkpoints` by `id`.
  - **`T3Commands`**:
    - `dispatchMessage`: add optional `T3SendMode sendMode = T3SendMode.auto`, `String? targetRunId`, `String? sourcePlanThreadId`, `String? sourcePlanId`:
      - `T3SendMode.auto`: `'dispatchMode': {'type': 'start_immediately'}`, `'deliveryIntent': 'auto'`.
      - `T3SendMode.steer`: validate non-empty `targetRunId`, emit `'dispatchMode': {'type': 'steer_active', 'targetRunId': targetRunId}`, `'deliveryIntent': 'steer'`.
      - `T3SendMode.queue`: emit `'dispatchMode': {'type': 'queue_after_active'}`, `'explicitQueue': true`, `'deliveryIntent': 'auto'`.
      - If either `sourcePlanThreadId` or `sourcePlanId` is provided, both must be non-empty; emit `'sourcePlanRef': {'threadId': sourcePlanThreadId, 'planId': sourcePlanId}`.
    - `deleteThread({commandId, threadId, bool? onlyIfUnused})` -> `'thread.delete'`.
    - `settleThread({commandId, threadId, String? expectedLatestRunId})` -> `'thread.settle'`.
    - `unsettleThread({commandId, threadId})` -> `'thread.unsettle'`, `'reason': 'user'`.
    - `visitThread({commandId, threadId, required DateTime visitedAt, bool? opened})` -> `'thread.visit'`.
    - `markThreadUnread({commandId, threadId})` -> `'thread.mark-unread'`.
    - `forkThread({commandId, required String sourceThreadId, required String targetThreadId, String? title, DateTime? createdAt})` -> `'thread.fork'`, `'createdBy': 'user'`, `'creationSource': 'mobile'`, `'sourceThreadId'`, `'targetThreadId'`, `'sourcePoint': {'type': 'latest_stable'}`, optional `'title'`, optional `'createdAt'`.
    - `rollbackCheckpoint({commandId, threadId, required String scopeId, required String checkpointId, bool? restoreFiles})` -> `'checkpoint.rollback'`.
    - `createProject({commandId, required String projectId, required String title, required String workspaceRoot, bool? createWorkspaceRootIfMissing})` -> `'project.create'`.
    - `updateProject({commandId, required String projectId, String? title, bool? pinned, bool? archived})` -> `'project.update'` (must validate at least one mutation field is non-null).
    - `deleteProject({commandId, required String projectId, bool? force, List<String>? expectedThreadIds, int? snapshotSequence})` -> `'project.delete'`.
  - **`T3RpcService`**:
    - `Future<void> secretsAnswerRequest(Map<String, Object?> payload)` -> `'secrets.answerRequest'`.
    - `Future<void> agentFeedbackAnswerRequest(Map<String, Object?> payload)` -> `'agentFeedback.answerRequest'`.
    - `Future<Map<String, Object?>> assetsCreateUrl(Map<String, Object?> payload)` -> `'assets.createUrl'`.
    - `Future<Map<String, Object?>> getArchivedShellSnapshot()` -> `'orchestration.getArchivedShellSnapshot'` with `{}`.
    - `Future<Map<String, Object?>> getFullThreadDiff({required String threadId, required int toTurnCount, bool? ignoreWhitespace})` -> `'orchestration.getFullThreadDiff'`.
    - `Future<Map<String, Object?>> getTurnDiff({required String threadId, required int fromTurnCount, required int toTurnCount, bool? ignoreWhitespace})` -> `'orchestration.getTurnDiff'`.
    - `Stream<Map<String, Object?>> subscribeCommandOutput({required String threadId, required String itemId})` -> `'orchestration.subscribeCommandOutput'`.
    - `Stream<Map<String, Object?>?> subscribePromptSuggestion(String threadId)` -> `'orchestration.subscribePromptSuggestion'` (allows `null` stream items; throws `T3RpcTransportException(malformedFrame)` for non-null non-Map values!).
    - `Future<Map<String, Object?>> projectsCreateNew({required String name})` -> `'projects.createNew'`.
    - `Future<Map<String, Object?>> projectsMutate(Map<String, Object?> mutation)` -> `'projects.mutate'`.
    - `Future<Map<String, Object?>> searchThreads({required String query, List<String>? projectIds, int? limit, bool? titlesOnly})` -> `'orchestration.searchThreads'`.

#### WP-1B (`W15`): Authenticated Chat Attachment Asset Loader
- **File Whitelist (ALL NEW)**:
  - `lib/src/t3/transport/t3_asset_loader.dart`
  - `test/t3/transport/t3_asset_loader_test.dart`
- **Contract**:
  - `T3AssetLoadException` with typed `T3AssetLoadFailureReason` (`invalidInput`, `invalidUrl`, `httpError`, `tooLarge`, `emptyPayload`).
  - `T3AssetLoader({http.Client Function()? httpClientFactory, int maxBytes = 10 * 1024 * 1024, int maxCacheEntries = 32})`.
  - `Future<Uint8List> loadAttachmentImage({required Uri httpBaseUrl, required String accessToken, required String attachmentId, String? fileName, String? mimeType, required Future<Map<String, Object?>> Function(Map<String, Object?>) createAssetUrl})`:
    - Validates loopback `http` `httpBaseUrl` (`127.0.0.1`, `localhost`, `::1`), non-empty `accessToken`, non-empty `attachmentId`.
    - Checks bounded LRU cache keyed by `(httpBaseUrl.authority, attachmentId)` first (and deduplicates concurrent in-flight loads for the same key, cleaning up on error!).
    - Calls `createAssetUrl({'resource': {'_tag': 'attachment', 'attachmentId': attachmentId, if (fileName != null && fileName.trim().isNotEmpty) 'fileName': fileName, if (mimeType != null && mimeType.trim().isNotEmpty) 'mimeType': mimeType, 'disposition': 'inline'}})`.
    - Validates `relativeUrl` strictly matches `^/api/assets/(?!\.{1,2}/)[\w.-]+/(?!(?:\.|%2[eE]){1,2}$)[^/\\?#\s]+$`.
    - Streams `GET httpBaseUrl.resolve(relativeUrl)` with `Authorization: Bearer $accessToken`.
    - Aborts on status != 200, declared `contentLength > maxBytes`, streamed bytes `> maxBytes`, or empty body.
    - `void clearCache()`.

#### WP-1C (`W16`): New Pure T3 Phase 3 UI Widgets & Dialogs
- **File Whitelist (ALL NEW)**:
  - `lib/src/t3/ui/widgets/t3_secret_request_card.dart`
  - `lib/src/t3/ui/widgets/t3_diff_sheet.dart`
  - `lib/src/t3/ui/widgets/t3_archived_threads_sheet.dart`
  - `lib/src/t3/ui/widgets/t3_project_editor_dialog.dart`
  - `test/t3/ui/widgets/t3_phase3_widgets_test.dart`
- **Design (decoupled from WP-1A so Wave 1 runs fully in parallel)**:
  - **`T3SecretRequestCard`**:
    - Props: `label`, `reason`, `secretStatus` (`pending`/`saved`/`declined`/`cancelled`), `delivery` (`String?`), `url` (`String?`), `placeholder` (`String?`), `fields` (`List<T3SecretFieldInput>` where `T3SecretFieldInput` has `name`, `label`, `placeholder`, `secret`, `optional`), `onSaveSingle` (`Future<void> Function(String)?`), `onSaveFields` (`Future<void> Function(Map<String, String>)?`), `onDecline` (`Future<void> Function()?`), `onOpenUrl` (`Future<void> Function(Uri)?`).
    - When `secretStatus != 'pending'`, renders compact read-only status summary (`Saved`, `Declined`, `Cancelled`) without inputs.
    - When `pending`: renders `label`, `reason`, optional `delivery == 'file'` note, optional http(s) URL button (rejecting non-http(s) schemes!), single obscured field (with visibility toggle) or multi-field form (respecting `secret` and `optional` per field; omitting empty optional fields from submitted map; requiring non-empty trimmed values for required fields), Save & Decline buttons disabled while submitting, and inline error banner on callback failure (re-enabling controls for retry).
  - **`T3DiffSheet`**:
    - Props: `threadTitle`, `loadDiff` (`Future<T3DiffViewData> Function({required bool ignoreWhitespace})`), where `T3DiffViewData` has `diff` (`String`) and `repositories` (`List<T3RepoDiffViewData>` with `name`, `relativePath`, `diff`).
    - Shows loading indicator, error state with Retry button, empty state ("No changes yet"), whitespace toggle (`Ignore whitespace`), copy button, and syntax-colored unified diff lines (`+` green tint, `-` red tint, `@@` accent) with repo tabs/selector when `repositories.isNotEmpty`.
  - **`T3ArchivedThreadsSheet`**:
    - Props: `loadArchived` (`Future<T3ArchivedThreadsData> Function()` returning `{List<T3ProjectShell> projects, List<T3ThreadShell> threads}`), `onUnarchive` (`Future<void> Function(String threadId)`), `onDelete` (`Future<void> Function(String threadId)`).
    - Shows loading, error + Retry, empty state, and archived threads grouped/labeled by project with Unarchive and Delete (with confirmation dialog) buttons, inline error feedback, and local list update on success.
  - **`T3ProjectEditorDialog`**:
    - Static helpers:
      - `showCreate(BuildContext)` returning `T3ProjectCreateDraft?` (`mode: newFolder` with `name`, OR `mode: existingPath` with `title`, `workspaceRoot`, `createIfMissing`).
      - `showRename(BuildContext, {required String initialTitle})` returning `String?`.
    - Validates non-empty trimmed inputs and absolute/non-empty workspace root when `existingPath` is chosen.

---

### Wave 2 (2 Parallel Worktrees — after Wave 1 merged)
- **WP-2A (`W17`)**: `T3AppController` (`lib/src/t3/controller/t3_app_controller.dart`, `test/t3/controller/t3_app_controller_test.dart`):
  - `ConnectionNetwork` (`observeNetwork()`), `enterBackground()`, `restoreForegroundConnection()` (mirroring Codex `AppController`!).
  - Per-thread text draft cache (`draftTextForThread` / `setDraftTextForThread`).
  - Active thread `promptSuggestion` (`subscribePromptSuggestion` lifecycle tied to active thread).
  - `subscribeCommandOutput(threadId, itemId)` returning `Stream<T3CommandOutputFrame>`.
  - `loadAttachmentImageBytes({required String attachmentId, String? fileName, String? mimeType})` via `T3AssetLoader` (cache cleared on disconnect/host switch).
  - `sendMessage` extended with `T3SendMode sendMode = T3SendMode.auto`, `String? sourcePlanThreadId`, `String? sourcePlanId`.
  - `answerSecretRequest`, `answerFeedbackRequest`.
  - `deleteThread`, `setThreadSettled`, `markThreadUnread`, `forkThread` (opens new forked thread on success), auto-`visitThread` when selecting an unread thread.
  - `loadArchivedShellSnapshot`, `loadFullThreadDiff`, `rollbackCheckpoint`.
  - `createNewProject`, `createProjectFromPath`, `updateProject` (rename/pin/archive), `deleteProject`, `refreshShell()` (full manual refresh for pull-to-refresh).
  - Remote media/document previews (`previewVideo`, `previewVisualization`, `previewDocument`, `cancelPreview`) reusing `downloadSftpInWorker`, `Attachments.channel`, `android_ssh_codex/previews`, and `DocumentPreviewKind`.
- **WP-2B (`W18`)**: `T3TurnItemTile` (`lib/src/t3/ui/widgets/t3_turn_item_tile.dart`, `test/t3/ui/widgets/t3_widgets_test.dart`):
  - Render message `attachments` in `T3UserMessageItem` & `T3AssistantMessageItem` (inline `Image.memory` thumbnail + full-screen `showImagePreview` via `loadAttachmentImage` callback, plus chips for non-image files).
  - Render `T3SecretRequestItem` via `T3SecretRequestCard`.
  - Render `T3FeedbackRequestItem` (preview summary + Send / Send with conversation / Decline callbacks when pending).
  - Render `T3LinkRequestItem` & `T3HandoffRequestItem` (clean cards with status, reason/details, and "Open in T3 Web UI" action when pending).
  - Render `T3ForkItem` & `T3ThreadCreatedItem` (compact link tiles tapping `onOpenThread(targetThreadId)`).
  - Make `T3SubagentItem` child thread tappable (`onOpenThread(childThreadId)`).
  - Add "Implement plan" button on `T3ProposedPlanItem` (when `!streaming` and `onImplementPlan != null`).
  - Live command output streaming in expanded `T3CommandExecutionItem` when `item.status == 'running'` and `subscribeCommandOutput != null`.

---

### Wave 3 (Final UI Integration — after Wave 2 merged)
- **WP-3 (`W19`)**: `lib/src/t3/ui/t3_app.dart`, `lib/src/t3/ui/t3_workspace_view.dart`, `lib/src/t3/ui/t3_thread_view.dart`, `test/t3/ui/t3_app_test.dart`, `test/t3/ui/t3_composer_settings_test.dart`:
  - `T3App`: wire `ConnectionLifecycle` + `controller.observeNetwork()`, Diagnostics export/clear menu (`Diagnostics.supported`), full `RemoteFileActions` (`download`, `previewVideo`, `previewVisualization`, `previewDocument`, `documentWorkingDirectory`, `cancelDownload`).
  - `T3WorkspaceView`: `RefreshIndicator` pull-to-refresh, unread indicator dot on `_ThreadRow`, "Archived threads" button -> `T3ArchivedThreadsSheet`, project create/rename/pin/archive/delete actions (`T3ProjectEditorDialog`), expanded thread menu (Rename, Pin/Unpin, Settle/Unsettle, Mark unread, Fork, Archive, Delete with confirm).
  - `T3ThreadView`: `SendModePicker` (`auto`/`steer`/`queue`) when run is active, `ComposerKeyboardShortcuts` (Enter to send, Ctrl+Enter newline, Tab to accept prompt suggestion), per-thread draft persistence, prompt suggestion pill bar above composer, "View diff" action -> `T3DiffSheet`, "Fork thread" action, wire `onRespondSecret`, `onRespondFeedback`, `onOpenThread`, `onImplementPlan`, `loadAttachmentImage`, `subscribeCommandOutput`.
