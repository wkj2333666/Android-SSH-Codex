# Android SSH T3 Subagent Discoverability & Link Tap Fix Spec (`v0.5.8`)

## 1. Live Diagnosis Summary
Following `v0.5.7` testing on Android against local `t3 v0.1.17` (`http://127.0.0.1:3773`), live trace inspection (`server.trace.ndjson.1`) and direct live-server verification identified five concrete UX/interaction bugs:

1. **Inline `t3-thread://` links inside `SelectableText.rich` suffer Android touch gesture-arena conflicts**: `T3TurnItemTile` renders Markdown via `MarkdownContent(selectable: true)` (`SelectableText.rich` / `EditableText`), whose `TapAndHorizontalDragGestureRecognizer(eagerVictoryOnDrag: true)` competes with inline `TextSpan` `TapGestureRecognizer`s on Android touchscreens. Additionally, inline text links are small touch targets on mobile.
2. **Completed subagents are completely invisible on entry**:
   - `T3ThreadView` hides `_activeSubagentsStrip` and hides the `_ThreadHeader` `Subagents` badge whenever `activeSubagents` is empty — even when `projection.subagents` contains 8–17 completed subagents.
   - `T3WorkspaceView` only renders running subagents returned by `subscribeShell(omitIdleSubagents: true)` and provides no action on a thread row to inspect its subagent family.
3. **`T3SubagentsSheet` blocks row taps during background refresh**: `_busy => _loading || _openingThreadId != null` disables `ListTile.onTap` while `getThreadFamily` is still fetching (400ms+ over SSH for threads with hundreds of subagents), and lacks a search filter for large families (e.g., 984 threads).
4. **`_T3SubagentCard` only makes its narrow header row tappable**: Tapping the preview text below the title does nothing, and there is no explicit `Open` button in the card action row when collapsed.
5. **Hardcoded `clientAppVersion: '0.1.0'`**: `T3HttpAuthClient.buildRpcWebSocketUri` sends `'0.1.0'` instead of the actual app version, obscuring client version identification in server traces.

## 2. Workstreams & Acceptance Criteria

### W25 — Reliable Android Markdown Links, Message Thread-Link Chips & Full-Card Subagent Tap
**File whitelist:**
- `lib/src/ui/widgets/t3_thread_link_scope.dart`
- `lib/src/t3/ui/widgets/t3_turn_item_tile.dart`
- `test/ui/markdown_content_test.dart`
- `test/t3/ui/widgets/t3_widgets_test.dart`

**Requirements:**
1. **`t3_thread_link_scope.dart`**:
   - Export `typedef T3MarkdownThreadLink = ({String label, T3ThreadLinkTarget target});`.
   - Export `List<T3MarkdownThreadLink> extractT3ThreadLinks(String markdown)`:
     - Finds Markdown links `[label](href)` whose `href` starts with `t3-thread://` (case-insensitive) and parses cleanly via `parseT3ThreadUri(href)`.
     - Unescapes backslash-escaped punctuation in `label` (e.g., `\&`, `\[`, `\]`, `\\`, `\*`, `\_`, `` \` ``) and trims whitespace; if the cleaned label is empty, falls back to `target.threadId`.
     - Deduplicates by `(target.environmentId, target.threadId)` preserving first-seen order.
     - Ignores malformed `t3-thread://` URLs.
2. **`t3_turn_item_tile.dart`**:
   - In `_message` and `_T3PlanCard`, wrap `MarkdownContent(text: ..., selectable: false)` in `SelectionArea(...)` so text remains selectable across paragraphs while inline links render in `RichText` (`RenderParagraph`) without `SelectableText`'s `EditableText` gesture-arena conflict. Do NOT modify `MarkdownContent`'s default `selectable = true` (Codex tests rely on it).
   - In `_message`, when `text.isNotEmpty`, extract valid `t3-thread://` links via `extractT3ThreadLinks(text)`. When non-empty and `T3ThreadLinkScope.maybeOf(context)` is non-null, render a compact `Wrap(key: const Key('t3-message-thread-links'), spacing: 6, runSpacing: 6)` of `ActionChip`s below the `MarkdownContent` (avatar `Icon(Icons.hub_outlined, size: 16)`, `ConstrainedBox(maxWidth: 260)` label with `maxLines: 1, overflow: TextOverflow.ellipsis`, `onPressed: () => unawaited(scope.onOpen(context, link.target))`).
   - In `_T3SubagentCard`, wrap BOTH the header row AND the collapsed `preview` text inside the same `InkWell(onTap: openThread)` so tapping anywhere on the card body opens the child thread. In the bottom action row (`Row`), place `Show details` / `Hide details` alongside an explicit `TextButton.icon` (`Open`, `Icons.open_in_new`) whenever `openThread != null`.
3. **Tests**:
   - `test/ui/markdown_content_test.dart`: unit tests for `extractT3ThreadLinks` (dedup, escaped `\&`, malformed rejection, order preservation, literal `%3A` preservation).
   - `test/t3/ui/widgets/t3_widgets_test.dart`: verify T3 messages use `SelectionArea` + `MarkdownBody(selectable: false)`, render tappable `t3-message-thread-links` `ActionChip`s that invoke `T3ThreadLinkScope.onOpen`, and verify `_T3SubagentCard` opens the child thread when tapping the preview text OR the `Open` button.

### W26 — `T3SubagentsSheet` Non-Blocking Taps + Search Filter & Real `clientAppVersion`
**File whitelist:**
- `lib/src/t3/ui/widgets/t3_subagents_sheet.dart`
- `lib/src/t3/transport/t3_http_auth_client.dart`
- `test/t3/ui/widgets/t3_subagents_sheet_test.dart`
- `test/t3/transport/t3_http_auth_client_test.dart`

**Requirements:**
1. **`t3_subagents_sheet.dart`**:
   - Separate `_opening` (`_openingThreadId != null`) from `_loading`.
   - Row `ListTile.onTap` MUST remain enabled while `_loading == true` (only disabled when `_openingThreadId != null`), so cached/initial subagents can be tapped immediately while `getThreadFamily` refreshes in the background.
   - `_openThread` MUST guard on `_openingThreadId != null` (not `_loading`).
   - Refresh button and Retry button remain guarded on `_loading || _openingThreadId != null`.
   - When `_subagents.isNotEmpty`, render a compact search `TextField` (`key: const Key('t3-subagents-search')`, hint `'Filter subagents'`, prefix `Icons.search`, clear icon button when non-empty) that filters displayed rows case-insensitively across `title`, `model`, `providerInstanceId`, `status`, and `threadId`. Show `'No matching subagents'` when a query matches zero rows.
2. **`t3_http_auth_client.dart`**:
   - Export `const t3AndroidClientAppVersion = '0.5.8';` and use it as the default value of `clientAppVersion` in `buildRpcWebSocketUri`.
3. **Tests**:
   - `test/t3/ui/widgets/t3_subagents_sheet_test.dart`: verify tapping an initial/cached subagent row succeeds while `loadSubagents` is still pending, verify search filtering and `'No matching subagents'`.
   - `test/t3/transport/t3_http_auth_client_test.dart`: verify default `clientAppVersion` equals `t3AndroidClientAppVersion` (`'0.5.8'`).

### W27 — Thread-View & Thread-List Subagent Discoverability (Wave 2, after W25+W26 merge)
**File whitelist:**
- `lib/src/t3/ui/t3_thread_view.dart`
- `lib/src/t3/ui/t3_workspace_view.dart`
- `test/t3/ui/t3_app_test.dart`

**Requirements:**
1. **`t3_thread_view.dart`**:
   - Pass both `subagentCount: subagents.length` and `activeSubagentCount: activeSubagents.length` to `_ThreadHeader`.
   - Header `Subagents` icon `Badge`: `isLabelVisible: subagentCount > 0`, `label: Text('${activeSubagentCount > 0 ? activeSubagentCount : subagentCount}')`, tooltip `'Subagents'` (keep exact tooltip `'Subagents'` so tests/accessibility remain consistent).
   - Render the top subagents strip (`Key('t3-active-subagents-strip')`) whenever `subagents.isNotEmpty` (not only when `activeSubagents.isNotEmpty`!):
     - Leading `ActionChip` (`Icons.hub_outlined`, label `'Subagents (${subagents.length})'`, `onPressed: connected ? () => _showSubagents(threadId, subagents) : null`).
     - Up to 8 chips from `subagents` (active first, then newest completed): active shows `CircularProgressIndicator`, completed shows `Icons.check_circle_outline`, failed shows `Icons.error_outline`, interrupted/cancelled shows `Icons.stop_circle_outlined`, default `Icons.hub_outlined`; tapping opens `_controller.openChildThread(subagent.threadId)`.
2. **`t3_workspace_view.dart`**:
   - Add `_ThreadAction.subagents` (`PopupMenuItem(value: _ThreadAction.subagents, child: Text('Subagents'))`) to `_ThreadRow`'s `...` menu.
   - Selecting it opens `T3SubagentsSheet` for `thread.id` (`initialSubagents` from `_controller.activeSubagentsForParent(thread.id)` mapped to `T3SubagentSummary`, `loadSubagents: () => _controller.loadSubagentsForThread(thread.id)`, `onSelectThread: _controller.selectThread`, `activeThreadId: _controller.activeThreadId`).
3. **`test/t3/ui/t3_app_test.dart`**:
   - Update `_tapMarkdownLink` to tap inline link text in `RichText` (`RenderParagraph`) inside `MarkdownBody` (compatible with `SelectionArea` + `MarkdownBody(selectable: false)`).
   - Verify completed subagents appear in the thread-top strip and header badge even with 0 running subagents, verify message `t3-thread://` quick-open chip opens the child thread, and verify opening `Subagents` from the thread-list `...` menu opens `T3SubagentsSheet` and navigates into a completed subagent with parent back navigation.
