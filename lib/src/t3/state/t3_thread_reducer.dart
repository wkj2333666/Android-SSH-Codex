import '../model/t3_server_config.dart';
import '../model/t3_shell_models.dart';
import '../model/t3_thread_models.dart';
import '../model/t3_turn_item.dart';

abstract final class T3ThreadReducer {
  static T3ThreadStreamState apply(
    T3ThreadStreamState state,
    Map<String, Object?> rawStreamItem,
  ) {
    final wire = T3Wire(rawStreamItem, 'ThreadStreamItem');
    final kind = wire.literal('kind', const [
      'synchronized',
      'snapshot',
      'unknown-event',
      'event',
    ]);
    if (kind == 'synchronized') {
      if (state.isSynchronized) return state;
      return T3ThreadStreamState(
        projection: state.projection,
        sequence: state.sequence,
        hasMoreHistory: state.hasMoreHistory,
        historyCursor: state.historyCursor,
        isSynchronized: true,
      );
    }
    if (kind == 'snapshot') {
      final sequence = wire.integer('snapshotSequence');
      return T3ThreadStreamState(
        projection: T3ThreadProjection.fromJson(wire.object('projection').json),
        sequence: sequence,
        hasMoreHistory: wire.optional<bool>('hasMoreHistory') ?? false,
        historyCursor: wire.nullable<String>('historyCursor', optional: true),
      );
    }

    final sequence = wire.integer('sequence');
    if (sequence <= state.sequence) return state;
    var projection = state.projection;
    if (kind == 'unknown-event') {
      wire.id('eventType');
    } else {
      final event = wire.object('event');
      final threadId = event.id('threadId');
      final type = event.id('type');
      event.id('id');
      event.date('occurredAt');
      if (projection == null || threadId != projection.thread.id) return state;
      projection = _applyEvent(projection, type, event);
    }

    return T3ThreadStreamState(
      projection: projection,
      sequence: sequence,
      hasMoreHistory: state.hasMoreHistory,
      historyCursor: state.historyCursor,
      isSynchronized: state.isSynchronized,
    );
  }

  static T3ThreadStreamState prependHistoryPage(
    T3ThreadStreamState state, {
    required String cursor,
    required Map<String, Object?> rawPage,
  }) {
    final projection = state.projection;
    if (cursor != state.historyCursor || projection == null) return state;
    final page = T3Wire(rawPage, 'ThreadHistoryPage');
    page.integer('snapshotSequence');
    final hasMoreHistory = page.required<bool>('hasMoreHistory');
    final nextCursor = page.nullable<String>('nextCursor');
    final items = page
        .objects('items', T3ThreadProjection.decodeProjectedItem)
        .toList()
      ..sort(T3TurnItem.compare);
    final subagents = page.json.containsKey('subagents')
        ? page.objects('subagents', T3ThreadProjection.decodeSubagent)
        : const <Map<String, Object?>>[];

    return T3ThreadStreamState(
      projection: projection.copyWith(
        turnItems: _prepend(
          projection.turnItems,
          items.where((item) => item.threadId == projection.thread.id),
          (item) => item.id,
        ),
        visibleTurnItems: _prepend(
          projection.visibleTurnItems,
          items,
          (item) => item.id,
        ),
        subagents: subagents.isEmpty
            ? null
            : _prepend(projection.subagents, subagents, _recordId),
      ),
      sequence: state.sequence,
      hasMoreHistory: hasMoreHistory,
      historyCursor: hasMoreHistory ? nextCursor : null,
      isSynchronized: state.isSynchronized,
    );
  }

  static T3ThreadProjection _applyEvent(
    T3ThreadProjection projection,
    String type,
    T3Wire event,
  ) {
    switch (type) {
      case 'turn-item.updated':
        final item = T3TurnItem.fromJson(event.object('payload').json);
        return projection.copyWith(
          turnItems: _upsert(projection.turnItems, item, (item) => item.id),
          visibleTurnItems:
              _upsert(projection.visibleTurnItems, item, (item) => item.id),
        );
      case 'run.created':
      case 'run.updated':
        final run = T3Run.fromJson(event.object('payload').json);
        return projection.copyWith(
            runs: _upsert(projection.runs, run, (run) => run.id));
      case 'runtime-request.updated':
        final request = T3RuntimeRequest.fromJson(event.object('payload').json);
        return projection.copyWith(
          runtimeRequests: _upsert(
              projection.runtimeRequests, request, (request) => request.id),
        );
      case 'message.updated':
        final message =
            T3ThreadProjection.decodeMessage(event.object('payload'));
        return projection.copyWith(
            messages: _upsert(projection.messages, message, _recordId));
      case 'plan.updated':
        final plan = T3ThreadProjection.decodePlan(event.object('payload'));
        return projection.copyWith(
            plans: _upsert(projection.plans, plan, _recordId));
      case 'subagent.updated':
        final subagent =
            T3ThreadProjection.decodeSubagent(event.object('payload'));
        return projection.copyWith(
            subagents: _upsert(projection.subagents, subagent, _recordId));
      case 'checkpoint.captured':
        final payload = event.object('payload');
        final checkpoint = T3Checkpoint.fromJson(payload.json);
        if (checkpoint.threadId != projection.thread.id) {
          payload.invalid('threadId', 'the event thread ID');
        }
        return projection.copyWith(
          checkpoints: _upsert(
            projection.checkpoints,
            checkpoint,
            (row) => row.id,
          ),
        );
      case 'thread.created':
      case 'thread.archived':
      case 'thread.unarchived':
      case 'thread.deleted':
      case 'thread.settled':
      case 'thread.unsettled':
      case 'thread.snoozed':
      case 'thread.unsnoozed':
      case 'thread.pinned':
      case 'thread.auto-settle-set':
      case 'thread.unpinned':
      case 'thread.pin-reordered':
      case 'thread.active-reordered':
      case 'thread.tags-updated':
      case 'thread.visited':
      case 'thread.marked-unread':
      case 'thread.metadata-updated':
      case 'thread.pull-request-synced':
      case 'thread.issue-synced':
      case 'thread.runtime-mode-updated':
      case 'thread.interaction-mode-updated':
      case 'thread.model-selection-updated':
      case 'thread.provider-switched':
      case 'thread.guest-share-updated':
        final payload = event.object('payload');
        final thread = T3ThreadShell.fromProjectionJson(payload.json);
        if (thread.id != projection.thread.id) {
          payload.invalid('id', 'the event thread ID');
        }
        return projection.copyWith(thread: thread);
      default:
        return projection;
    }
  }

  static String _recordId(Map<String, Object?> record) =>
      record['id'] as String;

  static List<T> _upsert<T>(
    List<T> records,
    T record,
    String Function(T) idOf,
  ) {
    final id = idOf(record);
    final index = records.indexWhere((value) => idOf(value) == id);
    if (index == -1) return [...records, record];
    return [...records]..[index] = record;
  }

  static List<T> _prepend<T>(
    List<T> records,
    Iterable<T> older,
    String Function(T) idOf,
  ) {
    final ids = records.map(idOf).toSet();
    return [...older.where((record) => ids.add(idOf(record))), ...records];
  }
}
