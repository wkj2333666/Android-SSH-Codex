import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'connection_keep_alive.dart';
import 'connection_network.dart';
import 'attachments.dart';
import 'attachment_media.dart';
import 'diagnostics.dart';
import 'profiles/host_profile.dart';
import 'profiles/profile_store.dart';
import 'projects/remote_project.dart';
import 'projects/shared_project_sync.dart';
import 'protocol/codex_remote_api.dart';
import 'account_usage.dart';
import 'ports/port_forward.dart';
import 'ports/port_forward_manager.dart';
import 'ports/port_discovery.dart';
import 'protocol/user_input_request.dart';
import 'protocol/foreground_probe.dart';
import 'protocol/json_rpc_client.dart';
import 'protocol/rpc_transport.dart';
import 'protocol/websocket_rpc_transport.dart';
import 'task_notifications.dart';
import 'tasks/task_catalog.dart';
import 'tasks/task_draft.dart';
import 'tasks/turn_settings.dart';
import 'tasks/permission_mode.dart';
import 'tasks/task_event_batcher.dart';
import 'tasks/task_message_queue.dart';
import 'tasks/task_operation_lock.dart';
import 'tasks/task_reducer.dart';
import 'tasks/task_refresh_lock.dart';
import 'tasks/task_turn_issue.dart';
import 'transport/anonymous_workspace.dart';
import 'transport/codex_daemon.dart';
import 'transport/connection_setup.dart';
import 'transport/attachment_upload.dart';
import 'transport/download_queue.dart';
import 'transport/file_download.dart' as downloads;
import 'transport/resumable_download.dart';
import 'transport/sftp_download_worker.dart';
import 'transport/ssh_connector.dart';
import 'transport/ssh_unix_tunnel.dart';

enum AppSection { hosts, tasks }

typedef _PredictionKey = ({String hostId, String threadId, String turnId});

final class _PredictionSample {
  bool pending = true;
  String? text;

  void dismiss() {
    pending = false;
    text = null;
  }
}

enum RemoteConnectionPhase { disconnected, connecting, connected, reconnecting }

enum ConnectionStage {
  profile,
  ssh,
  remoteAppServer,
  unixTunnel,
  rpcTunnel,
  initialize,
}

final class QueuedTaskMessage {
  const QueuedTaskMessage({
    required this.id,
    required this.text,
    this.skill,
    this.model,
    this.effort,
    this.serviceTier,
    this.permissionMode = PermissionMode.inherit,
    this.imagePaths = const [],
  });

  final String id;
  final String text;
  final RemoteSkill? skill;
  final String? model;
  final String? effort;
  final String? serviceTier;
  final PermissionMode permissionMode;
  final List<String> imagePaths;

  String get timelineItemId => 'local-user:$id';

  Map<String, dynamic> toJson() => {
        'id': id,
        'text': text,
        'model': model,
        'effort': effort,
        'serviceTier': serviceTier,
        'permissionMode': permissionMode.name,
        'imagePaths': imagePaths,
        if (skill case final s?)
          'skill': {
            'name': s.name,
            'description': s.description,
            'path': s.path,
          },
      };

  factory QueuedTaskMessage.fromJson(Map value) {
    final s = value['skill'] as Map?;
    return QueuedTaskMessage(
        id: value['id'] as String,
        text: value['text'] as String,
        model: value['model'] as String?,
        effort: value['effort'] as String?,
        serviceTier: value['serviceTier'] as String?,
        permissionMode: PermissionMode.restore(value['permissionMode']),
        imagePaths: (value['imagePaths'] as List? ?? const []).cast<String>(),
        skill: s == null
            ? null
            : RemoteSkill(
                name: s['name'] as String,
                description: s['description'] as String,
                path: s['path'] as String));
  }
}

HostProfile? resolveAutoConnectProfile(
  List<HostProfile> profiles,
  String? profileId,
) {
  if (profileId == null) return null;
  return profiles.where((profile) => profile.id == profileId).firstOrNull;
}

Future<String> resolveCodexSocketForProfile(
  SshCommandRunner run,
  HostProfile profile,
) async {
  switch (profile.appServerMode) {
    case AppServerMode.shared:
      return CodexDaemon.startShared(
        run,
        environment: profile.environment,
      );
    case AppServerMode.custom:
      final configuredSocketPath = profile.customAppServerSocket;
      if (configuredSocketPath == null ||
          RegExp(r'[\x00-\x1F\x7F]').hasMatch(configuredSocketPath)) {
        throw const CodexBootstrapException(
          'Custom app-server socket must be an absolute Unix socket path.',
        );
      }
      final socketPath = configuredSocketPath.trim();
      if (socketPath.isEmpty || !socketPath.startsWith('/')) {
        throw const CodexBootstrapException(
          'Custom app-server socket must be an absolute Unix socket path.',
        );
      }
      return socketPath;
    case AppServerMode.isolated:
      return CodexDaemon.bootstrap(
        run,
        environment: profile.environment,
      );
  }
}

bool hasRemoteNotificationVisibleChange({
  required TaskEvent? event,
  required bool activeTurnChanged,
}) =>
    event != null || activeTurnChanged;

bool requiresThreadResumeForSend({required bool subscribed}) => !subscribed;

bool requiresThreadResumeForSteer({required bool subscribed}) => !subscribed;

final class AppController extends ChangeNotifier {
  AppController({required ProfileStore store, TaskNotifications? notifications})
      : _store = store,
        _connector = SshConnector(store),
        _notifications = notifications ?? TaskNotifications(),
        _openTestTransport = null;

  @visibleForTesting
  AppController.withRpcTransportForTesting({
    required ProfileStore store,
    required Future<RpcTransport> Function(HostProfile) openTransport,
    TaskNotifications? notifications,
  })  : _store = store,
        _connector = SshConnector(store),
        _notifications = notifications ?? TaskNotifications(),
        _openTestTransport = openTransport;

  factory AppController.memory({
    List<TaskSnapshot> cachedTasks = const [],
    List<RemoteModel> cachedModels = const [],
    ProfileStore? store,
    TaskNotifications? notifications,
  }) {
    final controller = AppController(
      store: store ?? MemoryProfileStore(),
      notifications: notifications,
    );
    controller._workspaceLoaded = true;
    controller._models = cachedModels;
    controller._taskReducer.applyRefresh(
        controller._taskReducer.beginRefresh(controller._epoch),
        cachedTasks, {});
    controller._taskCatalog.replaceRecentPage(cachedTasks, nextCursor: null);
    return controller;
  }

  final ProfileStore _store;

  @visibleForTesting
  factory AppController.connectedForTesting({
    required JsonRpcClient rpc,
    List<TaskSnapshot> cachedTasks = const [],
    ProfileStore? store,
    String hostId = 'test',
    Future<String> Function()? createAnonymousWorkspace,
    TaskNotifications? notifications,
  }) {
    final controller = AppController.memory(
      cachedTasks: cachedTasks,
      store: store,
      notifications: notifications,
    );
    controller._rpc = rpc;
    controller._testCreateAnonymousWorkspace = createAnonymousWorkspace;
    controller._api = CodexRemoteApi(rpc);
    controller.accountUsage.bind(controller._api);
    controller._selectedHostId = hostId;
    controller._workspaceHostId = hostId;
    controller._connectionPhase = RemoteConnectionPhase.connected;
    controller._notificationSubscription = rpc.notifications.listen(
      (event) =>
          controller._handleNotification(controller._connectionAttempt, event),
    );
    controller._requestSubscription = rpc.serverRequests.listen(
      (request) => controller._handleServerRequest(
        controller._connectionAttempt,
        request,
      ),
    );
    return controller;
  }
  final SshConnector _connector;
  final Future<RpcTransport> Function(HostProfile)? _openTestTransport;
  final TaskNotifications _notifications;
  final TaskNotificationDetector _notificationDetector =
      TaskNotificationDetector();
  String? _pendingNotificationTaskId;
  bool _hasRefreshedTasks = false;

  TaskNotifications get notifications => _notifications;
  Future<String> Function()? _testCreateAnonymousWorkspace;
  final ConnectionKeepAlive _keepAlive = ConnectionKeepAlive();
  bool _connectionWantsKeepAlive = false;
  bool _downloadWantsKeepAlive = false;
  late final downloadQueue = DownloadQueue(
    _publishQueuedDownload,
    onChanged: _downloadQueueChanged,
  );
  late final ConnectionNetwork _network = ConnectionNetwork(_networkChanged);
  bool _networkAvailable = true;
  String? _keepAliveWarning;
  final TaskReducer _taskReducer = TaskReducer();
  late final TaskEventBatcher _agentDeltaBatcher = TaskEventBatcher(
    onFlush: _applyAgentDeltaBatch,
  );
  final TaskCatalog _taskCatalog = TaskCatalog();
  final TaskHistoryLoadState _historyLoadState = TaskHistoryLoadState();
  final Map<String, TaskMessageQueue<QueuedTaskMessage>> _outboxes = {};
  TaskMessageQueue<QueuedTaskMessage> get _messageQueue =>
      _outboxes.putIfAbsent(
          _workspaceHostId ?? _selectedHostId ?? '', TaskMessageQueue.new);
  final Map<String, String> _deliveryStates = {};
  final Map<(String, String), Map<String, dynamic>> _savedDrafts = {};
  Timer? _draftSaveTimer;
  Future<void> _workspaceWrite = Future.value();
  bool _disposed = false;
  bool _workspaceLoaded = false;
  final Map<String, RemoteThreadGoal?> _goals = {};
  final Map<String, int> _goalRevisions = {};
  Timer? _projectSyncTimer;
  final TaskOperationLock _messageOperations = TaskOperationLock();
  final Map<String, Set<String>> _inFlightQueuedMessageIds = {};
  final TaskRefreshLock<CodexRemoteApi> _refreshOperations = TaskRefreshLock();
  bool _isTaskListRefreshing = false;
  String? _taskListRefreshError;

  List<HostProfile> _profiles = const [];
  List<RemoteProject> _projects = const [];
  List<RemoteProject> _storedProjects = const [];
  List<RemoteModel> _models = const [];
  final AccountUsageController accountUsage = AccountUsageController();
  final PortForwardManager portForwards = PortForwardManager();
  bool get canDiscoverPorts =>
      isConnected && _ssh != null && _workspaceHostId == _selectedHostId;

  Future<void> savePortForward(PortForwardRule rule) async {
    if (rule.hostId != _selectedHostId) {
      throw StateError('The selected SSH host changed.');
    }
    await portForwards.upsert(rule);
    await _saveWorkspace();
  }

  Future<void> removePortForward(String id) async {
    await portForwards.remove(id);
    await _saveWorkspace();
  }

  Future<List<ListeningPort>> discoverPorts(String hostId) async {
    final ssh = _ssh;
    if (!isConnected ||
        ssh == null ||
        hostId != _selectedHostId ||
        hostId != _workspaceHostId) {
      throw StateError('Connect to this SSH host to discover ports.');
    }
    final ports = await discoverListeningPorts(ssh.client);
    if (!identical(ssh, _ssh) || hostId != _selectedHostId) {
      throw StateError('SSH connection changed during port discovery.');
    }
    return ports;
  }

  Future<Uri> forwardLoopbackUrl(String hostId, Uri source) async {
    // Validate before creating/persisting any rule. Never log URL query tokens.
    mapForwardedUri(source, 1024);
    if (!isConnected ||
        hostId != _selectedHostId ||
        hostId != _workspaceHostId) {
      throw StateError(
          'Reconnect to this SSH host before opening its localhost URL.');
    }
    final existing =
        portForwards.loopbackRule(hostId, source.port, source.host);
    final rule = existing?.copyWith(enabled: true) ??
        PortForwardRule(
          id: portForwards.newId(),
          hostId: hostId,
          remoteHost: source.host,
          remotePort: source.port,
          scheme: source.scheme,
          label: 'From localhost link',
        );
    await savePortForward(rule);
    if (!isConnected || hostId != _selectedHostId) {
      throw StateError('SSH host changed while opening the forwarded URL.');
    }
    final state = portForwards.stateFor(rule.id);
    if (state.localPort == null) {
      throw StateError(state.error ?? 'Forwarding is waiting for SSH.');
    }
    return mapForwardedUri(source, state.localPort!);
  }

  AppSection _section = AppSection.hosts;
  RemoteConnectionPhase _connectionPhase = RemoteConnectionPhase.disconnected;
  String? _selectedHostId;
  String? _workspaceHostId;
  final Map<String, List<String>> _cachedProjectTaskIds = {};
  String? _selectedProjectId;
  String? _selectedTaskId;
  final Map<String, String> _activeTurnIds = {};
  final _turnIssues = TaskTurnIssues();
  final _predictionSamples = <_PredictionKey, _PredictionSample>{};
  _PredictionKey? _predictionSource;
  int _predictionRevision = 0;
  CodexRemoteApi? _unsupportedPredictionApi;
  final Map<String, DateTime> _projectActivityByCwd = {};
  Map<String, DateTime>? _projectActivityDuringDiscovery;
  Future<void> _projectActivityWrite = Future.value();
  String? _error;
  HostKeyChallenge? _hostKeyChallenge;
  Completer<bool>? _hostKeyCompleter;
  List<PendingApproval> _approvals = const [];
  List<UserInputRequest> _userInputRequests = const [];
  List<UserInputRequest> get userInputRequests => _userInputRequests;
  final Set<String> _interactiveThreadIds = {};
  Set<String> _subscribedThreadIds = {};
  final Map<String, Future<void>> _pendingThreadSubscriptions = {};
  final Map<String, int> _serviceTierRevisions = {};
  SshConnection? _ssh;
  SshUnixTunnel? _tunnel;
  JsonRpcClient? _rpc;
  CodexRemoteApi? _api;
  CodexRemoteApi? _projectDiscoveryApi;
  CodexRemoteApi? _unsupportedProjectsApi;
  CodexRemoteApi? _projectOperationApi;
  Future<void> _projectOperation = Future.value();
  StreamSubscription<RpcNotification>? _notificationSubscription;
  StreamSubscription<RpcServerRequest>? _requestSubscription;
  Timer? _refreshTimer;
  Timer? _reconnectTimer;
  bool _inBackground = false;
  bool _expediteReconnect = false;
  ConnectionSetup? _openingAttempt;
  CodexRemoteApi? _foregroundProbeApi;
  var _epoch = 0;
  var _connectionAttempt = 0;
  var _reconnectAttempt = 0;
  var _loadingProjectPage = false;
  var _loadingRecentPage = false;
  var _loadingUnassignedPage = false;
  var _projectPageGeneration = 0;
  var _nextQueuedMessageId = 0;
  Future<void> _autoConnectIntentWrite = Future.value();

  List<HostProfile> get profiles => _profiles;
  List<RemoteProject> get projects => _projects;
  List<RemoteModel> get models => _models;
  AppSection get section => _section;
  RemoteConnectionPhase get connectionPhase => _connectionPhase;
  final Map<(String, String), TaskDraft> _drafts = {};

  TaskDraft draftForTask(String taskId) {
    final hostId = _selectedHostId ?? '';
    return _drafts.putIfAbsent((hostId, taskId), () {
      final draft = TaskDraft(
        retainFilesOnDispose: _store is WorkspaceStore,
        canUpload: () =>
            isConnected &&
            _selectedHostId == hostId &&
            _workspaceHostId == hostId,
        upload: (attachment, target, cancellation, {onProgress}) {
          if (_selectedHostId != hostId) {
            throw StateError(
                'Reconnect to the original host to resume upload.');
          }
          return uploadAttachmentNow(attachment, target, cancellation,
              onProgress: onProgress);
        },
      );
      final saved = _savedDrafts[(hostId, taskId)];
      if (saved != null) draft.restore(saved);
      void save() {
        if (hostId == _selectedHostId && draft.hasComposerInput) {
          _dismissPrediction(taskId);
        }
        if (_disposed || draft.sending) return;
        _savedDrafts[(hostId, taskId)] = draft.toJson();
        _draftSaveTimer?.cancel();
        _draftSaveTimer = Timer(const Duration(milliseconds: 200), () {
          unawaited(_saveWorkspace().catchError((Object error) {
            _error = 'Could not save draft: $error';
            if (!_disposed) notifyListeners();
          }));
        });
      }

      draft.composer.addListener(save);
      draft.addListener(save);
      return draft;
    });
  }

  String? deliveryState(String id) => _deliveryStates[id];
  RemoteThreadGoal? get selectedGoal => _goals[_selectedTaskId];

  String? composerPredictionFor(String taskId) =>
      _predictionSource?.threadId == taskId &&
              _predictionSource?.hostId == _selectedHostId &&
              _canPredictFor(taskId)
          ? _predictionSamples[_predictionSource]?.text
          : null;

  bool acceptComposerPrediction(String taskId, String expected) {
    if (composerPredictionFor(taskId) != expected) return false;
    _dismissPrediction(taskId);
    draftForTask(taskId).composer.value = TextEditingValue(
      text: expected,
      selection: TextSelection.collapsed(offset: expected.length),
    );
    return true;
  }

  bool _canPredictFor(String threadId) =>
      !_disposed &&
      !_inBackground &&
      isConnected &&
      _selectedHostId == _workspaceHostId &&
      _section == AppSection.tasks &&
      _selectedTaskId == threadId &&
      !_activeTurnIds.containsKey(threadId) &&
      !_messageQueue.hasPending(threadId) &&
      !draftForTask(threadId).hasComposerInput;

  void _clearPrediction([String? threadId]) {
    if (threadId != null && _selectedTaskId != threadId) return;
    _predictionRevision++;
    _predictionSource = null;
  }

  void _dismissPrediction(String threadId) {
    final source = _predictionSource;
    if (source?.threadId == threadId && source?.hostId == _selectedHostId) {
      _predictionSamples[source]?.dismiss();
    }
    _clearPrediction(threadId);
  }

  Future<void> _requestPrediction(
    String threadId,
    String turnId, {
    bool fromHistory = false,
  }) async {
    final api = _api;
    final hostId = _selectedHostId;
    if (api == null || hostId == null || !_canPredictFor(threadId)) return;
    final source = (hostId: hostId, threadId: threadId, turnId: turnId);
    final previous = _predictionSamples[source];
    if (previous != null) {
      if (fromHistory &&
          (previous.pending || previous.text != null) &&
          _predictionSource != source) {
        _predictionSource = source;
        if (previous.text != null) notifyListeners();
      }
      return;
    }
    if (api == _unsupportedPredictionApi) return;
    final sample = _predictionSamples[source] = _PredictionSample();
    if (_predictionSamples.length > 128) {
      _predictionSamples.remove(_predictionSamples.keys.first);
    }
    _predictionSource = source;
    final attempt = _connectionAttempt;
    final trigger = fromHistory ? 'history' : 'live';
    Diagnostics.record('prediction.sampleRequested', {'trigger': trigger});
    try {
      final text = await api.sampleComposerPrediction(threadId, turnId);
      if (api != _api || attempt != _connectionAttempt || !sample.pending) {
        return;
      }
      sample.pending = false;
      sample.text = text;
      Diagnostics.record('prediction.sampleReceived', {
        'trigger': trigger,
        'hasSuggestion': text != null,
      });
      if (text != null &&
          _predictionSource == source &&
          _canPredictFor(threadId)) {
        notifyListeners();
      }
    } catch (error) {
      if (api != _api || attempt != _connectionAttempt) return;
      if (error is RpcDisconnectedException && sample.pending) {
        _predictionSamples.remove(source);
      } else {
        sample.dismiss();
      }
      if (error is RpcRemoteException && error.code == -32601) {
        _unsupportedPredictionApi = api;
      }
      // Unsupported servers and prediction failures never interrupt chat.
      Diagnostics.record('prediction.sampleFailed', {
        'attempt': attempt,
        'trigger': trigger,
        'errorType': error.runtimeType.toString(),
        if (error is RpcRemoteException) 'rpcCode': error.code,
      });
    }
  }

  Future<void> _restoreWorkspace() async {
    final store = _store;
    if (store is! WorkspaceStore) return;
    final saved = await (store as WorkspaceStore).readWorkspace();
    portForwards.restore(saved['portForwards']);
    downloadQueue.restore(saved['downloads']);
    for (final raw in saved['drafts'] as List? ?? const []) {
      final entry = raw as Map;
      _savedDrafts[(entry['host'] as String, entry['task'] as String)] =
          (entry['draft'] as Map).cast<String, dynamic>();
    }
    for (final raw in saved['outbox'] as List? ?? const []) {
      final entry = raw as Map;
      final message = QueuedTaskMessage.fromJson(entry['message'] as Map);
      final host = entry['host'] as String;
      _outboxes
          .putIfAbsent(host, TaskMessageQueue.new)
          .enqueue(entry['task'] as String, message);
      _deliveryStates[message.id] = entry['state'] == 'sending'
          ? 'uncertain'
          : entry['state'] as String? ?? 'queued';
    }
    _workspaceLoaded = true;
  }

  Future<void> _saveWorkspace() {
    final store = _store;
    if (store is! WorkspaceStore) return Future.value();
    if (!_workspaceLoaded) {
      return Future.error(StateError('Draft storage has not been restored.'));
    }
    final snapshot = <String, dynamic>{
      'portForwards': portForwards.rules.map((rule) => rule.toJson()).toList(),
      'downloads': downloadQueue.toJson(),
      'drafts': [
        for (final entry in _savedDrafts.entries)
          {'host': entry.key.$1, 'task': entry.key.$2, 'draft': entry.value}
      ],
      'outbox': [
        for (final host in _outboxes.entries)
          for (final task in host.value.threadIds)
            for (final message in host.value.values(task))
              {
                'host': host.key,
                'task': task,
                'message': message.toJson(),
                'state': _deliveryStates[message.id] ?? 'queued',
              }
      ],
    };
    final result = _workspaceWrite
        .then((_) => (store as WorkspaceStore).writeWorkspace(snapshot));
    _workspaceWrite = result.catchError((Object _) {});
    return result;
  }

  Future<void> flushWorkspace() async {
    _draftSaveTimer?.cancel();
    if (!_workspaceLoaded) return;
    await Future.wait([_saveWorkspace(), _projectActivityWrite]);
  }

  String? get selectedHostId => _selectedHostId;
  String? get selectedProjectId => _selectedProjectId;
  String? get selectedTaskId => _selectedTaskId;
  String? get error => _error ?? _keepAliveWarning;
  HostKeyChallenge? get hostKeyChallenge => _hostKeyChallenge;
  List<PendingApproval> get approvals => _approvals;
  TaskState get taskState => _taskReducer.state;
  bool get unassignedExpanded => _taskCatalog.unassignedExpanded;
  bool get hasMoreProjectTasks => _taskCatalog.projectNextCursor != null;
  bool get hasMoreRecentTasks => _taskCatalog.recentNextCursor != null;
  bool get hasMoreUnassignedTasks => _taskCatalog.unassignedNextCursor != null;
  bool get isLoadingProjectPage => _loadingProjectPage;
  bool get isLoadingRecentTasks => _loadingRecentPage;
  bool get isLoadingUnassignedPage => _loadingUnassignedPage;
  bool get hasOlderTaskContext =>
      _historyLoadState.taskId == _selectedTaskId && _historyLoadState.hasOlder;
  bool get isLoadingOlderTaskContext =>
      _historyLoadState.taskId == _selectedTaskId &&
      _historyLoadState.isLoadingOlder;
  String? get olderTaskContextError =>
      _historyLoadState.taskId == _selectedTaskId
          ? _historyLoadState.olderError
          : null;

  HostProfile? get selectedHost =>
      _profiles.where((profile) => profile.id == _selectedHostId).firstOrNull;

  RemoteProject? get selectedProject => _selectedProjectId == null
      ? null
      : _projects
          .where((project) => project.id == _selectedProjectId)
          .firstOrNull;

  List<TaskRecord> get projectTasks =>
      _tasksForIds(_taskCatalog.projectTaskIds);

  List<TaskRecord> get recentTasks => _tasksForIds(_taskCatalog.recentTaskIds);

  List<TaskRecord> get unassignedTasks =>
      _tasksForIds(_taskCatalog.unassignedTaskIds);

  TaskRecord? get selectedTask => _selectedTaskId == null
      ? null
      : _taskReducer.state.tasks[_selectedTaskId];

  TaskTurnIssue? turnIssueForTask(String taskId) => _turnIssues.forTask(taskId);

  bool hasTurnIssuePopup(String taskId, String turnId) =>
      _turnIssues.hasPopup(taskId, turnId);

  bool takeTurnIssuePopup(String taskId, String turnId) =>
      _turnIssues.takePopup(taskId, turnId);

  bool get isConnected => _connectionPhase == RemoteConnectionPhase.connected;
  bool get isTaskListRefreshing => _isTaskListRefreshing;
  String? get taskListRefreshError => _taskListRefreshError;

  bool isTaskDetailLoading(String taskId) =>
      _historyLoadState.taskId == taskId && _historyLoadState.isInitialLoading;

  String? taskDetailError(String taskId) => _historyLoadState.taskId == taskId
      ? _historyLoadState.initialError
      : null;

  List<QueuedTaskMessage> queuedMessagesForTask(String taskId) =>
      _messageQueue.values(taskId);

  Set<String> inFlightQueuedMessageIdsForTask(String taskId) =>
      Set.unmodifiable(_inFlightQueuedMessageIds[taskId] ?? const <String>{});

  Future<void> initialize() async {
    HostProfile? autoConnectProfile;
    try {
      _profiles = await _store.readProfiles();
      autoConnectProfile = resolveAutoConnectProfile(
        _profiles,
        await _store.readAutoConnectHostId(),
      );
    } catch (exception) {
      _profiles = const [];
      _error = 'Could not read secure storage: $exception';
    }
    try {
      await _restoreWorkspace();
    } catch (exception) {
      _workspaceLoaded = false;
      _error = 'Could not restore drafts and queued messages: $exception';
    }
    notifyListeners();
    if (autoConnectProfile != null) {
      unawaited(connectHost(autoConnectProfile));
    }
  }

  void observeNetwork() => unawaited(_network.start());

  void selectSection(AppSection section) {
    if (_section == section) return;
    _clearPrediction();
    _section = section;
    _dismissViewedTaskNotification();
    notifyListeners();
  }

  Future<void> saveProfile(HostProfile profile, HostSecret secret) async {
    await _store.writeProfile(profile, secret);
    _profiles = await _store.readProfiles();
    _selectedHostId = profile.id;
    notifyListeners();
  }

  Future<void> deleteProfile(String id) async {
    if (_selectedHostId == id) await disconnect();
    if (_workspaceHostId == id) {
      _pendingNotificationTaskId = null;
      _resetTaskNotifications();
      _workspaceHostId = null;
      _models = const [];
      _projects = const [];
      _storedProjects = const [];
      _projectActivityByCwd.clear();
      _selectedTaskId = null;
      _selectedProjectId = null;
      _taskCatalog.clear();
      _cachedProjectTaskIds.clear();
      _turnIssues.clear();
      _epoch = _taskReducer.beginConnection();
    }
    for (final key in _drafts.keys.where((key) => key.$1 == id).toList()) {
      final draft = _drafts.remove(key);
      if (draft != null) {
        for (final file in draft.attachments.toList()) {
          draft.removeAttachment(file);
        }
        draft.dispose();
      }
    }
    _savedDrafts.removeWhere((key, _) => key.$1 == id);
    _outboxes.remove(id);
    await portForwards.removeHost(id);
    await _saveWorkspace();
    await _projectActivityWrite;
    await _store.deleteProfile(id);
    _profiles = await _store.readProfiles();
    notifyListeners();
  }

  Future<HostSecret> readSecret(String id) => _store.readSecret(id);

  Future<void> connectHost(HostProfile profile) async {
    cancelDownload();
    final preserveWorkspace = _workspaceHostId == profile.id;
    final attempt = ++_connectionAttempt;
    _openingAttempt?.cancel(StateError('Connection replaced'));
    _cancelHostKeyPrompt();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempt = 0;
    _messageOperations.clear();
    _inFlightQueuedMessageIds.clear();
    await _closeTransport();
    if (attempt != _connectionAttempt) return;
    _agentDeltaBatcher.clear();
    _epoch = _taskReducer.beginConnection(clearTasks: !preserveWorkspace);
    if (!preserveWorkspace) {
      if (_workspaceHostId != null) _pendingNotificationTaskId = null;
      _resetTaskNotifications();
      _models = const [];
      _projects = const [];
      _storedProjects = const [];
      _projectActivityByCwd.clear();
      _selectedProjectId = null;
      _selectedTaskId = null;
      _taskCatalog.clear();
      _cachedProjectTaskIds.clear();
      _turnIssues.clear();
    }
    _workspaceHostId = profile.id;
    _goals.clear();
    _goalRevisions.clear();
    await _openConnection(profile,
        attempt: attempt,
        reconnecting: false,
        preserveWorkspace: preserveWorkspace);
  }

  Future<void> _openConnection(
    HostProfile profile, {
    required int attempt,
    required bool reconnecting,
    bool preserveWorkspace = false,
  }) async {
    final setup = ConnectionSetup(attempt);
    _openingAttempt = setup;
    Diagnostics.record('connection.open', {
      'attempt': attempt,
      'reconnecting': reconnecting,
      'background': _inBackground,
    });
    _selectedHostId = profile.id;
    if (!reconnecting && !preserveWorkspace) _selectedTaskId = null;
    _connectionPhase = reconnecting
        ? RemoteConnectionPhase.reconnecting
        : RemoteConnectionPhase.connecting;
    _error = null;
    _section = AppSection.tasks;
    notifyListeners();

    SshConnection? ssh;
    SshUnixTunnel? tunnel;
    JsonRpcClient? rpc;
    StreamSubscription<RpcNotification>? notifications;
    StreamSubscription<RpcServerRequest>? requests;
    var published = false;
    var stage = ConnectionStage.profile;
    late final CodexRemoteApi api;

    Future<RpcTransport> openSshTransport(HostSecret secret) async {
      stage = ConnectionStage.ssh;
      ssh = await setup.run<SshConnection>(
        stage.name,
        () => _connector.connect(
          profile,
          secret,
          prompt: (challenge) {
            if (attempt != _connectionAttempt) return Future.value(false);
            return _promptForHostKey(challenge);
          },
          diagnosticAttempt: attempt,
          setup: setup,
        ),
        timeout: profile.sshOptions
            .setupTimeout(hasJumpHost: profile.proxyJump != null),
        closeLateResult: (connection) =>
            connection.close(reason: 'late_connection_setup_result'),
      );
      stage = ConnectionStage.remoteAppServer;
      final client = ssh!.client;
      final socketPath = await setup.run(
          stage.name,
          () => resolveCodexSocketForProfile(
                (command, {environment}) async {
                  final commandWatch = Stopwatch()..start();
                  final result = await client.runWithResult(
                    command,
                    environment: environment,
                  );
                  Diagnostics.record('bootstrap.commandResult', {
                    'attempt': attempt,
                    'mode': profile.appServerMode.name,
                    'durationMs': commandWatch.elapsedMilliseconds,
                    'exitCode': result.exitCode,
                    'exitSignal': result.exitSignal?.signalName,
                    'stdoutBytes': result.stdout.length,
                    'stderrBytes': result.stderr.length,
                  });
                  return SshCommandResult(
                    stdout: result.stdout,
                    stderr: result.stderr,
                    exitCode: result.exitCode,
                    exitSignal: result.exitSignal?.signalName,
                  );
                },
                profile,
              ));
      stage = ConnectionStage.unixTunnel;
      tunnel = await setup.run<SshUnixTunnel>(
          stage.name,
          () => SshUnixTunnel.start(
                client,
                socketPath,
                environment: profile.environment,
              ),
          closeLateResult: (value) => value.close());
      stage = ConnectionStage.rpcTunnel;
      final activeTunnel = tunnel!;
      setup.watchClosed(activeTunnel.firstFailure, () {});
      return setup.run(
          stage.name,
          () => WebSocketRpcTransport.connect(
                Uri.parse('ws://127.0.0.1:${activeTunnel.localPort}/'),
              ),
          closeLateResult: (value) =>
              boundedConnectionCleanup('lateWebSocket', value.close));
    }

    try {
      if (!_inBackground) {
        await setup.run('keepAlive', () => _setKeepAlive(true));
      }
      if (attempt != _connectionAttempt) return;
      final secret =
          await setup.run('profileSecret', () => _store.readSecret(profile.id));
      if (!reconnecting && !preserveWorkspace) {
        final projects = await setup.run(
            'profileProjects', () => _store.readProjects(profile.id));
        final activity = await setup.run(
            'projectActivity', () => _readCachedProjectActivity(profile.id));
        if (attempt != _connectionAttempt) return;
        _projectActivityByCwd.addAll(activity);
        _replaceSharedProjects(projects);
        _taskCatalog.clear();
        _historyLoadState.clear();
      }
      final openTestTransport = _openTestTransport;
      final RpcTransport transport;
      if (openTestTransport == null) {
        transport = await openSshTransport(secret);
      } else {
        stage = ConnectionStage.rpcTunnel;
        transport = await setup.run(
          stage.name,
          () => openTestTransport(profile),
          closeLateResult: (value) =>
              boundedConnectionCleanup('lateRpcTransport', value.close),
        );
      }
      rpc = JsonRpcClient(transport)..start();
      setup.watchClosed(rpc.done, () {});
      api = CodexRemoteApi(rpc);
      notifications = api.notifications.listen(
        (notification) => _handleNotification(attempt, notification),
      );
      requests = api.serverRequests.listen(
        (request) => _handleServerRequest(attempt, request),
      );
      stage = ConnectionStage.initialize;
      await setup.run(stage.name, api.initialize);
      if (attempt != _connectionAttempt) return;
      _ssh = ssh;
      _tunnel = tunnel;
      _rpc = rpc;
      _api = api;
      _notificationSubscription = notifications;
      _requestSubscription = requests;
      _subscribedThreadIds = {};
      _connectionPhase = RemoteConnectionPhase.connected;
      _reconnectAttempt = 0;
      _expediteReconnect = false;
      published = true;
      unawaited(rpc.done.then((_) => _handleTransportLoss(attempt, profile)));
      Diagnostics.record('connection.ready', {'attempt': attempt});
    } catch (exception, stackTrace) {
      if (attempt != _connectionAttempt) return;
      _cancelHostKeyPrompt();
      Diagnostics.record('connection.failed', {
        'attempt': attempt,
        'stage': stage.name,
        'appServerMode': profile.appServerMode.name,
        ...Diagnostics.errorFields(exception,
            sensitiveValues: profile.environment.values),
      });
      debugPrint(
        'Connection failed during ${stage.name} for '
        '${profile.hostName}:${profile.port}: $exception',
      );
      debugPrintStack(stackTrace: stackTrace);
      _error = describeConnectionFailure(stage, exception, profile);
      if (reconnecting) {
        _connectionPhase = RemoteConnectionPhase.reconnecting;
        _scheduleReconnect(profile, attempt);
      } else {
        _connectionPhase = RemoteConnectionPhase.disconnected;
        await _setKeepAlive(false);
      }
    } finally {
      setup.dispose();
      if (identical(_openingAttempt, setup)) _openingAttempt = null;
      if (!published) {
        await Future.wait([
          if (notifications != null)
            boundedConnectionCleanup('notifications', notifications.cancel),
          if (requests != null)
            boundedConnectionCleanup('requests', requests.cancel),
          if (rpc != null) boundedConnectionCleanup('rpc', rpc.close),
          if (tunnel case final openingTunnel?)
            boundedConnectionCleanup('tunnel', openingTunnel.close),
          if (ssh case final openingSsh?)
            boundedConnectionCleanup(
                'ssh',
                () =>
                    openingSsh.close(reason: 'unpublished_connection_cleanup')),
        ]);
      }
    }
    if (attempt != _connectionAttempt) return;
    final epoch = _epoch;
    bool isCurrent() => _isCurrentSession(api, attempt, epoch, profile.id);
    notifyListeners();
    if (!published || !isCurrent()) return;

    if (ssh case final connection?) {
      unawaited(portForwards.attach(
          profile.id,
          (host, port) async => SshPortForwardChannel(
              await connection.client.forwardLocal(host, port))));
    }
    accountUsage.bind(api);
    if (!isCurrent()) return;
    unawaited(_rememberAutoConnectHost(profile.id));
    _startRefreshTimer();
    unawaited(_loadModelCatalog(api, attempt, epoch, profile.id));
    unawaited(accountUsage.refresh());
    if (!isCurrent()) return;
    unawaited(refreshTasks(resetPages: true));
    if (!isCurrent()) return;
    if (_pendingNotificationTaskId != null) {
      _openPendingNotificationTask();
    } else if ((reconnecting || preserveWorkspace) &&
        !_historyLoadState.isInitialLoading) {
      unawaited(_reloadSelectedTask());
    }
    if (!isCurrent()) return;
    _flushReadyQueuedPrompts();
    for (final key in _savedDrafts.keys.toList()) {
      if (key.$1 == profile.id) draftForTask(key.$2);
    }
    for (final entry in _drafts.entries) {
      if (entry.key.$1 == profile.id) entry.value.resumeWaitingUploads();
    }
  }

  Future<void> _loadModelCatalog(
    CodexRemoteApi api,
    int attempt,
    int epoch,
    String profileId,
  ) async {
    try {
      final catalog = await api.readModelCatalog();
      if (!_isCurrentSession(api, attempt, epoch, profileId)) return;
      _models = catalog;
      notifyListeners();
    } catch (exception) {
      if (_isCurrentSession(api, attempt, epoch, profileId)) {
        debugPrint('Could not read remote model catalog: $exception');
      }
    }
  }

  Future<void> _handleTransportLoss(int attempt, HostProfile profile) async {
    Diagnostics.record('connection.transportLoss', {
      'attempt': attempt,
      'currentAttempt': _connectionAttempt,
      'phase': _connectionPhase.name,
      'background': _inBackground,
    });
    if (attempt != _connectionAttempt ||
        _connectionPhase != RemoteConnectionPhase.connected) {
      return;
    }
    _connectionPhase = RemoteConnectionPhase.reconnecting;
    _error = 'Remote connection lost. Reconnecting...';
    final closing = _closeTransport(reason: 'transport_loss_cleanup');
    notifyListeners();
    await closing;
    if (attempt == _connectionAttempt) {
      _scheduleReconnect(profile, attempt);
    }
  }

  void _scheduleReconnect(HostProfile profile, int attempt,
      {bool immediate = false}) {
    if (!_networkAvailable ||
        (_inBackground && !_keepAlive.isEnabled) ||
        attempt != _connectionAttempt ||
        _reconnectTimer != null) {
      return;
    }
    const delays = [1, 2, 4, 8, 15];
    final delayIndex = _reconnectAttempt < delays.length
        ? _reconnectAttempt
        : delays.length - 1;
    final seconds = immediate || _expediteReconnect ? 0 : delays[delayIndex];
    Diagnostics.record('connection.retryScheduled', {
      'attempt': attempt,
      'delaySeconds': seconds,
      'background': _inBackground,
      'keepAliveCached': _keepAlive.isEnabled,
    });
    _expediteReconnect = false;
    _reconnectAttempt++;
    _reconnectTimer = Timer(Duration(seconds: seconds), () {
      _reconnectTimer = null;
      if (attempt != _connectionAttempt) return;
      final nextAttempt = ++_connectionAttempt;
      _agentDeltaBatcher.clear();
      _epoch = _taskReducer.beginConnection(clearTasks: false);
      unawaited(_openConnection(
        profile,
        attempt: nextAttempt,
        reconnecting: true,
      ));
    });
  }

  void _startRefreshTimer() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (_inBackground || !isConnected) return;
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) {
        if (!isTaskListRefreshing) unawaited(refreshTasks());
      },
    );
  }

  Future<void> _networkChanged(bool available) async {
    _networkAvailable = available;
    Diagnostics.record('connection.networkChanged', {'available': available});
    if (!available) {
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      return;
    }
    final profile = _profiles.where((p) => p.id == _selectedHostId).firstOrNull;
    if (profile == null) return;
    if (_openingAttempt case final setup?) {
      setup.checkDeadline();
      return;
    }
    if (_connectionPhase == RemoteConnectionPhase.reconnecting) {
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _scheduleReconnect(profile, _connectionAttempt, immediate: true);
      return;
    }
    final api = _api;
    final rpc = _rpc;
    if (!isConnected ||
        api == null ||
        rpc == null ||
        _foregroundProbeApi == api) {
      return;
    }
    _foregroundProbeApi = api;
    final attempt = _connectionAttempt;
    final epoch = _epoch;
    try {
      final sshHealthy = await _ssh?.checkHealth() ?? false;
      final disconnected =
          !sshHealthy || await foregroundTransportDisconnected(rpc);
      if (!_isCurrentSession(api, attempt, epoch, profile.id)) return;
      if (disconnected) {
        _expediteReconnect = true;
        await _handleTransportLoss(attempt, profile);
      } else if (available) {
        unawaited(_reloadSelectedTask());
      }
    } catch (error) {
      Diagnostics.record(
          'connection.networkRecovery.error', Diagnostics.errorFields(error));
    } finally {
      if (_foregroundProbeApi == api) _foregroundProbeApi = null;
    }
  }

  void enterBackground() {
    unawaited(flushWorkspace().catchError((Object error) {
      _error = 'Could not save draft: $error';
    }));
    Diagnostics.record('connection.background', {
      'phase': _connectionPhase.name,
      'attempt': _connectionAttempt,
      'keepAliveCached': _keepAlive.isEnabled,
    });
    _inBackground = true;
    final hadPrediction = _predictionSamples[_predictionSource]?.text != null;
    _clearPrediction();
    _expediteReconnect = false;
    _refreshTimer?.cancel();
    _refreshTimer = null;
    if (!_keepAlive.isEnabled) {
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
    }
    if (hadPrediction) notifyListeners();
    // Keep the transport; backgrounding is not an explicit disconnect.
  }

  Future<void> _setKeepAlive(bool enabled) async {
    _connectionWantsKeepAlive = enabled;
    await _syncKeepAlive(verifyNative: enabled);
  }

  Future<void> _syncKeepAlive({bool verifyNative = false}) async {
    final attempt = _connectionAttempt;
    try {
      await _keepAlive.setEnabled(
        !_disposed && (_connectionWantsKeepAlive || _downloadWantsKeepAlive),
        verifyNative: verifyNative,
        downloadActive: !_disposed && _downloadWantsKeepAlive,
      );
      if (attempt == _connectionAttempt) _keepAliveWarning = null;
    } catch (exception) {
      if (attempt != _connectionAttempt) return;
      _keepAliveWarning = 'Background connection protection: $exception';
      Diagnostics.record('keepAlive.error', Diagnostics.errorFields(exception));
      debugPrint(_keepAliveWarning);
    }
  }

  Future<void> restoreForegroundConnection() async {
    Diagnostics.record('connection.foreground', {
      'phase': _connectionPhase.name,
      'attempt': _connectionAttempt,
      'keepAliveCached': _keepAlive.isEnabled,
    });
    _inBackground = false;
    _dismissViewedTaskNotification();
    _expediteReconnect = true;
    final profile =
        _profiles.where((profile) => profile.id == _selectedHostId).firstOrNull;
    // Respect explicit disconnect, and never overlap an in-flight connection.
    if (profile == null) return;
    if (_openingAttempt case final setup?) {
      setup.checkDeadline();
      return;
    }
    if (_connectionPhase != RemoteConnectionPhase.disconnected) {
      final attempt = _connectionAttempt;
      await _setKeepAlive(true);
      if (attempt != _connectionAttempt ||
          _connectionPhase == RemoteConnectionPhase.disconnected) {
        return;
      }
    }
    if (_connectionPhase == RemoteConnectionPhase.reconnecting) {
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
      _scheduleReconnect(profile, _connectionAttempt, immediate: true);
      return;
    }
    final api = _api;
    final rpc = _rpc;
    if (!isConnected ||
        api == null ||
        rpc == null ||
        _foregroundProbeApi == api) {
      return;
    }
    _foregroundProbeApi = api;
    final attempt = _connectionAttempt;
    final epoch = _epoch;
    try {
      final sshHealthy = await _ssh?.checkHealth() ?? false;
      final disconnected =
          !sshHealthy || await foregroundTransportDisconnected(rpc);
      if (!_isCurrentSession(api, attempt, epoch, profile.id) ||
          _inBackground) {
        return;
      }
      if (disconnected) {
        await _handleTransportLoss(attempt, profile);
        return;
      }
      _expediteReconnect = false;
      _startRefreshTimer();
      if (!_historyLoadState.isInitialLoading) {
        unawaited(_reloadSelectedTask());
      }
      if (_isCurrentSession(api, attempt, epoch, profile.id) &&
          !_inBackground &&
          !isTaskListRefreshing) {
        unawaited(refreshTasks());
      }
    } catch (exception) {
      if (_isCurrentSession(api, attempt, epoch, profile.id)) {
        debugPrint('Foreground connection check failed: $exception');
        // Resume polling even if catch-up preparation failed. Only a confirmed
        // transport disconnect (above or rpc.done) may tear down this session.
        _expediteReconnect = false;
        _startRefreshTimer();
      }
    } finally {
      if (_foregroundProbeApi == api) _foregroundProbeApi = null;
    }
  }

  Future<bool> _promptForHostKey(HostKeyChallenge challenge) async {
    _hostKeyCompleter?.complete(false);
    final completer = Completer<bool>();
    _hostKeyCompleter = completer;
    _hostKeyChallenge = challenge;
    notifyListeners();
    return completer.future;
  }

  void answerHostKey(bool accepted) {
    final completer = _hostKeyCompleter;
    _hostKeyCompleter = null;
    _hostKeyChallenge = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(accepted);
    }
    notifyListeners();
  }

  void _cancelHostKeyPrompt() {
    final completer = _hostKeyCompleter;
    _hostKeyCompleter = null;
    _hostKeyChallenge = null;
    if (completer != null && !completer.isCompleted) completer.complete(false);
  }

  Future<void> refreshTasks({
    bool resetPages = false,
  }) async {
    final api = _api;
    final epoch = _epoch;
    final attempt = _connectionAttempt;
    final hostId = _workspaceHostId;
    if (api == null ||
        hostId == null ||
        hostId != _selectedHostId ||
        !isConnected) {
      return;
    }
    bool isCurrent() => _isCurrentSession(api, attempt, epoch, hostId);
    final operation = _refreshOperations.tryAcquire(
      api,
      epoch,
      resetPages: resetPages,
    );
    if (operation == null) return;
    _isTaskListRefreshing = true;
    notifyListeners();
    var resetNext = resetPages;
    RemoteTaskPage? discoveryHead;
    try {
      while (isCurrent()) {
        final shouldResetPages = resetNext;
        resetNext = false;
        final projectSyncError = await _syncSharedProjects(api, epoch);
        if (!isCurrent()) return;
        final initialProject = selectedProject;
        final token = _taskReducer.beginRefresh(epoch);
        final heads = await Future.wait([
          api.readTaskPage(),
          if (initialProject != null) _readProjectTasks(api, initialProject),
        ], eagerError: true);
        if (!isCurrent()) return;
        final unassignedPage = heads.first;
        _discoverProjects(unassignedPage.tasks);
        final project = selectedProject;
        final selectedProjectId = project?.id;
        final projectPage = project == null
            ? null
            : initialProject?.id == project.id
                ? heads.last
                : await _readProjectTasks(api, project);
        if (!isCurrent()) return;
        if (selectedProjectId != _selectedProjectId) {
          resetNext = true;
          continue;
        }
        final snapshots = <String, TaskSnapshot>{
          for (final task in unassignedPage.tasks) task.id: task,
          if (projectPage != null)
            for (final task in projectPage.tasks) task.id: task,
        };
        final loadedByUs = _interactiveThreadIds;
        final previousTasks = _taskReducer.state.tasks;
        _taskReducer.applyRefresh(
          token,
          snapshots.values.toList(growable: false),
          loadedByUs,
          retainExisting: true,
        );
        final nextTasks = _taskReducer.state.tasks;
        // The reducer retains cached tasks across pages. A complete listing
        // can also tell the detector which cached tasks have disappeared.
        final alerts = _notificationDetector.onTasksRefreshed(
          previous: previousTasks,
          next: unassignedPage.nextCursor == null
              ? {for (final id in snapshots.keys) id: nextTasks[id]!}
              : nextTasks,
          initialized: _hasRefreshedTasks,
          activeTaskId: _selectedTaskId,
          viewingTasks: _section == AppSection.tasks,
          inBackground: _inBackground,
        );
        _hasRefreshedTasks = true;
        for (final id in alerts.cancelThreadIds) {
          unawaited(_cancelNotification(id));
        }
        for (final alert in alerts.notify) {
          unawaited(_showNotification(alert));
        }
        if (projectPage == null) {
          _taskCatalog.clearProjectPage();
        } else if (shouldResetPages) {
          _taskCatalog.replaceProjectPage(
            projectPage.tasks,
            nextCursor: projectPage.nextCursor,
          );
        } else {
          _taskCatalog.mergeProjectHead(
            projectPage.tasks,
            nextCursor: projectPage.nextCursor,
          );
        }
        if (shouldResetPages) {
          _taskCatalog.replaceRecentPage(
            unassignedPage.tasks,
            nextCursor: unassignedPage.nextCursor,
          );
        } else {
          _taskCatalog.mergeRecentHead(
            unassignedPage.tasks,
            nextCursor: unassignedPage.nextCursor,
          );
        }
        if (shouldResetPages) {
          _taskCatalog.replaceUnassignedPage(
            unassignedPage.tasks,
            projects: _projects,
            nextCursor: unassignedPage.nextCursor,
          );
        } else {
          _taskCatalog.mergeUnassignedHead(
            unassignedPage.tasks,
            projects: _projects,
            nextCursor: unassignedPage.nextCursor,
          );
        }
        _taskCatalog.reconcileProjectMembership(
          snapshots.values,
          project,
        );
        _taskListRefreshError = projectSyncError;
        discoveryHead = unassignedPage;
        notifyListeners();
        if (!isCurrent()) return;
        _flushReadyQueuedPrompts();
        final queuedResetPages = operation.takeQueuedResetPages();
        if (queuedResetPages == null) break;
        resetNext = queuedResetPages;
      }
    } catch (exception) {
      if (!isCurrent()) return;
      _taskListRefreshError = _friendlyError(exception);
    } finally {
      _refreshOperations.release(operation);
      if (isCurrent()) {
        _isTaskListRefreshing = false;
        notifyListeners();
      }
    }
    if (discoveryHead != null && isCurrent()) {
      _startProjectDiscovery(api, discoveryHead,
          attempt: attempt, epoch: epoch, profileId: hostId);
    }
  }

  Future<void> selectTask(String taskId) async {
    _notificationDetector.markDismissed(taskId);
    unawaited(_cancelNotification(taskId));
    if (_selectedTaskId != taskId) _clearPrediction();
    _selectedTaskId = taskId;
    _section = AppSection.tasks;
    _historyLoadState.clear();
    notifyListeners();
    await _loadInitialTaskContext(taskId);
  }

  Future<void> openTaskFromNotification(String taskId) async {
    if (taskId.trim().isEmpty) return;
    if (_section != AppSection.tasks) {
      _section = AppSection.tasks;
      notifyListeners();
    }
    if (isConnected) {
      _pendingNotificationTaskId = null;
      if (!_taskReducer.state.tasks.containsKey(taskId)) {
        _taskReducer.applyEvent(
          _epoch,
          TaskEvent.statusChanged(taskId, TaskStatus.unknown),
        );
      }
      await selectTask(taskId);
    } else {
      _pendingNotificationTaskId = taskId;
    }
  }

  void _openPendingNotificationTask() {
    final taskId = _pendingNotificationTaskId;
    if (taskId == null || !isConnected) return;
    _pendingNotificationTaskId = null;
    unawaited(
      openTaskFromNotification(taskId).catchError((Object error) {
        Diagnostics.record(
          'codex.notificationOpenFailed',
          Diagnostics.errorFields(error),
        );
      }),
    );
  }

  void clearSelectedTask() {
    _clearPrediction();
    _selectedTaskId = null;
    _historyLoadState.clear();
    notifyListeners();
  }

  Future<({RemoteTurnPage page, RemoteSubagentDetails? details})>
      readSubagentHistory(String threadId, String hostId,
          {String? cursor}) async {
    final api = _api;
    final epoch = _epoch;
    if (api == null || !isConnected || hostId != _selectedHostId) {
      throw StateError('Connect to this host to load subagent history.');
    }
    final metadata = cursor == null
        ? api.readSubagentDetails(threadId).then<RemoteSubagentDetails?>(
              (details) => details,
              onError: (Object _) => null,
            )
        : null;
    final page = await api.readThreadTurnsPage(threadId, cursor: cursor);
    final details = metadata == null ? null : await metadata;
    if (api != _api || epoch != _epoch || hostId != _selectedHostId) {
      throw StateError('Connection changed. Reload subagent history.');
    }
    return (page: page, details: details);
  }

  Future<void> retrySelectedTaskDetails() => _reloadSelectedTask();

  Future<void> _reloadSelectedTask() async {
    final taskId = _selectedTaskId;
    if (taskId != null) await _loadInitialTaskContext(taskId);
  }

  Future<void> _loadInitialTaskContext(String taskId) async {
    final api = _api;
    final epoch = _epoch;
    if (api == null || !isConnected) return;
    final attempt = _connectionAttempt;
    final profileId = _selectedHostId!;
    bool isCurrent() => _isCurrentSession(api, attempt, epoch, profileId);
    unawaited(_refreshGoal(taskId));
    final predictionRevision = ++_predictionRevision;
    final token = _historyLoadState.beginInitial(taskId);
    notifyListeners();
    if (!isCurrent()) return;
    try {
      _agentDeltaBatcher.flush();
      final readToken = _taskReducer.captureItemsRead(epoch, taskId);
      final page = await api.readThreadTurnsPage(taskId);
      if (!isCurrent()) return;
      if (!_historyLoadState.complete(token, nextCursor: page.nextCursor)) {
        return;
      }
      _agentDeltaBatcher.flush();
      _taskReducer.mergeLatestItems(epoch, taskId, page.items,
          readToken: readToken);
      final subscribed = _subscribedThreadIds.contains(taskId);
      unawaited(_restoreLatestTurnMetadata(
        api,
        epoch,
        token,
        predictionRevision: predictionRevision,
        subscribed: subscribed,
      ));
      if (!subscribed) {
        unawaited(_rejoinLoadedTask(
          token,
          api: api,
          attempt: attempt,
          epoch: epoch,
          profileId: profileId,
          predictionRevision: predictionRevision,
        ));
      }
    } catch (exception) {
      if (!isCurrent()) return;
      _historyLoadState.fail(token, _friendlyError(exception));
    }
    notifyListeners();
  }

  Future<void> _rejoinLoadedTask(
    TaskHistoryPageToken token, {
    required CodexRemoteApi api,
    required int attempt,
    required int epoch,
    required String profileId,
    required int predictionRevision,
  }) async {
    final taskId = token.taskId;
    bool isCurrent() =>
        _isCurrentSession(api, attempt, epoch, profileId) &&
        _historyLoadState.isCurrentInitial(token);
    try {
      // Resume is the subscription RPC. Only rejoin a thread this server
      // already has in memory so opening history doesn't acquire a writer.
      if (!await api.isThreadLoaded(taskId) || !isCurrent()) return;
      await _ensureThreadSubscribed(taskId,
          api: api, attempt: attempt, epoch: epoch, profileId: profileId);
      if (!isCurrent()) return;
      // Catch up on items written between the history read and live join.
      await _catchUpTaskItems(taskId,
          api: api, epoch: epoch, isCurrent: isCurrent);
      if (!isCurrent()) return;
      await _restoreLatestTurnMetadata(
        api,
        epoch,
        token,
        predictionRevision: predictionRevision,
        subscribed: true,
      );
    } catch (exception) {
      if (!isCurrent()) return;
      _historyLoadState.reportLiveError(
          token, 'Live updates unavailable: ${_friendlyError(exception)}');
      notifyListeners();
    }
  }

  Future<void> _restoreLatestTurnMetadata(
    CodexRemoteApi api,
    int epoch,
    TaskHistoryPageToken token, {
    required int predictionRevision,
    required bool subscribed,
  }) async {
    final taskId = token.taskId;
    final revision = _turnIssues.revision;
    try {
      final latest = await api.readLatestTurnMetadata(taskId);
      if (api != _api ||
          epoch != _epoch ||
          !_historyLoadState.isCurrentInitial(token)) {
        return;
      }
      final issue = latest.issue;
      if (issue != null && revision == _turnIssues.revision) {
        _turnIssues.restore(taskId, issue);
        notifyListeners();
      }
      final turnId = latest.completedTurnId;
      if (predictionRevision == _predictionRevision) {
        // A snapshot must not overwrite turn events received while reading.
        final previous = _activeTurnIds[taskId];
        if (latest.activeTurnId case final activeTurnId?) {
          _activeTurnIds[taskId] = activeTurnId;
        } else {
          _activeTurnIds.remove(taskId);
        }
        if (previous != latest.activeTurnId) notifyListeners();
        if (turnId != null && subscribed) {
          unawaited(_requestPrediction(taskId, turnId, fromHistory: true));
        }
      }
    } catch (_) {
      // Turn metadata is optional; loading the timeline must remain separate.
    }
  }

  Future<void> loadOlderSelectedTaskContext() async {
    final api = _api;
    final epoch = _epoch;
    if (api == null || !isConnected) return;
    final token = _historyLoadState.beginOlder();
    if (token == null) return;
    notifyListeners();
    try {
      final page = await api.readThreadTurnsPage(
        token.taskId,
        cursor: token.cursor,
      );
      if (api != _api || epoch != _epoch || token.taskId != _selectedTaskId) {
        return;
      }
      if (!_historyLoadState.complete(token, nextCursor: page.nextCursor)) {
        return;
      }
      _taskReducer.prependItems(epoch, token.taskId, page.items);
    } catch (exception) {
      if (api != _api || epoch != _epoch) return;
      _historyLoadState.fail(token, _friendlyError(exception));
    }
    notifyListeners();
  }

  Future<void> selectProject(String? projectId) async {
    final project = projectId == null
        ? null
        : _projects.where((project) => project.id == projectId).firstOrNull;
    if (projectId != null && project == null) return;
    if (_selectedProjectId == projectId) return;
    _clearPrediction();
    if (_selectedProjectId case final previous?) {
      _cachedProjectTaskIds[previous] = List.of(_taskCatalog.projectTaskIds);
    }
    _selectedProjectId = projectId;
    _selectedTaskId = null;
    _historyLoadState.clear();
    _taskCatalog
        .restoreCachedProjectPage(_cachedProjectTaskIds[projectId] ?? const []);
    final api = _api;
    final epoch = _epoch;
    final pageToken = _taskReducer.capturePageMerge(epoch);
    final catalogGeneration = _taskCatalog.projectGeneration;
    final generation = ++_projectPageGeneration;
    if (project == null || api == null || !isConnected) {
      _loadingProjectPage = false;
      notifyListeners();
      return;
    }
    _loadingProjectPage = true;
    notifyListeners();
    try {
      final page = await _readProjectTasks(api, project);
      if (api != _api ||
          epoch != _epoch ||
          generation != _projectPageGeneration ||
          project.id != _selectedProjectId) {
        return;
      }
      if (!_taskCatalog.isCurrentProjectGeneration(catalogGeneration)) return;
      _discoverProjects(page.tasks);
      final applied = _taskReducer.applyPageMerge(
        pageToken,
        page.tasks,
        _interactiveThreadIds,
      );
      if (!applied) return;
      _taskCatalog.replaceProjectPage(
        page.tasks,
        nextCursor: page.nextCursor,
      );
      if (project.isDirectoryGroup) {
        _taskCatalog.reconcileProjectMembership(page.tasks, project);
      }
    } catch (exception) {
      if (api == _api &&
          epoch == _epoch &&
          generation == _projectPageGeneration) {
        _error = _friendlyError(exception);
      }
    } finally {
      if (generation == _projectPageGeneration) {
        _loadingProjectPage = false;
        notifyListeners();
      }
    }
  }

  Future<RemoteTaskPage> _readProjectTasks(
    CodexRemoteApi api,
    RemoteProject project, {
    String? cursor,
  }) =>
      api.readTaskPage(
        projectId: project.remoteId,
        cwd: project.remoteId == null ? project.cwd : null,
        cursor: cursor,
      );

  Future<T> _withProjectSync<T>(
    CodexRemoteApi api,
    int epoch,
    Future<T> Function(SharedProjectSync sync) action,
  ) {
    final hostId = _workspaceHostId!;
    final attempt = _connectionAttempt;
    void check() => _ensureCurrentSession(api, attempt, epoch, hostId);
    if (_projectOperationApi != api) {
      _projectOperationApi = api;
      _projectOperation = Future.value();
    }
    final result = _projectOperation.then((_) async {
      check();
      final value = await action(SharedProjectSync(api, _store, hostId, check));
      check();
      return value;
    });
    _projectOperation =
        result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  void _replaceSharedProjects(List<RemoteProject> projects) {
    _storedProjects = List.unmodifiable(projects);
    _updateProjects();
  }

  bool _updateProjects() {
    final hostId = _workspaceHostId;
    if (hostId == null) return false;
    final projects = mergeRemoteProjects(
      hostId: hostId,
      existing: _storedProjects,
      discoveredCwds: _projectActivityByCwd.keys,
      activityByCwd: _projectActivityByCwd,
    );
    if (listEquals(projects, _projects)) return false;
    final previous = selectedProject;
    _projects = projects;
    if (!_projects.any((project) => project.id == _selectedProjectId)) {
      _selectedProjectId = _projects
              .where((project) =>
                  previous != null && project.containsCwd(previous.cwd))
              .firstOrNull
              ?.id ??
          _projects.firstOrNull?.id;
      _taskCatalog.clearProjectPage();
      _projectPageGeneration++;
      _loadingProjectPage = false;
    }
    return true;
  }

  Future<String?> _syncSharedProjects(CodexRemoteApi api, int epoch) async {
    if (_unsupportedProjectsApi == api) return null;
    try {
      await _withProjectSync<void>(api, epoch, (sync) async {
        final projects = await sync.synchronize();
        sync.checkSession();
        if (!listEquals(projects, _storedProjects)) {
          _replaceSharedProjects(projects);
        }
      });
    } on RpcRemoteException catch (error) {
      if (api != _api || epoch != _epoch) return null;
      if (error.code == -32601) {
        _unsupportedProjectsApi = api;
      } else {
        return 'Project sync failed: ${_friendlyError(error)}';
      }
    } catch (error) {
      if (api != _api || epoch != _epoch) return null;
      return 'Project sync failed: ${_friendlyError(error)}';
    }
    return null;
  }

  Future<void> saveProject({
    String? projectId,
    required String name,
    required String cwd,
  }) async {
    final hostId = _selectedHostId;
    if (hostId == null) throw StateError('Connect to a host first.');
    final normalizedName = name.trim();
    final normalizedCwd = normalizeRemoteCwd(cwd);
    if (normalizedName.isEmpty || normalizedCwd.isEmpty) {
      throw ArgumentError('Project name and remote directory are required.');
    }
    if (!normalizedCwd.startsWith('/')) {
      throw ArgumentError('Use an absolute remote directory path.');
    }
    final api = _requireApi();
    final epoch = _epoch;
    if (_unsupportedProjectsApi == api) {
      throw StateError('Update remote Codex to enable shared projects.');
    }
    final previous =
        _projects.where((project) => project.id == projectId).firstOrNull;
    if (projectId != null && (previous == null || previous.isDirectoryGroup)) {
      throw StateError('Select a saved project to edit.');
    }
    await _withProjectSync<void>(api, epoch, (sync) async {
      final shared = await sync.synchronize();
      sync.checkSession();
      final byId =
          shared.where((project) => project.id == projectId).firstOrNull;
      if (previous?.remoteId != null && byId == null) {
        throw StateError(
            'This project was deleted on another client. Refresh the list.');
      }
      final byPath = shared
          .where((project) => project.containsCwd(normalizedCwd))
          .toList();
      final existing = byId ?? (byPath.length == 1 ? byPath.single : null);
      final draft =
          existing?.copyWith(name: normalizedName, cwd: normalizedCwd) ??
              RemoteProject(
                id: previous?.id ??
                    '$hostId-${DateTime.now().microsecondsSinceEpoch}',
                hostId: hostId,
                name: normalizedName,
                cwd: normalizedCwd,
              );
      // Persist an unsynced draft first so a lost create response can be retried.
      if (existing == null) await _store.writeProject(draft);
      sync.checkSession();
      final saved = existing == null
          ? await api.createProject(draft)
          : await api.updateProject(draft);
      sync.checkSession();
      if (existing == null) {
        await sync.adoptUnassignedTasks(saved, cwd: normalizedCwd);
      }
      await _store.writeProject(saved);
      sync.checkSession();
      if (draft.remoteId == null) await _store.deleteProject(hostId, draft.id);
      sync.checkSession();
      _replaceSharedProjects([
        for (final project in shared)
          if (project.remoteId != saved.remoteId) project,
        saved,
      ]);
      _selectedProjectId = saved.id;
    });
    _selectedTaskId = null;
    _historyLoadState.clear();
    _taskCatalog.clearProjectPage();
    notifyListeners();
    await refreshTasks(resetPages: true);
  }

  Future<void> deleteProject(String projectId) async {
    final hostId = _selectedHostId;
    if (hostId == null) return;
    final api = _requireApi();
    await _withProjectSync<void>(api, _epoch, (sync) async {
      final project = _projects.where((p) => p.id == projectId).firstOrNull;
      if (project == null) return;
      if (project.isDirectoryGroup) {
        throw StateError('Select a saved project to delete.');
      }
      if (project.remoteId != null) await api.deleteProject(project.remoteId!);
      sync.checkSession();
      await _store.deleteProject(hostId, projectId);
      sync.checkSession();
      if (_selectedProjectId == projectId) {
        _selectedTaskId = null;
        _historyLoadState.clear();
      }
      _replaceSharedProjects(
          _storedProjects.where((p) => p.id != projectId).toList());
    });
    notifyListeners();
    await refreshTasks(resetPages: true);
  }

  void toggleUnassigned() {
    _taskCatalog.toggleUnassigned();
    notifyListeners();
  }

  Future<void> loadMoreProjectTasks() async {
    final api = _api;
    final project = selectedProject;
    final continuation = _taskCatalog.projectContinuation;
    final epoch = _epoch;
    if (api == null ||
        !isConnected ||
        project == null ||
        continuation == null ||
        _loadingProjectPage) {
      return;
    }
    final pageToken = _taskReducer.capturePageMerge(epoch);
    final generation = ++_projectPageGeneration;
    _loadingProjectPage = true;
    notifyListeners();
    try {
      final page = await _readProjectTasks(
        api,
        project,
        cursor: continuation.cursor,
      );
      if (api != _api ||
          epoch != _epoch ||
          generation != _projectPageGeneration ||
          project.id != _selectedProjectId) {
        return;
      }
      if (!_taskCatalog.isCurrentProjectContinuation(continuation)) return;
      final applied = _taskReducer.applyPageMerge(
        pageToken,
        page.tasks,
        _interactiveThreadIds,
      );
      if (!applied) return;
      _taskCatalog.appendProjectPage(
        continuation,
        page.tasks,
        nextCursor: page.nextCursor,
      );
      if (project.isDirectoryGroup) {
        _taskCatalog.reconcileProjectMembership(page.tasks, project);
      }
    } catch (exception) {
      if (api == _api &&
          epoch == _epoch &&
          generation == _projectPageGeneration) {
        _error = _friendlyError(exception);
      }
    } finally {
      if (generation == _projectPageGeneration) {
        _loadingProjectPage = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMoreRecentTasks() async {
    final api = _api;
    final continuation = _taskCatalog.recentContinuation;
    final epoch = _epoch;
    if (api == null ||
        !isConnected ||
        continuation == null ||
        _loadingRecentPage) {
      return;
    }
    final pageToken = _taskReducer.capturePageMerge(epoch);
    _loadingRecentPage = true;
    notifyListeners();
    try {
      final page = await api.readTaskPage(cursor: continuation.cursor);
      if (api != _api || epoch != _epoch) return;
      if (!_taskCatalog.isCurrentRecentContinuation(continuation)) return;
      _discoverProjects(page.tasks);
      final applied = _taskReducer.applyPageMerge(
        pageToken,
        page.tasks,
        _interactiveThreadIds,
      );
      if (!applied) return;
      _taskCatalog.appendRecentPage(
        continuation,
        page.tasks,
        nextCursor: page.nextCursor,
      );
      _taskCatalog.reconcileProjectMembership(page.tasks, selectedProject);
    } catch (exception) {
      if (api == _api && epoch == _epoch) {
        _error = _friendlyError(exception);
      }
    } finally {
      if (api == _api && epoch == _epoch) {
        _loadingRecentPage = false;
        notifyListeners();
      }
    }
  }

  Future<void> loadMoreUnassignedTasks() async {
    final api = _api;
    final continuation = _taskCatalog.unassignedContinuation;
    final epoch = _epoch;
    if (api == null ||
        !isConnected ||
        continuation == null ||
        _loadingUnassignedPage) {
      return;
    }
    final pageToken = _taskReducer.capturePageMerge(epoch);
    _loadingUnassignedPage = true;
    notifyListeners();
    try {
      final page = await api.readTaskPage(cursor: continuation.cursor);
      if (api != _api || epoch != _epoch) return;
      if (!_taskCatalog.isCurrentUnassignedContinuation(continuation)) return;
      _discoverProjects(page.tasks);
      final applied = _taskReducer.applyPageMerge(
        pageToken,
        page.tasks,
        _interactiveThreadIds,
      );
      if (!applied) return;
      _taskCatalog.appendUnassignedPage(
        continuation,
        page.tasks,
        projects: _projects,
        nextCursor: page.nextCursor,
      );
      _taskCatalog.reconcileProjectMembership(page.tasks, selectedProject);
    } catch (exception) {
      if (api == _api && epoch == _epoch) {
        _error = _friendlyError(exception);
      }
    } finally {
      if (api == _api && epoch == _epoch) {
        _loadingUnassignedPage = false;
        notifyListeners();
      }
    }
  }

  void _discoverProjects(Iterable<TaskSnapshot> tasks) {
    final hostId = _workspaceHostId;
    if (hostId == null || hostId != _selectedHostId) return;
    if (_projectActivityDuringDiscovery case final observed?) {
      _mergeProjectActivity(observed, tasks);
    }
    if (!_mergeProjectActivity(_projectActivityByCwd, tasks)) return;
    _updateProjects();
    _cacheProjectActivity(hostId);
  }

  bool _mergeProjectActivity(
    Map<String, DateTime> activity,
    Iterable<TaskSnapshot> tasks,
  ) {
    var changed = false;
    for (final task in tasks) {
      final cwd = unassignedProjectCwd(task.cwd, task.projectId);
      if (cwd == null) continue;
      final current = activity[cwd];
      if (current == null || task.updatedAt.isAfter(current)) {
        activity[cwd] = task.updatedAt;
        changed = true;
      }
    }
    return changed;
  }

  Future<Map<String, DateTime>> _readCachedProjectActivity(
      String hostId) async {
    final store = _store;
    if (store is! ProjectDiscoveryStore) return {};
    try {
      await _projectActivityWrite;
      return await (store as ProjectDiscoveryStore).readProjectActivity(hostId);
    } catch (error) {
      debugPrint('Could not read cached project directories: $error');
      return {};
    }
  }

  void _cacheProjectActivity(String hostId) {
    final store = _store;
    if (store is! ProjectDiscoveryStore) return;
    final activity = Map<String, DateTime>.of(_projectActivityByCwd);
    _projectActivityWrite = _projectActivityWrite.then((_) async {
      await (store as ProjectDiscoveryStore)
          .writeProjectActivity(hostId, activity);
    }).catchError((Object error) {
      debugPrint('Could not cache project directories: $error');
    });
  }

  void _startProjectDiscovery(
    CodexRemoteApi api,
    RemoteTaskPage head, {
    required int attempt,
    required int epoch,
    required String profileId,
  }) {
    if (identical(_projectDiscoveryApi, api)) return;
    if (!_isCurrentSession(api, attempt, epoch, profileId)) return;
    _projectDiscoveryApi = api;
    _projectActivityDuringDiscovery = {};
    unawaited(_discoverAllProjects(
      api,
      head,
      attempt: attempt,
      epoch: epoch,
      profileId: profileId,
    ));
  }

  Future<void> _discoverAllProjects(
    CodexRemoteApi api,
    RemoteTaskPage head, {
    required int attempt,
    required int epoch,
    required String profileId,
  }) async {
    bool isCurrent() => _isCurrentSession(api, attempt, epoch, profileId);
    try {
      final observed = _projectActivityDuringDiscovery!;
      _mergeProjectActivity(observed, head.tasks);
      final seenCursors = <String>{};
      var cursor = head.nextCursor;
      while (cursor != null) {
        if (!seenCursors.add(cursor)) {
          throw StateError(
              'Task pagination repeated a cursor during project discovery.');
        }
        final page = await api.readTaskPage(cursor: cursor);
        if (!isCurrent()) return;
        _mergeProjectActivity(observed, page.tasks);
        cursor = page.nextCursor;
      }
      _projectActivityDuringDiscovery = null;
      if (mapEquals(observed, _projectActivityByCwd)) return;
      _projectActivityByCwd
        ..clear()
        ..addAll(observed);
      _cacheProjectActivity(profileId);
      final before = _selectedProjectId;
      if (!_updateProjects()) return;
      notifyListeners();
      if (isCurrent() && before != _selectedProjectId) await refreshTasks();
    } catch (exception) {
      if (isCurrent()) {
        _projectActivityDuringDiscovery = null;
        debugPrint('Could not discover remote projects: $exception');
      }
    }
  }

  Future<void> startNewTask({
    String? cwd,
    required String prompt,
    String? projectId,
    String? model,
    String? effort,
    String? serviceTier,
    PermissionMode permissionMode = PermissionMode.inherit,
  }) async {
    final api = _requireApi();
    final attempt = _connectionAttempt;
    final epoch = _epoch;
    final profileId = _selectedHostId!;
    final project = _projects.where((p) => p.id == projectId).firstOrNull;
    if (projectId != null && project == null) {
      throw StateError('The project was removed. Refresh the project list.');
    }
    final requestedCwd = cwd?.trim();
    final workingDirectory = project == null && (requestedCwd?.isEmpty ?? true)
        ? await _allocateAnonymousWorkspace()
        : requestedCwd;
    _ensureCurrentSession(api, attempt, epoch, profileId);
    final created = await api.startThread(
        cwd: workingDirectory, projectId: project?.remoteId);
    if (!_isCurrentSession(api, attempt, epoch, profileId)) return;
    final threadId = created.id;
    draftForTask(threadId).permissionMode = permissionMode;
    _subscribedThreadIds = {..._subscribedThreadIds, threadId};
    draftForTask(threadId).setSettings(
        TurnSettings(
          model: model,
          effort: effort,
          serviceTier: serviceTier,
        ),
        explicit: model != null || effort != null || serviceTier != null);
    _selectedTaskId = threadId;
    _taskReducer.applyEvent(
      _epoch,
      TaskEvent.statusChanged(threadId, TaskStatus.running),
    );
    _taskReducer.setServiceTier(epoch, threadId, created.serviceTier);
    notifyListeners();
    final mentions = await api.resolveMcpMentions(threadId, prompt);
    _ensureCurrentSession(api, attempt, epoch, profileId);
    await api.startTurn(
      threadId,
      prompt,
      mcpMentions: mentions,
      permissionMode: permissionMode,
      model: model,
      effort: effort,
      serviceTier: serviceTier,
    );
    if (!_isCurrentSession(api, attempt, epoch, profileId)) return;
    _taskReducer.setTurnSettings(epoch, threadId, model, effort);
    await refreshTasks();
  }

  Future<String> _allocateAnonymousWorkspace() {
    final override = _testCreateAnonymousWorkspace;
    if (override != null) return override();
    final ssh = _ssh;
    if (ssh == null) throw StateError('SSH is disconnected');
    return createRemoteAnonymousWorkspace(ssh.client);
  }

  Future<Uint8List> loadAttachmentImage(String path) async {
    final ssh = _ssh;
    final attempt = _connectionAttempt;
    if (ssh == null) throw StateError('SSH is disconnected');
    final bytes = await readAttachmentImage(ssh.client, path);
    if (!identical(ssh, _ssh) || attempt != _connectionAttempt) {
      throw StateError('Connection changed');
    }
    return bytes;
  }

  Future<RemoteAttachment> uploadAttachmentNow(
    LocalAttachment attachment,
    AttachmentUploadTarget target,
    AttachmentUploadCancellation cancellation, {
    void Function(int acknowledged, int total)? onProgress,
  }) async {
    final profile = selectedHost;
    if (profile == null) throw StateError('Select an SSH host first.');
    final profileId = profile.id;
    final secret = await _store.readSecret(profileId);
    final result = await uploadAttachmentResumable(
      attachment: attachment,
      target: target,
      cancellation: cancellation,
      onProgress: onProgress,
      onRetry: (retry, acknowledged, error) =>
          Diagnostics.record('attachment.uploadRetry', {
        'retry': retry,
        'acknowledgedBytes': acknowledged,
        ...Diagnostics.errorFields(error),
      }),
      connect: () async {
        cancellation.check();
        if (_selectedHostId != profileId) {
          throw StateError('Selected host changed during attachment upload.');
        }
        final connection = await _connector.connect(
          profile,
          secret,
          prompt: (_) async => false,
          diagnosticAttempt: _connectionAttempt,
          diagnosticRole: 'attachment-upload',
        );
        if (cancellation.isCancelled || _selectedHostId != profileId) {
          await connection.close(reason: 'attachment_upload_cancelled');
          cancellation.check();
          throw StateError('Selected host changed during attachment upload.');
        }
        return SftpAttachmentUploadSession.open(connection, target);
      },
    );
    if (_selectedHostId != profileId) {
      throw StateError('Selected host changed during attachment upload.');
    }
    return result;
  }

  bool _downloadingFile = false;
  DownloadCancellation? _downloadCancellation;

  void cancelDownload() {
    final cancellation = _downloadCancellation;
    if (cancellation == null || cancellation.isCancelled) return;
    Diagnostics.record('download.cancelRequested');
    cancellation.cancel();
  }

  Future<void> queueDownload(String link, {String? cwd}) async {
    if (!Attachments.supported) throw UnsupportedError('Android download only');
    final profile = selectedHost;
    final path = downloads.remoteFilePath(link, cwd ?? selectedTask?.cwd ?? '');
    if (profile == null || path == null) {
      throw StateError('Remote file unavailable');
    }
    await _authorizeDownloads();
    downloadQueue.enqueue(profile.id, path, profile.label);
  }

  Future<void> retryDownload(DownloadEntry entry) async {
    await _authorizeDownloads();
    downloadQueue.retry(entry);
  }

  Future<void> _authorizeDownloads() async {
    if (await Attachments.channel.invokeMethod<bool>('authorizeDownloads') !=
        true) {
      throw StateError('Allow storage access in Android settings to download.');
    }
    if (_disposed) throw StateError('Downloads are closed');
  }

  void _downloadQueueChanged() {
    if (_workspaceLoaded) {
      unawaited(_saveWorkspace().catchError((Object error) {
        Diagnostics.record(
            'download.historyFailed', Diagnostics.errorFields(error));
      }));
    }
    final busy = downloadQueue.activeCount > 0;
    if (_downloadWantsKeepAlive != busy) {
      _downloadWantsKeepAlive = busy;
      unawaited(_syncKeepAlive());
    }
  }

  Future<SavedDownload> _publishQueuedDownload(
    DownloadEntry entry,
    DownloadCancellation cancellation,
    void Function(downloads.DownloadProgress) onProgress,
  ) {
    final profile =
        _profiles.where((profile) => profile.id == entry.hostId).firstOrNull;
    if (profile == null) throw StateError('The SSH host was removed.');
    return _receiveFile(profile, entry.path, cancellation,
        purpose: 'download',
        onProgress: onProgress, openFile: (file, name) async {
      final size = await file.length();
      cancellation.check();
      onProgress(downloads.DownloadProgress(size, size, saving: true));
      return PublicDownloadStorage.save(file.path, name);
    });
  }

  Future<bool> previewVideo(String link,
          {void Function(downloads.DownloadProgress)? onProgress,
          VoidCallback? onReady}) =>
      _receiveRemoteFile(link, onProgress: onProgress, purpose: 'video-preview',
          openFile: (file, name) async {
        onReady?.call();
        return await Attachments.channel.invokeMethod<bool>('playVideo', {
              'path': file.path,
              'name': name,
            }) ??
            false;
      });

  Future<bool> previewVisualization(String path,
          {void Function(downloads.DownloadProgress)? onProgress,
          VoidCallback? onReady}) =>
      _receiveRemoteFile(Uri(path: path).toString(),
          onProgress: onProgress,
          purpose: 'html-preview',
          maxBytes: 8 * 1024 * 1024, openFile: (file, name) async {
        onReady?.call();
        const channel = MethodChannel('android_ssh_codex/previews');
        return await channel.invokeMethod<bool>('openVisualization', {
              'path': file.path,
              'name': name,
            }) ??
            false;
      });

  Future<bool> _receiveRemoteFile(String link,
      {required Future<bool> Function(File file, String name) openFile,
      required String purpose,
      int maxBytes = downloads.maxDownloadBytes,
      String? cwd,
      void Function(downloads.DownloadProgress)? onProgress}) async {
    if (_downloadingFile) throw StateError('A download is already active');
    if (!Attachments.supported) throw UnsupportedError('Android download only');
    final ssh = _ssh;
    final profile = selectedHost;
    final path = downloads.remoteFilePath(link, cwd ?? selectedTask?.cwd ?? '');
    if (ssh == null || profile == null || path == null) {
      throw StateError('Remote file unavailable');
    }
    _downloadingFile = true;
    final cancellation = DownloadCancellation();
    _downloadCancellation = cancellation;
    try {
      return await _receiveFile(profile, path, cancellation,
          purpose: purpose,
          maxBytes: maxBytes,
          onProgress: onProgress,
          openFile: openFile);
    } finally {
      _downloadingFile = false;
      _downloadCancellation = null;
    }
  }

  Future<T> _receiveFile<T>(
    HostProfile profile,
    String path,
    DownloadCancellation cancellation, {
    required String purpose,
    required Future<T> Function(File file, String name) openFile,
    int maxBytes = downloads.maxDownloadBytes,
    void Function(downloads.DownloadProgress)? onProgress,
  }) async {
    Directory? temporary;
    var stage = 'temporary_storage';
    try {
      final cache = await PublicDownloadStorage.channel
          .invokeMethod<String>('stagingDirectory');
      if (cache == null) throw StateError('No download directory');
      temporary = await Directory(cache).createTemp('codex-download-');
      final file = File('${temporary.path}/payload.bin');
      stage = 'ssh_transfer';
      final secret = await _store.readSecret(profile.id);
      final targetKey = await _store.readHostFingerprint(profile.id);
      final jumpKey = profile.proxyJump == null
          ? null
          : await _store.readHostFingerprint('${profile.id}.jump');
      final transfer = Stopwatch()..start();
      int? preparationMs;
      int? totalBytes;
      final retryCount = await downloadSftpInWorker(
        profile: profile,
        secret: secret,
        targetKey: targetKey,
        jumpKey: jumpKey,
        path: path,
        destination: file.path,
        purpose: purpose,
        maxBytes: maxBytes,
        cancellation: cancellation,
        onProgress: (progress) {
          totalBytes = progress.total ?? totalBytes;
          if (!progress.checking &&
              !progress.reconnecting &&
              progress.total != null) {
            preparationMs ??= transfer.elapsedMilliseconds;
          }
          onProgress?.call(progress);
        },
      );
      transfer.stop();
      cancellation.check();
      stage = purpose == 'download' ? 'phone_save' : 'phone_preview';
      // The player owns the file until it closes. Do not delete the temporary
      // payload while the native decoder might still seek within it.
      final publish = Stopwatch()..start();
      final result = await openFile(file, path.split('/').last);
      if (purpose == 'download') {
        Diagnostics.record('download.completed', {
          'bytes': totalBytes,
          'preflightMs': preparationMs,
          'transferMs': transfer.elapsedMilliseconds,
          'publishMs': publish.elapsedMilliseconds,
          'retries': retryCount,
        });
      }
      return result;
    } catch (error) {
      Diagnostics.record('download.failed', {
        'purpose': purpose,
        'stage': stage,
        if (error is downloads.FileDownloadException) ...{
          'transferStage': error.stage,
          'receivedBytes': error.received,
          'exitCode': error.exitCode,
        },
        ...(error is DownloadWorkerFailure
            ? error.diagnosticFields
            : Diagnostics.errorFields(error)),
      });
      rethrow;
    } finally {
      try {
        await temporary?.delete(recursive: true);
      } on FileSystemException {
        // Android can reclaim a cache file; cleanup must not mask the result.
      }
    }
  }

  Future<bool> previewDocument(
    String link, {
    String? cwd,
    required Future<bool> Function(
      File file,
      String name,
      DocumentPreviewKind kind,
    ) open,
    void Function(downloads.DownloadProgress)? onProgress,
  }) {
    final path = downloads.remoteFilePath(link, cwd ?? selectedTask?.cwd ?? '');
    final kind = path == null ? null : DocumentPreviewKind.forPath(path);
    if (kind == null) throw StateError('Unsupported document preview');
    return _receiveRemoteFile(link,
        cwd: cwd,
        purpose: 'document-preview',
        maxBytes: kind.maxBytes,
        onProgress: onProgress,
        openFile: (file, name) => open(file, name, kind));
  }

  Future<TaskMessageDisposition> sendPrompt(
    String prompt, {
    TaskSendMode mode = TaskSendMode.auto,
    RemoteSkill? skill,
    String? model,
    String? effort,
    String? serviceTier,
    PermissionMode permissionMode = PermissionMode.inherit,
    List<RemoteAttachment> attachments = const [],
  }) async {
    final api = _api;
    final attempt = _connectionAttempt;
    final epoch = _epoch;
    final profileId = _selectedHostId;
    if (profileId == null) throw StateError('Select a host first.');
    if (!isConnected && mode == TaskSendMode.steer) {
      throw StateError(
          'Reconnect to steer the active turn. Use Queue while offline.');
    }
    var task = selectedTask;
    if (task == null) throw StateError('Select or create a task first.');
    task = _taskReducer.state.tasks[task.id] ?? task;
    final normalized = attachmentPrompt(prompt, attachments);
    if (normalized.isEmpty) throw ArgumentError('Message is required.');
    final pending = QueuedTaskMessage(
      id: 'queued-${DateTime.now().microsecondsSinceEpoch}-${_nextQueuedMessageId++}',
      text: skill == null ? normalized : '\$${skill.name} $normalized',
      skill: skill,
      model: model,
      effort: effort,
      serviceTier: serviceTier,
      permissionMode: permissionMode,
      imagePaths: List.unmodifiable(
          attachments.where((file) => file.isImage).map((file) => file.path)),
    );
    if (!isConnected ||
        api == null ||
        mode == TaskSendMode.queue ||
        (mode == TaskSendMode.auto && _messageQueue.hasPending(task.id))) {
      await _enqueuePrompt(task.id, pending);
      return TaskMessageDisposition.queued;
    }

    var activeTurnId = _activeTurnIds[task.id];
    if (mode == TaskSendMode.steer ||
        (activeTurnId == null &&
            (task.status == TaskStatus.running ||
                task.status == TaskStatus.queued))) {
      activeTurnId = await api.readActiveTurnId(task.id);
      _ensureCurrentSession(api, attempt, epoch, profileId);
      if (activeTurnId != null) {
        _activeTurnIds[task.id] = activeTurnId;
      } else {
        _activeTurnIds.remove(task.id);
      }
    }
    final route = mode == TaskSendMode.auto
        ? chooseTaskMessageRoute(
            task.status,
            activeTurnId: activeTurnId,
          )
        : chooseExplicitMessageRoute(mode, activeTurnId: activeTurnId);
    switch (route) {
      case TaskMessageRoute.steer:
        return _steerPrompt(
          task,
          pending,
          activeTurnId!,
          api: api,
          attempt: attempt,
          epoch: epoch,
          profileId: profileId,
          queueIfFinished: mode != TaskSendMode.steer,
        );
      case TaskMessageRoute.queue:
        await _enqueuePrompt(task.id, pending);
        return TaskMessageDisposition.queued;
      case TaskMessageRoute.start:
        await _startPendingPrompt(task, pending);
        return TaskMessageDisposition.started;
    }
  }

  Future<TaskMessageDisposition> _steerPrompt(
    TaskRecord task,
    QueuedTaskMessage pending,
    String turnId, {
    required CodexRemoteApi api,
    required int attempt,
    required int epoch,
    required String profileId,
    bool queueIfFinished = true,
  }) async {
    _setLocalUserMessageStatus(task.id, pending, 'sending', epoch: epoch);
    var steerRequested = false;
    try {
      if (requiresThreadResumeForSteer(
        subscribed: _subscribedThreadIds.contains(task.id),
      )) {
        await _ensureThreadSubscribed(
          task.id,
          api: api,
          attempt: attempt,
          epoch: epoch,
          profileId: profileId,
        );
      }
      final mentions = await api.resolveMcpMentions(task.id, pending.text,
          skillName: pending.skill?.name);
      _ensureCurrentSession(api, attempt, epoch, profileId);
      try {
        await _journalPrompt(profileId, task.id, pending);
        _ensureCurrentSession(api, attempt, epoch, profileId);
        steerRequested = true;
        await api.steerTurn(task.id, turnId, pending.text,
            imagePaths: pending.imagePaths, mcpMentions: mentions);
        await _settlePrompt(profileId, task.id, pending, 'sent');
      } on RpcRemoteException {
        steerRequested = false;
        final refreshedTurnId = await api.readActiveTurnId(task.id);
        _ensureCurrentSession(api, attempt, epoch, profileId);
        if (refreshedTurnId == null) {
          _activeTurnIds.remove(task.id);
          if (!queueIfFinished) {
            throw StateError('The turn finished before Steer was accepted. '
                'Use Auto to start a new turn.');
          }
          _setLocalUserMessageStatus(
            task.id,
            pending,
            'queued',
            epoch: epoch,
          );
          await _enqueuePrompt(task.id, pending);
          return TaskMessageDisposition.queued;
        }
        if (refreshedTurnId == turnId) rethrow;
        _activeTurnIds[task.id] = refreshedTurnId;
        steerRequested = true;
        await api.steerTurn(task.id, refreshedTurnId, pending.text,
            imagePaths: pending.imagePaths, mcpMentions: mentions);
        await _settlePrompt(profileId, task.id, pending, 'sent');
      }
      _recordSubmittedPrompt(
        task.id,
        pending,
        api: api,
        attempt: attempt,
        epoch: epoch,
        profileId: profileId,
      );
      return TaskMessageDisposition.steered;
    } catch (exception) {
      if (steerRequested && _isUncertainSubmissionFailure(exception)) {
        await _settlePrompt(profileId, task.id, pending, 'uncertain');
        _setLocalUserMessageStatus(task.id, pending, 'uncertain', epoch: epoch);
        return TaskMessageDisposition.queued;
      }
      _setLocalUserMessageStatus(task.id, pending, 'failed', epoch: epoch);
      await _settlePrompt(profileId, task.id, pending, 'sent');
      rethrow;
    }
  }

  Future<void> _enqueuePrompt(
      String threadId, QueuedTaskMessage pending) async {
    _captureSubmittedDraft(_selectedHostId!, threadId);
    if (!_messageQueue.values(threadId).contains(pending)) {
      _messageQueue.enqueue(threadId, pending);
    }
    _deliveryStates[pending.id] = 'queued';
    try {
      await _saveWorkspace();
    } catch (_) {
      _messageQueue.remove(threadId, pending);
      _deliveryStates.remove(pending.id);
      rethrow;
    }
    notifyListeners();
    unawaited(_flushQueuedPrompt(threadId));
  }

  Future<void> _journalPrompt(
      String host, String task, QueuedTaskMessage pending) async {
    _captureSubmittedDraft(host, task);
    final queue = _outboxes.putIfAbsent(host, TaskMessageQueue.new);
    if (!queue.values(task).contains(pending)) queue.enqueue(task, pending);
    _deliveryStates[pending.id] = 'sending';
    _markQueuedMessageInFlight(task, pending.id);
    await _saveWorkspace();
  }

  Future<void> _settlePrompt(
      String host, String task, QueuedTaskMessage pending, String state) async {
    _unmarkQueuedMessageInFlight(task, pending.id);
    if (state == 'sent') {
      _outboxes[host]?.remove(task, pending);
      _deliveryStates.remove(pending.id);
    } else {
      _deliveryStates[pending.id] = state;
    }
    try {
      await _saveWorkspace();
    } catch (error) {
      _error =
          'Could not save delivery status. Check conversation before retrying: $error';
    }
    if (!_disposed) notifyListeners();
  }

  void _captureSubmittedDraft(String host, String task) {
    final draft = _drafts[(host, task)];
    if (draft != null && draft.sending) {
      _savedDrafts[(host, task)] = draft.toJson();
    }
  }

  Future<void> retryQueuedMessage(String taskId, String messageId) async {
    final pending = _messageQueue
        .values(taskId)
        .where((message) => message.id == messageId)
        .firstOrNull;
    if (pending == null || _deliveryStates[messageId] == 'sending') return;
    _requireApi();
    _deliveryStates[messageId] = 'queued';
    await _saveWorkspace();
    await _flushQueuedPrompt(taskId);
    notifyListeners();
  }

  Future<void> _startPendingPrompt(
    TaskRecord task,
    QueuedTaskMessage pending, {
    bool keepOnFailure = false,
  }) async {
    final api = _requireApi();
    final attempt = _connectionAttempt;
    final epoch = _epoch;
    final profileId = _selectedHostId!;
    _setLocalUserMessageStatus(task.id, pending, 'sending', epoch: epoch);
    var turnRequested = false;
    try {
      if (requiresThreadResumeForSend(
        subscribed: _subscribedThreadIds.contains(task.id),
      )) {
        await _ensureThreadSubscribed(
          task.id,
          api: api,
          attempt: attempt,
          epoch: epoch,
          profileId: profileId,
        );
      }
      final mentions = await api.resolveMcpMentions(task.id, pending.text,
          skillName: pending.skill?.name);
      _ensureCurrentSession(api, attempt, epoch, profileId);
      await _journalPrompt(profileId, task.id, pending);
      _ensureCurrentSession(api, attempt, epoch, profileId);
      turnRequested = true;
      await api.startTurn(
        task.id,
        pending.text,
        skill: pending.skill,
        model: pending.model,
        effort: pending.effort,
        serviceTier: pending.serviceTier,
        imagePaths: pending.imagePaths,
        permissionMode: pending.permissionMode,
        mcpMentions: mentions,
      );
      await _settlePrompt(profileId, task.id, pending, 'sent');
      if (!_isCurrentSession(api, attempt, epoch, profileId)) return;
      _taskReducer.setTurnSettings(
          epoch, task.id, pending.model, pending.effort);
      _recordSubmittedPrompt(
        task.id,
        pending,
        api: api,
        attempt: attempt,
        epoch: epoch,
        profileId: profileId,
      );
    } catch (exception) {
      if (turnRequested && _isUncertainSubmissionFailure(exception)) {
        await _settlePrompt(profileId, task.id, pending, 'uncertain');
        _setLocalUserMessageStatus(task.id, pending, 'uncertain', epoch: epoch);
        return;
      }
      _setLocalUserMessageStatus(task.id, pending, 'failed', epoch: epoch);
      await _settlePrompt(
          profileId, task.id, pending, keepOnFailure ? 'failed' : 'sent');
      rethrow;
    }
  }

  void _setLocalUserMessageStatus(
    String threadId,
    QueuedTaskMessage pending,
    String status, {
    required int epoch,
  }) {
    if (_disposed) return;
    if (status == 'sending') {
      _taskReducer.appendPendingUserMessage(
        epoch,
        threadId,
        pending.timelineItemId,
        pending.text,
      );
    } else {
      _taskReducer.updatePendingUserMessageStatus(
        epoch,
        threadId,
        pending.timelineItemId,
        status,
      );
    }
    notifyListeners();
  }

  void _recordSubmittedPrompt(
    String threadId,
    QueuedTaskMessage pending, {
    required CodexRemoteApi api,
    required int attempt,
    required int epoch,
    required String profileId,
  }) {
    if (!_isCurrentSession(api, attempt, epoch, profileId)) return;
    _setLocalUserMessageStatus(threadId, pending, 'sent', epoch: epoch);
    _interactiveThreadIds.add(threadId);
    _taskReducer.markLocalParticipation(epoch, threadId);
    _taskReducer.applyEvent(
      epoch,
      TaskEvent.statusChanged(threadId, TaskStatus.running),
    );
    notifyListeners();
    unawaited(_catchUpTaskContext(
      threadId,
      api: api,
      attempt: attempt,
      epoch: epoch,
      profileId: profileId,
    ));
  }

  Future<void> _catchUpTaskItems(
    String threadId, {
    required CodexRemoteApi api,
    required int epoch,
    required bool Function() isCurrent,
  }) async {
    try {
      _agentDeltaBatcher.flush();
      final readToken = _taskReducer.captureItemsRead(epoch, threadId);
      final page = await api.readThreadTurnsPage(threadId);
      if (!isCurrent()) return;
      _agentDeltaBatcher.flush();
      _taskReducer.mergeLatestItems(epoch, threadId, page.items,
          readToken: readToken);
      if (_selectedTaskId == threadId && _historyLoadState.taskId != threadId) {
        final token = _historyLoadState.beginInitial(threadId);
        _historyLoadState.complete(token, nextCursor: page.nextCursor);
      }
      notifyListeners();
    } catch (exception) {
      if (isCurrent()) {
        debugPrint('Could not catch up selected task context: $exception');
      }
    }
  }

  Future<void> _catchUpTaskContext(
    String threadId, {
    required CodexRemoteApi api,
    required int attempt,
    required int epoch,
    required String profileId,
  }) async {
    bool isCurrent() => _isCurrentSession(api, attempt, epoch, profileId);
    await _catchUpTaskItems(threadId,
        api: api, epoch: epoch, isCurrent: isCurrent);
    if (!isCurrent()) return;
    try {
      final activeTurnId = await api.readActiveTurnId(threadId);
      if (!isCurrent()) return;
      if (activeTurnId == null) {
        _activeTurnIds.remove(threadId);
      } else {
        _activeTurnIds[threadId] = activeTurnId;
      }
      notifyListeners();
    } catch (exception) {
      debugPrint('Could not refresh selected task turn state: $exception');
    }
  }

  Future<void> _flushQueuedPrompt(String threadId) async {
    final operation = _messageOperations.tryAcquire(threadId);
    if (operation == null) return;
    final attempt = _connectionAttempt;
    try {
      final pending = _messageQueue.peek(threadId);
      final task = _taskReducer.state.tasks[threadId];
      if (pending == null ||
          task == null ||
          !isConnected ||
          (_deliveryStates[pending.id] != null &&
              _deliveryStates[pending.id] != 'queued')) {
        return;
      }
      String? activeTurnId;
      var activeTurnChecked = false;
      {
        final api = _requireApi();
        final epoch = _epoch;
        final profileId = _selectedHostId!;
        activeTurnId = await api.readActiveTurnId(threadId);
        _ensureCurrentSession(api, attempt, epoch, profileId);
        activeTurnChecked = true;
        if (activeTurnId == null) {
          _activeTurnIds.remove(threadId);
        } else {
          _activeTurnIds[threadId] = activeTurnId;
        }
      }
      if (chooseQueuedPromptAction(
            task.status,
            activeTurnId: activeTurnId,
            activeTurnChecked: activeTurnChecked,
          ) ==
          QueuedPromptAction.wait) {
        return;
      }
      _markQueuedMessageInFlight(threadId, pending.id);
      try {
        await _startPendingPrompt(task, pending, keepOnFailure: true);
      } finally {
        _unmarkQueuedMessageInFlight(threadId, pending.id);
      }
    } catch (exception) {
      if (attempt == _connectionAttempt && isConnected) {
        _error = _friendlyError(exception);
        notifyListeners();
      }
    } finally {
      _messageOperations.release(threadId, operation);
    }
  }

  void _flushReadyQueuedPrompts() {
    for (final threadId in _messageQueue.threadIds) {
      if (!_taskReducer.state.tasks.containsKey(threadId)) {
        _taskReducer.applyEvent(
            _epoch, TaskEvent.statusChanged(threadId, TaskStatus.unknown));
      }
      unawaited(_flushQueuedPrompt(threadId));
    }
  }

  void _markQueuedMessageInFlight(String threadId, String messageId) {
    final ids = _inFlightQueuedMessageIds.putIfAbsent(threadId, () => {});
    if (ids.add(messageId) && !_disposed) notifyListeners();
  }

  void _unmarkQueuedMessageInFlight(String threadId, String messageId) {
    final ids = _inFlightQueuedMessageIds[threadId];
    if (ids == null || !ids.remove(messageId)) return;
    if (ids.isEmpty) _inFlightQueuedMessageIds.remove(threadId);
    if (!_disposed) notifyListeners();
  }

  Future<void> removeQueuedMessage(String taskId, String messageId) async {
    if (_deliveryStates[messageId] == 'sending') {
      throw StateError('This message is already being sent.');
    }
    final operation = _messageOperations.tryAcquire(taskId);
    if (operation == null) {
      throw StateError('A queued message is already being sent.');
    }
    try {
      final pending = _messageQueue
          .values(taskId)
          .where((message) => message.id == messageId)
          .firstOrNull;
      if (pending != null && _messageQueue.remove(taskId, pending)) {
        _deliveryStates.remove(pending.id);
        await _saveWorkspace();
        notifyListeners();
      }
    } finally {
      _messageOperations.release(taskId, operation);
    }
  }

  Future<void> steerQueuedMessage(String taskId, String messageId) async {
    if (_deliveryStates[messageId] == 'sending' ||
        _deliveryStates[messageId] == 'uncertain') {
      throw StateError('Check delivery before sending this message again.');
    }
    final operation = _messageOperations.tryAcquire(taskId);
    if (operation == null) {
      throw StateError('A queued message is already being sent.');
    }
    try {
      final pending = _messageQueue
          .values(taskId)
          .where((message) => message.id == messageId)
          .firstOrNull;
      if (pending == null) return;
      final api = _requireApi();
      final attempt = _connectionAttempt;
      final epoch = _epoch;
      final profileId = _selectedHostId!;
      var turnId = _activeTurnIds[taskId];
      if (turnId == null) {
        turnId = await api.readActiveTurnId(taskId);
        _ensureCurrentSession(api, attempt, epoch, profileId);
        if (turnId != null) _activeTurnIds[taskId] = turnId;
      }
      if (turnId == null) {
        throw StateError('This task does not have an active turn to steer.');
      }
      _markQueuedMessageInFlight(taskId, pending.id);
      _setLocalUserMessageStatus(taskId, pending, 'sending', epoch: epoch);
      var steerRequested = false;
      try {
        if (requiresThreadResumeForSteer(
          subscribed: _subscribedThreadIds.contains(taskId),
        )) {
          await _ensureThreadSubscribed(
            taskId,
            api: api,
            attempt: attempt,
            epoch: epoch,
            profileId: profileId,
          );
        }
        final mentions = await api.resolveMcpMentions(taskId, pending.text,
            skillName: pending.skill?.name);
        _ensureCurrentSession(api, attempt, epoch, profileId);
        try {
          await _journalPrompt(profileId, taskId, pending);
          _ensureCurrentSession(api, attempt, epoch, profileId);
          steerRequested = true;
          await api.steerTurn(taskId, turnId, pending.text,
              imagePaths: pending.imagePaths, mcpMentions: mentions);
          await _settlePrompt(profileId, taskId, pending, 'sent');
        } on RpcRemoteException {
          steerRequested = false;
          final refreshedTurnId = await api.readActiveTurnId(taskId);
          _ensureCurrentSession(api, attempt, epoch, profileId);
          if (refreshedTurnId == null) {
            _activeTurnIds.remove(taskId);
            throw StateError(
              'This task no longer has an active turn to steer.',
            );
          }
          if (refreshedTurnId == turnId) rethrow;
          _activeTurnIds[taskId] = refreshedTurnId;
          steerRequested = true;
          await api.steerTurn(taskId, refreshedTurnId, pending.text,
              imagePaths: pending.imagePaths, mcpMentions: mentions);
          await _settlePrompt(profileId, taskId, pending, 'sent');
        }
        _recordSubmittedPrompt(
          taskId,
          pending,
          api: api,
          attempt: attempt,
          epoch: epoch,
          profileId: profileId,
        );
        if (_messageQueue.remove(taskId, pending)) notifyListeners();
      } catch (exception) {
        if (steerRequested && _isUncertainSubmissionFailure(exception)) {
          await _settlePrompt(profileId, taskId, pending, 'uncertain');
          _setLocalUserMessageStatus(taskId, pending, 'uncertain',
              epoch: epoch);
          return;
        }
        await _settlePrompt(profileId, taskId, pending, 'failed');
        _setLocalUserMessageStatus(taskId, pending, 'queued', epoch: epoch);
        rethrow;
      }
    } finally {
      _unmarkQueuedMessageInFlight(taskId, messageId);
      _messageOperations.release(taskId, operation);
    }
  }

  Future<List<RemoteMcpServer>> listMcpForSelectedTask() async {
    final id = _selectedTaskId;
    if (id == null) throw StateError('Select a task first.');
    final api = _requireApi();
    final attempt = _connectionAttempt;
    final epoch = _epoch;
    final profileId = _selectedHostId!;
    await _ensureThreadSubscribed(id,
        api: api, attempt: attempt, epoch: epoch, profileId: profileId);
    final result = await api.listMcpServers(id, refresh: true);
    _ensureCurrentSession(api, attempt, epoch, profileId);
    return result;
  }

  Future<List<RemoteSkill>> listSkillsForSelectedTask() async {
    final cwd = selectedTask?.cwd.isNotEmpty == true
        ? selectedTask!.cwd
        : selectedProject?.cwd;
    if (cwd == null || cwd.isEmpty) {
      throw StateError('The selected task has no working directory.');
    }
    return _requireApi().listSkills(cwd);
  }

  Future<void> _refreshGoal(String taskId) async {
    final api = _api;
    final epoch = _epoch;
    if (api == null || !isConnected) return;
    final revision = _goalRevisions[taskId] ?? 0;
    try {
      final goal = await api.readThreadGoal(taskId);
      if (api != _api ||
          epoch != _epoch ||
          revision != (_goalRevisions[taskId] ?? 0)) {
        return;
      }
      _goals[taskId] = goal;
      notifyListeners();
    } catch (_) {
      // Older servers can omit goals; opening a conversation must still work.
    }
  }

  Future<RemoteThreadGoal?> readSelectedGoal() async {
    final task = selectedTask;
    if (task == null) throw StateError('Select a task first.');
    await _refreshGoal(task.id);
    return _goals[task.id];
  }

  Future<RemoteThreadGoal> setSelectedGoal({
    required String objective,
    int? tokenBudget,
  }) async {
    final task = selectedTask;
    if (task == null) throw StateError('Select a task first.');
    final normalizedObjective = objective.trim();
    if (normalizedObjective.isEmpty) {
      throw ArgumentError('Goal objective is required.');
    }
    if (tokenBudget != null && tokenBudget <= 0) {
      throw ArgumentError('Token budget must be positive.');
    }
    final api = _requireApi();
    final epoch = _epoch;
    final result = await api.setThreadGoal(
      task.id,
      objective: normalizedObjective,
      tokenBudget: tokenBudget,
      status: _goals[task.id]?.objective == normalizedObjective
          ? _goals[task.id]!.status
          : 'active',
    );
    if (api == _api && epoch == _epoch) {
      _goals[task.id] = result;
      notifyListeners();
    }
    return result;
  }

  Future<void> clearSelectedGoal() async {
    final task = selectedTask;
    if (task == null) throw StateError('Select a task first.');
    final api = _requireApi();
    final epoch = _epoch;
    await api.clearThreadGoal(task.id);
    if (api == _api && epoch == _epoch) {
      _goals.remove(task.id);
      notifyListeners();
    }
  }

  Future<void> setGoalPaused(bool paused) async {
    final id = _selectedTaskId;
    if (id == null) return;
    final api = _requireApi();
    final epoch = _epoch;
    final goal =
        await api.setThreadGoal(id, status: paused ? 'paused' : 'active');
    if (api != _api || epoch != _epoch) return;
    _goals[id] = goal;
    notifyListeners();
  }

  Future<RemoteTaskPage> findTasks(
      {String? query,
      String? cursor,
      bool archived = false,
      bool? pinned}) async {
    final api = _requireApi();
    final epoch = _epoch;
    final result = await api.readTaskPage(
        searchTerm: query,
        cursor: cursor,
        archived: archived,
        isPinned: pinned);
    if (api != _api || epoch != _epoch) throw StateError('Connection changed');
    return result;
  }

  Future<void> openFoundTask(TaskSnapshot task) async {
    _taskReducer.applySnapshot(_epoch, task, _interactiveThreadIds);
    await selectTask(task.id);
  }

  Future<void> renameTask(String id, String name) async {
    if (name.trim().isEmpty) throw ArgumentError('Name is required');
    final api = _requireApi();
    final epoch = _epoch;
    await api.renameThread(id, name.trim());
    if (api != _api || epoch != _epoch) return;
    _taskReducer.updateMetadata(epoch, id, title: name.trim());
    notifyListeners();
    await refreshTasks(resetPages: true);
  }

  Future<void> pinTask(String id, bool pinned) async {
    final api = _requireApi();
    final epoch = _epoch;
    await api.pinThread(id, pinned);
    if (api != _api || epoch != _epoch) return;
    _taskReducer.updateMetadata(epoch, id, isPinned: pinned);
    notifyListeners();
    await refreshTasks(resetPages: true);
  }

  Future<void> archiveTask(String id, bool archived) async {
    if (archived && _messageQueue.hasPending(id)) {
      throw StateError('Resolve queued messages before archiving this task.');
    }
    final api = _requireApi();
    final epoch = _epoch;
    await api.archiveThread(id, archived: archived);
    if (api != _api || epoch != _epoch) return;
    if (archived) {
      if (_notificationDetector.onTaskViewed(id)) {
        unawaited(_cancelNotification(id));
      }
      if (_selectedTaskId == id) clearSelectedTask();
    }
    // Rebuild catalog pages so a removed task cannot survive a head merge.
    await refreshTasks(resetPages: true);
  }

  Future<void> forkSelectedTask({String? turnId}) async {
    final task = selectedTask;
    if (task == null) return;
    final api = _requireApi();
    final epoch = _epoch;
    final fork = await api.forkThread(task.id, lastTurnId: turnId);
    if (api != _api || epoch != _epoch) return;
    _taskReducer.applySnapshot(epoch, fork, _interactiveThreadIds);
    await selectTask(fork.id);
    await refreshTasks();
  }

  Future<void> revertSelectedTask(String turnId) async {
    final task = selectedTask;
    if (task == null) return;
    final api = _requireApi();
    final epoch = _epoch;
    final attempt = _connectionAttempt;
    final host = _selectedHostId!;
    if (_messageQueue.hasPending(task.id)) {
      throw StateError('Resolve queued messages before reverting history.');
    }
    await _ensureThreadSubscribed(task.id,
        api: api, epoch: epoch, attempt: attempt, profileId: host);
    if (await api.readActiveTurnId(task.id) != null) {
      throw StateError('Stop the active turn before reverting history.');
    }
    _ensureCurrentSession(api, attempt, epoch, host);
    await api.revertThread(task.id, turnId);
    _ensureCurrentSession(api, attempt, epoch, host);
    _agentDeltaBatcher.clear();
    _taskReducer.replaceItems(epoch, task.id, const []);
    await _loadInitialTaskContext(task.id);
  }

  Future<void> compactSelectedTask() {
    final task = selectedTask;
    if (task == null) throw StateError('Select a task first.');
    return _requireApi().compactThread(task.id);
  }

  Future<void> interruptSelectedTask() async {
    final task = selectedTask;
    if (task == null) return;
    final api = _requireApi();
    final attempt = _connectionAttempt;
    final epoch = _epoch;
    final profileId = _selectedHostId!;
    // Resolve the actual active turn even if it was started by another client.
    final turnId = await api.readActiveTurnId(task.id);
    _ensureCurrentSession(api, attempt, epoch, profileId);
    if (turnId == null) {
      _activeTurnIds.remove(task.id);
      await refreshTasks();
      return;
    }
    try {
      await api.interruptTurn(task.id, turnId);
    } finally {
      if (_isCurrentSession(api, attempt, epoch, profileId)) {
        unawaited(refreshTasks());
      }
    }
  }

  void answerApproval(PendingApproval approval, String decision) {
    if (!isConnected ||
        !_approvals.any((pending) => identical(pending, approval))) {
      return;
    }
    _api!.answerApproval(approval.requestId, decision);
    _approvals = _approvals
        .where((item) => item.requestId != approval.requestId)
        .toList(growable: false);
    if (approval.threadId.isNotEmpty) {
      _dismissResolvedRequest(approval.threadId);
    }
    notifyListeners();
  }

  Future<void> _showNotification(TaskNotificationEvent event) async {
    try {
      await _notifications.show(event);
    } catch (error) {
      Diagnostics.record(
        'codex.notificationFailed',
        Diagnostics.errorFields(error),
      );
    }
  }

  Future<void> _cancelNotification(String threadId) async {
    try {
      await _notifications.cancel(threadId);
    } catch (error) {
      Diagnostics.record(
        'codex.notificationFailed',
        Diagnostics.errorFields(error),
      );
    }
  }

  void _cancelAllTrackedNotifications() {
    final threadIds =
        _notificationDetector.takeAllActiveNotificationThreadIds();
    for (final id in threadIds) {
      unawaited(_cancelNotification(id));
    }
  }

  void _resetTaskNotifications() {
    _cancelAllTrackedNotifications();
    _notificationDetector.reset();
    _hasRefreshedTasks = false;
  }

  void _dismissViewedTaskNotification() {
    final id = _selectedTaskId;
    if (!_inBackground &&
        _section == AppSection.tasks &&
        id != null &&
        _notificationDetector.onTaskViewed(id)) {
      unawaited(_cancelNotification(id));
    }
  }

  bool _hasPendingRequestsForThread(String threadId) =>
      _approvals.any((approval) => approval.threadId == threadId) ||
      _userInputRequests.any((request) => request.threadId == threadId);

  void _dismissResolvedRequest(String threadId) {
    if (_notificationDetector.onRequestsRemaining(
      threadId,
      hasPendingRequests: _hasPendingRequestsForThread(threadId),
    )) {
      unawaited(_cancelNotification(threadId));
    }
  }

  String _taskTitleForNotification(String threadId) {
    final title = _taskReducer.state.tasks[threadId]?.title.trim();
    return title == null || title.isEmpty ? 'Task $threadId' : title;
  }

  Future<void> _ensureThreadSubscribed(
    String threadId, {
    required CodexRemoteApi api,
    required int attempt,
    required int epoch,
    required String profileId,
  }) async {
    _ensureCurrentSession(api, attempt, epoch, profileId);
    if (_subscribedThreadIds.contains(threadId)) return;
    final pending = _pendingThreadSubscriptions[threadId];
    if (pending != null) return pending;
    final operation = () async {
      final tierRevision = _serviceTierRevisions[threadId];
      final settings = await api.resumeThread(threadId);
      _ensureCurrentSession(api, attempt, epoch, profileId);
      _taskReducer.setTurnSettings(
          epoch, threadId, settings.model, settings.effort);
      if (_serviceTierRevisions[threadId] == tierRevision) {
        _taskReducer.setServiceTier(epoch, threadId, settings.serviceTier);
      }
      _subscribedThreadIds = {..._subscribedThreadIds, threadId};
      if (_selectedTaskId == threadId) notifyListeners();
    }();
    _pendingThreadSubscriptions[threadId] = operation;
    try {
      await operation;
    } finally {
      if (identical(_pendingThreadSubscriptions[threadId], operation)) {
        unawaited(_pendingThreadSubscriptions.remove(threadId));
      }
    }
  }

  bool _isCurrentSession(
    CodexRemoteApi api,
    int attempt,
    int epoch,
    String profileId,
  ) =>
      identical(api, _api) &&
      attempt == _connectionAttempt &&
      epoch == _epoch &&
      profileId == _selectedHostId;

  void _ensureCurrentSession(
    CodexRemoteApi api,
    int attempt,
    int epoch,
    String profileId,
  ) {
    if (!_isCurrentSession(api, attempt, epoch, profileId)) {
      throw StateError('The remote connection changed while sending.');
    }
  }

  void _handleNotification(int attempt, RpcNotification notification) {
    if (attempt != _connectionAttempt) return;
    final method = notification.method;
    final params = notification.params;
    if (method == 'thread/settings/updated') {
      final id = params['threadId'];
      final settings = params['threadSettings'];
      if (id is String &&
          settings is Map &&
          settings.containsKey('serviceTier')) {
        final tier = settings['serviceTier'];
        if (tier == null || tier is String) {
          _serviceTierRevisions[id] = (_serviceTierRevisions[id] ?? 0) + 1;
          _taskReducer.setServiceTier(_epoch, id, tier as String?);
          notifyListeners();
        }
      }
      return;
    }
    if (method == 'account/rateLimits/updated') {
      accountUsage.update(params);
      return;
    }
    if (method == 'account/updated') {
      accountUsage.bind(_api);
      unawaited(accountUsage.refresh());
      return;
    }
    if (method == 'thread/name/updated') {
      final id = params['threadId'] as String?;
      final name = params['threadName'] as String?;
      if (id != null && name != null) {
        _taskReducer.updateMetadata(_epoch, id, title: name);
        notifyListeners();
      }
    }
    if (method == 'thread/goal/updated' || method == 'thread/goal/cleared') {
      final id = params['threadId'] as String?;
      if (id != null) {
        _goalRevisions[id] = (_goalRevisions[id] ?? 0) + 1;
        _goals[id] = method.endsWith('/cleared')
            ? null
            : CodexRemoteApi.parseGoal(params['goal']);
        notifyListeners();
      }
      return;
    }
    if (method == 'project/changed' ||
        method == 'thread/project/updated' ||
        method == 'thread/name/updated' ||
        method == 'thread/metadata/updated' ||
        method == 'thread/archived' ||
        method == 'thread/unarchived') {
      _projectSyncTimer?.cancel();
      _projectSyncTimer = Timer(const Duration(milliseconds: 250), () {
        if (attempt == _connectionAttempt && isConnected) {
          unawaited(refreshTasks(resetPages: true));
        }
      });
    }
    if (method == 'thread/reverted') {
      final id = params['threadId'] as String?;
      if (id != null) {
        _agentDeltaBatcher.clear();
        _clearPrediction(id);
        _turnIssues.clearTask(id);
        _taskReducer.replaceItems(_epoch, id, const []);
        if (_selectedTaskId == id) unawaited(_loadInitialTaskContext(id));
      }
    }
    if (notification.method == 'serverRequest/resolved') {
      final id = notification.params['requestId'];
      final threadId = notification.params['threadId'];
      _userInputRequests = _userInputRequests
          .where((r) => r.id != id || r.threadId != threadId)
          .toList();
      _approvals = _approvals
          .where((r) => r.requestId != id || r.threadId != threadId)
          .toList();
      if (threadId is String && threadId.isNotEmpty) {
        _dismissResolvedRequest(threadId);
      }
      notifyListeners();
      return;
    }
    final event = CodexRemoteApi.parseNotification(
      notification.method,
      notification.params,
    );
    if (notification.method == 'item/agentMessage/delta' && event != null) {
      _agentDeltaBatcher.add(event);
      return;
    }
    if (notification.method == 'item/completed' ||
        notification.method == 'turn/completed') {
      _agentDeltaBatcher.flush();
    }
    if (event != null) _taskReducer.applyEvent(_epoch, event);
    final threadId = notification.params['threadId'] as String? ??
        (notification.params['thread'] is Map
            ? (notification.params['thread'] as Map)['id'] as String?
            : null);
    final issue = CodexRemoteApi.parseTurnIssue(method, params);
    if (threadId != null && issue != null) {
      _turnIssues.record(threadId, issue,
          popup: _selectedTaskId == threadId && _section == AppSection.tasks);
    }
    if (method == 'thread/archived' &&
        threadId != null &&
        _notificationDetector.onTaskViewed(threadId)) {
      unawaited(_cancelNotification(threadId));
    }
    var activeTurnChanged = false;
    if (notification.method == 'turn/started') {
      if (threadId != null && _notificationDetector.onTurnStarted(threadId)) {
        unawaited(_cancelNotification(threadId));
      }
      final turn = notification.params['turn'];
      final turnId = turn is Map ? turn['id'] as String? : null;
      if (threadId != null && turnId != null) {
        _clearPrediction(threadId);
        _turnIssues.turnStarted();
        activeTurnChanged = _activeTurnIds[threadId] != turnId;
        _activeTurnIds[threadId] = turnId;
      }
    } else if (notification.method == 'turn/completed' && threadId != null) {
      _interactiveThreadIds.remove(threadId);
      final activeTurn = _activeTurnIds[threadId];
      activeTurnChanged = _activeTurnIds.remove(threadId) != null;
      final turn = params['turn'];
      if (event?.status case final status?) {
        final alert = _notificationDetector.onTurnCompleted(
          threadId: threadId,
          status: status,
          taskTitle: _taskTitleForNotification(threadId),
          turnId: turn is Map ? turn['id'] as String? : null,
          issue: issue,
          activeTaskId: _selectedTaskId,
          viewingTasks: _section == AppSection.tasks,
          inBackground: _inBackground,
        );
        if (alert != null) unawaited(_showNotification(alert));
      }
      if (_selectedTaskId == threadId) _predictionRevision++;
      if (turn is Map &&
          turn['status'] == 'completed' &&
          turn['id'] is String &&
          (activeTurn == null || activeTurn == turn['id'])) {
        unawaited(_requestPrediction(threadId, turn['id'] as String));
      }
      unawaited(refreshTasks());
      unawaited(_flushQueuedPrompt(threadId));
    } else if (issue != null && threadId != null) {
      final alert = _notificationDetector.onTurnIssue(
        threadId: threadId,
        issue: issue,
        taskTitle: _taskTitleForNotification(threadId),
        activeTaskId: _selectedTaskId,
        viewingTasks: _section == AppSection.tasks,
        inBackground: _inBackground,
      );
      if (alert != null) unawaited(_showNotification(alert));
    }
    if ((threadId != null && issue != null) ||
        hasRemoteNotificationVisibleChange(
          event: event,
          activeTurnChanged: activeTurnChanged,
        )) {
      notifyListeners();
    }
  }

  void _applyAgentDeltaBatch(List<TaskEvent> events) {
    _taskReducer.applyEvents(_epoch, events);
    notifyListeners();
  }

  void _handleServerRequest(int attempt, RpcServerRequest request) {
    if (attempt != _connectionAttempt) return;
    if (request.method == 'item/tool/requestUserInput') {
      if (_userInputRequests.any((r) => r.id == request.id)) return;
      final UserInputRequest input;
      try {
        input = UserInputRequest(request);
      } catch (_) {
        _rpc?.respondError(request.id, -32602, 'Invalid user input request');
        return;
      }
      _userInputRequests = [..._userInputRequests, input];
      final alert = _notificationDetector.onUserInputRequested(
        input,
        taskTitle: _taskTitleForNotification(input.threadId),
        activeTaskId: _selectedTaskId,
        viewingTasks: _section == AppSection.tasks,
        inBackground: _inBackground,
      );
      if (alert != null) unawaited(_showNotification(alert));
      notifyListeners();
      return;
    }
    if (!request.method.contains('requestApproval')) {
      _rpc?.respondError(request.id, -32601, 'Unsupported server request');
      return;
    }
    final approval = CodexRemoteApi.parseApproval(request);
    _approvals = [..._approvals, approval];
    final alert = _notificationDetector.onApprovalRequested(
      approval,
      taskTitle: _taskTitleForNotification(approval.threadId),
      activeTaskId: _selectedTaskId,
      viewingTasks: _section == AppSection.tasks,
      inBackground: _inBackground,
    );
    if (alert != null) unawaited(_showNotification(alert));
    notifyListeners();
  }

  CodexRemoteApi _requireApi() {
    final api = _api;
    if (api == null || !isConnected) {
      throw StateError('Connect to a host first.');
    }
    return api;
  }

  void answerUserInput(UserInputRequest request, Map<String, String> answers) {
    if (!isConnected || !_userInputRequests.any((r) => identical(r, request))) {
      return;
    }
    try {
      _rpc!.respond(request.id, request.response(answers));
    } catch (_) {
      _error = 'Could not send answers. Check the connection and retry.';
      notifyListeners();
      return;
    }
    _userInputRequests =
        _userInputRequests.where((r) => !identical(r, request)).toList();
    _dismissResolvedRequest(request.threadId);
    notifyListeners();
  }

  Future<void> disconnect() async {
    cancelDownload();
    _pendingNotificationTaskId = null;
    _resetTaskNotifications();
    Diagnostics.record('connection.userDisconnect');
    _expediteReconnect = false;
    final attempt = ++_connectionAttempt;
    _openingAttempt?.cancel(StateError('User disconnected'));
    final stoppingKeepAlive = _setKeepAlive(false);
    _cancelHostKeyPrompt();
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _connectionPhase = RemoteConnectionPhase.disconnected;
    _loadingProjectPage = false;
    _loadingRecentPage = false;
    _loadingUnassignedPage = false;
    _projectPageGeneration++;
    _historyLoadState.clear();
    _activeTurnIds.clear();
    _messageOperations.clear();
    _inFlightQueuedMessageIds.clear();
    _subscribedThreadIds = {};
    _interactiveThreadIds.clear();
    _agentDeltaBatcher.clear();
    _epoch = _taskReducer.beginConnection(clearTasks: false);
    _approvals = const [];
    final clearingIntent =
        _writeAutoConnectIntent(null).catchError((Object error) {
      if (attempt == _connectionAttempt) {
        _error = 'Disconnected, but could not clear auto-connect: $error';
      }
    });
    await _closeTransport(reason: 'user_disconnect');
    await _projectActivityWrite;
    await clearingIntent;
    await stoppingKeepAlive;
    if (attempt == _connectionAttempt) notifyListeners();
  }

  Future<void> _rememberAutoConnectHost(String profileId) async {
    try {
      await _writeAutoConnectIntent(profileId);
    } catch (exception) {
      debugPrint('Could not remember auto-connect host: $exception');
    }
  }

  Future<void> _writeAutoConnectIntent(String? profileId) {
    final operation = _autoConnectIntentWrite.then(
      (_) => _store.writeAutoConnectHostId(profileId),
    );
    _autoConnectIntentWrite = operation.catchError((Object exception) {
      debugPrint('Could not persist auto-connect intent: $exception');
    });
    return operation;
  }

  List<TaskRecord> _tasksForIds(List<String> ids) => (ids
      .map((id) => _taskReducer.state.tasks[id])
      .whereType<TaskRecord>()
      .toList(growable: false))
    ..sort((a, b) => a.isPinned == b.isPinned
        ? b.updatedAt.compareTo(a.updatedAt)
        : a.isPinned
            ? -1
            : 1);

  Future<void> _closeTransport(
      {String reason = 'connection_replaced_or_closed'}) async {
    _isTaskListRefreshing = false;
    _taskListRefreshError = null;
    _clearPrediction();
    // Results and completed attempts deduplicate across reconnects. A sample
    // still in flight on this transport can be retried on the new one.
    _predictionSamples.removeWhere((_, sample) => sample.pending);
    _unsupportedPredictionApi = null;
    final closingPorts = portForwards.detach();
    accountUsage.bind(null);
    _userInputRequests = const [];
    Diagnostics.record('connection.closeRequested', {'closeReason': reason});
    _refreshTimer?.cancel();
    _refreshTimer = null;
    _agentDeltaBatcher.clear();
    _approvals = const [];
    _historyLoadState.cancelPending();
    _projectDiscoveryApi = null;
    _projectActivityDuringDiscovery = null;
    _subscribedThreadIds = {};
    _pendingThreadSubscriptions.clear();
    _serviceTierRevisions.clear();
    _loadingProjectPage = false;
    _loadingRecentPage = false;
    _loadingUnassignedPage = false;
    _projectPageGeneration++;
    final notificationSubscription = _notificationSubscription;
    final requestSubscription = _requestSubscription;
    final rpc = _rpc;
    final tunnel = _tunnel;
    final ssh = _ssh;
    _notificationSubscription = null;
    _requestSubscription = null;
    _rpc = null;
    _api = null;
    _tunnel = null;
    _ssh = null;
    await Future.wait([
      boundedConnectionCleanup('portForwards', () => closingPorts),
      if (notificationSubscription != null)
        boundedConnectionCleanup(
            'notifications', notificationSubscription.cancel),
      if (requestSubscription != null)
        boundedConnectionCleanup('requests', requestSubscription.cancel),
      if (rpc != null) boundedConnectionCleanup('rpc', rpc.close),
      if (tunnel != null) boundedConnectionCleanup('tunnel', tunnel.close),
      if (ssh != null)
        boundedConnectionCleanup('ssh', () => ssh.close(reason: reason)),
    ]);
  }

  void clearError() {
    _error = null;
    _keepAliveWarning = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _draftSaveTimer?.cancel();
    _projectSyncTimer?.cancel();
    unawaited(flushWorkspace().catchError((Object error) {
      debugPrint('Could not save workspace on close: $error');
    }));
    for (final draft in _drafts.values) {
      draft.dispose();
    }
    _drafts.clear();
    cancelDownload();
    downloadQueue.dispose();
    _network.dispose();
    _connectionAttempt++;
    _openingAttempt?.cancel(StateError('Controller disposed'));
    _cancelHostKeyPrompt();
    _reconnectTimer?.cancel();
    _refreshTimer?.cancel();
    _agentDeltaBatcher.dispose();
    unawaited(_closeTransport(reason: 'controller_disposed'));
    accountUsage.dispose();
    portForwards.dispose();
    unawaited(_setKeepAlive(false));
    super.dispose();
  }
}

bool _isUncertainSubmissionFailure(Object exception) =>
    exception is RpcTimeoutException || exception is RpcDisconnectedException;

String _friendlyError(Object exception) {
  if (exception is RpcRemoteException) return exception.message;
  final text = exception.toString();
  return text.replaceFirst(
      RegExp(r'^(Exception|StateError|ArgumentError):\s*'), '');
}

String describeConnectionFailure(
  ConnectionStage stage,
  Object exception,
  HostProfile profile,
) {
  final detail = _friendlyError(exception);
  final target = profile.proxyJump;
  final endpoint = target == null
      ? '${profile.hostName}:${profile.port}'
      : '${target.hostName}:${target.port}';
  return switch (stage) {
    ConnectionStage.profile => 'Could not read the SSH profile: $detail',
    ConnectionStage.ssh => 'SSH connection to $endpoint failed: $detail',
    ConnectionStage.remoteAppServer =>
      'SSH connected successfully, but the remote Codex app-server failed: '
          '$detail',
    ConnectionStage.unixTunnel =>
      'SSH connected successfully, but the remote Codex socket could not be '
          'forwarded: $detail',
    ConnectionStage.rpcTunnel =>
      'SSH connected successfully, but the Codex tunnel refused the local RPC '
          'connection: $detail',
    ConnectionStage.initialize =>
      'The Codex tunnel connected, but RPC initialization failed: $detail',
  };
}

extension<T> on Iterable<T> {
  T? get firstOrNull {
    final iterator = this.iterator;
    return iterator.moveNext() ? iterator.current : null;
  }
}
