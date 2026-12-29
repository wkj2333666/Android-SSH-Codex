# Android SSH T3 — Standalone Todo List Card Spec (W33)

## Problem
Currently, `T3TurnItemTile._activityPresentation` in `lib/src/t3/ui/widgets/t3_turn_item_tile.dart` classifies `T3TodoListItem` alongside routine work events (`reasoning`, `command_execution`, `file_change`, `file_search`, `web_search`, `dynamic_tool`, `checkpoint`, `notification`, `compaction`, `handoff`). As a result:

1. `T3TurnItemTile.groupedActivityLabel(T3TodoListItem)` returns a non-null string (`item.title ?? 'Todo list'`).
2. `T3ThreadView._timelineRows` folds `T3TodoListItem` inside `TimelineActivityPanel` (`"N work events"`), hiding task progress behind the same collapsed container as tool calls and shell commands.
3. Even when rendered standalone, `T3TodoListItem` currently renders via `_TurnDetails` (`ExpansionTile` collapsed by default), requiring an extra tap to see the checklist.

In T3 Desktop (`ReadOnlyThreadTimeline`), `itemType === 'todo_list'` explicitly breaks work-event grouping and is never folded with routine work activities, because a task checklist represents high-level progress rather than noisy tool output.

## Goals
1. **Never group `T3TodoListItem` with work events**:
   - Remove `T3TodoListItem` from `T3TurnItemTile._activityPresentation`.
   - `T3TurnItemTile.groupedActivityLabel(item)` MUST return `null` for `T3TodoListItem` regardless of `item.status` (`pending`, `running`, `completed`, `failed`, `cancelled`, `interrupted`).
   - `T3ThreadView._timelineRows` automatically keeps `T3TodoListItem` as a standalone row and splits surrounding work-event groups around it.
2. **Render `T3TodoListItem` as a dedicated standalone card (`_T3TodoListCard`)**:
   - Keyed by `ValueKey((item.threadId, item.id))`.
   - **Expanded by default** (`_expanded = true`) so checklist items and progress are immediately visible in the timeline without tapping.
   - **Independently collapsible** via tapping its own card header (`InkWell`), so users can fold a long or completed checklist on its own without mixing it with `"N work events"`.
   - **Header**:
     - Leading `Icons.checklist` icon (`size: 18`, colored with `theme.colorScheme.primary`).
     - Title: trimmed non-empty `item.title` if present, otherwise `'Todo list'` (`theme.textTheme.titleSmall`, `maxLines: 1`, `overflow: TextOverflow.ellipsis`).
     - Progress count: when `steps.isNotEmpty`, display `'$completedCount/${steps.length}'` (using `theme.textTheme.labelMedium` / muted color, or `primary` when all steps are completed).
     - Collapsed subtitle preview: when `!_expanded` and a `running` step (or else first `pending` step) exists, display that step's text as a single-line preview (`maxLines: 1`, `overflow: TextOverflow.ellipsis`) beneath the title, matching T3 Desktop's `Tasks done/total · current` summary cue.
     - Trailing expand/collapse chevron (`Icons.expand_less` when expanded, `Icons.expand_more` when collapsed) with semantic tooltip (`'Collapse todo list'` / `'Expand todo list'`).
     - Slim `LinearProgressIndicator(value: completedCount / steps.length, minHeight: 2)` beneath the header when `steps.isNotEmpty`.
   - **Expanded body**:
     - Bounded scrollable viewport: `ConstrainedBox(constraints: const BoxConstraints(maxHeight: 280), child: SingleChildScrollView(primary: false, ...))` so short checklists fit naturally with zero clipping while very long checklists (e.g. 20+ items) stay bounded inside the timeline `ListView`.
     - Optional `explanation`: when `explanation != null && explanation.trim().isNotEmpty`, render it above the steps in `theme.textTheme.bodySmall` (`color: theme.colorScheme.onSurfaceVariant`).
     - Empty state: when `steps.isEmpty` and no non-blank explanation, render `'No tasks'` (`theme.textTheme.bodySmall`).
     - Each step row (`CrossAxisAlignment.start`, `spacing: 8`):
       - Status icon (`size: 18`, `semanticLabel: status`):
         - `'completed'` → `Icons.check_circle_outline` (`color: theme.colorScheme.primary`)
         - `'running'` → `Icons.pending_outlined` (`color: theme.colorScheme.tertiary`)
         - `'pending'` → `Icons.radio_button_unchecked` (`color: theme.colorScheme.onSurfaceVariant`)
         - Any unknown status → `throw StateError('Unknown todo status $status')` (fail fast, no silent fallback).
       - Step text (`Expanded(child: Text(...))`):
         - `'completed'`: `color: theme.colorScheme.onSurfaceVariant`, `decoration: TextDecoration.lineThrough`
         - `'running'`: `fontWeight: FontWeight.w600`
         - `'pending'`: default body text style
3. **Client App Version Bump**:
   - Bump `t3AndroidClientAppVersion` in `lib/src/t3/transport/t3_http_auth_client.dart` from `'0.5.10'` to `'0.5.11'` (and update `test/t3/transport/t3_http_auth_client_test.dart`).

## File Whitelist (W33)
1. `lib/src/t3/ui/widgets/t3_turn_item_tile.dart`
2. `lib/src/t3/transport/t3_http_auth_client.dart`
3. `test/t3/ui/widgets/t3_widgets_test.dart`
4. `test/t3/ui/t3_app_test.dart`
5. `test/t3/transport/t3_http_auth_client_test.dart`

No Codex app files (`lib/src/ui/...`, `lib/src/tasks/...`) may be modified.

## Acceptance Criteria & Required Tests
1. `test/t3/ui/widgets/t3_widgets_test.dart`:
   - Remove `todo_list` from the collapsed `toolItems` (`ExpansionTile`) loop.
   - Verify `T3TurnItemTile.groupedActivityLabel` returns `null` for `T3TodoListItem` across all statuses (`pending`, `running`, `completed`, `failed`, `cancelled`, `interrupted`).
   - Verify `T3TodoListItem` renders expanded by default as a standalone card showing title (default `'Todo list'` and custom `item.title`), progress count (`'1/3'`), optional `explanation`, and all step texts/icons immediately without tapping.
   - Verify tapping the todo card header collapses the checklist, displays the active (`running`, or next `pending`) step preview in the collapsed header, and tapping again expands it back.
   - Verify a long todo list (e.g. 25 steps) renders inside a bounded `SingleChildScrollView` with height `<= 280`.
2. `test/t3/ui/t3_app_test.dart`:
   - Add an integration test verifying that a thread with `[reasoning, command_execution, todo_list, dynamic_tool, file_change, assistant_message]` produces **two** separate `TimelineActivityPanel`s (`2 work events` each), keeps the `todo_list` card standalone outside both panels, and shows its checklist steps immediately without expanding either work-event panel.
3. `test/t3/transport/t3_http_auth_client_test.dart`:
   - Verify `t3AndroidClientAppVersion == '0.5.11'`.
4. Verification commands must all pass with zero issues:
   - `dart format --output=none --set-exit-if-changed <whitelisted files>`
   - `flutter analyze`
   - `flutter test test/t3 test/ui/markdown_content_test.dart test/ui/timeline_item_test.dart`
