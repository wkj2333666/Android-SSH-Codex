# Android SSH T3 Collapsible & Bounded-Viewport Subagents List Spec (`v0.5.10`)

## 1. Problem
In `T3WorkspaceView._threadList`, `_controller.activeSubagentsForParent(thread.id)` renders every nested `_SubagentChildRow` expanded directly inside the parent thread's `Column`. When a parent thread has dozens of subagents (e.g. 60), the thread list becomes flooded and forces scrolling past every subagent to reach the next thread.

## 2. Workstream W32 Requirements

### Strict File Whitelist
- `lib/src/t3/ui/t3_workspace_view.dart`
- `lib/src/t3/transport/t3_http_auth_client.dart`
- `test/t3/ui/t3_app_test.dart`
- `test/t3/transport/t3_http_auth_client_test.dart`

### 2.1 `lib/src/t3/ui/t3_workspace_view.dart`
1. **Collapsed by default with per-parent toggle state**:
   - Track expanded parent thread IDs in `_T3WorkspaceViewState`: `final _expandedSubagents = <String>{};`.
   - For each listed parent `thread` in `_threadList`, compute `final subagents = _controller.activeSubagentsForParent(thread.id);`.
   - When `subagents.isNotEmpty`, render a compact indented toggle row (`_SubagentGroupToggle`, `key: ValueKey(('t3-subagent-toggle', thread.id))`, `padding: EdgeInsets.only(left: 28)`) immediately below `_ThreadRow`:
     - Leading: `Row(mainAxisSize: MainAxisSize.min, spacing: 6)` with `Icon(expanded ? Icons.expand_less : Icons.expand_more, size: 18, color: colors.outline)` and a status/activity indicator (if any subagent has `displayStatus == approval` -> amber `Icons.gpp_maybe_outlined`, else if `input` -> tertiary `Icons.help_outline`, else if any `activeRunStatus != null` -> `WorkspaceActivityIcon(running: true, color: colors.primary)`, else `Icon(Icons.hub_outlined, size: 16, color: colors.outline)`).
     - Title: concise summary:
       - Let `count = subagents.length` and `runningCount = subagents.where((s) => s.activeRunStatus != null).length`.
       - Label: `runningCount > 0 ? '$count ${count == 1 ? 'subagent' : 'subagents'} · $runningCount running' : '$count ${count == 1 ? 'subagent' : 'subagents'}'`.
     - `onTap`: toggles `thread.id` in `_expandedSubagents` via `setState`.
     - Default is **collapsed** (no `_SubagentChildRow` rendered until expanded).
2. **Bounded-height scrollable viewport when expanded (`_SubagentChildViewport`)**:
   - When `expanded && subagents.isNotEmpty`, render `_SubagentChildViewport(key: ValueKey(('t3-subagent-viewport', thread.id)), subagents: subagents, activeThreadId: _controller.activeThreadId, onTapChild: ...)`:
     - StatefulWidget owning a `ScrollController` (properly disposed in `dispose()`).
     - Computes `available = media.size.height - media.viewInsets.bottom - media.padding.vertical` and `maxHeight = (available * 0.35).clamp(120.0, 260.0).toDouble()`.
     - Wraps the inner list in `ConstrainedBox(constraints: BoxConstraints(maxHeight: maxHeight))` + `NotificationListener<ScrollNotification>(onNotification: (_) => true, ...)` (so scrolling inside the nested subagent viewport never triggers the outer `RefreshIndicator`!) + `Scrollbar(controller: _scroll, thumbVisibility: subagents.length > 4, child: ListView.builder(controller: _scroll, primary: false, shrinkWrap: true, padding: const EdgeInsets.only(right: 8), itemCount: subagents.length, itemBuilder: ...))`.
     - Uses `ListView.builder` so 60+ subagents are built lazily!
3. **`_SubagentChildRow` cleanup**:
   - Pass `child.displayStatus` directly to `_threadStatusPresentation(child.displayStatus, colors)` (removing the `limited -> idle` special case).

### 2.2 `lib/src/t3/transport/t3_http_auth_client.dart`
- Update `const t3AndroidClientAppVersion = '0.5.10';` and update `test/t3/transport/t3_http_auth_client_test.dart`.

### 2.3 Tests (`test/t3/ui/t3_app_test.dart`)
- Update `'nests subagents in the wide sidebar and returns via system Back'` to verify the subagent starts collapsed behind its toggle (`1 subagent · 1 running`), expands on tap, selects the subagent, and returns via system Back.
- Add a dedicated regression test with **60 subagents** under a parent thread verifying:
  1. All 60 subagents start collapsed (the next parent thread is immediately visible without scrolling, and none of the 60 `_SubagentChildRow`s are mounted).
  2. Tapping the toggle (`60 subagents · ...`) expands the bounded viewport (`ValueKey(('t3-subagent-viewport', 'thread-1'))`) whose rendered height is strictly `<= 260.0`, while the next parent thread remains right below it.
  3. Scrolling inside the bounded viewport reveals subagent #60 (index 59), tapping it opens that child thread, and collapsing the toggle hides the viewport again cleanly.
