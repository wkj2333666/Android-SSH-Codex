# Android SSH T3 Thread Notifications Spec (`v0.5.9`)

## 1. Goal
Deliver reliable Android system notifications (heads-up banner + sound/vibration + tap-to-open exact thread) whenever a remote T3 thread:
1. **Completes a run** (`Done` / unread completion),
2. **Fails or hits a usage limit** (`Failed` / `Limited`),
3. **Requests approval or user input** (`Approval needed` / `Input needed` via `pendingRuntimeRequest` — including subagent threads!), or
4. **Displays an interactive input card while backgrounded** (`secret_request`, `feedback_request`, `link_request`, `handoff_request` on the active thread).

Notifications work while the app is in the background (powered by the existing `ConnectionService` + `ConnectionRuntime` shared FlutterEngine) and auto-dismiss when the user opens the thread or reads it on another device (T3 Desktop).

## 2. Workstreams

### W29 — Native Android `ThreadNotifications` Bridge & Tap-to-Open Intent Plumbing
**File whitelist:**
- `tool/android/ThreadNotifications.kt` (new)
- `tool/android/ConnectionRuntime.kt`
- `tool/android/MainActivity.kt`
- `tool/configure_android_connection_service.sh`
- `test/tool/android_connection_service_test.sh`

**Requirements:**
1. **`tool/android/ThreadNotifications.kt`**:
   - MethodChannel name: `"android_ssh_codex/thread_notifications"`.
   - Dedicated NotificationChannel: ID `"t3_thread_alerts"`, name `"Thread alerts"`, `NotificationManager.IMPORTANCE_HIGH` (separate from the silent `IMPORTANCE_LOW` `"ssh_connection"` foreground service channel).
   - `const val EXTRA_OPEN_THREAD_ID = "openThreadId"` and `private const val NOTIFICATION_ID = 4200`.
   - `install(context: Context, messenger: BinaryMessenger)`:
     - Registers MethodChannel on the application-lifetime FlutterEngine (works even when `MainActivity` is stopped/destroyed while `ConnectionService` keeps SSH alive!).
     - `"show"`: validates non-blank `threadId`, `title`, `body` (returns `INVALID_ARGS` error if missing). Checks `NotificationManager.areNotificationsEnabled()` AND on API 33+ `context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED`; if not permitted, returns `false` cleanly without throwing. Ensures channel `"t3_thread_alerts"` exists, builds notification with `R.drawable.ic_connection`, `setContentTitle(title)`, `setContentText(body)`, `setStyle(Notification.BigTextStyle().bigText(body))`, `setAutoCancel(true)`, `setCategory(if (category == "completed") Notification.CATEGORY_STATUS else Notification.CATEGORY_MESSAGE)`, and `PendingIntent.getActivity(app, threadId.hashCode(), Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP).putExtra(EXTRA_OPEN_THREAD_ID, threadId), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)`. Calls `manager.notify(threadId, NOTIFICATION_ID, notification)` (per-thread tag so different threads get independent notifications and same-thread updates coalesce!) and returns `true`.
     - `"cancel"`: extracts non-blank `threadId`, calls `manager.cancel(threadId, NOTIFICATION_ID)`, returns `null`.
     - `"consumePendingThread"`: marks Dart listener ready (`dartReady = true`), returns and clears any buffered `pendingOpenThreadId`.
   - `dispatchOpenThread(threadId: String?)`:
     - Ignores null/blank. Under synchronization: if `!dartReady`, buffers `pendingOpenThreadId = threadId`; if `dartReady`, posts to main looper `channel?.invokeMethod("openThread", mapOf("threadId" to threadId))`.
   - `detachDartListener()` (optional, not required to clear channel since channel is app-lifetime).
2. **`tool/android/ConnectionRuntime.kt`**:
   - Call `ThreadNotifications.install(app, created.dartExecutor.binaryMessenger)` in `obtain(context)` alongside `PublicDownloads.install(...)`.
3. **`tool/android/MainActivity.kt`**:
   - Helper `handleNotificationIntent(intent: Intent?)`: extracts `intent?.getStringExtra(ThreadNotifications.EXTRA_OPEN_THREAD_ID)`, removes the extra via `intent?.removeExtra(ThreadNotifications.EXTRA_OPEN_THREAD_ID)` so rotation/relaunch never replays it, and calls `ThreadNotifications.dispatchOpenThread(threadId)`.
   - Invoke `handleNotificationIntent(intent)` in `configureFlutterEngine` AND `override fun onNewIntent(intent: Intent)` (calling `super.onNewIntent(intent)`, `setIntent(intent)`, `handleNotificationIntent(intent)`).
4. **`tool/configure_android_connection_service.sh`** & **`test/tool/android_connection_service_test.sh`**:
   - Copy `ThreadNotifications.kt` into `$kotlin_dir/` and assert byte-for-byte copy + `ConnectionRuntime.kt` install + `MainActivity.kt` `onNewIntent` / `handleNotificationIntent` + `"t3_thread_alerts"` / `IMPORTANCE_HIGH` in `test/tool/android_connection_service_test.sh`.

### W30 — Dart `T3ThreadNotifications` Channel Wrapper, `pendingRequestId` & Pure `T3NotificationDetector`
**File whitelist:**
- `lib/src/t3/model/t3_shell_models.dart`
- `lib/src/t3/transport/t3_thread_notifications.dart` (new)
- `test/t3/state/t3_models_and_commands_test.dart`
- `test/t3/transport/t3_thread_notifications_test.dart` (new)

**Requirements:**
1. **`lib/src/t3/model/t3_shell_models.dart`**:
   - Add `final String? pendingRequestId;` to `T3ThreadShell` (optional constructor parameter defaulting to `null`, populated from `request.id('id')` when `pendingRuntimeRequest != null` in `T3ThreadShell.fromJson`).
2. **`lib/src/t3/transport/t3_thread_notifications.dart`**:
   - `enum T3NotificationKind { completed, failed, limited, approval, userInput, secretRequest, feedbackRequest, linkRequest, handoffRequest }`
   - `final class T3ThreadNotificationEvent` with `threadId`, `kind`, `title`, `body` (plus value equality/`hashCode`).
   - `class T3ThreadNotifications`:
     - `static const channel = MethodChannel('android_ssh_codex/thread_notifications');`
     - `bool get supported => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;`
     - `Future<bool> show(T3ThreadNotificationEvent event)`: if `!supported` returns `false`; otherwise calls `channel.invokeMethod<bool>('show', {...}) ?? false`.
     - `Future<void> cancel(String threadId)`: if `!supported` returns immediately; otherwise calls `channel.invokeMethod<void>('cancel', {'threadId': threadId})`.
     - `Future<void> attachOpenHandler(void Function(String threadId) onOpenThread)`: sets `channel.setMethodCallHandler` for `'openThread'` (reading `threadId` string arg), and if `supported`, calls `channel.invokeMethod<String>('consumePendingThread')` and forwards non-empty result to `onOpenThread`.
     - `void detachOpenHandler()`: clears `channel.setMethodCallHandler(null)`.
   - `class T3NotificationDetector`:
     - `({List<T3ThreadNotificationEvent> notify, List<String> cancelThreadIds}) onShellTransition({required T3ShellState previous, required T3ShellState next, required String? activeThreadId, required bool inBackground})`:
       - Auto-dismiss: for any thread currently tracked as having an active notification, if it was removed from `next.threads` OR (`!thread.unread && !thread.hasUnreadFailure && thread.pendingRequestId == null`), emit its `threadId` in `cancelThreadIds` and untrack it (works even on reconnect snapshots so reading on T3 Desktop auto-dismisses phone notifications!).
       - Initial/reconnect snapshot suppression: if `!previous.isSynchronized || !next.isSynchronized`, return `(notify: const [], cancelThreadIds: cancelThreadIds)`.
       - Live delta notifications: for each thread in `next.threads.values`, let `prev = previous.threads[thread.id]` and `suppressed = !inBackground && activeThreadId == thread.id`:
         1. **Pending runtime request (approval / user_input)** — applies to BOTH listed threads AND subagent threads: if `thread.pendingRequestId != null && thread.pendingRequestId != prev?.pendingRequestId`: dedup key `'req:${thread.pendingRequestId}'`; if not previously notified, mark notified, and if `!suppressed` emit `approval` (`'Approval needed'`) or `userInput` (`'Input needed'`) with `body: thread.title` and track thread as actively notified.
         2. **Unread failure / usage limit** (only when `thread.isListed`): if `thread.hasUnreadFailure && prev?.hasUnreadFailure != true`: dedup key `'fail:${(thread.latestRunCompletedAt ?? thread.latestRunStartedAt ?? thread.latestRunRequestedAt ?? thread.updatedAt).toIso8601String()}'`; if not previously notified, mark notified, and if `!suppressed` emit `limited` (`'Usage limit reached'`) or `failed` (`'Thread failed'`) with `body: thread.title` and track thread as actively notified.
         3. **Unread completion (`Done`)** (only when `thread.isListed`): if `thread.displayStatus == T3ThreadDisplayStatus.done && prev?.displayStatus != T3ThreadDisplayStatus.done`: dedup key `'done:${(thread.latestRunCompletedAt ?? thread.updatedAt).toIso8601String()}'`; if not previously notified, mark notified, and if `!suppressed` emit `completed` (`'Thread completed'`) with `body: thread.title` and track thread as actively notified.
     - `List<T3ThreadNotificationEvent> onActiveThreadTransition({required T3ThreadStreamState previous, required T3ThreadStreamState next, required bool inBackground})`:
       - Only fires when `inBackground && previous.projection != null && next.projection != null && previous.projection!.thread.id == next.projection!.thread.id`.
       - Finds newly pending interactive cards in `next.projection!.turnItems` whose ID was not pending in `previous.projection!.turnItems`:
         - `T3SecretRequestItem` (`secretStatus == 'pending'`) -> `secretRequest`, title `'Input needed'`, body `'${threadTitle} · ${item.label}'`
         - `T3FeedbackRequestItem` (`feedbackStatus == 'pending'`) -> `feedbackRequest`, title `'Input needed'`, body `threadTitle`
         - `T3LinkRequestItem` (`linkStatus == 'pending'`) -> `linkRequest`, title `'Action needed'`, body `threadTitle`
         - `T3HandoffRequestItem` (`handoffStatus == 'pending'`) -> `handoffRequest`, title `'Action needed'`, body `threadTitle`
       - Deduplicated by `'item:${item.id}'` and tracks `thread.id` as actively notified.
     - `void markDismissed(String threadId)` and `void reset()`.

### W31 — Wire Notifications & Tap-to-Open Thread into `T3AppController` & `T3App` (Wave 2)
**File whitelist:**
- `lib/src/t3/controller/t3_app_controller.dart`
- `lib/src/t3/ui/t3_app.dart`
- `lib/src/t3/transport/t3_http_auth_client.dart` (`t3AndroidClientAppVersion = '0.5.9'`)
- `test/t3/transport/t3_http_auth_client_test.dart`
- `test/t3/controller/t3_app_controller_test.dart`
- `test/t3/ui/t3_app_test.dart`
