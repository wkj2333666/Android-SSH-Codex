# Android SSH T3 — Phase 1 Work Packages & Acceptance Criteria

This document defines the exact parallel implementation split for **Phase 1 (MVP)** across `codex (gpt-6.2-sol, reasoningEffort=high, serviceTier=default)` subagents.

---

## Wave 1 (4 Parallel Independent Worktrees — Zero File Overlap)

### Work Package 1 (`W1`): SSH Discovery, Tunnel & HTTP Auth Layer
- **Allowed file whitelist (ONLY these files may be created/edited)**:
  - `lib/src/t3/transport/t3_errors.dart`
  - `lib/src/t3/transport/t3_remote_discovery.dart`
  - `lib/src/t3/transport/t3_http_auth_client.dart`
  - `lib/src/t3/transport/t3_tunnel_session.dart`
  - `test/t3/transport/t3_remote_discovery_test.dart`
  - `test/t3/transport/t3_http_auth_client_test.dart`
  - `test/t3/transport/t3_tunnel_session_test.dart`
- **Frozen Public Interfaces**:
  - `T3DiscoveryFailureReason` (`binaryNotFound`, `serverNotRunning`, `invalidRuntimeRecord`, `startFailed`, `commandFailed`)
  - `T3DiscoveryException implements Exception` (`reason`, `message`, `exitCode`, `stderrTail`)
  - `T3AuthFailureReason` (`pairingFailed`, `tokenExchangeFailed`, `unauthorized`, `ticketFailed`, `invalidResponse`)
  - `T3AuthException implements Exception` (`reason`, `message`, `statusCode`)
  - `T3ProtocolMismatchException implements Exception` (`expectedVersion`, `actualVersion`, `message`)
  - `T3HttpException implements Exception` (`statusCode`, `uri`, `message`, `body`)
  - `T3DiscoveredServer` (`executable`, `pid`, `remotePort`, `origin`, `serverKind`)
  - `T3RemoteDiscovery`:
    - `Future<T3DiscoveredServer> discover(SshCommandRunner run)`
    - `Future<String> createPairingCredential(SshCommandRunner run, {required String executable})`
    - `Future<T3DiscoveredServer> startServer(SshCommandRunner run, {required String executable, int preferredPort = 3773, Duration readyTimeout = const Duration(seconds: 20)})`
  - `T3EnvironmentDescriptor` (`environmentId`, `label`, `serverVersion`, `orchestrationProtocolVersion`, `os`, `arch`)
  - `T3AccessToken` (`accessToken`, `tokenType`, `expiresInSeconds`, `scope`, `issuedAt`)
  - `T3WebSocketTicket` (`ticket`, `expiresAt`)
  - `T3HttpAuthClient`:
    - `Future<T3EnvironmentDescriptor> fetchEnvironmentDescriptor(Uri httpBaseUrl)`
    - `Future<T3AccessToken> exchangePairingCredential(Uri httpBaseUrl, {required String credential, String clientLabel = 'Android SSH T3'})`
    - `Future<T3WebSocketTicket> issueRpcWebSocketTicket(Uri httpBaseUrl, {required String accessToken})`
    - `Uri buildRpcWebSocketUri(Uri wsBaseUrl, {required String wsTicket, String clientAppVersion = '0.1.0'})`
    - `Future<Map<String, Object?>> fetchThreadHistoryPage(Uri httpBaseUrl, {required String accessToken, required String threadId, String? cursor})`
  - `T3TunnelSession`:
    - `static Future<T3TunnelSession> open({required PortForwardOpener openForward, required int remotePort, String remoteHost = '127.0.0.1'})`
    - Getters: `int localPort`, `int remotePort`, `Uri httpBaseUrl`, `Uri wsBaseUrl`, `bool isClosed`
    - `Future<void> close()`
- **Acceptance Criteria**:
  1. Uses `SshCommandRunner` from `lib/src/transport/codex_daemon.dart` (or equivalent injected typedef) and `PortForwardOpener` from `lib/src/ports/port_forward_manager.dart` — zero duplicate SSH client logic.
  2. Discovery shell script never kills or modifies an existing running process, validates `origin` loopback + live non-zombie PID, and rejects missing/corrupt `server-runtime.json` with `T3DiscoveryException`.
  3. `exchangePairingCredential` sends exact `application/x-www-form-urlencoded` body per `02_protocol_and_auth_contract.md` §4.2.
  4. `issueRpcWebSocketTicket` hits `POST /api/auth/websocket-ticket/rpc` with `Authorization: Bearer ...` and throws `T3AuthException(unauthorized)` on 401/403 (no silent fallback to bare path!).
  5. `fetchEnvironmentDescriptor` throws `T3ProtocolMismatchException` when `orchestrationProtocolVersion != 2`.
  6. `T3TunnelSession` binds strictly to `InternetAddress.loopbackIPv4` port `0`, forwards real TCP bytes end-to-end in tests, and cleanly shuts down active sockets on `close()`.
  7. Unit tests cover happy paths + every error reason (`binaryNotFound`, `serverNotRunning`, `invalidRuntimeRecord`, `pairingFailed`, `401`, protocol mismatch, malformed JSON, tunnel close).

---

### Work Package 2 (`W2`): WebSocket Frame Parts & Effect v4 RPC Client
- **Allowed file whitelist (ONLY these files may be created/edited)**:
  - `lib/src/t3/rpc/t3_rpc_errors.dart`
  - `lib/src/t3/rpc/t3_socket_frame_joiner.dart`
  - `lib/src/t3/rpc/t3_effect_rpc_client.dart`
  - `lib/src/t3/rpc/t3_rpc_service.dart`
  - `test/t3/rpc/t3_socket_frame_joiner_test.dart`
  - `test/t3/rpc/t3_effect_rpc_client_test.dart`
  - `test/t3/rpc/t3_rpc_service_test.dart`
- **Frozen Public Interfaces**:
  - `T3RpcException implements Exception` (`method`, `errorTag`, `message`, `rawError`)
  - `T3RpcAuthorizationException extends T3RpcException` (`requiredScope`, `requiredPermission`)
  - `T3RpcTransportException implements Exception` (`reason`, `message`) where `reason` ∈ `T3RpcTransportFailureReason { closed, pingTimeout, protocolError, serverDefect, malformedFrame }`
  - `T3SocketFrameJoiner`:
    - `String? add(String frame)` (returns complete JSON string, or `null` when buffered part starting with `\u001e`)
    - `void reset()`
    - `bool get hasPendingPart`
  - `T3EffectRpcClient`:
    - Constructor accepts injected `WebSocketChannel` (or abstract message sink/stream transport for deterministic tests), `Duration pingInterval = const Duration(seconds: 5)`, `Duration pingTimeout = const Duration(seconds: 15)`.
    - `Future<Object?> request(String tag, Map<String, Object?> payload)`
    - `Stream<Object?> subscribe(String tag, Map<String, Object?> payload)` (automatically sends `Ack` after every `Chunk`, sends `Interrupt` on cancel!)
    - `bool get isClosed`
    - `Future<void> get done`
    - `Future<void> close()`
  - `T3RpcService`:
    - Wraps `T3EffectRpcClient` with typed raw-JSON methods matching `02_protocol_and_auth_contract.md` §6:
      - `Future<Map<String, Object?>> serverProbe()`
      - `Future<Map<String, Object?>> serverGetConfig()`
      - `Stream<Map<String, Object?>> subscribeShell({int? afterSequence, bool requestCompletionMarker = true, bool omitIdleSubagents = true})`
      - `Stream<Map<String, Object?>> subscribeThread(String threadId, {int? afterSequence, bool requestCompletionMarker = true, bool acceptBoundedSnapshot = true})`
      - `Future<Map<String, Object?>> dispatchCommand(Map<String, Object?> command)`
      - `Future<Map<String, Object?>> forceStopThread(String threadId)`
- **Acceptance Criteria**:
  1. Uses exact Effect v4 wire fields: `Request(id, tag, payload, headers)`, `Chunk(requestId, values)`, `Exit(requestId, exit)`, `Ack(requestId)`, `Interrupt(requestId)`, `Ping`, `Pong`, `Defect`, `ClientProtocolError`.
  2. Handles both single JSON object frames AND JSON array batches `[msg1, msg2]`.
  3. Sends `Ack` immediately on every `Chunk`, and sends `Interrupt` when a Dart `StreamSubscription` is cancelled (without throwing if socket is already closed).
  4. `EnvironmentAuthorizationError` inside `Exit.Failure.cause[Fail]` maps strictly to `T3RpcAuthorizationException`.
  5. `Die`, `Interrupt` causes, `Defect`, `ClientProtocolError`, invalid JSON, and 15s ping timeout all fail in-flight requests/streams explicitly — ZERO swallowed errors.
  6. Deterministic unit tests (using fake timers/streams, zero real `Future.delayed` flakiness) verify frame-part reassembly (including multi-part UTF-8 / emoji), unary success & failure, streaming multi-chunk + `Ack` + cancel `Interrupt`, ping/pong liveness & timeout, and server defect teardown.

---

### Work Package 3 (`W3`): Domain Models, Command Builders & Pure Reducers
- **Allowed file whitelist (ONLY these files may be created/edited)**:
  - `lib/src/t3/model/t3_server_config.dart`
  - `lib/src/t3/model/t3_shell_models.dart`
  - `lib/src/t3/model/t3_thread_models.dart`
  - `lib/src/t3/model/t3_turn_item.dart`
  - `lib/src/t3/model/t3_commands.dart`
  - `lib/src/t3/state/t3_shell_reducer.dart`
  - `lib/src/t3/state/t3_thread_reducer.dart`
  - `test/t3/state/t3_models_and_commands_test.dart`
  - `test/t3/state/t3_shell_reducer_test.dart`
  - `test/t3/state/t3_thread_reducer_test.dart`
- **Frozen Public Interfaces**:
  - `T3SchemaException implements Exception` (thrown explicitly whenever a required wire field is missing or has the wrong type — ZERO silent default guessing for required IDs/types!)
  - `T3ServerConfig` (`environmentId`, `environmentLabel`, `serverVersion`, `cwd`, `providers: List<T3Provider>`)
  - `T3Provider` (`instanceId`, `driver`, `displayName`, `enabled`, `installed`, `status`, `models: List<T3ProviderModel>`, `supportedRuntimeModes`, `showInteractionModeToggle`)
  - `T3ProviderModel` (`slug`, `name`, `shortName`, `isDefault`, `options: List<T3ProviderOptionDescriptor>`)
  - `T3ModelSelection` (`instanceId`, `model`, `options: List<T3OptionSelection>`, `toJson()`)
  - `T3ProjectShell` (`id`, `title`, `workspaceRoot`, `defaultModelSelection`, `pinnedAt`, `archivedAt`)
  - `T3ThreadShell` (`id`, `projectId`, `title`, `providerInstanceId`, `modelSelection`, `runtimeMode`, `interactionMode`, `branch`, `worktreePath`, `createdAt`, `updatedAt`, `archivedAt`, `pinnedAt`, `settledAt`, `activeRunStatus`, `pendingRequestCount`, `unread`)
  - `T3TurnItem` sealed class hierarchy covering:
    - `T3UserMessageItem`, `T3AssistantMessageItem`, `T3ReasoningItem`, `T3ProposedPlanItem`, `T3TodoListItem`, `T3CommandExecutionItem`, `T3FileChangeItem`, `T3FileSearchItem`, `T3WebSearchItem`, `T3ApprovalRequestItem`, `T3UserInputRequestItem`, `T3SubagentItem`, `T3ErrorItem`, `T3SystemNoticeItem`, `T3RunInterruptItem`, `T3UnknownTurnItem` (explicitly preserves `rawType` and `title` without crashing!)
  - `T3RuntimeRequest` (`id`, `nodeId`, `kind`, `status`, `decision`, `feedback`, `answers`, `createdAt`, `resolvedAt`)
  - `T3Run` (`id`, `threadId`, `ordinal`, `status`, `providerInstanceId`, `modelSelection`, `queuePosition`, `requestedAt`, `startedAt`, `completedAt`)
  - `T3ThreadProjection` + `T3ThreadStreamState` (`projection`, `sequence`, `hasMoreHistory`, `historyCursor`, `isSynchronized`, `activeRun`, `pendingRequests`)
  - `T3ShellState` (`snapshotSequence`, `projects`, `threads`, `archivedThreads`, `isSynchronized`)
  - `T3ShellReducer.apply(T3ShellState state, Map<String, Object?> rawStreamItem)`
  - `T3ThreadReducer.apply(T3ThreadStreamState state, Map<String, Object?> rawStreamItem)`
  - `T3ThreadReducer.prependHistoryPage(T3ThreadStreamState state, {required String cursor, required Map<String, Object?> rawPage})`
  - `T3Commands` static builders for all 10 commands in `02_protocol_and_auth_contract.md` §7.
- **Acceptance Criteria**:
  1. Strict `fromJson` parsing throws `T3SchemaException` on missing required fields (`id`, `threadId`, `projectId`, `kind`, `type`, `sequence`, etc.).
  2. Supports `ModelSelection` options in canonical array format `[{"id": "...", "value": ...}]` and legacy map format (as defined in `packages/contracts/src/model.ts`), encoding strictly in canonical array format.
  3. Reducers enforce strict sequence monotonicity, idempotency on duplicate/stale sequences, `unknown-event` pass-through, `visibleTurnItems` deterministic ordering by `(ordinal, id)`, and cursor guard on `prependHistoryPage`.
  4. Unit tests cover full realistic `v0.1.13` fixtures (including Codex + Antigravity providers in one `ServerConfig`, streaming `assistant_message` updates, `approval_request` + `runtime-request.updated`, `user_input_request`, `command_execution`, `subagent`, unknown item type, out-of-order/stale sequences, and malformed JSON throwing `T3SchemaException`).

---

### Work Package 4 (`W4`): Dual-App Android Build & CI Release Pipeline
- **Allowed file whitelist (ONLY these files may be created/edited)**:
  - `tool/prepare_android_t3.sh`
  - `tool/android/ConnectionService.kt` (minimal change ONLY for app-specific notification title)
  - `.github/workflows/build.yml`
  - `.github/workflows/ci.yml`
  - `test/tool/android_t3_build_test.sh`
  - `lib/main_t3.dart` (minimal compiling Flutter entrypoint stub showing `Android SSH T3` placeholder until Wave 2 replaces it with the real T3 app)
- **Acceptance Criteria**:
  1. `tool/prepare_android.sh` is **NOT modified**; `Android SSH Codex` build, package ID (`io.github.wkj2333666.android_ssh_codex`), and artifact names remain 100% unchanged.
  2. `tool/prepare_android_t3.sh` sets `applicationId = "io.github.wkj2333666.android_ssh_t3"`, `android:label="Android SSH T3"`, `minSdk = 26`, signing config, and connection service without duplicating Kotlin files.
  3. `tool/android/ConnectionService.kt` uses `"T3 connection active"` when `packageName == "io.github.wkj2333666.android_ssh_t3"` and `"Codex connection active"` otherwise.
  4. `.github/workflows/build.yml` adds job `android-t3` (with identical trusted-ref signing guard and `apksigner` / `jarsigner` SHA-256 verification), building `-t lib/main_t3.dart` and outputting `android-ssh-t3-<abi>-release.apk` + `android-ssh-t3-release.aab` + `SHA256SUMS-android-t3.txt`; `release` job depends on `[android, android-t3, ohos]`.
  5. `.github/workflows/ci.yml` executes `bash test/tool/android_t3_build_test.sh` alongside existing tool tests.
  6. All existing tool tests (`test/tool/*.sh`) AND new `test/tool/android_t3_build_test.sh` pass!

---

## Wave 2 (2 Parallel Worktrees — Starts Immediately After Wave 1 Passes Acceptance)

- **Work Package 5 (`W5` — `lib/src/t3/controller/*`, `test/t3/controller/*`)**: `T3AppController` connecting SSH → Discovery/Pairing → Tunnel → Auth/Ticket → RPC → Shell & Thread subscriptions, foreground keep-alive, reconnect without auto-replaying mutations, port-forwarding & WebView fallback URL helper.
- **Work Package 6 (`W6` — `lib/main_t3.dart`, `lib/src/t3/ui/*`, `test/t3/ui/*`)**: Native Flutter UI reusing `HostProfile`/`ProfileEditor`, `MarkdownContent` (with LaTeX), `PreviewBrowser` (for opening forwarded T3 Web UI), Project/Thread list with Provider badges, Streaming Chat timeline, Provider+Model+Options & Runtime/Interaction mode pickers, Approval & UserInput interactive panels, Send/Interrupt/ForceStop.
