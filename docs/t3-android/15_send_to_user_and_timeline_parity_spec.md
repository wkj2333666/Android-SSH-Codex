# Android SSH T3 — `send_to_user` & v0.1.18 Timeline Parity Spec (W35)

## 1. Root Cause Analysis (Verified Against T3 Code v0.1.18)

In T3 Code v0.1.18 (`PierreEntryIcon` + `ReadOnlyThreadTimeline` + `ownerWindow`), several user-facing timeline entries are transmitted either as promoted `dynamic_tool` outputs or with v0.1.18 timeline filtering/omission semantics that Android SSH T3 did not handle:

1. **`send_to_user` messages buried inside `"N work events"` as raw JSON**:
   - T3 Code emits `send_to_user` as a `TurnItem` of `type: 'dynamic_tool'`, `status: 'completed'`, with `toolName` normalizing to `'send_to_user'` (e.g. `'send_to_user'`, `'mcp__t3-code__send_to_user'`, `'t3-code.send_to_user'`, `'t3_code.send_to_user'`, `'t3-code-direct.send_to_user'`, `'t3-code-<prefix>_send_to_user'`, with optional trailing `' complete'`/`' completed'`) or `'execute'`.
   - Its `output` (recursively unwrapped across direct JSON map, `structuredContent`, `content` array of `{text: ...}`, JSON string, or `output` after `"\nCommand output:\n"`) contains a non-error, non-blank string `sentMessage` (`<= 4000` chars).
   - Previously, Android SSH T3 treated it as an ordinary `dynamic_tool` work event, folding it inside `TimelineActivityPanel` (`"N work events"`) and showing raw JSON instead of a first-class Markdown message.
2. **Exact siblings of `send_to_user` (other promoted `dynamic_tool` outputs)**:
   - **`html_render`** (`toolName` normalizing to `'html_render'` or `'execute'`, `status == 'completed'`, non-error unwrapped `output.htmlRender` with `attachmentId`, `title`, finite `height`): previously folded inside `"N work events"` as raw JSON instead of rendered as a standalone HTML preview card with an `'Open in T3 Web UI'` action.
   - **`t3_widget_set` / Home Screen widget** (`toolName` normalizing to `'t3_widget_set'` or `'execute'`, `status == 'completed'`, non-error unwrapped `output.widget.id` or `output.homeWidgetId`): previously folded inside `"N work events"` as raw JSON instead of rendered as a standalone Home Screen widget card (matching T3 Desktop `Ux`).
   - **`t3McpApp` (MCP App)** (unwrapped non-error `output.t3McpApp` with non-blank `attachmentId`, `server`, `tool`, `resourceUri` starting with `'ui://'`, and `toolName` matching `'${server}.${tool}'` or `'mcp__${server}__${tool}'`): previously folded inside `"N work events"` as raw JSON instead of surfaced as a standalone interactive app card with `'Open in T3 Web UI'`.
   - **`dynamic_tool` `outputExpired` & `viewedImagePath`**: not decoded or displayed on ordinary `T3DynamicToolItem`s.
3. **Timeline filtering & answered/omitted parity gaps (from T3 Desktop `PierreEntryIcon` projection)**:
   - **Pending queued `user_message`** (`inputIntent == 'queued_turn' && status == 'pending'`): duplicated in BOTH `T3QueuePanel` and the timeline.
   - **Cancelled empty `assistant_message`** (`status == 'cancelled' && text.isEmpty && attachments.isEmpty && !textOmitted`): rendered as a blank assistant bubble.
   - **Cancelled `run_interrupt_request` / `run_interrupt_result`** (`status == 'cancelled'`): rendered as stale `'Run interruption'` noise rows.
   - **Async `user_input_request` answer echo + missing `questionAnswer` display**:
     - `T3UserInputRequestItem` did not decode optional `questionAnswer` (`{requestId, questionTextById?, answers, attachmentsByQuestionId?}`).
     - When answered asynchronously (`responseMode == 'message'`), T3 emits a synthetic `user_message` with `messageId == 'async-answer:${questionAnswer.requestId}'` in the same `runId`, which leaked into the timeline while `T3UserInputCard` missed displaying `item.questionAnswer` when `runtimeRequest?.answers` was absent.
   - **Omitted text/output flags**: `user_message.textOmitted`, `assistant_message.textOmitted`, `reasoning.textOmitted`, `command_execution.outputOmitted` were not decoded, leaving empty bubbles/tiles when truncated on history/snapshots.
   - **Cross-thread / scheduled `user_message` attribution**: `user_message` optional `senderThreadId`, `linkedSender`, and `scheduledTaskId` were not decoded or labeled.

## 2. Model & Extraction Design (`lib/src/t3/model/t3_turn_item.dart`)

### 2.1 Typed Payloads & Dynamic Tool Output Extraction
Add lightweight, immutable value types and exact T3 v0.1.18 extraction logic in `lib/src/t3/model/t3_turn_item.dart`:

1. **`final class T3HtmlRenderPayload`**:
   - `final String attachmentId;` (non-empty, `<= 256` chars)
   - `final String title;` (trimmed `<= 200` chars, fallback `'HTML'`)
   - `final num height;` (finite number)
2. **`final class T3McpAppPayload`**:
   - `final String attachmentId;` (non-blank, `<= 256` chars)
   - `final String server;` (non-blank, `<= 256` chars)
   - `final String tool;` (non-blank, `<= 256` chars)
   - `final String resourceUri;` (`<= 4096` chars, starts with `'ui://'`)
3. **Tool name normalizer (`T3DynamicToolItem.normalizeBuiltInToolName(String? toolName)`)** faithful to T3 v0.1.18 `p7t`/`m7t`:
   - Strips trailing `\s+(?:complete|completed)\s*$` (case-insensitive) and trims.
   - Recognizes T3 built-in server names `{'t3-code', 't3_code', 't3code', 't3-code-direct', 't3_code_direct'}` across:
     - `^mcp__(<server>)__(<tool>)$`
     - `^(<server>)(?:[.:/]|\s*·\s*)(<tool>)$`
     - `^(?:mcp[-_]{1,2})?t3[-_ ]?code(?:__|[-_.:/ ])(<tool>)$`
     - Bare built-in tool name (`send_to_user`, `html_render`, `t3_widget_set`)
     - Prefixed `t3-code-*_<builtin>` (longest matching built-in suffix)
4. **Recursive MCP output unwrapper** faithful to T3 v0.1.18 `o8`/`u8`:
   - Bounds: max recursion depth `4`, max visited nodes `128`, max inspected string bytes `16384`, max list length `32`.
   - String: if trimmed starts with `{`, `[`, or `"`, `jsonDecode` and recurse (if JSON decode fails, return non-error empty).
   - List: iterate elements; for each element that is a Map, inspect its `'text'` field (and if `'text'` is a Map, its `'text'` field or itself) and recurse; take first decoded Map `data` and OR `failed`.
   - Map:
     - `failed = map['isError'] == true || map['is_error'] == true || map['_tag'] == 'OrchestratorMcpFailure' || map['error'] != null`.
     - Check unwrap candidates in order: `map['structuredContent']`, else `map['content']`, else if `map['output'] is String` containing `'\nCommand output:\n'`, slice after `'\nCommand output:\n'`.
     - If an unwrap candidate exists, recurse on it and combine `failed = failed || child.failed`.
     - Otherwise return `(data: map, failed: failed)`.
5. **Computed getters on `T3DynamicToolItem`** (alongside decoded `viewedImagePath` (`String?`) and `outputExpired` (`bool`, default `false`)):
   - `String? get sentMessage`:
     - Requires `status == 'completed'`, and `toolName == 'execute' || normalizeBuiltInToolName(toolName) == 'send_to_user'`.
     - Unwrap `output`; if failed or `data == null`, return `null`.
     - Extract `data['sentMessage']`: must be `String`, `trim().isNotEmpty`, `length <= 4000`.
   - `T3HtmlRenderPayload? get htmlRender`:
     - Requires `status == 'completed'`, and `toolName == 'execute' || normalizeBuiltInToolName(toolName) == 'html_render'`.
     - Unwrap `output`; if failed or `data == null`, return `null`.
     - Validate `data['htmlRender']` Map: `attachmentId` non-empty `<= 256`, `title` is `String` (trimmed `<= 200`, fallback `'HTML'`), `height` is finite `num`.
   - `String? get homeWidgetId`:
     - Requires `status == 'completed'`, and `toolName == 'execute' || normalizeBuiltInToolName(toolName) == 't3_widget_set'`.
     - Unwrap `output`; if failed or `data == null`, return `null`.
     - Extract `(data['widget'] is Map ? (data['widget'] as Map)['id'] : data['homeWidgetId'])` as non-blank `String` `<= 256`.
   - `T3McpAppPayload? get mcpApp`:
     - Requires `toolName != null && (toolName!.contains('.') || toolName!.startsWith('mcp__'))`.
     - Unwrap `output`; if failed or `data == null`, return `null`.
     - Validate `data['t3McpApp']` Map (`attachmentId`, `server`, `tool`, `resourceUri` starting with `'ui://'`).
     - Verify `toolName == '${app.server}.${app.tool}' || toolName == 'mcp__${app.server}__${app.tool}'` (matching T3 `m8`!).
   - `bool get isPromotedTimelineItem => sentMessage != null || htmlRender != null || homeWidgetId != null || mcpApp != null;`

### 2.2 Additional Optional Fields on Existing `T3TurnItem` Subclasses (Backward-Compatible)
- **`T3UserMessageItem`**:
  - `final bool textOmitted;` (`wire.nullable<bool>('textOmitted', optional: true) ?? false`)
  - `final String? senderThreadId;` (`wire.nullable<String>('senderThreadId', optional: true)`)
  - `final Map<String, Object?>? linkedSender;` (`wire.json['linkedSender'] != null ? T3Wire.freezeObject(wire.object('linkedSender').json) : null`)
  - `final String? scheduledTaskId;` (`wire.nullable<String>('scheduledTaskId', optional: true)`)
- **`T3AssistantMessageItem`**:
  - `final bool textOmitted;` (`wire.nullable<bool>('textOmitted', optional: true) ?? false`)
  - `final String? delivery;` (`wire.nullable<String>('delivery', optional: true)`)
- **`T3ReasoningItem`**:
  - `final bool textOmitted;` (`wire.nullable<bool>('textOmitted', optional: true) ?? false`)
- **`T3CommandExecutionItem`**:
  - `final bool outputOmitted;` (`wire.nullable<bool>('outputOmitted', optional: true) ?? false`)
- **`T3UserInputRequestItem`**:
  - `final Map<String, Object?>? questionAnswer;` (`wire.json['questionAnswer'] != null ? _decodeQuestionAnswer(wire.object('questionAnswer')) : null`, validating non-empty `requestId` and `answers` object).

## 3. UI & Timeline Rendering (`t3_turn_item_tile.dart`, `t3_thread_view.dart`, `t3_user_input_card.dart`)

### 3.1 `lib/src/t3/ui/widgets/t3_turn_item_tile.dart`
1. **Work-group exclusion (`groupedActivityLabel`)**:
   - In `_activityPresentation(T3TurnItem item)`: for `T3DynamicToolItem` where `item.isPromotedTimelineItem` is `true`, return `null`!
   - Consequently `groupedActivityLabel(item)` returns `null` for `send_to_user`, `html_render`, `t3_widget_set`, and `t3McpApp`, so `T3ThreadView._timelineRows` NEVER folds them into `TimelineActivityPanel` (`"N work events"`).
2. **`send_to_user` standalone message rendering**:
   - In `build`, when `item` is `T3DynamicToolItem` and `item.sentMessage case final text?`:
     - Render via `_message(context, text, const [], user: false, senderLabel: 'T3 Code')`!
     - This gives `send_to_user` messages the exact same first-class rendering as assistant messages: `TimelineMessageBubble(user: false, copyableText: text)`, subtle `'T3 Code'` caption (matching T3 Desktop `Wx`), `SelectionArea` + `MarkdownContent(text: text, selectable: false)`, LaTeX math, AND clickable `t3-thread://` links + quick-open `ActionChip`s!
3. **Promoted sibling cards**:
   - **`htmlRender != null`**: render standalone `_T3PromotedCard` with `Icons.web_outlined`, `title: htmlRender.title`, subtitle `'Rendered HTML preview'`, and `'Open in T3 Web UI'` button (when `onOpenWebUi != null`).
   - **`homeWidgetId != null`**: render standalone `_T3PromotedCard` with `Icons.widgets_outlined`, `title: 'Home Screen widget'`, subtitle `"Home Screen widgets aren't supported on this platform."`, and `'Open in T3 Web UI'` button (when `onOpenWebUi != null`).
   - **`mcpApp != null`**: render standalone `_T3PromotedCard` with `Icons.apps_outlined`, `title: item.title ?? '${mcpApp.server} · ${mcpApp.tool}'`, subtitle `'Interactive MCP app'`, and `'Open in T3 Web UI'` button (when `onOpenWebUi != null`).
4. **Ordinary `T3DynamicToolItem` details**:
   - Show `viewedImagePath` when non-null.
   - Show `'Output expired'` when `output == null && outputExpired` (and keep `'Output omitted'` when `outputOmitted`).
5. **Omitted text/output & user message attribution**:
   - `T3UserMessageItem`:
     - If `senderThreadId != null` or `linkedSender != null`, show a subtle attribution caption (e.g. linked sender title or `'From another thread'`, tappable via `onOpenThread(senderThreadId!)` when `senderThreadId != null && linkedSender == null && onOpenThread != null`).
     - Else if `scheduledTaskId != null`, show subtle `'Scheduled task'` caption.
     - When `text.isEmpty && textOmitted`, show muted `'Message text omitted'`.
   - `T3AssistantMessageItem`:
     - When `text.isEmpty && textOmitted`, show muted `'Message text omitted'`.
   - `T3ReasoningItem`:
     - When `text.isEmpty && textOmitted`, show `'Reasoning omitted'`.
   - `T3CommandExecutionItem` (`_T3CommandDetails`):
     - When `output == null && item.outputOmitted`, show `'Output omitted'`.

### 3.2 `lib/src/t3/ui/t3_thread_view.dart`
Add a clean static helper `T3ThreadView.filterTimelineItems(List<T3TurnItem> items)` (used in `_timeline` before `_timelineRows` and directly testable!) that mirrors T3 Desktop's `PierreEntryIcon` filtering:
1. Build map `asyncAnswerRunByMessageId` from every `T3UserInputRequestItem` whose `questionAnswer?['requestId']` is a non-empty `String`: `'async-answer:$requestId' -> item.runId`.
2. Filter out:
   - `item is T3UserMessageItem && item.inputIntent == 'queued_turn' && item.status == 'pending'` (already shown in `T3QueuePanel`).
   - `item is T3UserMessageItem && asyncAnswerRunByMessageId.containsKey(item.messageId) && asyncAnswerRunByMessageId[item.messageId] == item.runId` (synthetic async answer echo).
   - `item is T3AssistantMessageItem && item.status == 'cancelled' && item.text.isEmpty && item.attachments.isEmpty && !item.textOmitted` (blank cancelled bubble).
   - `item is T3RunInterruptItem && item.status == 'cancelled'` (cancelled interrupt noise).
3. Keep `checkpoint` untouched (existing `t3_app_test.dart` covers checkpoint in work events).

### 3.3 `lib/src/t3/ui/widgets/t3_user_input_card.dart`
In the answered (`!pending`) branch, resolve each question's answer from:
`request?.answers?[question.id] ?? (item.questionAnswer?['answers'] as Map<String, Object?>?)?[question.id]`
so answered `user_input_request` cards always display the submitted answers even in async mode or thread history where `runtimeRequest` is absent!

## 4. Client Version Alignment
- Bump `t3AndroidClientAppVersion` in `lib/src/t3/transport/t3_http_auth_client.dart` from `'0.5.12'` to `'0.5.13'` and update `test/t3/transport/t3_http_auth_client_test.dart`.

## 5. Strict File Whitelist (W35)
1. `lib/src/t3/model/t3_turn_item.dart`
2. `lib/src/t3/ui/widgets/t3_turn_item_tile.dart`
3. `lib/src/t3/ui/widgets/t3_user_input_card.dart`
4. `lib/src/t3/ui/t3_thread_view.dart`
5. `lib/src/t3/transport/t3_http_auth_client.dart`
6. `test/t3/state/t3_models_and_commands_test.dart`
7. `test/t3/ui/widgets/t3_widgets_test.dart`
8. `test/t3/ui/t3_app_test.dart`
9. `test/t3/transport/t3_http_auth_client_test.dart`

## 6. Acceptance Criteria & Required Tests
1. **`test/t3/state/t3_models_and_commands_test.dart`**:
   - Test `T3DynamicToolItem.sentMessage` extraction across:
     - bare `'send_to_user'`, `'mcp__t3-code__send_to_user'`, `'t3-code.send_to_user'`, `'t3-code-direct.send_to_user'`, `'send_to_user complete'`, and `'execute'`;
     - direct JSON object, `structuredContent`, MCP `content: [{type: 'text', text: '<json>'}]`, raw JSON string, and `output` with `"\nCommand output:\n<json>"`;
     - negative cases: `status != 'completed'`, `isError: true`, `_tag: 'OrchestratorMcpFailure'`, blank `sentMessage`, `sentMessage.length > 4000`, unrelated tool name.
   - Test `T3DynamicToolItem.htmlRender`, `homeWidgetId`, `mcpApp`, `outputExpired`, `viewedImagePath`.
   - Test optional `textOmitted`, `senderThreadId`, `linkedSender`, `scheduledTaskId`, `outputOmitted`, and `T3UserInputRequestItem.questionAnswer`.
2. **`test/t3/ui/widgets/t3_widgets_test.dart`**:
   - Verify `T3TurnItemTile.groupedActivityLabel` returns `null` for promoted `send_to_user`, `html_render`, `t3_widget_set`, and `t3McpApp` items, while failed/running `send_to_user` still groups as a routine tool.
   - Verify `send_to_user` renders as a standalone `TimelineMessageBubble` (`'T3 Code'` caption + Markdown + `t3-thread://` clickable link chip), NOT inside `ExpansionTile`.
   - Verify `html_render`, `t3_widget_set`, and `t3McpApp` render standalone cards with `'Open in T3 Web UI'` callback.
   - Verify `T3UserInputCard` displays answers from `item.questionAnswer` when `runtimeRequest` is null.
   - Verify `outputExpired` / `textOmitted` / `outputOmitted` / `senderThreadId` / `scheduledTaskId` rendering.
3. **`test/t3/ui/t3_app_test.dart`**:
   - Integration test verifying a thread with `[reasoning, send_to_user(completed, MCP content output), command_execution, html_render(completed), file_change]` renders `send_to_user` as a visible Markdown message bubble and `html_render` as a visible standalone card splitting the work-event panels, NOT folded inside `"N work events"`.
   - Integration test verifying `T3ThreadView` filters out:
     - pending `queued_turn` `user_message` (keeping it only in `T3QueuePanel`),
     - cancelled empty `assistant_message`,
     - cancelled `run_interrupt_request`,
     - synthetic `async-answer:<requestId>` `user_message` while showing the recorded answer on the `T3UserInputCard`.
4. **Verification**:
   - `dart format --output=none --set-exit-if-changed <all 9 whitelisted files>`
   - `flutter analyze`
   - `flutter test test/t3 test/ui/markdown_content_test.dart test/ui/timeline_item_test.dart`
   - `bash test/tool/android_t3_build_test.sh`
