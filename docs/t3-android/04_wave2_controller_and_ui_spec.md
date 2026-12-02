# Android SSH T3 — Wave 2 Specification (Controller & Native Flutter UI)

> Status: **FROZEN (Wave 2)**  
> Builds on merged Wave 1 (`lib/src/t3/transport/*`, `lib/src/t3/rpc/*`, `lib/src/t3/model/*`, `lib/src/t3/state/*`, `tool/prepare_android_t3.sh`).

---

## 1. Work Package 5 (`W5`): `T3AppController` & Connection Orchestration

### File Whitelist (ONLY these files)
- `lib/src/t3/controller/t3_app_controller.dart`
- `test/t3/controller/t3_app_controller_test.dart`

### Public Contract
- `enum T3ConnectionPhase { disconnected, connecting, connected, reconnecting }`
- `enum T3ConnectionStage { ssh, discovery, tunnel, descriptor, auth, websocket, config, shell }`
- `final class T3ConnectionError`: `stage`, `message`, `canAutoStartServer` (`true` ONLY when `T3DiscoveryException.reason == T3DiscoveryFailureReason.serverNotRunning`), `rawError`.
- `final class T3AppController extends ChangeNotifier`:
  - Injectable dependencies (with sensible production defaults so `T3AppController()` works out-of-the-box in `lib/main_t3.dart` AND is 100% deterministic in unit tests!):
    - `ProfileStore store` (default: `SecureProfileStore()`)
    - `ConnectionKeepAlive keepAlive` (default: `ConnectionKeepAlive()`)
    - `SshConnector? sshConnector` / injectable `T3SshConnectFn`
    - `T3RemoteDiscovery discovery` (default: `const T3RemoteDiscovery()`)
    - `T3HttpAuthClient httpClient` (default: `const T3HttpAuthClient()`)
    - `T3TunnelOpener tunnelOpener` (default: `T3TunnelSession.open`)
    - `T3WebSocketOpener webSocketOpener` (default: `WebSocketChannel.connect`)
    - `String Function() idGenerator` (default: cryptographically random UUID v4 using `dart:math` `Random.secure()`)
    - `DateTime Function() clock` (default: `() => DateTime.now().toUtc()`)
  - **Host & Lifecycle State**:
    - `List<HostProfile> get profiles`
    - `String? get selectedHostId` / `HostProfile? get selectedHost`
    - `T3ConnectionPhase get phase`
    - `T3ConnectionStage? get stage`
    - `T3ConnectionError? get lastError`
    - `bool get isConnected` (`phase == T3ConnectionPhase.connected`)
    - `T3DiscoveredServer? get discoveredServer`
    - `T3EnvironmentDescriptor? get environment`
    - `T3ServerConfig? get serverConfig`
    - `Uri? get webUiBaseUrl` (returns `tunnel.httpBaseUrl` when connected — used for WebView T3 fallback!)
    - `PortForwardManager get portForwards`
  - **Shell & Thread State**:
    - `T3ShellState get shellState`
    - `List<T3ProjectShell> get projects` (sorted: pinned first, then alphabetical by title; excludes archived)
    - `List<T3ThreadShell> threadsForProject(String projectId)` (sorted: pinned first, then newest `updatedAt` desc)
    - `String? get activeThreadId`
    - `T3ThreadStreamState get activeThreadState`
    - `bool get isLoadingOlderHistory`
    - `bool get isDispatchingCommand`
  - **Host Profile Methods**:
    - `Future<void> initialize()` (loads saved profiles + restores saved port forward rules)
    - `Future<HostSecret> readSecret(String profileId)`
    - `Future<void> saveProfile(HostProfile profile, HostSecret secret)`
    - `Future<void> deleteProfile(String profileId)`
  - **Connection Methods**:
    - `Future<void> connectHost(HostProfile profile, {required HostKeyPrompt onHostKey, bool allowAutoStart = false})`
      1. Cleanly closes any previous session (never stopping external remote `t3` server).
      2. Sets `phase = connecting`, enables `ConnectionKeepAlive` (on Android; non-fatal warning recorded in diagnostics if notification permission disabled — must NOT block connection!).
      3. Connects SSH via `SshConnector` → `stage = ssh`.
      4. Runs `discovery.discover(runSsh)` → `stage = discovery`. If `serverNotRunning` and `allowAutoStart == true`, invokes `discovery.startServer(...)`. Otherwise surfaces `T3ConnectionError(canAutoStartServer: true)` and disconnects cleanly (NEVER silently auto-starts when `allowAutoStart == false`!).
      5. Opens `T3TunnelSession` on phone loopback → `stage = tunnel`.
      6. Verifies `httpClient.fetchEnvironmentDescriptor(tunnel.httpBaseUrl)` → `stage = descriptor` (rejects protocol mismatch!).
      7. Obtains Bearer token: reuses in-memory token for this host if valid, otherwise runs `discovery.createPairingCredential` + `httpClient.exchangePairingCredential` → `stage = auth`.
      8. Mints WS ticket via `httpClient.issueRpcWebSocketTicket`; on `T3AuthException(unauthorized)`, clears cached bearer token and re-pairs **at most once** (explicit 1-shot re-auth, never infinite loop!).
      9. Connects `WebSocketChannel` + `T3EffectRpcClient` + `T3RpcService` → `stage = websocket`.
      10. Fetches `serverGetConfig()` → `stage = config`, parses `T3ServerConfig`.
      11. Subscribes `subscribeShell(afterSequence: ...)` → `stage = shell`; attaches `PortForwardManager` to the SSH client; transitions to `phase = connected`.
      12. Watches `rpcClient.done`: if disconnected involuntarily while not explicitly disconnected by user, transitions to `phase = reconnecting` and triggers bounded exponential-backoff reconnect (1s, 2s, 4s, 8s, max 15s, max 5 attempts) without auto-replaying any pending user mutation!
    - `Future<void> disconnect()` (cancels reconnect, closes RPC + tunnel + SSH, disables `ConnectionKeepAlive`, never kills remote `t3`).
    - `Future<void> reconnectNow({required HostKeyPrompt onHostKey})`
  - **Thread & Command Methods** (all require `isConnected`, otherwise throw `StateError`):
    - `Future<void> selectThread(String? threadId)` (cancels previous thread subscription, opens `subscribeThread(threadId, acceptBoundedSnapshot: true)` and feeds every item through `T3ThreadReducer.apply`; keeps `activeThreadId` synced across reconnects!).
    - `Future<void> loadOlderHistory()` (guards against concurrent load and null `historyCursor`; calls `httpClient.fetchThreadHistoryPage` and applies `T3ThreadReducer.prependHistoryPage`).
    - `Future<String> createThread({required String projectId, required String title, required T3ModelSelection modelSelection, required T3RuntimeMode runtimeMode, required T3InteractionMode interactionMode, String? branch, String? worktreePath})` (generates unique `threadId`, dispatches `T3Commands.createThread`, selects the new thread, returns `threadId`).
    - `Future<void> sendMessage({required String threadId, required String text, required T3ModelSelection modelSelection})` (dispatches `T3Commands.dispatchMessage`).
    - `Future<void> interruptActiveRun(String threadId)` (interrupts `activeThreadState.activeRun` via `T3Commands.interruptRun`).
    - `Future<void> forceStopThread(String threadId)` (calls `rpcService.forceStopThread(threadId)`).
    - `Future<void> respondToApproval({required String threadId, required String requestId, required T3ApprovalDecision decision, String? feedback})`
    - `Future<void> respondToUserInput({required String threadId, required String requestId, required Map<String, List<String>> answers})`
    - `Future<void> dismissUserInput({required String threadId, required String requestId})`
    - `Future<void> updateModelSelection(String threadId, T3ModelSelection modelSelection)`
    - `Future<void> updateRuntimeMode(String threadId, T3RuntimeMode runtimeMode)`
    - `Future<void> updateInteractionMode(String threadId, T3InteractionMode interactionMode)`
    - `Future<void> renameThread(String threadId, String title)`
    - `Future<void> setThreadArchived(String threadId, {required bool archived})`
    - `Future<void> setThreadPinned(String threadId, {required bool pinned})`
    - `Future<Uri> buildAuthenticatedWebUiUri({String? threadId})` (returns `http://127.0.0.1:<localPort>/` or `/threads/<threadId>` when connected, throwing `StateError` if disconnected).

### Hard Red Lines for W5
- ZERO silent fallback: never swallow SSH/discovery/auth/RPC errors; every connect failure sets `lastError` with exact `stage` and `message` and cleans up partially opened tunnel/SSH resources!
- ZERO auto-replay of failed `sendMessage` / `dispatchCommand` on reconnect.
- ZERO modification to any file outside W5 whitelist.

---

## 2. Work Package 6a (`W6a`): Pure T3 UI Widget Library (Parallel with W5!)

### File Whitelist (ONLY these files)
- `lib/src/t3/ui/widgets/t3_provider_badge.dart`
- `lib/src/t3/ui/widgets/t3_turn_item_tile.dart`
- `lib/src/t3/ui/widgets/t3_approval_card.dart`
- `lib/src/t3/ui/widgets/t3_user_input_card.dart`
- `lib/src/t3/ui/widgets/t3_model_picker_sheet.dart`
- `test/t3/ui/widgets/t3_widgets_test.dart`

### Requirements
1. **Depends ONLY on `lib/src/t3/model/*` (W3) and existing `lib/src/ui/widgets/markdown_content.dart` — ZERO dependency on `T3AppController`!**
2. `T3ProviderBadge({required String providerInstanceId, String? label, Key? key})`:
   - Renders a compact Material 3 chip/pill distinguishing `codex`, `antigravity`, `claudeAgent`, etc.
3. `T3TurnItemTile({required T3TurnItem item, T3RuntimeRequest? runtimeRequest, Future<void> Function(String requestId, T3ApprovalDecision decision, String? feedback)? onRespondApproval, Future<void> Function(String requestId, Map<String, List<String>> answers)? onRespondUserInput, Future<void> Function(String requestId)? onDismissUserInput, Key? key})`:
   - Uses an **exhaustive `switch (item)`** over ALL 16 public `T3TurnItem` subclasses (ZERO wildcard `_ =>`!).
   - Renders `T3UserMessageItem`, `T3AssistantMessageItem` (with streaming indicator when `streaming == true`), and `T3ProposedPlanItem` using existing `MarkdownContent` (preserving GFM + LaTeX math rendering!).
   - Renders `T3ReasoningItem`, `T3CommandExecutionItem`, `T3FileChangeItem`, `T3FileSearchItem`, `T3WebSearchItem`, `T3TodoListItem`, `T3SubagentItem` as compact collapsible `ExpansionTile`/cards with bounded scrollable body height so long tool outputs never blow up timeline scrolling.
   - Renders `T3ApprovalRequestItem` via `T3ApprovalCard` (showing interactive buttons ONLY when `runtimeRequest?.status == T3RuntimeRequestStatus.pending`, otherwise showing resolved status badge).
   - Renders `T3UserInputRequestItem` via `T3UserInputCard` (interactive when pending, summary when resolved).
   - Renders `T3ErrorItem`, `T3SystemNoticeItem`, `T3RunInterruptItem`, and `T3UnknownTurnItem` clearly without crashing.
4. `T3ApprovalCard`: supports provider-advertised `options` or default Accept / Session / Decline buttons, optional feedback text field, disables buttons while submission future is in flight, surfaces submission errors explicitly (never swallows!).
5. `T3UserInputCard`: supports single-select (`Radio`), multi-select (`Checkbox`), optional `allowCustomAnswer` free-text input, `Submit` and `Dismiss` actions, disables while in flight, surfaces submission errors explicitly.
6. `T3ModelPickerSheet`:
   - Inputs: `List<T3Provider> providers`, `T3ModelSelection currentSelection`, `T3RuntimeMode currentRuntimeMode`, `T3InteractionMode currentInteractionMode`.
   - Returns `T3ModelPickerResult(modelSelection, runtimeMode, interactionMode)` via `Navigator.pop`.
   - Lists ONLY enabled+installed providers (`provider.enabled && provider.installed`) or shows disabled reason clearly without allowing invalid selection.
   - Dynamically renders each model's `options` (`select` → choice chips/dropdown; `boolean` → switch) directly from `T3ProviderModel.options` — never hardcoding Codex-only fields onto Antigravity or vice versa!
   - Renders `supportedRuntimeModes` (defaulting to all 4 `T3RuntimeMode` values only when provider list is empty) and `T3InteractionMode` toggle when `showInteractionModeToggle != false`.
7. Widget tests in `test/t3/ui/widgets/t3_widgets_test.dart` thoroughly exercise all 16 `T3TurnItem` types (including LaTeX formula rendering), pending vs resolved `T3ApprovalCard`, single/multi/custom `T3UserInputCard`, and switching between Codex + Antigravity providers & dynamic options in `T3ModelPickerSheet`.

---

## 3. Work Package 6b (`W6b`): Full App Screens & `lib/main_t3.dart` Wiring (Starts Right After W5 + W6a Merge)

### File Whitelist (ONLY these files)
- `lib/main_t3.dart`
- `lib/src/t3/ui/t3_app.dart`
- `lib/src/t3/ui/t3_hosts_view.dart`
- `lib/src/t3/ui/t3_workspace_view.dart`
- `lib/src/t3/ui/t3_thread_view.dart`
- `test/t3/ui/t3_app_test.dart`

### Requirements
- Reuses `ProfileEditor` (from `lib/src/ui/profile_editor.dart`) and `PreviewBrowser` (from `lib/src/ui/preview_browser.dart`) for opening the forwarded T3 Web UI in-app WebView (or external browser fallback via `url_launcher`).
- End-to-end flows: Add/Edit/Delete/Connect SSH host → Prompt TOFU host key fingerprint → If `canAutoStartServer == true`, offer explicit "Start remote T3 server" button → Browse Projects & Threads (with `T3ProviderBadge`, running status, pending request badge, Pin/Archive/Rename) → Create new thread choosing Provider/Model/Options/Mode → Stream live chat with `T3TurnItemTile`, Load Earlier History, Send, Interrupt / Force Stop, inline Approval & UserInput, one-tap "Open T3 Web UI" fallback!
- Widget tests verify full host → workspace → create thread → stream & send → approval → Web UI fallback flows using `T3AppController` with fakes.
