# Android SSH T3 — Architecture & Dual-Release Specification

> Status: **FROZEN (Phase 0)**  
> Target T3 Server Protocol Baseline: **T3 Code `v0.1.13` (Orchestration Protocol v2)**  
> Target Platform: **Android only** (OpenHarmony is out of scope for `Android SSH T3`; existing `Android SSH Codex` Android + OpenHarmony builds remain untouched).

---

## 1. Product Goal & Core Boundary

`Android SSH T3` is a native Flutter Android client for a remote T3 Code server (`t3`) connected strictly over **SSH + local loopback port forwarding**.

- **Same repository, two independent Android apps**:
  - **App 1 (existing, untouched)**: `Android SSH Codex`
    - Entrypoint: `lib/main.dart`
    - Application ID: `io.github.wkj2333666.android_ssh_codex`
    - Release artifacts: `app-<abi>-release.apk`, `app-release.aab`, `android-ssh-codex-ohos-arm64-unsigned.hap`
  - **App 2 (new)**: `Android SSH T3`
    - Entrypoint: `lib/main_t3.dart`
    - Application ID: `io.github.wkj2333666.android_ssh_t3`
    - Release artifacts: `android-ssh-t3-<abi>-release.apk`, `android-ssh-t3-release.aab`
- Both apps can be installed and run **side-by-side** on the same Android phone with completely isolated secure storage, preferences, caches, and foreground notifications.
- **No modifications to existing Codex behavior**: All T3 Dart code lives under `lib/src/t3/` and `lib/main_t3.dart`, with tests under `test/t3/`. Existing Codex modules (`lib/src/profiles/`, `lib/src/ssh_config/`, `lib/src/transport/ssh_connector.dart`, `lib/src/ports/`, `lib/src/connection_keep_alive.dart`, `lib/src/ui/widgets/markdown_content.dart`, `lib/src/ui/preview_browser.dart`, `tool/android/*.kt`) are reused without altering Codex semantics.

---

## 2. Remote `t3 serve` vs. Desktop-Managed Runtime (`~/.t3/runtime`)

Both run the **exact same `t3` server binary, HTTP/WebSocket protocol, and SQLite state under `~/.t3/userdata/`**:

| Aspect | Manual `t3 serve` / `t3 service install` | Desktop-Managed SSH Runtime |
| :--- | :--- | :--- |
| Binary location | `t3` on `PATH` (e.g., `/usr/local/bin/t3`, `~/.local/bin/t3`) | `~/.t3/runtime/<version>/t3` (standalone binary downloaded by T3 Desktop, no Node.js required) |
| Server command | `t3 serve --host 127.0.0.1 --port <port> --base-dir ~/.t3` | Same command via `~/.t3/ssh-launch/<key>/run-t3.sh` |
| State & runtime record | `~/.t3/userdata/server-runtime.json` (`pid`, `port`, `origin`) | Same `~/.t3/userdata/server-runtime.json` |
| Auth pairing CLI | `"$T3_BIN" auth pairing create --base-dir "$HOME/.t3" --json` | Identical |

**Mandatory lifecycle rule**:
- `Android SSH T3` **adopts** an already-running server reported in `~/.t3/userdata/server-runtime.json` (verified live by PID + loopback HTTP probe).
- `Android SSH T3` **NEVER kills, restarts, or replaces** an already-running external or Desktop-managed `t3` server on connect or disconnect.
- Starting `t3 serve` is only permitted if no live server owns `~/.t3` AND the caller explicitly requests `allowAutoStart: true`.

---

## 3. High-Level Module Architecture

```
lib/main_t3.dart
lib/src/t3/
├── transport/          # [Worker 1] SSH discovery, pairing, HTTP auth, WS ticket, SSH tunnel
│   ├── t3_errors.dart
│   ├── t3_remote_discovery.dart
│   ├── t3_http_auth_client.dart
│   └── t3_tunnel_session.dart
├── rpc/                # [Worker 2] frameParts reassembly, Effect v4 JSON WS RPC client
│   ├── t3_rpc_errors.dart
│   ├── t3_socket_frame_joiner.dart
│   ├── t3_effect_rpc_client.dart
│   └── t3_rpc_service.dart
├── model/              # [Worker 3] Immutable v0.1.13 wire models & command builders
│   ├── t3_server_config.dart
│   ├── t3_shell_models.dart
│   ├── t3_thread_models.dart
│   ├── t3_turn_item.dart
│   └── t3_commands.dart
├── state/              # [Worker 3] Pure deterministic Shell & Thread reducers
│   ├── t3_shell_reducer.dart
│   └── t3_thread_reducer.dart
├── controller/         # [Wave 2 - Worker 5] Connection lifecycle, reconnect, orchestration
└── ui/                 # [Wave 2 - Worker 6] Native Flutter UI + WebView T3 fallback
```

---

## 4. Dual-App Android Build & CI Release Contract

- `tool/prepare_android.sh` remains **unchanged** for `Android SSH Codex` (`io.github.wkj2333666.android_ssh_codex`).
- `tool/prepare_android_t3.sh` prepares Android for `Android SSH T3`:
  - Reuses the exact same `tool/configure_android_signing.sh` and `tool/configure_android_connection_service.sh` scripts and `tool/android/*.kt` Kotlin sources (keeping Kotlin package/namespace `io.github.wkj2333666.android_ssh_codex`).
  - Sets `applicationId = "io.github.wkj2333666.android_ssh_t3"` in `android/app/build.gradle.kts`.
  - Sets `android:label="Android SSH T3"` in `android/app/src/main/AndroidManifest.xml`.
- `tool/android/ConnectionService.kt`:
  - Keeps `"Codex connection active"` when `packageName == "io.github.wkj2333666.android_ssh_codex"` and uses `"T3 connection active"` when `packageName == "io.github.wkj2333666.android_ssh_t3"`.
  - All existing `test/tool/android_connection_service_test.sh` assertions must continue to pass unchanged.
- `.github/workflows/build.yml`:
  - Adds parallel job `android-t3` (`Android SSH T3 APK and AAB`) alongside `android` and `ohos`.
  - Uses the exact same trusted-ref signing guard (`if: github.ref == 'refs/heads/main' || startsWith(github.ref, 'refs/tags/v')`), `ANDROID_KEYSTORE_BASE64` secrets, and `apksigner` / `jarsigner` SHA-256 verification.
  - Builds with `-t lib/main_t3.dart`, renames artifacts to `android-ssh-t3-<abi>-release.apk` and `android-ssh-t3-release.aab`, computes `SHA256SUMS-android-t3.txt`, and uploads artifact `android-t3-release`.
  - `release` job depends on `[android, android-t3, ohos]` and publishes all assets in one GitHub Release with combined `SHA256SUMS.txt`.

---

## 5. Subagent Engineering Red Lines (Mandatory Acceptance Gate)

Every implementation worker (`codex / gpt-6.2-sol / reasoningEffort=high / serviceTier=default`) is strictly audited against these four rules before merge. Any violation triggers rejection:

1. **Zero Silent Fallback**: No empty `catch (_) {}`, no swallowing decode/auth/HTTP/RPC errors into default values or guessed fallbacks. Every failure path must throw a typed exception with clear diagnostic context.
2. **Zero Defensive Bloat**: No compatibility shims for hypothetical old server versions outside this spec, no redundant nested `try/catch` or speculative null-coalescing chains that hide real schema violations, no unnecessary abstraction layers.
3. **Zero Scope Creep**: Strictly touch only the assigned file whitelist and exact frozen public contracts. Never alter test assertions to match buggy code; never add unrequested features.
4. **Hard Evidence Verification**: Every worker must ship deterministic unit tests covering both happy paths (with exact `v0.1.13` wire fixtures) and explicit negative/failure paths, passing `dart format --output=none --set-exit-if-changed`, `flutter analyze`, and `flutter test`.
