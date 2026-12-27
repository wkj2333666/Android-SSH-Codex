# Android SSH T3 Thread Status (`Done` / Unread / Approval / Input / Failed / Waiting / Working) Spec

## 1. Live Root Cause Diagnosis
Inspecting `t3 v0.1.17` live `subscribeShell` output (`http://127.0.0.1:3773`) and T3 Desktop client code (`PierreEntryIcon` `IK`/`sm`/`Fue`/`RK`/`zK` + `main` `gY`) revealed two bugs:

1. **`unread` is permanently `false` on real `t3 v0.1.17` servers**: `T3ThreadShell.fromJson` only computed `unread` from `latestVisibleMessage`, which `t3 v0.1.17` sends as `null` on 100% of shell threads. T3 Desktop computes unread from `latestRunCompletedAt > lastVisitedAt` (excluding `interrupted`, `cancelled`, and `latestRunQuiet == true`).
2. **Thread list only shows 2 states (`Active run` vs idle gray dot)**: `T3ThreadShell` discards non-active run statuses (`completed`, `failed`), `blockedOnThreadWait`, `lastErrorClass`, and `pendingRuntimeRequest.kind`, so `_ThreadRow` never renders T3's green **`Done`** (unread) state, **`Approval`**, **`Input`**, **`Failed`**, **`Limited`**, **`Waiting`**, or **`Setting up`** states.

## 2. Workstream W28 Requirements

### Strict File Whitelist
- `lib/src/t3/model/t3_shell_models.dart`
- `lib/src/t3/controller/t3_app_controller.dart`
- `lib/src/t3/ui/t3_workspace_view.dart`
- `test/t3/state/t3_models_and_commands_test.dart`
- `test/t3/controller/t3_app_controller_test.dart`
- `test/t3/ui/t3_app_test.dart`

### 2.1 `lib/src/t3/model/t3_shell_models.dart`
1. Add `enum T3ThreadDisplayStatus { approval, input, waiting, preparing, working, limited, failed, done, idle }`.
2. Add optional fields to `T3ThreadShell` (preserving backwards-compatible defaults):
   - `final T3RunStatus? latestRunStatus;` (from wire `status` when `!= 'idle'`)
   - `final String? pendingRequestKind;` (from `pendingRuntimeRequest['kind']`)
   - `final bool blockedOnThreadWait;` (`false` default, parsed via optional nullable bool `blockedOnThreadWait`)
   - `final String? lastErrorClass;` (optional nullable string `lastErrorClass`)
   - `final DateTime? latestRunRequestedAt;` (optional nullable date)
   - `final DateTime? latestRunStartedAt;` (optional nullable date)
   - `final DateTime? latestRunCompletedAt;` (optional nullable date)
   - `final DateTime? lastVisitedAt;` (optional nullable date)
   - `final bool latestRunQuiet;` (`false` default, optional nullable bool)
3. **Exact T3 Desktop `unread` rule in `T3ThreadShell.fromJson`**:
   - If `latestRunCompletedAt != null`:
     `unread = runStatus != T3RunStatus.interrupted && runStatus != T3RunStatus.cancelled && !latestRunQuiet && lastVisitedAt != null && latestRunCompletedAt.isAfter(lastVisitedAt);`
   - Else if `latestVisibleMessage != null` (backwards compatibility when `latestRunCompletedAt` is absent):
     `unread = role == 'assistant' && (lastVisitedAt == null || updatedAt.isAfter(lastVisitedAt));`
   - Else `unread = false`.
4. **`hasUnreadFailure` getter** (exact T3 Desktop `sm(e)`):
   - Returns `false` if `latestRunStatus != T3RunStatus.failed`.
   - Returns `true` if `lastVisitedAt == null`.
   - Otherwise computes `failureAt = latestRunCompletedAt ?? latestRunStartedAt ?? latestRunRequestedAt`; returns `failureAt == null || failureAt.isAfter(lastVisitedAt!)`.
5. **`displayStatus` getter** (exact T3 Desktop `Fue` + `RK` + `zK` + `gY` priority):
   1. `pendingRequestKind == 'approval'` -> `T3ThreadDisplayStatus.approval`
   2. `pendingRequestKind == 'user_input'` -> `T3ThreadDisplayStatus.input`
   3. `activeRunStatus != null`:
      - `activeRunStatus == T3RunStatus.waiting || (activeRunStatus == T3RunStatus.running && blockedOnThreadWait)` -> `T3ThreadDisplayStatus.waiting`
      - `activeRunStatus == T3RunStatus.preparing` -> `T3ThreadDisplayStatus.preparing`
      - else -> `T3ThreadDisplayStatus.working`
   4. `hasUnreadFailure`:
      - `lastErrorClass == 'usage_limit'` -> `T3ThreadDisplayStatus.limited`
      - else -> `T3ThreadDisplayStatus.failed`
   5. `unread` -> `T3ThreadDisplayStatus.done`
   6. else -> `T3ThreadDisplayStatus.idle`

### 2.2 `lib/src/t3/controller/t3_app_controller.dart`
- In `_switchActiveThread`: mark thread visited (`markThreadVisited(threadId)`) whenever `threadId != null && thread != null && (thread.unread || thread.hasUnreadFailure)` so opening either a `Done` (unread) thread OR an unread `Failed`/`Limited` thread clears the unread state on the server.

### 2.3 `lib/src/t3/ui/t3_workspace_view.dart`
- In `_ThreadRow`:
  - Render leading status indicator & concise status label from `thread.displayStatus` (matching T3 Desktop's semantics and clear color coding):
    - `working`: spinner (`WorkspaceActivityIcon(running: true, color: colors.primary)`), label `'Working'`
    - `preparing`: spinner (`WorkspaceActivityIcon(running: true, color: colors.primary)`), label `'Setting up'`
    - `waiting`: `Icon(Icons.hourglass_empty, size: 18, color: colors.outline)`, label `'Waiting'`
    - `approval`: `Icon(Icons.gpp_maybe_outlined, size: 18, color: warningColor)`, label `'Approval'`
    - `input`: `Icon(Icons.help_outline, size: 18, color: colors.tertiary)`, label `'Input'`
    - `limited`: `Icon(Icons.warning_amber_outlined, size: 18, color: warningColor)`, label `'Limited'`
    - `failed`: `Icon(Icons.error_outline, size: 18, color: colors.error)`, label `'Failed'`
    - `done` (unread!): `Icon(Icons.check_circle, size: 18, color: successColor)` (green `Color(0xFF16A34A)` light / `Color(0xFF4ADE80)` dark), label `'Done'` wrapped in a single `Tooltip(message: 'Unread', ...)` (do NOT duplicate `'Unread'` tooltip on both leading and subtitle so `find.byTooltip('Unread')` matches once cleanly!).
    - `idle`: `WorkspaceActivityIcon(running: false, color: colors.outline)`, no status label.
  - Keep `settledAt != null` (`Settled` icon), `pending > 0` badge (`N pending request(s)`), and `pinned` icon.
  - In `PopupMenuButton`, show `'Mark read'` when `thread.unread || thread.hasUnreadFailure`, else `'Mark unread'`, and call `markThreadVisited` / `markThreadUnread` accordingly.
- In `_SubagentChildRow`: reflect `child.displayStatus` in the leading status icon (spinner for `working`/`preparing`, green check for `done`, error icon for `failed`, approval/input/waiting icons, else idle dot).

### 2.4 Tests
- `test/t3/state/t3_models_and_commands_test.dart`: unit tests for `T3ThreadShell.fromJson` unread (`latestRunCompletedAt > lastVisitedAt`, `interrupted`/`cancelled`/`latestRunQuiet` excluded, legacy `latestVisibleMessage` fallback), `hasUnreadFailure`, and every branch of `displayStatus` priority (`approval > input > waiting > preparing > working > limited > failed > done > idle`).
- `test/t3/controller/t3_app_controller_test.dart`: verify opening a thread with `latestRunCompletedAt > lastVisitedAt` (no `latestVisibleMessage`) OR an unread failed thread dispatches `thread.visit`.
- `test/t3/ui/t3_app_test.dart`: verify green `'Done'` + `'Unread'` tooltip renders for unread completed threads (both via `latestRunCompletedAt > lastVisitedAt` and legacy fixture), clears on `Mark read` / visiting, renders `'Approval'`, `'Input'`, `'Working'`, `'Waiting'`, `'Failed'`, `'Limited'` appropriately, and updates any prior `'Active run'` expectation cleanly.
