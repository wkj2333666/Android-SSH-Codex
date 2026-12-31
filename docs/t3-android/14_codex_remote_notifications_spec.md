# Android SSH Codex (CodexRemote) Task Notifications Spec (W34)

## 1. Goal
Deliver reliable Android system notifications (heads-up banner, sound/vibration, auto-dismissal, and tap-to-open exact task) for **Android SSH Codex (CodexRemote)**, reusing the shared native Android notification bridge already installed in both APKs (`tool/android/ThreadNotifications.kt`, `tool/android/ConnectionRuntime.kt`, `tool/android/MainActivity.kt`, `tool/configure_android_connection_service.sh`).

Notify the user whenever a remote Codex task:
1. **Requests approval** (`*requestApproval` server request: command or file change approval),
2. **Requests user input** (`item/tool/requestUserInput` server request),
3. **Completes a turn** (`turn/completed` with `status == completed`, or a previously synchronized `running` task becoming `completed` during `refreshTasks()`), or
4. **Fails or hits a usage limit** (`turn/completed` with `status == failed`, non-retrying `error` notification, or a previously synchronized `running` task becoming `failed` during `refreshTasks()`).

## 2. Native Android Layer (Already Installed — No Changes Required)
`tool/android/ThreadNotifications.kt` is already compiled into the Android SSH Codex APK via `tool/configure_android_connection_service.sh`, installed on the application-lifetime FlutterEngine in `tool/android/ConnectionRuntime.kt`, and wired into `MainActivity.kt` (`configureFlutterEngine` + `onNewIntent`) alongside `POST_NOTIFICATIONS` permission requests.
- MethodChannel: `android_ssh_codex/thread_notifications`
- Methods:
  - `'show'`: `{'threadId': String, 'title': String, 'body': String, 'category': String}` (returns `bool`; native maps `category == 'completed'` to `Notification.CATEGORY_STATUS`, all others to `Notification.CATEGORY_MESSAGE`)
  - `'cancel'`: `{'threadId': String}`
  - `'consumePendingThread'`: returns buffered `String?` and marks Dart listener ready
  - Native → Dart `'openThread'`: `{'threadId': String}`

## 3. Dart Module Design

### 3.1 `lib/src/task_notifications.dart` (new)
Self-contained CodexRemote notification channel wrapper and pure state detector (MUST NOT import anything from `lib/src/t3/`):

1. **`enum TaskNotificationKind { completed, failed, limited, approval, userInput }`**
2. **`final class TaskNotificationEvent`** with `final String threadId`, `final TaskNotificationKind kind`, `final String title`, `final String body`, value `operator ==`, `hashCode`, and `toString()`.
3. **`class TaskNotifications`**:
   - `static const channel = MethodChannel('android_ssh_codex/thread_notifications');`
   - `TaskNotifications({MethodChannel? channel, bool? supportedOverride})`
   - `bool get supported => _supportedOverride ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.android);`
   - `Future<bool> show(TaskNotificationEvent event)`: if `!supported` return `false`; invoke `'show'` with `{'threadId': event.threadId, 'title': event.title, 'body': event.body, 'category': event.kind.name}` and return `result == true`.
   - `Future<void> cancel(String threadId)`: if `!supported` return; invoke `'cancel'` with `{'threadId': threadId}`.
   - `Future<void> attachOpenHandler(void Function(String threadId) onOpenThread)`: register `'openThread'` handler on `_channel` (forwarding non-empty `threadId`), and if `supported`, invoke `'consumePendingThread'` and forward non-empty result to `onOpenThread`.
   - `void detachOpenHandler()`: `_channel.setMethodCallHandler(null)`.
4. **`class TaskNotificationDetector`**:
   - Suppression rule:
     `bool _isSuppressed(String threadId, {required String? activeTaskId, required bool viewingTasks, required bool inBackground}) => !inBackground && viewingTasks && activeTaskId == threadId;`
     - Suppress ONLY when the app is in the foreground, on `AppSection.tasks`, AND actively viewing that exact `threadId`.
     - Notify when backgrounded, on `AppSection.hosts`, viewing the task list (`activeTaskId == null`), or viewing a different task!
   - Tracks `_notifiedKeys = <String, Set<String>>{}` (deduplication), `_activeRequestNotifications = <String>{}`, and `_activeTurnNotifications = <String>{}` (separately so answering a request doesn't cancel a turn notification and vice-versa, matching `T3NotificationDetector`).
   - Helper `_composeBody(String taskTitle, String? detail)`:
     - Use non-blank `taskTitle` (fallback `'Task $threadId'`).
     - If `detail` is non-null and `detail.trim().isNotEmpty`, return `'$title · ${detail.trim()}'` (avoid duplicating if `detail.trim() == title`); otherwise return `title`.
   - Methods:
     - **`TaskNotificationEvent? onApprovalRequested(PendingApproval approval, {required String taskTitle, required String? activeTaskId, required bool viewingTasks, required bool inBackground})`**:
       - Ignore blank `approval.threadId`.
       - Dedup key: `'approval:${approval.requestId}'`. If duplicate, return `null`.
       - Record dedup key. If suppressed, return `null`.
       - Track `threadId` in `_activeRequestNotifications`.
       - Title: `approval.title.trim().isNotEmpty ? approval.title.trim() : 'Approval needed'`.
       - Body: `_composeBody(taskTitle, approval.detail)`.
       - Kind: `TaskNotificationKind.approval`.
     - **`TaskNotificationEvent? onUserInputRequested(UserInputRequest request, {required String taskTitle, required String? activeTaskId, required bool viewingTasks, required bool inBackground})`**:
       - Ignore blank `request.threadId`.
       - Dedup key: `'input:${request.id}'`. If duplicate, return `null`.
       - Record dedup key. If suppressed, return `null`.
       - Track `threadId` in `_activeRequestNotifications`.
       - Title: `'Input needed'`.
       - Body: `_composeBody(taskTitle, request.questions.first.question)`.
       - Kind: `TaskNotificationKind.userInput`.
     - **`TaskNotificationEvent? onTurnCompleted({required String threadId, required TaskStatus status, required String taskTitle, String? turnId, TaskTurnIssue? issue, required String? activeTaskId, required bool viewingTasks, required bool inBackground})`**:
       - Ignore blank `threadId`.
       - If `status == TaskStatus.completed`:
         - Dedup key: `turnId != null && turnId.isNotEmpty ? 'done:$turnId' : 'done:${++_fallbackSequence}'`.
         - If duplicate or suppressed (still record key when suppressed so it never replays later), return `null`.
         - Track `threadId` in `_activeTurnNotifications`.
         - Return `TaskNotificationEvent(threadId: threadId, kind: TaskNotificationKind.completed, title: 'Task completed', body: _displayTitle(taskTitle, threadId))`.
       - If `status == TaskStatus.failed`:
         - Delegate to failure logic using `turnId: issue?.turnId ?? turnId` and `issue`.
       - All other statuses (`interrupted`, `running`, `queued`, `unknown`): return `null`.
     - **`TaskNotificationEvent? onTurnIssue({required String threadId, required TaskTurnIssue issue, required String taskTitle, required String? activeTaskId, required bool viewingTasks, required bool inBackground})`**:
       - Ignore blank `threadId`.
       - Uses the SAME failure dedup key `'fail:${issue.turnId}'` as `onTurnCompleted(..., status: TaskStatus.failed, ...)`, so when Codex emits both `error (willRetry: false)` and `turn/completed (failed)` for the same `turnId`, **at most one** notification is emitted!
       - Usage limit detection: `code = issue.code?.toLowerCase() ?? ''`; `limited = code.contains('usagelimit') || code.contains('usage_limit')`.
       - Kind: `limited ? TaskNotificationKind.limited : TaskNotificationKind.failed`.
       - Title: `limited ? 'Usage limit reached' : 'Task failed'`.
       - Body: `_composeBody(taskTitle, issue.message)`.
       - Record dedup key; if duplicate or suppressed, return `null`.
       - Track `threadId` in `_activeTurnNotifications`.
     - **`({List<TaskNotificationEvent> notify, List<String> cancelThreadIds}) onTasksRefreshed({required Map<String, TaskRecord> previous, required Map<String, TaskRecord> next, required bool initialized, required String? activeTaskId, required bool viewingTasks, required bool inBackground})`**:
       - Auto-dismiss: for any thread currently tracked in `_activeTurnNotifications` or `_activeRequestNotifications` that is no longer present in `next` (e.g. archived/deleted), call `markDismissed(id)` and include `id` in `cancelThreadIds`.
       - If `!initialized`: return `(notify: const [], cancelThreadIds: cancelThreadIds)` — NEVER fire notifications for historical completed/failed tasks on initial host connect!
       - For each `(id, task)` in `next.entries`:
         - Let `prev = previous[id]`.
         - Only fire if `prev != null && prev.status == TaskStatus.running` and `task.status` is `TaskStatus.completed` or `TaskStatus.failed`.
         - Dedup key: `'refresh-${task.status.name}:${task.updatedAt.toUtc().toIso8601String()}'`.
         - If `_recordKey(id, key)` and not suppressed:
           - Emit `completed` (`'Task completed'`) or `failed` (`'Task failed'`) with `body: _displayTitle(task.title, id)` and track `id` in `_activeTurnNotifications`.
     - **`bool onRequestsRemaining(String threadId, {required bool hasPendingRequests})`**:
       - Returns `true` (caller cancels Android notification) iff `!hasPendingRequests && _activeRequestNotifications.remove(threadId) && !_activeTurnNotifications.contains(threadId)`.
     - **`bool onTurnStarted(String threadId)`**:
       - Removes `threadId` from `_activeTurnNotifications`. Returns `true` iff it was present and `!_activeRequestNotifications.contains(threadId)`.
     - **`bool onTaskViewed(String threadId)`**:
       - Removes `threadId` from both `_activeTurnNotifications` and `_activeRequestNotifications`. Returns `true` if either was present.
     - **`void markDismissed(String threadId)`**: removes `threadId` from both active sets.
     - **`List<String> takeAllActiveNotificationThreadIds()`**: returns all currently active thread IDs and clears both active sets.
     - **`void reset()`**: clears `_notifiedKeys`, `_activeRequestNotifications`, and `_activeTurnNotifications`.

### 3.2 `lib/src/app_controller.dart`
1. **Dependency injection**:
   - Add optional `TaskNotifications? notifications` parameter to:
     - `AppController({required ProfileStore store, TaskNotifications? notifications})`
     - `AppController.withRpcTransportForTesting({required ProfileStore store, required Future<RpcTransport> Function(HostProfile) openTransport, TaskNotifications? notifications})`
     - `AppController.memory({List<TaskSnapshot> cachedTasks = const [], List<RemoteModel> cachedModels = const [], ProfileStore? store, TaskNotifications? notifications})`
     - `AppController.connectedForTesting({required JsonRpcClient rpc, List<TaskSnapshot> cachedTasks = const [], ProfileStore? store, String hostId = 'test', Future<String> Function()? createAnonymousWorkspace, TaskNotifications? notifications})`
   - Also subscribe `controller._requestSubscription = rpc.serverRequests.listen((request) => controller._handleServerRequest(controller._connectionAttempt, request))` in `AppController.connectedForTesting` so tests can exercise live approval and user-input server requests over `JsonRpcClient`.
   - Expose `TaskNotifications get notifications => _notifications;`.
   - Private fields:
     - `final TaskNotifications _notifications;`
     - `final TaskNotificationDetector _notificationDetector = TaskNotificationDetector();`
     - `String? _pendingNotificationTaskId;`
     - `bool _hasRefreshedTasks = false;`
2. **Helper methods**:
   - `_showNotification(TaskNotificationEvent event)`: calls `_notifications.show(event)` inside `try/catch`, recording errors via `Diagnostics.record('codex.notificationFailed', Diagnostics.errorFields(error))` (never breaks connection or swallows silently).
   - `_cancelNotification(String threadId)`: calls `_notifications.cancel(threadId)` inside `try/catch`, recording errors via `Diagnostics.record('codex.notificationFailed', Diagnostics.errorFields(error))`.
   - `_cancelAllTrackedNotifications()`: cancels every thread ID from `_notificationDetector.takeAllActiveNotificationThreadIds()`.
   - `_hasPendingRequestsForThread(String threadId)`: true if any `_approvals` or `_userInputRequests` has matching `threadId`.
   - `_taskTitleForNotification(String threadId)`: returns trimmed `_taskReducer.state.tasks[threadId]?.title` if non-empty, else `'Task $threadId'`.
3. **Notification triggers**:
   - In `_handleServerRequest`:
     - On valid `UserInputRequest`: notify via `_notificationDetector.onUserInputRequested(...)` and `unawaited(_showNotification(alert))` if non-null.
     - On `PendingApproval`: notify via `_notificationDetector.onApprovalRequested(...)` and `unawaited(_showNotification(alert))` if non-null.
   - In `_handleNotification`:
     - On `serverRequest/resolved`: after removing matching request(s), if `threadId is String && threadId.isNotEmpty` and `_notificationDetector.onRequestsRemaining(threadId, hasPendingRequests: _hasPendingRequestsForThread(threadId))`, call `unawaited(_cancelNotification(threadId))`.
     - On `turn/started`: if `threadId != null && _notificationDetector.onTurnStarted(threadId)`, call `unawaited(_cancelNotification(threadId))`.
     - On `turn/completed`: if `threadId != null && event?.status != null`, call `_notificationDetector.onTurnCompleted(...)` (passing `turnId`, `issue`, `status: event!.status!`, `taskTitle: _taskTitleForNotification(threadId)`, etc.) and `unawaited(_showNotification(alert))` if non-null.
     - On `error` (`issue != null` when `method != 'turn/completed'`): if `threadId != null`, call `_notificationDetector.onTurnIssue(...)` and `unawaited(_showNotification(alert))` if non-null.
   - In `refreshTasks`:
     - Capture `final previousTasks = _taskReducer.state.tasks;` immediately BEFORE `_taskReducer.applyRefresh(...)`.
     - Immediately AFTER `_taskReducer.applyRefresh(...)`, call:
       ```dart
       final alerts = _notificationDetector.onTasksRefreshed(
         previous: previousTasks,
         next: _taskReducer.state.tasks,
         initialized: _hasRefreshedTasks,
         activeTaskId: _selectedTaskId,
         viewingTasks: _section == AppSection.tasks,
         inBackground: _inBackground,
       );
       _hasRefreshedTasks = true;
       for (final id in alerts.cancelThreadIds) {
         unawaited(_cancelNotification(id));
       }
       for (final alert in alerts.notify) {
         unawaited(_showNotification(alert));
       }
       ```
4. **Auto-dismissal**:
   - `answerApproval`: after removing the approval, if `approval.threadId.isNotEmpty && _notificationDetector.onRequestsRemaining(approval.threadId, hasPendingRequests: _hasPendingRequestsForThread(approval.threadId))`, call `unawaited(_cancelNotification(approval.threadId))`.
   - `answerUserInput`: after removing the user input request, if `_notificationDetector.onRequestsRemaining(request.threadId, hasPendingRequests: _hasPendingRequestsForThread(request.threadId))`, call `unawaited(_cancelNotification(request.threadId))`.
   - `selectTask(String taskId)`: call `_notificationDetector.markDismissed(taskId)` and `unawaited(_cancelNotification(taskId))` (ensures even notifications that survived process restart are dismissed when opening that task).
   - `selectSection(AppSection section)`: if switching to `AppSection.tasks` while `!_inBackground && _selectedTaskId != null && _notificationDetector.onTaskViewed(_selectedTaskId!)`, call `unawaited(_cancelNotification(_selectedTaskId!))`.
   - `restoreForegroundConnection()`: after setting `_inBackground = false`, if `_section == AppSection.tasks && _selectedTaskId != null && _notificationDetector.onTaskViewed(_selectedTaskId!)`, call `unawaited(_cancelNotification(_selectedTaskId!))`.
   - Explicit host switch (`connectHost` when `!preserveWorkspace`) / `disconnect()` / `deleteProfile` of active workspace: cancel tracked notifications via `_cancelAllTrackedNotifications()`, call `_notificationDetector.reset()`, and reset `_hasRefreshedTasks = false`. (Do NOT reset `_notificationDetector` or `_hasRefreshedTasks` on transient `_handleTransportLoss` reconnects!)
5. **Tap-to-open task (`openTaskFromNotification`)**:
   - `Future<void> openTaskFromNotification(String taskId) async`:
     - Ignore empty/whitespace `taskId`.
     - If `_section != AppSection.tasks`: set `_section = AppSection.tasks` and `notifyListeners()`.
     - If `isConnected`:
       - `_pendingNotificationTaskId = null;`
       - `await selectTask(taskId);`
     - Else:
       - `_pendingNotificationTaskId = taskId;`
   - Private `_openPendingNotificationTask()`:
     - If `_pendingNotificationTaskId` is non-null and `isConnected`, clear `_pendingNotificationTaskId` and invoke `unawaited(openTaskFromNotification(taskId).catchError(...))` (recording `codex.notificationOpenFailed` on error).
   - In `_openConnection`: right after `published = true` and `refreshTasks(resetPages: true)`:
     - If `_pendingNotificationTaskId != null`, call `_openPendingNotificationTask()` instead of `_reloadSelectedTask()`; otherwise keep existing `(reconnecting || preserveWorkspace) && !_historyLoadState.isInitialLoading` → `_reloadSelectedTask()`.

### 3.3 `lib/src/app.dart`
In `_AndroidSshCodexAppState`:
- `initState()`: attach `widget.controller.notifications.attachOpenHandler((threadId) => _openFromNotification(widget.controller, threadId))` (catching errors with `Diagnostics.record('codex.notificationAttachFailed', Diagnostics.errorFields(error))`).
- `didUpdateWidget(AndroidSshCodexApp oldWidget)`: if `oldWidget.controller != widget.controller`, detach old controller's handler and attach new controller's handler.
- `dispose()`: call `widget.controller.notifications.detachOpenHandler()`.
- `_openFromNotification(AppController controller, String threadId)`: if `mounted && widget.controller == controller`, call `unawaited(controller.openTaskFromNotification(threadId).catchError((error) => Diagnostics.record('codex.notificationOpenFailed', Diagnostics.errorFields(error))))`.

### 3.4 Version Alignment
- Update `t3AndroidClientAppVersion` in `lib/src/t3/transport/t3_http_auth_client.dart` from `'0.5.11'` to `'0.5.12'` and update `test/t3/transport/t3_http_auth_client_test.dart` so both APKs built from `v0.5.12` report `0.5.12`.

## 4. Strict File Whitelist (W34)
1. `lib/src/task_notifications.dart` (new)
2. `lib/src/app_controller.dart`
3. `lib/src/app.dart`
4. `lib/src/t3/transport/t3_http_auth_client.dart`
5. `test/task_notifications_test.dart` (new)
6. `test/t3/transport/t3_http_auth_client_test.dart`

## 5. Acceptance Criteria & Verification
1. `test/task_notifications_test.dart` covers:
   - `TaskNotifications` MethodChannel calls (`show`, `cancel`, `attachOpenHandler` + `consumePendingThread`, `openThread`, `detachOpenHandler`, non-Android suppression).
   - `TaskNotificationDetector` unit tests for approvals, user input, completions, failures, usage limits, dedup of `error` + `turn/completed(failed)` for same `turnId`, ignoring `interrupted`, suppression only when foreground + `AppSection.tasks` + matching task, `onTasksRefreshed` initial suppression + live `running -> completed/failed` + archived cancel, and auto-dismiss transitions.
   - `AppController` integration tests with fake `JsonRpcClient` + fake `TaskNotifications`: live approvals, user input, completions, failures/limits, remote `serverRequest/resolved` & local answer auto-cancel, `refreshTasks` transitions without initial-load spam, foreground suppression vs background delivery, `selectTask`/`restoreForegroundConnection`/`selectSection` dismissal, tap-to-open both connected and buffered during connection setup, and host-switch/disconnect reset.
   - `AndroidSshCodexApp` widget test verifying native `openThread` and cold-start `consumePendingThread` open the tapped task from `AppSection.hosts`.
2. Verification commands pass cleanly:
   - `dart format --output=none --set-exit-if-changed lib/src/task_notifications.dart lib/src/app_controller.dart lib/src/app.dart lib/src/t3/transport/t3_http_auth_client.dart test/task_notifications_test.dart test/t3/transport/t3_http_auth_client_test.dart`
   - `flutter analyze`
   - `flutter test test/task_notifications_test.dart test/task_controls_test.dart test/app_controller_connection_test.dart test/app_controller_startup_test.dart test/t3/transport/t3_http_auth_client_test.dart`
   - `bash test/tool/android_connection_service_test.sh && bash test/tool/android_t3_build_test.sh`
