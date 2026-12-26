# Android SSH T3 — Subagent Navigation, Visibility & Link Support Spec

- **Baseline**: `main` (`v0.5.6`, commit `2d95833`)
- **Governance**: Orchestrator writes spec & audits; Codex (`gpt-6.2-sol`, `reasoningEffort: high`, `serviceTier: default`, `cyberAccessProgram: standard`) implements in isolated worktrees.

## Root Causes Diagnosed from Real T3 Server (`statev2.sqlite` + `server.trace.ndjson`)
1. **`t3-thread://` Markdown links fail**: `MarkdownContent.onTapLink` routes `t3-thread://v2/<envId>/<threadId>` to `openWebLink`, which rejects non-http(s) links (`"Only HTTP and HTTPS links can be opened."`). Furthermore, real T3 delegated thread IDs contain literal `%3A` (e.g. `thread:delegated-task:command%3Amcp%3A...`), so parsing MUST preserve the raw threadId segment without percent-decoding!
2. **Sidebar hides all subagents**: `T3ThreadShell` discards `lineage.parentThreadId` / `lineage.rootThreadId` / `lineage.relationshipToParent`, so active subagent threads sent by `subscribeShell` never appear nested under their parent thread in the sidebar.
3. **No Subagents bar / family sheet inside a thread**: `T3ThreadView` has neither a live active-subagents strip nor a Subagents sheet backed by `orchestration.getThreadFamily` + `projection.subagents`.
4. **`T3SubagentItem` buried inside collapsed work groups**: `T3TurnItemTile.groupedActivityLabel` collapses `T3SubagentItem` inside `TimelineActivityPanel`, requiring 3 clicks to reach `"Open child thread"`, and does not restore `promptOmitted`/`resultOmitted` from `projection.subagents`.
5. **No parent/child thread navigation stack or breadcrumb**: Opening a child thread and pressing Back calls `clearActiveThread()` (exiting to the thread list instead of returning to the parent thread), and wide/split mode shows no Back button at all.

## Wave 1 (3 Parallel Independent Worktrees — Zero File Overlap)

### W21: Lineage Models, `getThreadFamily` RPC & `T3ThreadLinkScope`
- **Whitelist**:
  - `lib/src/t3/model/t3_shell_models.dart`
  - `lib/src/t3/model/t3_turn_item.dart`
  - `lib/src/t3/rpc/t3_rpc_service.dart`
  - `lib/src/ui/widgets/t3_thread_link_scope.dart` (NEW)
  - `lib/src/ui/widgets/markdown_content.dart`
  - `test/t3/state/t3_models_and_commands_test.dart`
  - `test/t3/rpc/t3_rpc_service_test.dart`
  - `test/ui/markdown_content_test.dart`
- **Contracts**:
  - `T3ThreadShell`: add `final String? parentThreadId;`, `final String? rootThreadId;`, `final String? relationshipToParent;`, `bool get isSubagent => relationshipToParent == 'subagent';` decoded from optional `lineage` object.
  - `T3SubagentItem`: add `final bool promptOmitted;`, `final bool resultOmitted;` (default `false` when absent/null).
  - `T3RpcService`: add `Future<Map<String, Object?>> getThreadFamily(String threadId)` calling `'orchestration.getThreadFamily'` with `{'threadId': threadId}`.
  - `t3_thread_link_scope.dart`:
    - `typedef T3ThreadLinkTarget = ({String? environmentId, String threadId});`
    - `T3ThreadLinkTarget? parseT3ThreadUri(String href)`:
      - Must start with `t3-thread://` (case-insensitive scheme).
      - Strip optional `?query` and `#fragment` BEFORE slicing.
      - Match `t3-thread://v2/<envId>/<rawThreadId>`: `<envId>` non-empty without `/`, `<rawThreadId>` non-empty without `/` — **DO NOT percent-decode `<rawThreadId>`** (real IDs contain literal `%3A`!).
      - Match `t3-thread://<rawThreadId>` (single segment, no `/`, not `v2`): returns `(environmentId: null, threadId: rawThreadId)`.
      - Reject empty segments, whitespace, extra `/` segments, or unknown version prefixes -> return `null`.
    - `T3ThreadLinkScope` (`InheritedWidget`) exposing `Future<void> Function(BuildContext context, T3ThreadLinkTarget target) onOpen`.
  - `markdown_content.dart`: in `onTapLink`, before `RemoteFileActions` / `openWebLink`, if `href != null && href.toLowerCase().startsWith('t3-thread://')`:
    - Look up `T3ThreadLinkScope.maybeOf(context)`. If present, parse with `parseT3ThreadUri(href)`; if valid call `unawaited(scope.onOpen(context, target))`, else show SnackBar `'Invalid T3 thread link.'`.

### W22: `T3SubagentsSheet` Widget
- **Whitelist (ALL NEW)**:
  - `lib/src/t3/ui/widgets/t3_subagents_sheet.dart`
  - `test/t3/ui/widgets/t3_subagents_sheet_test.dart`
- **Contract**:
  - `final class T3SubagentSummary`: `threadId` (`String`), `title` (`String`), `status` (`String`), `isActive` (`bool`), `providerInstanceId` (`String`), `model` (`String?`), `updatedAt` (`DateTime?`), `resultPreview` (`String?`).
  - `T3SubagentsSheet`: `loadSubagents` (`Future<List<T3SubagentSummary>> Function()`), `onSelectThread` (`Future<void> Function(String threadId)`), optional `initialSubagents` (`List<T3SubagentSummary>`).
  - Shows loading / error + Retry / Refresh / empty state (`No subagents in this thread`).
  - Sorts active (`isActive == true`) first, then by `updatedAt` descending.
  - Displays status indicator, title, `T3ProviderBadge`, optional model, optional 2-line `resultPreview`; tapping calls `onSelectThread(threadId)` (disabling row while opening, closing sheet on success, or showing inline error on failure without closing!).

### W23: Promote `T3SubagentItem` to Prominent Tappable Timeline Card
- **Whitelist**:
  - `lib/src/t3/ui/widgets/t3_turn_item_tile.dart`
  - `test/t3/ui/widgets/t3_widgets_test.dart`
- **Contract**:
  - Remove `T3SubagentItem` from `groupedActivityLabel` and `_activityPresentation` so subagents are ALWAYS top-level visible cards in the timeline (never buried inside collapsed work groups).
  - Add optional `final Map<String, Object?>? subagentRecord;` to `T3TurnItemTile`.
  - Render `T3SubagentItem` as `_T3SubagentCard`:
    - Resolves effective `title` (`subagent.title ?? subagentRecord?['title'] ?? 'Subagent'`), `prompt` (falls back to `subagentRecord?['prompt']` when `subagent.promptOmitted` or empty), `result` (falls back to `subagentRecord?['result']` when `subagent.resultOmitted` or null), and `childThreadId` (`subagent.childThreadId ?? subagentRecord?['childThreadId']`).
    - Header row (`InkWell` when `childThreadId != null && onOpenThread != null`) shows status icon (active spinner/hub icon for running/waiting/starting/preparing/queued, check for completed, error for failed, stop for interrupted), title, `T3ProviderBadge`, status text, and clear `'Open'` / chevron button.
    - Shows compact 2-line preview of `progress ?? result` (when non-empty) right on the card.
    - Collapsible `Details` toggle (`Show details` / `Hide details`) reveals bounded scrollable (maxHeight 280) full `prompt`, `progress`, `result`, and `Thread $childThreadId`.

## Wave 2 (After Wave 1 Merged)

### W24: End-to-End Subagent Integration (`T3AppController`, `T3App`, `T3WorkspaceView`, `T3ThreadView`)
- **Whitelist**:
  - `lib/src/t3/controller/t3_app_controller.dart`
  - `lib/src/t3/ui/t3_app.dart`
  - `lib/src/t3/ui/t3_workspace_view.dart`
  - `lib/src/t3/ui/t3_thread_view.dart`
  - `test/t3/controller/t3_app_controller_test.dart`
  - `test/t3/ui/t3_app_test.dart`
- **Contracts**:
  - `T3AppController`:
    - Thread navigation stack (`openChildThread`, `navigateBackFromThread`, `parentThreadIdForActive`, `parentThreadTitleForActive`, `canNavigateToParent`). Opening a root thread from sidebar clears the back stack; `openChildThread` pushes current thread onto the stack; `navigateBackFromThread` pops stack or uses `activeThread.parentThreadId` before falling back to `clearActiveThread()`.
    - `activeSubagentsForParent(String parentThreadId)` returning shell subagent threads whose `parentThreadId == parentThreadId` (active first, newest first).
    - `activeThreadSubagents` merging `projection.subagents` + active shell subagents for the current thread into `List<T3SubagentSummary>`.
    - `loadSubagentsForThread(String threadId)` calling `getThreadFamily(threadId)` and merging with `projection.subagents` (returning all child/descendant subagent threads with `childThreadId`, active first, newest first).
    - `openThreadLink(T3ThreadLinkTarget target)`: checks `target.environmentId == null || target.environmentId == environment?.environmentId` (throws clear `StateError` if it targets a different T3 environment!), then calls `openChildThread(target.threadId)` (or `selectThread` if no active thread).
  - `T3App`: wrap shell in `T3ThreadLinkScope` wired to `controller.openThreadLink`.
  - `T3WorkspaceView`:
    - Render indented child subagent rows directly beneath each parent `_ThreadRow` for `controller.activeSubagentsForParent(thread.id)`, tapping opens the child thread via `selectThread(child.id)` (and because `child.parentThreadId == parent.id`, Back returns to the parent!).
    - Wire `PopScope` and `T3ThreadView.onBack` to `controller.navigateBackFromThread()`.
  - `T3ThreadView`:
    - When viewing a child/subagent thread (`controller.parentThreadIdForActive != null`), render a visible `"Subagent · Back to <parentTitle>"` banner/button in BOTH narrow and wide layouts!
    - Render a compact horizontal **Active Subagents Strip** right below the header whenever `activeThreadSubagents` has active subagents (tapping a chip opens that child thread in 1 tap).
    - Add a **Subagents** header `IconButton` (`Icons.hub_outlined`, with active count badge) opening `T3SubagentsSheet`.
    - Pass `subagentRecord` (`subagentsById[item.subagentId]`) and `onOpenThread: _controller.openChildThread` to `T3TurnItemTile`.
