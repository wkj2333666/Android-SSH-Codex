# Android SSH T3 — Frozen Protocol & Auth Contract (`v0.1.13`)

> Authoritative wire contract derived directly from `pingdotgg/t3code@v0.1.13` (`bc0f04da`) and Effect v4 (`effect/rpc`).  
> Workers MUST implement these exact endpoints, headers, query parameters, JSON keys, and enum literals — **zero guessing, zero legacy shims**.

---

## 1. Constants

| Name | Exact Value |
| :--- | :--- |
| `ORCHESTRATION_PROTOCOL_VERSION` | `2` |
| `ORCHESTRATION_PROTOCOL_QUERY_PARAM` | `orchestrationProtocol` |
| `ORCHESTRATION_PROTOCOL_HEADER` | `x-t3-orchestration-protocol` |
| `SOCKET_FRAME_PARTS_QUERY_PARAM` | `frameParts` |
| `SOCKET_FRAME_PART_PREFIX` | `"\u001e"` (ASCII RS, `0x1E`) |
| `AUTH_TOKEN_EXCHANGE_GRANT_TYPE` | `"urn:ietf:params:oauth:grant-type:token-exchange"` |
| `AUTH_BOOTSTRAP_TOKEN_TYPE` | `"urn:t3:params:oauth:token-type:environment-bootstrap"` |
| `AUTH_ACCESS_TOKEN_TYPE` | `"urn:ietf:params:oauth:token-type:access_token"` |
| `DEFAULT_REMOTE_PORT` | `3773` |
| `RPC_PING_INTERVAL` | `5 seconds` |
| `RPC_PING_TIMEOUT` | `15 seconds` |

---

## 2. SSH Remote Discovery & Pairing Contract

Executed over an existing authenticated `SshConnection` (`dartssh2` `SSHClient`):

### 2.1 Binary & Runtime Discovery (`discover`)
1. Locate `t3` executable in strict deterministic order:
   - `command -v t3` (if executable and not a directory)
   - Latest complete standalone runtime under `$HOME/.t3/runtime/*/t3` where sibling `.install-complete` exists (sorted by version descending)
   - `$HOME/.t3/ssh-launch/*/run-t3.sh` (only if executable)
   - If none found → fail with `T3DiscoveryException(reason: T3DiscoveryFailureReason.binaryNotFound)`.
2. Read `$HOME/.t3/userdata/server-runtime.json`:
   - Expected JSON fields: `pid` (positive int), `port` (int `1..65535`), `origin` (string URL whose scheme is `http` and host is `127.0.0.1` or `localhost`).
   - Verify process is alive (`kill -0 "$pid"` and not zombie `Z` in `ps -o stat= -p "$pid"`).
   - If runtime file missing, invalid, or PID dead → fail with `T3DiscoveryException(reason: T3DiscoveryFailureReason.serverNotRunning)` (do NOT silently guess port `3773`).
3. Output strictly formatted single-line JSON on stdout:
   ```json
   {"executable":"/path/to/t3","pid":12345,"remotePort":3773,"origin":"http://127.0.0.1:3773","serverKind":"external"}
   ```

### 2.2 Pairing Credential Issuance (`createPairingCredential`)
Run over SSH using the discovered `executable`:
```sh
"$T3_BIN" auth pairing create --base-dir "$HOME/.t3" --json
```
- Must exit with code `0`.
- Parse JSON stdout expecting non-empty string field `credential`.
- On non-zero exit or missing/empty `credential` → throw `T3AuthException(reason: T3AuthFailureReason.pairingFailed, detail: ...)`.

### 2.3 Explicit Server Start (`startServer`, opt-in only)
Only invoked if caller explicitly asks to start a server after `serverNotRunning`:
- Never kill or overwrite an existing live process.
- Launch detached:
  ```sh
  nohup env T3CODE_NO_BROWSER=1 "$T3_BIN" serve --host 127.0.0.1 --port "$PORT" --base-dir "$HOME/.t3" >>"$HOME/.t3/ssh-launch/android-t3.log" 2>&1 </dev/null &
  ```
- Poll `$HOME/.t3/userdata/server-runtime.json` up to timeout (default 20s) until valid live `pid` + `port` appear; fail explicitly with log tail on timeout.

---

## 3. Local SSH Tunnel Contract

- Bind `ServerSocket.bind(InternetAddress.loopbackIPv4, 0)` on phone `127.0.0.1:<localPort>`.
- Forward each accepted local TCP socket via `sshClient.forwardLocal('127.0.0.1', remotePort)` (same loopback-only security model as `PortForwardManager`).
- Expose:
  - `httpBaseUrl = Uri.parse('http://127.0.0.1:$localPort')`
  - `wsBaseUrl = Uri.parse('ws://127.0.0.1:$localPort')`
- Closing the tunnel closes the local `ServerSocket` and active forwarded sockets, and **NEVER stops the remote `t3` server**.

---

## 4. HTTP Environment & Auth Contract

All HTTP requests go to `http://127.0.0.1:<localPort>`.

### 4.1 Environment Descriptor (Pre-Auth Verification)
- `GET /.well-known/t3/environment`
- Success `200`:
  ```json
  {
    "environmentId": "uuid",
    "label": "wkj-pi",
    "platform": { "os": "linux", "arch": "arm64" },
    "serverVersion": "0.1.13",
    "orchestrationProtocolVersion": 2,
    "capabilities": {}
  }
  ```
- Validation: If `orchestrationProtocolVersion` is present and `!= 2`, throw `T3ProtocolMismatchException`.

### 4.2 Exchange Pairing Credential for Bearer Session Token
- `POST /oauth/token`
- Header: `Content-Type: application/x-www-form-urlencoded`
- Form body fields:
  - `grant_type=urn:ietf:params:oauth:grant-type:token-exchange`
  - `subject_token=<pairingCredential>`
  - `subject_token_type=urn:t3:params:oauth:token-type:environment-bootstrap`
  - `requested_token_type=urn:ietf:params:oauth:token-type:access_token`
  - `client_label=Android SSH T3`
  - `client_device_type=mobile`
  - `client_os=android`
- Success `200` JSON:
  ```json
  {
    "access_token": "...",
    "issued_token_type": "urn:ietf:params:oauth:token-type:access_token",
    "token_type": "Bearer",
    "expires_in": 3600,
    "scope": "orchestration:read orchestration:operate ..."
  }
  ```
- Any non-200 status or missing `access_token` → throw `T3AuthException`.

### 4.3 Mint Short-Lived WebSocket Ticket
- `POST /api/auth/websocket-ticket/rpc`
- Header: `Authorization: Bearer <access_token>`
- Success `200` JSON:
  ```json
  {
    "ticket": "...",
    "expiresAt": "2026-12-02T07:45:00.000Z"
  }
  ```
- Note: Do NOT fall back to `/api/auth/websocket-ticket` on 404 unless explicitly tested; on `v0.1.13`, `/api/auth/websocket-ticket/rpc` is standard. Return `401` / `403` as `T3AuthException(reason: T3AuthFailureReason.unauthorized)`.

### 4.4 Fetch Older Thread History Page (HTTP)
- `GET /api/orchestration/threads/<threadId>/history?cursor=<cursor>` (`cursor` optional; URL-encode both `threadId` and `cursor`)
- Headers:
  - `Authorization: Bearer <access_token>`
  - `x-t3-orchestration-protocol: 2`
- Success `200` JSON: `OrchestrationV2ThreadHistoryPage`:
  ```json
  {
    "snapshotSequence": 42,
    "items": [ /* OrchestrationV2ProjectedTurnItem[] */ ],
    "nextCursor": "opaque-or-null",
    "hasMoreHistory": true,
    "subagents": [ /* optional */ ]
  }
  ```

---

## 5. WebSocket Transport & Effect v4 RPC Wire Protocol

### 5.1 WebSocket URL
```
ws://127.0.0.1:<localPort>/ws
  ?wsTicket=<ticket>
  &orchestrationProtocol=2
  &frameParts=1
  &clientSurface=mobile
  &clientDeviceType=phone
  &clientOs=android
  &connectionMethod=ssh
```

### 5.2 Frame Parts Reassembly (`frameParts=1`)
Matches `packages/shared/src/socketFrameParts.ts`:
- If a received text frame starts with `"\u001e"`:
  - Append `frame.substring(1)` to `pendingBuffer`.
  - Count as socket liveness (resets ping timeout), emit no RPC frame yet.
- Otherwise:
  - If `pendingBuffer` is non-empty, concatenate `pendingBuffer + frame`, clear `pendingBuffer`, and pass the complete string to JSON decoding.
  - Otherwise pass `frame` directly to JSON decoding.
- Reset `pendingBuffer` on socket close.

### 5.3 Effect v4 JSON `RpcMessage` Envelopes
Each complete JSON frame decodes to either a single JSON `Map` or a JSON `List` of `Map`s (`Array.isArray(decoded) ? decoded : [decoded]`).

**Client → Server (`FromClientEncoded`)**:
- Unary or Stream Request:
  ```json
  {"_tag":"Request","id":"1","tag":"server.getConfig","payload":{},"headers":[]}
  ```
  (`id` is a monotonically increasing string integer `"1"`, `"2"`, ...)
- Stream Chunk Acknowledgement (**MANDATORY** immediately upon receiving any `Chunk` for a stream request, otherwise server backpressure stalls the stream):
  ```json
  {"_tag":"Ack","requestId":"1"}
  ```
- Stream Unsubscribe / Request Cancel:
  ```json
  {"_tag":"Interrupt","requestId":"1"}
  ```
- Heartbeat Ping (sent every 5 seconds):
  ```json
  {"_tag":"Ping"}
  ```

**Server → Client (`FromServerEncoded`)**:
- Stream Chunk:
  ```json
  {"_tag":"Chunk","requestId":"1","values":[ ... ]}
  ```
  Emit every element in `values` in order, then immediately send `{"_tag":"Ack","requestId":"1"}`.
- Terminal Exit (Success):
  ```json
  {"_tag":"Exit","requestId":"1","exit":{"_tag":"Success","value": ... }}
  ```
- Terminal Exit (Failure):
  ```json
  {"_tag":"Exit","requestId":"1","exit":{"_tag":"Failure","cause":[
    {"_tag":"Fail","error": { "_tag": "...", "message": "..." }},
    {"_tag":"Die","defect": ...},
    {"_tag":"Interrupt","fiberId": 123}
  ]}}
  ```
  - For unary calls: fail the `Completer` with `T3RpcException` (or `T3RpcAuthorizationException` if `error._tag == "EnvironmentAuthorizationError"`).
  - For streams: add the typed error to the stream controller and close the stream.
  - Note: For a completed stream, server sends `{"_tag":"Exit","requestId":"1","exit":{"_tag":"Success","value":null}}` → close stream cleanly.
- Server Defect / Protocol Error:
  ```json
  {"_tag":"Defect","defect": ...}
  {"_tag":"ClientProtocolError","error": ...}
  ```
  → Fail all pending requests/streams with `T3RpcTransportException` and close socket.
- Heartbeat Pong:
  ```json
  {"_tag":"Pong"}
  ```
  → Resets liveness timer. Any inbound frame (including `Chunk`, `Exit`, `Pong`, or `frameParts` part) resets the 15s liveness timer. If 15s elapse with zero inbound frames, fail all pending operations with `T3RpcTransportException(reason: pingTimeout)` and close socket.

---

## 6. Frozen RPC Methods (Phase 1 Scope)

| Method Tag | Kind | Payload | Output |
| :--- | :--- | :--- | :--- |
| `server.probe` | Unary | `{}` | `{ serverTime?: string }` |
| `server.getConfig` | Unary | `{}` | `ServerConfig` |
| `orchestration.subscribeShell` | Stream | `{ afterSequence?: int, requestCompletionMarker?: true, omitIdleSubagents?: true }` | `OrchestrationV2ShellStreamItem` |
| `orchestration.subscribeThread` | Stream | `{ threadId: string, afterSequence?: int, requestCompletionMarker?: true, acceptBoundedSnapshot?: true }` *(NOTE: intentionally omit `acceptCompactIds` and `acceptDedupedBodies` so server sends full non-interned records)* | `OrchestrationV2ThreadStreamItem` |
| `orchestration.dispatchCommand` | Unary | `OrchestrationV2Command` (see §7) | `{ sequence: int, ... }` |
| `orchestration.forceStopThread` | Unary | `{ threadId: string }` | `{ ... }` |

The shell stream is not a ready-made sidebar. Apply Desktop's lineage rule
to project, recent, and search results: hide subagents, side chats, and
workflow steps; keep ordinary forks. Retain the underlying thread records.

An invalid thread snapshot or a rejected thread subscription is not evidence
that SSH disconnected. Keep the workspace on its existing connection, show
a thread-local error, and retry that thread with a fresh snapshot. A closed
WebSocket still follows the normal reconnect path.

---

## 7. Frozen `OrchestrationV2Command` Payloads

Every command sent via `orchestration.dispatchCommand` carries a client-generated unique `commandId` (UUID v4 or unique non-empty string):

1. **`thread.create`**:
   ```json
   {
     "type": "thread.create",
     "createdBy": "user",
     "creationSource": "mobile",
     "commandId": "<uuid>",
     "threadId": "<uuid>",
     "projectId": "<projectId>",
     "title": "New thread",
     "modelSelection": { "instanceId": "codex", "model": "gpt-6.2-sol", "options": [{"id":"reasoningEffort","value":"high"}] },
     "runtimeMode": "full-access",
     "interactionMode": "default",
     "branch": null,
     "worktreePath": null,
     "createdAt": "2026-12-02T07:45:00.000Z"
   }
   ```
2. **`message.dispatch`**:
   ```json
   {
     "type": "message.dispatch",
     "createdBy": "user",
     "creationSource": "mobile",
     "commandId": "<uuid>",
     "threadId": "<threadId>",
     "messageId": "<uuid>",
     "text": "Hello",
     "attachments": [],
     "modelSelection": { "instanceId": "...", "model": "...", "options": [...] },
     "dispatchMode": { "type": "start_immediately" },
     "deliveryIntent": "auto"
   }
   ```
3. **`run.interrupt`**:
   ```json
   {
     "type": "run.interrupt",
     "commandId": "<uuid>",
     "threadId": "<threadId>",
     "runId": "<runId>"
   }
   ```
4. **`runtime-request.respond`**:
   ```json
   {
     "type": "runtime-request.respond",
     "commandId": "<uuid>",
     "threadId": "<threadId>",
     "requestId": "<requestId>",
     "decision": "accept",
     "feedback": "optional",
     "answers": { "questionId": ["answer"] }
   }
   ```
   (`decision` ∈ `accept | acceptForSession | acceptAlways | decline | cancel`; omit optional keys when null)
5. **`thread.user-input.dismiss`**:
   ```json
   { "type": "thread.user-input.dismiss", "commandId": "<uuid>", "threadId": "<threadId>", "requestId": "<requestId>" }
   ```
6. **`thread.model-selection.set`**:
   ```json
   { "type": "thread.model-selection.set", "commandId": "<uuid>", "threadId": "<threadId>", "modelSelection": { ... } }
   ```
7. **`thread.runtime-mode.set`**:
   ```json
   { "type": "thread.runtime-mode.set", "commandId": "<uuid>", "threadId": "<threadId>", "runtimeMode": "full-access" }
   ```
8. **`thread.interaction-mode.set`**:
   ```json
   { "type": "thread.interaction-mode.set", "commandId": "<uuid>", "threadId": "<threadId>", "interactionMode": "default" }
   ```
9. **`thread.metadata.update`** (rename):
   ```json
   { "type": "thread.metadata.update", "commandId": "<uuid>", "threadId": "<threadId>", "title": "Renamed" }
   ```
10. **`thread.archive` / `thread.unarchive` / `thread.pin` / `thread.unpin`**:
    ```json
    { "type": "thread.archive", "commandId": "<uuid>", "threadId": "<threadId>" }
    ```

---

## 8. Frozen Enums & Reducer Invariants

- **`RuntimeMode`**: `"approval-required"`, `"auto-accept-edits"`, `"auto"`, `"full-access"`
- **`ProviderInteractionMode`**: `"default"`, `"plan"`
- **`RunStatus`**: `"preparing"`, `"queued"`, `"starting"`, `"running"`, `"waiting"`, `"completed"`, `"interrupted"`, `"failed"`, `"cancelled"`, `"rolled_back"`
  - Active/unfinished set: `{preparing, queued, starting, running, waiting}`
- **`RuntimeRequestStatus`**: `"pending"`, `"resolved"`, `"expired"`, `"cancelled"`
- **`ApprovalDecision`**: `"accept"`, `"acceptForSession"`, `"acceptAlways"`, `"decline"`, `"cancel"`
- **Shell Reducer invariants**:
  - `snapshot` replaces `projects`, `threads`, `archivedThreads`, and sets `snapshotSequence`.
  - Events with `sequence <= state.snapshotSequence` are ignored (strict idempotency).
  - `thread.updated` with `location == "active"` upserts into `threads` and removes from `archivedThreads`; with `location == "archive"` removes from `threads`.
  - `project.updated` / `project.removed` / `thread.removed` update collections and advance `snapshotSequence`.
- **Thread Reducer invariants**:
  - `snapshot` replaces `projection`, sets `sequence = snapshotSequence`, `hasMoreHistory`, `historyCursor`.
  - `synchronized` marks stream caught-up without mutating `projection`.
  - `unknown-event` advances `sequence` without crashing.
  - `event` with `sequence <= state.sequence` is ignored; `event.threadId != projection.thread.id` is ignored.
  - `turn-item.updated` upserts into `turnItems` and updates `visibleTurnItems` sorted by `(ordinal, id)`.
  - `run.created` / `run.updated`, `runtime-request.updated`, `message.updated`, `plan.updated`, `subagent.updated`, and `thread.*` updates mutate only their respective projection collections and advance `sequence`.
  - `prependHistoryPage(cursor, page)` is a no-op if `state.historyCursor != cursor`; otherwise prepends non-duplicate items ordered by `(ordinal, id)` and updates `historyCursor = page.hasMoreHistory ? page.nextCursor : null`.
