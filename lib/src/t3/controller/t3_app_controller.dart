import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import '../../attachments.dart';
import '../../connection_keep_alive.dart';
import '../../diagnostics.dart';
import '../../ports/port_discovery.dart';
import '../../ports/port_forward.dart';
import '../../ports/port_forward_manager.dart';
import '../../profiles/host_profile.dart';
import '../../profiles/profile_store.dart';
import '../../transport/codex_daemon.dart';
import '../../transport/connection_setup.dart';
import '../../transport/download_queue.dart';
import '../../transport/file_download.dart';
import '../../transport/resumable_download.dart';
import '../../transport/sftp_download_worker.dart';
import '../../transport/ssh_connector.dart';
import '../model/t3_commands.dart';
import '../model/t3_queue_commands.dart';
import '../model/t3_server_config.dart';
import '../model/t3_shell_models.dart';
import '../model/t3_thread_models.dart';
import '../rpc/t3_effect_rpc_client.dart';
import '../rpc/t3_rpc_errors.dart';
import '../rpc/t3_rpc_service.dart';
import '../state/t3_shell_reducer.dart';
import '../state/t3_thread_reducer.dart';
import '../transport/t3_attachment_uploader.dart';
import '../transport/t3_errors.dart';
import '../transport/t3_http_auth_client.dart';
import '../transport/t3_remote_discovery.dart';
import '../transport/t3_tunnel_session.dart';

enum T3ConnectionPhase { disconnected, connecting, connected, reconnecting }

enum T3ConnectionStage {
  ssh,
  discovery,
  tunnel,
  descriptor,
  auth,
  websocket,
  config,
  shell
}

final class T3ConnectionError {
  T3ConnectionError({required this.stage, required this.rawError})
      : message = rawError.toString(),
        canAutoStartServer = _serverNotRunning(rawError);

  final T3ConnectionStage stage;
  final String message;
  final bool canAutoStartServer;
  final Object rawError;
}

typedef T3SshConnectFn = Future<SshConnection> Function(
  HostProfile profile,
  HostSecret secret, {
  required HostKeyPrompt prompt,
  ConnectionSetup? setup,
});

typedef T3Tunnel = ({
  Uri httpBaseUrl,
  Uri wsBaseUrl,
  Future<void> Function() close,
});
typedef T3TunnelOpener = Future<T3Tunnel> Function({
  required PortForwardOpener openForward,
  required int remotePort,
});
typedef T3WebSocketOpener = WebSocketChannel Function(Uri uri);

typedef T3UploadAttachmentFn = Future<T3UploadedAttachment> Function({
  required Uri httpBaseUrl,
  required String accessToken,
  required String name,
  required String mimeType,
  required List<int> bytes,
  required bool isImage,
  required Future<Map<String, Object?>> Function(Map<String, Object?>)
      createUploadUrl,
  Future<void> Function(String)? deleteAttachment,
});

typedef T3HttpRequests = ({
  Future<T3EnvironmentDescriptor> Function(Uri) descriptor,
  Future<T3AccessToken> Function(Uri, {required String credential}) exchange,
  Future<T3WebSocketTicket> Function(Uri, {required String accessToken}) ticket,
  Future<Map<String, Object?>> Function(
    Uri, {
    required String accessToken,
    required String threadId,
    String? cursor,
  }) history,
});

final class T3AppController extends ChangeNotifier {
  T3AppController({
    ProfileStore? store,
    ConnectionKeepAlive? keepAlive,
    SshConnector? sshConnector,
    T3SshConnectFn? sshConnect,
    T3RemoteDiscovery discovery = const T3RemoteDiscovery(),
    T3HttpAuthClient httpClient = const T3HttpAuthClient(),
    T3HttpRequests? httpRequests,
    T3TunnelOpener? tunnelOpener,
    T3WebSocketOpener? webSocketOpener,
    T3AttachmentUploader attachmentUploader = const T3AttachmentUploader(),
    T3UploadAttachmentFn? uploadAttachmentFn,
    Future<List<ListeningPort>> Function(SshConnection)?
        discoverListeningPortsFn,
    DownloadWorker? downloadWorker,
    Future<void> Function(DownloadEntry)? openDownloadFn,
    String Function()? idGenerator,
    DateTime Function()? clock,
    Timer Function(Duration, void Function())? reconnectTimer,
  })  : _store = store ?? SecureProfileStore(),
        _keepAlive = keepAlive ?? ConnectionKeepAlive(),
        _discovery = discovery,
        _httpClient = httpClient,
        _http = httpRequests ??
            (
              descriptor: httpClient.fetchEnvironmentDescriptor,
              exchange: httpClient.exchangePairingCredential,
              ticket: httpClient.issueRpcWebSocketTicket,
              history: httpClient.fetchThreadHistoryPage,
            ),
        _openTunnel = tunnelOpener ?? _defaultTunnel,
        _openWebSocket = webSocketOpener ?? WebSocketChannel.connect,
        _attachmentUploader = attachmentUploader,
        _uploadAttachment = uploadAttachmentFn ?? attachmentUploader.upload,
        _discoverListeningPorts = discoverListeningPortsFn ??
            ((ssh) => discoverListeningPorts(ssh.client)),
        _openDownload = openDownloadFn ?? _openSavedDownload,
        _newId = idGenerator ?? _uuid,
        _clock = clock ?? (() => DateTime.now().toUtc()),
        _timer = reconnectTimer ?? Timer.new {
    _connectSsh = sshConnect ?? (sshConnector ?? SshConnector(_store)).connect;
    downloadQueue = DownloadQueue(
      downloadWorker ?? _publishQueuedDownload,
      onChanged: _downloadsChanged,
    );
    portForwards.addListener(_portForwardsChanged);
  }

  final ProfileStore _store;
  final ConnectionKeepAlive _keepAlive;
  final T3RemoteDiscovery _discovery;
  final T3HttpAuthClient _httpClient;
  final T3HttpRequests _http;
  final T3TunnelOpener _openTunnel;
  final T3WebSocketOpener _openWebSocket;
  final T3AttachmentUploader _attachmentUploader;
  final T3UploadAttachmentFn _uploadAttachment;
  final Future<List<ListeningPort>> Function(SshConnection)
      _discoverListeningPorts;
  final Future<void> Function(DownloadEntry) _openDownload;
  final String Function() _newId;
  final DateTime Function() _clock;
  final Timer Function(Duration, void Function()) _timer;
  late final T3SshConnectFn _connectSsh;
  final _tokens = <(String, String), T3AccessToken>{};

  @override
  void dispose() {
    _disposed = true;
    portForwards.removeListener(_portForwardsChanged);
    downloadQueue.dispose();
    unawaited(disconnect());
    portForwards.dispose();
    super.dispose();
  }

  final PortForwardManager portForwards = PortForwardManager();
  late final DownloadQueue downloadQueue;
  Map<String, List<Map<String, Object?>>>? _workspacePreferences;
  Future<void> _workspaceWrite = Future.value();
  Future<void> _workspaceWrites = Future.value();
  Object? _workspaceSaveError;
  List<HostProfile> _profiles = const [];
  HostProfile? _selectedHost;
  T3ConnectionPhase _phase = T3ConnectionPhase.disconnected;
  T3ConnectionError? _lastError;
  _T3Session? _session;
  Future<void> _closing = Future.value();
  Timer? _retry;
  int _revision = 0;
  bool _disposed = false;

  String? _resumeEnvironmentId;
  T3ShellState _shellState = T3ShellState();
  bool _isShellStale = false;
  String? _activeThreadId;
  T3ThreadStreamState _activeThreadState = const T3ThreadStreamState();
  Object? _activeThreadError;
  Object? _historyLoad;
  int _threadRevision = 0;

  List<HostProfile> get profiles => _profiles;
  String? get selectedHostId => _selectedHost?.id;
  HostProfile? get selectedHost => _selectedHost;
  T3ConnectionPhase get phase => _phase;
  T3ConnectionStage? get stage => _session?.stage;
  T3ConnectionError? get lastError => _lastError;
  bool get isConnected => phase == T3ConnectionPhase.connected;
  T3DiscoveredServer? get discoveredServer => _session?.server;
  T3EnvironmentDescriptor? get environment => _session?.environment;
  T3ServerConfig? get serverConfig => _session?.config;
  Uri? get webUiBaseUrl => isConnected ? _session?.tunnel?.httpBaseUrl : null;
  T3ShellState get shellState => _shellState;
  bool get isShellStale => _isShellStale;
  bool get isRefreshingShell => _isShellStale && _session?.shell != null;
  String? get activeThreadId => _activeThreadId;
  T3ThreadStreamState get activeThreadState => _activeThreadState;
  Object? get activeThreadError => _activeThreadError;
  bool get isLoadingOlderHistory => _historyLoad != null;
  bool get isDispatchingCommand => (_session?.commandsInFlight ?? 0) > 0;
  Object? get workspaceSaveError => _workspaceSaveError;

  List<T3ProjectShell> get projects => shellState.projects.values
      .where((project) => project.archivedAt == null)
      .toList()
    ..sort((a, b) {
      final pinned = _pinnedFirst(a.pinnedAt, b.pinnedAt);
      return pinned != 0
          ? pinned
          : a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });

  T3ProjectShell? projectById(String id) => shellState.projects[id];

  Iterable<T3ThreadShell> get _listedThreads =>
      shellState.threads.values.where((thread) => thread.isListed);

  List<T3ThreadShell> get recentThreads => _listedThreads
      .where((thread) =>
          thread.archivedAt == null &&
          projectById(thread.projectId)?.archivedAt == null)
      .toList()
    ..sort(_compareThreads);

  List<T3ThreadShell> threadsForProject(String projectId) =>
      _listedThreads.where((thread) => thread.projectId == projectId).toList()
        ..sort(_compareThreads);

  Future<void> initialize() async {
    final store = _store;
    final profiles = await store.readProfiles();
    final workspace = store is WorkspaceStore
        ? await (store as WorkspaceStore).readWorkspace()
        : null;
    if (_disposed) return;
    _profiles = List.unmodifiable(profiles);
    if (workspace != null && _workspacePreferences == null) {
      portForwards.restore(workspace['portForwards']);
      downloadQueue.restore(workspace['downloads']);
      _workspacePreferences = {
        'portForwards': _portForwardPreferences(),
        'downloads': downloadQueue.toJson(),
      };
    }
    _changed();
  }

  Future<HostSecret> readSecret(String profileId) =>
      _store.readSecret(profileId);

  Future<void> saveProfile(HostProfile profile, HostSecret secret) async {
    await _store.writeProfile(profile, secret);
    _tokens.removeWhere((key, _) => key.$1 == profile.id);
    _profiles = List.unmodifiable(await _store.readProfiles());
    if (selectedHostId == profile.id) _selectedHost = profile;
    _changed();
  }

  Future<void> deleteProfile(String profileId) async {
    if (selectedHostId == profileId) {
      _selectedHost = null;
      await disconnect();
    }
    await _store.deleteProfile(profileId);
    _tokens.removeWhere((key, _) => key.$1 == profileId);
    final previousWrite = _workspaceWrite;
    final removal = portForwards.removeHost(profileId);
    final write = _workspaceWrite;
    await removal;
    _profiles = List.unmodifiable(await _store.readProfiles());
    _changed();
    if (write != previousWrite) await write;
  }

  List<Map<String, Object?>> _portForwardPreferences() =>
      [for (final rule in portForwards.rules) rule.toJson()];

  void _portForwardsChanged() =>
      _persistWorkspace('portForwards', _portForwardPreferences());

  void _downloadsChanged() =>
      _persistWorkspace('downloads', downloadQueue.toJson());

  void _persistWorkspace(String key, List<Map<String, Object?>> value) {
    final store = _store;
    final previous = _workspacePreferences;
    if (previous == null || store is! WorkspaceStore) return;
    if (jsonEncode(value) == jsonEncode(previous[key])) return;
    final preferences = _workspacePreferences = {...previous, key: value};
    final workspaceStore = store as WorkspaceStore;
    final write = _workspaceWrite = _workspaceWrites.then((_) async {
      final workspace = await workspaceStore.readWorkspace();
      await workspaceStore.writeWorkspace({...workspace, ...preferences});
      if (_workspaceSaveError != null) {
        _workspaceSaveError = null;
        _changed();
      }
    });
    _workspaceWrites = write.catchError((Object error) {
      Diagnostics.record(
        't3.workspaceSaveFailed',
        Diagnostics.errorFields(error),
      );
      _workspaceSaveError = error;
      _changed();
    });
  }

  Future<List<ListeningPort>> discoverPorts() async {
    final session = _requireConnection();
    final ssh = session.ssh;
    if (ssh == null) throw StateError('T3 SSH connection is unavailable.');
    final ports = await _discoverListeningPorts(ssh);
    _checkSession(session);
    return ports;
  }

  Future<Uri> forwardLoopbackUrl(String hostId, Uri source) async {
    mapForwardedUri(source, 1024);
    final session = _requireConnection();
    if (session.host.id != hostId) {
      throw StateError('The selected SSH host has changed.');
    }
    final existing = portForwards.loopbackRule(
      hostId,
      source.port,
      source.host,
    );
    final rule = existing?.copyWith(enabled: true) ??
        PortForwardRule(
          id: portForwards.newId(),
          hostId: hostId,
          remoteHost: source.host,
          remotePort: source.port,
          label: 'From localhost link',
          scheme: source.scheme,
        );
    await portForwards.upsert(rule);
    _checkSession(session);
    final state = portForwards.stateFor(rule.id);
    final localPort = state.localPort;
    if (localPort == null) {
      throw StateError(state.error ?? 'Could not forward port.');
    }
    return mapForwardedUri(source, localPort);
  }

  Future<void> enqueueRemoteFileDownload(String href, {String? cwd}) async {
    final path = remoteFilePath(href, cwd ?? '');
    if (path == null) {
      throw ArgumentError.value(href, 'href', 'Invalid remote file path.');
    }
    final host = _requireConnection().host;
    downloadQueue.enqueue(host.id, path, host.label);
  }

  Future<void> openDownload(DownloadEntry entry) => _openDownload(entry);

  static Future<void> _openSavedDownload(DownloadEntry entry) =>
      switch (entry.uri) {
        final uri? => PublicDownloadStorage.open(uri),
        null => PublicDownloadStorage.showFolder(),
      };

  Future<SavedDownload> _publishQueuedDownload(
    DownloadEntry entry,
    DownloadCancellation cancellation,
    void Function(DownloadProgress) onProgress,
  ) async {
    final profile =
        _profiles.where((profile) => profile.id == entry.hostId).firstOrNull;
    if (profile == null) throw StateError('The SSH host was removed.');
    if (await Attachments.channel.invokeMethod<bool>('authorizeDownloads') !=
        true) {
      throw StateError('Allow storage access in Android settings to download.');
    }
    cancellation.check();
    final cache = await PublicDownloadStorage.channel.invokeMethod<String>(
      'stagingDirectory',
    );
    if (cache == null) throw StateError('No download directory.');
    final temporary = await Directory(cache).createTemp('t3-download-');
    try {
      final file = File('${temporary.path}/payload.bin');
      await downloadSftpInWorker(
        profile: profile,
        secret: await _store.readSecret(profile.id),
        targetKey: await _store.readHostFingerprint(profile.id),
        jumpKey: profile.proxyJump == null
            ? null
            : await _store.readHostFingerprint('${profile.id}.jump'),
        path: entry.path,
        destination: file.path,
        purpose: 'download',
        maxBytes: maxDownloadBytes,
        cancellation: cancellation,
        onProgress: onProgress,
      );
      final size = await file.length();
      cancellation.check();
      onProgress(DownloadProgress(size, size, saving: true));
      return await PublicDownloadStorage.save(file.path, entry.name);
    } finally {
      try {
        await temporary.delete(recursive: true);
      } on FileSystemException catch (error) {
        Diagnostics.record(
          't3.downloadCleanupFailed',
          Diagnostics.errorFields(error),
        );
      }
    }
  }

  Future<void> connectHost(
    HostProfile profile, {
    required HostKeyPrompt onHostKey,
    bool allowAutoStart = false,
  }) {
    _resetProjections();
    return _begin(profile, onHostKey, allowAutoStart: allowAutoStart);
  }

  Future<void> reconnectNow({required HostKeyPrompt onHostKey}) async {
    final host = selectedHost;
    if (host == null) throw StateError('Select a T3 host first.');
    await _begin(host, onHostKey);
  }

  Future<void> _begin(
    HostProfile profile,
    HostKeyPrompt prompt, {
    bool allowAutoStart = false,
  }) async {
    if (_disposed) throw StateError('T3 controller is disposed.');
    final revision = ++_revision;
    _retry?.cancel();
    _selectedHost = profile;
    _phase = T3ConnectionPhase.connecting;
    _lastError = null;
    final closing = _closeSession();
    _changed();
    await closing;
    if (revision == _revision) {
      await _open(profile, prompt, revision, allowAutoStart: allowAutoStart);
    }
  }

  Future<void> _open(
    HostProfile profile,
    HostKeyPrompt prompt,
    int revision, {
    bool allowAutoStart = false,
    int retry = 0,
  }) async {
    final session =
        _session = _T3Session(revision, retry, profile, prompt, _clock);

    Future<T> step<T>(
        T3ConnectionStage stage, Future<T> Function() operation) async {
      _checkSession(session);
      session.stage = stage;
      _changed();
      final result = await session.setup.run(stage.name, operation);
      _checkSession(session);
      return result;
    }

    try {
      final ssh = await step(T3ConnectionStage.ssh, () async {
        try {
          await _keepAlive.setEnabled(true);
        } catch (error) {
          Diagnostics.record(
              't3.keepAliveEnableFailed', Diagnostics.errorFields(error));
        }
        _checkSession(session);
        final secret = await readSecret(profile.id);
        _checkSession(session);
        final ssh = await _connectSsh(profile, secret,
            prompt: prompt, setup: session.setup);
        if (_session != session) {
          await boundedConnectionCleanup('t3.lateSsh', ssh.close);
          throw StateError('T3 SSH setup was cancelled.');
        }
        return session.ssh = ssh;
      });

      Future<SshCommandResult> run(String command,
          {Map<String, String>? environment}) async {
        _checkSession(session);
        final result =
            await ssh.client.runWithResult(command, environment: environment);
        return SshCommandResult(
            stdout: result.stdout,
            stderr: result.stderr,
            exitCode: result.exitCode,
            exitSignal: result.exitSignal?.signalName);
      }

      Future<PortForwardChannel> forward(String host, int port) async =>
          SshPortForwardChannel(await ssh.client.forwardLocal(host, port));

      final server = await step(T3ConnectionStage.discovery,
          () => _discover(run, allowAutoStart: allowAutoStart));
      session.server = server;
      final tunnel = await step(T3ConnectionStage.tunnel, () async {
        final tunnel = await _openTunnel(
            openForward: forward, remotePort: server.remotePort);
        if (_session != session) {
          await boundedConnectionCleanup('t3.lateTunnel', tunnel.close);
          throw StateError('T3 tunnel setup was cancelled.');
        }
        return session.tunnel = tunnel;
      });
      final descriptor = await step(T3ConnectionStage.descriptor,
          () => _http.descriptor(tunnel.httpBaseUrl));
      _checkSession(session);
      session.environment = descriptor;
      if (_resumeEnvironmentId != descriptor.environmentId) {
        _resetProjections();
        _resumeEnvironmentId = descriptor.environmentId;
      }
      final ticket = await step(T3ConnectionStage.auth,
          () => _authenticate(session, run, tunnel.httpBaseUrl));

      await step(T3ConnectionStage.websocket, () async {
        final uri = _httpClient.buildRpcWebSocketUri(tunnel.wsBaseUrl,
            wsTicket: ticket.ticket);
        final channel = _openWebSocket(uri);
        session.closeRpc = () async {
          await channel.sink.close();
        };
        final client = session.client = T3EffectRpcClient(channel);
        session.closeRpc = client.close;
        session.rpc = T3RpcService(client);
        unawaited(client.closed.then((error) {
          if (isConnected) _streamFailed(session, error);
        }));
        await channel.ready;
      });
      session.config = await step(
          T3ConnectionStage.config,
          () async =>
              T3ServerConfig.fromJson(await session.rpc.serverGetConfig()));
      await step(T3ConnectionStage.shell, () async {
        _subscribeShell(session);
        _subscribeThread(session);
        await portForwards.attach(profile.id, forward);
      });
      _checkSession(session);
      final client = session.client!;
      if (client.isClosed) throw await client.closed;
      session.setup.dispose();
      _phase = T3ConnectionPhase.connected;
      _lastError = null;
      _changed();
    } catch (error) {
      if (_session == session) {
        await _fail(session, session.stage, error);
      } else {
        await _closing;
      }
    }
  }

  Future<T3DiscoveredServer> _discover(
    SshCommandRunner run, {
    required bool allowAutoStart,
  }) async {
    if (!allowAutoStart) return _discovery.discover(run);
    // Discovery's first command resolves the executable even when its
    // subsequent runtime probe fails with serverNotRunning.
    Future<SshCommandResult>? executableResult;
    try {
      return await _discovery.discover((command, {environment}) {
        final result = run(command, environment: environment);
        executableResult ??= result;
        return result;
      });
    } on T3DiscoveryException catch (error) {
      if (!_serverNotRunning(error)) rethrow;
      final result = await executableResult!;
      final executable =
          utf8.decode(result.stdout).replaceFirst(RegExp(r'\n$'), '');
      return _discovery.startServer(run, executable: executable);
    }
  }

  Future<T3WebSocketTicket> _authenticate(
    _T3Session session,
    SshCommandRunner run,
    Uri baseUrl,
  ) async {
    final key = (session.host.id, session.environment!.environmentId);
    Future<T3AccessToken> pair() async {
      final credential = await _discovery.createPairingCredential(run,
          executable: session.server!.executable);
      _checkSession(session);
      return _http.exchange(baseUrl, credential: credential);
    }

    Future<T3WebSocketTicket> issue(T3AccessToken token) async {
      _checkSession(session);
      final ticket =
          await _http.ticket(baseUrl, accessToken: token.accessToken);
      _checkSession(session);
      session.token = _tokens[key] = token;
      return ticket;
    }

    final cached = _tokens[key];
    final token = cached != null &&
            _clock().isBefore(
                cached.issuedAt.add(Duration(seconds: cached.expiresInSeconds)))
        ? cached
        : await pair();
    try {
      return await issue(token);
    } on T3AuthException catch (error) {
      if (error.reason != T3AuthFailureReason.unauthorized) rethrow;
      _checkSession(session);
      _tokens.remove(key);
    }
    return issue(await pair());
  }

  Future<void> disconnect() async {
    ++_revision;
    _retry?.cancel();
    _phase = T3ConnectionPhase.disconnected;
    _lastError = null;
    _resetProjections();
    final closing = _closeSession();
    _changed();
    await closing;
  }

  Future<void> _closeSession() {
    final session = _session;
    if (session == null) return _closing;
    _session = null;
    _historyLoad = null;
    session.setup.cancel(StateError('T3 session closed.'));
    session.setup.dispose();
    return _closing = Future.wait([
      boundedConnectionCleanup('t3.portForwards', portForwards.detach),
      if (session.shell != null)
        boundedConnectionCleanup('t3.shell', session.shell!.cancel),
      if (session.thread != null)
        boundedConnectionCleanup('t3.thread', session.thread!.cancel),
      if (session.closeRpc case final close?)
        boundedConnectionCleanup('t3.rpc', close),
      if (session.tunnel != null)
        boundedConnectionCleanup('t3.tunnel', session.tunnel!.close),
      if (session.ssh != null)
        boundedConnectionCleanup('t3.ssh', session.ssh!.close),
      boundedConnectionCleanup(
          't3.keepAlive', () => _keepAlive.setEnabled(false)),
    ]);
  }

  static const _backoff = [1, 2, 4, 8, 15];

  Future<void> _fail(
    _T3Session session,
    T3ConnectionStage stage,
    Object error,
  ) async {
    if (_session != session) return;
    final nextAttempt = isConnected ? 0 : session.retry;
    final reconnect = isConnected
        ? _lostSocket(session, error)
        : nextAttempt > 0 &&
            nextAttempt < _backoff.length &&
            !_isFatalReconnectError(error);
    _lastError = T3ConnectionError(stage: stage, rawError: error);
    _phase = reconnect
        ? T3ConnectionPhase.reconnecting
        : T3ConnectionPhase.disconnected;
    final closing = _closeSession();
    _changed();
    await closing;
    if (!reconnect || session.revision != _revision) return;
    _retry = _timer(Duration(seconds: _backoff[nextAttempt]), () {
      if (session.revision != _revision) return;
      _retry = null;
      unawaited(_open(selectedHost!, session.prompt, session.revision,
          retry: nextAttempt + 1));
    });
  }

  void _streamFailed(_T3Session session, Object error) {
    if (_session != session) return;
    final stage = !isConnected
        ? session.stage
        : _lostSocket(session, error)
            ? T3ConnectionStage.websocket
            : T3ConnectionStage.shell;
    unawaited(_fail(session, stage, error));
  }

  void retryShell() {
    final session = _session;
    if (!isConnected ||
        session == null ||
        !_isShellStale ||
        session.shell != null ||
        session.client!.isClosed) {
      return;
    }
    session.shellRetriedAfter = null;
    _subscribeShell(session);
    _changed();
  }

  void _subscribeShell(_T3Session session) {
    final sequence = _isShellStale ? -1 : _shellState.snapshotSequence;
    session.shell = _listen(
      session,
      session.rpc.subscribeShell(afterSequence: sequence < 0 ? null : sequence),
      (item) {
        _shellState = T3ShellReducer.apply(_shellState, item);
        // Repository enrichment uses the snapshot envelope without replacing the lists.
        if (item['kind'] == 'snapshot' &&
            item['resolvedRepositoryIdentityRoots'] == null) {
          _isShellStale = false;
        }
      },
      onFailure: (error) {
        if (!_isShellBufferOverflow(error)) {
          _streamFailed(session, error);
          return;
        }
        // The RPC lifecycle handles shutdown, including a close racing overflow.
        if (session.client!.isClosed) return;

        final subscription = session.shell!;
        session.shell = null;
        unawaited(boundedConnectionCleanup('t3.shell', subscription.cancel));
        final cursor = _shellState.snapshotSequence;
        if (!_isShellStale &&
            cursor >= 0 &&
            session.shellRetriedAfter != cursor) {
          session.shellRetriedAfter = cursor;
          _subscribeShell(session);
          return;
        }
        _isShellStale = true;
        _changed();
      },
    );
  }

  StreamSubscription<Map<String, Object?>> _listen(
    _T3Session session,
    Stream<Map<String, Object?>> stream,
    void Function(Map<String, Object?>) apply, {
    required void Function(Object) onFailure,
  }) {
    void fail(Object error) {
      if (_session != session) return;
      onFailure(error);
    }

    return stream.listen(
      (item) {
        if (_session != session) return;
        try {
          apply(item);
        } catch (error) {
          fail(error);
          return;
        }
        _changed();
      },
      onError: fail,
      onDone: () {
        if (session.client?.isClosed == false) {
          fail(StateError('T3 subscription ended.'));
        }
      },
    );
  }

  Future<void> selectThread(String? threadId) async {
    final session = _requireConnection();
    if (threadId == _activeThreadId && _activeThreadError == null) return;
    final revision = ++_threadRevision;
    final cancellation = _resetActiveThread(threadId);
    _changed();
    await cancellation;
    if (_session == session && revision == _threadRevision) {
      _subscribeThread(session);
    }
  }

  void clearActiveThread() {
    ++_threadRevision;
    unawaited(_resetActiveThread(null));
    _changed();
  }

  Future<void>? _resetActiveThread(String? threadId) {
    _activeThreadId = threadId;
    _activeThreadState = const T3ThreadStreamState();
    _activeThreadError = null;
    _historyLoad = null;
    final session = _session;
    final cancellation = session?.thread?.cancel();
    session?.thread = null;
    return cancellation;
  }

  void _subscribeThread(_T3Session session) {
    final id = _activeThreadId;
    if (id == null) return;
    final sequence =
        _activeThreadError == null ? _activeThreadState.sequence : -1;
    session.thread = _listen(
      session,
      session.rpc
          .subscribeThread(id, afterSequence: sequence < 0 ? null : sequence),
      (item) {
        final state = T3ThreadReducer.apply(_activeThreadState, item);
        _activeThreadState = state;
        _activeThreadError = null;
      },
      onFailure: (error) {
        // The shell subscription and RPC lifecycle handle socket shutdown.
        if (session.client?.isClosed != false) return;
        final subscription = session.thread;
        if (subscription == null) return;
        session.thread = null;
        final state = _activeThreadState;
        _activeThreadState = T3ThreadStreamState(
          projection: state.projection,
          sequence: state.sequence,
          hasMoreHistory: state.hasMoreHistory,
          historyCursor: state.historyCursor,
        );
        _activeThreadError = error;
        _historyLoad = null;
        unawaited(boundedConnectionCleanup('t3.thread', subscription.cancel));
        _changed();
      },
    );
  }

  Future<void> loadOlderHistory() async {
    final session = _requireConnection();
    final cursor = activeThreadState.historyCursor;
    if (_activeThreadError != null || _historyLoad != null || cursor == null) {
      return;
    }
    final threadId = activeThreadId!;
    final load = _historyLoad = Object();
    _changed();
    try {
      _checkSession(session);
      final page = await _http.history(session.tunnel!.httpBaseUrl,
          accessToken: session.token!.accessToken,
          threadId: threadId,
          cursor: cursor);
      if (_historyLoad != load) return;
      _activeThreadState = T3ThreadReducer.prependHistoryPage(
        _activeThreadState,
        cursor: cursor,
        rawPage: page,
      );
    } finally {
      if (_historyLoad == load) {
        _historyLoad = null;
        _changed();
      }
    }
  }

  Future<String> createThread({
    required String projectId,
    required String title,
    required T3ModelSelection modelSelection,
    required T3RuntimeMode runtimeMode,
    required T3InteractionMode interactionMode,
    String? branch,
    String? worktreePath,
  }) async {
    final session = _requireConnection();
    final threadId = _newId();
    await _dispatch((id) => T3Commands.createThread(
          commandId: id,
          threadId: threadId,
          projectId: projectId,
          title: title,
          modelSelection: modelSelection,
          runtimeMode: runtimeMode,
          interactionMode: interactionMode,
          branch: branch,
          worktreePath: worktreePath,
          createdAt: _clock(),
        ));
    if (_session == session) await selectThread(threadId);
    return threadId;
  }

  Future<void> sendMessage({
    required String threadId,
    required String text,
    required T3ModelSelection modelSelection,
    List<T3UploadedAttachment> attachments = const [],
  }) =>
      _dispatch(
        (id) => T3Commands.dispatchMessage(
          commandId: id,
          threadId: threadId,
          messageId: _newId(),
          text: text,
          modelSelection: modelSelection,
          attachments: [
            for (final attachment in attachments)
              attachment.toChatAttachmentJson(),
          ],
        ),
      );

  Future<void> promoteQueuedRunToSteer({
    required String threadId,
    required String queuedRunId,
    required String targetRunId,
  }) =>
      _dispatch(
        (id) => T3QueueCommands.promoteToSteer(
          commandId: id,
          threadId: threadId,
          queuedRunId: queuedRunId,
          targetRunId: targetRunId,
        ),
      );

  Future<void> cancelQueuedRun({
    required String threadId,
    required String runId,
  }) =>
      _dispatch(
        (id) => T3QueueCommands.cancelQueuedRun(
          commandId: id,
          threadId: threadId,
          runId: runId,
        ),
      );

  Future<void> editQueuedRun({
    required String threadId,
    required String runId,
    required String text,
    T3ModelSelection? modelSelection,
    List<Map<String, Object?>>? attachments,
  }) =>
      _dispatch(
        (id) => T3QueueCommands.editQueuedRun(
          commandId: id,
          threadId: threadId,
          runId: runId,
          text: text,
          modelSelection: modelSelection,
          attachments: attachments,
        ),
      );

  Future<void> resumeQueue(String threadId) => _dispatch(
        (id) => T3QueueCommands.resumeQueue(commandId: id, threadId: threadId),
      );

  Future<T3UploadedAttachment> uploadAttachment({
    required String name,
    required String mimeType,
    required List<int> bytes,
    required bool isImage,
  }) async {
    final session = _requireConnection();
    final uploaded = await _uploadAttachment(
      httpBaseUrl: session.tunnel!.httpBaseUrl,
      accessToken: session.token!.accessToken,
      name: name,
      mimeType: mimeType,
      bytes: bytes,
      isImage: isImage,
      createUploadUrl: (payload) => _commandResult(
        session,
        (rpc) => rpc.attachmentsCreateUploadUrl(payload),
      ),
      deleteAttachment: (id) =>
          _command(session, (rpc) => rpc.attachmentsDelete(id)),
    );
    _checkSession(session);
    return uploaded;
  }

  Future<void> discardAttachment(String attachmentId) =>
      _attachmentUploader.discard(
        attachmentId: attachmentId,
        deleteAttachment: (id) =>
            _command(_requireConnection(), (rpc) => rpc.attachmentsDelete(id)),
      );

  Future<void> interruptActiveRun(String threadId) async {
    _requireConnection();
    final run = activeThreadState.activeRun;
    if (run == null || activeThreadId != threadId) {
      throw StateError('Thread has no active run.');
    }
    await _dispatch((id) => T3Commands.interruptRun(
        commandId: id, threadId: threadId, runId: run.id));
  }

  Future<void> forceStopThread(String threadId) async =>
      _command(_requireConnection(), (rpc) => rpc.forceStopThread(threadId));

  Future<void> respondToApproval({
    required String threadId,
    required String requestId,
    required T3ApprovalDecision decision,
    String? feedback,
  }) =>
      _dispatch((id) => T3Commands.respondToRuntimeRequest(
            commandId: id,
            threadId: threadId,
            requestId: requestId,
            decision: decision,
            feedback: feedback,
          ));

  Future<void> respondToUserInput({
    required String threadId,
    required String requestId,
    required Map<String, List<String>> answers,
  }) =>
      _dispatch((id) => T3Commands.respondToRuntimeRequest(
            commandId: id,
            threadId: threadId,
            requestId: requestId,
            answers: answers,
          ));

  Future<void> dismissUserInput(
          {required String threadId, required String requestId}) =>
      _dispatch((id) => T3Commands.dismissUserInput(
            commandId: id,
            threadId: threadId,
            requestId: requestId,
          ));

  Future<void> updateModelSelection(
          String threadId, T3ModelSelection modelSelection) =>
      _dispatch((id) => T3Commands.setModelSelection(
            commandId: id,
            threadId: threadId,
            modelSelection: modelSelection,
          ));

  Future<void> updateRuntimeMode(String threadId, T3RuntimeMode runtimeMode) =>
      _dispatch((id) => T3Commands.setRuntimeMode(
            commandId: id,
            threadId: threadId,
            runtimeMode: runtimeMode,
          ));

  Future<void> updateInteractionMode(
          String threadId, T3InteractionMode interactionMode) =>
      _dispatch((id) => T3Commands.setInteractionMode(
            commandId: id,
            threadId: threadId,
            interactionMode: interactionMode,
          ));

  Future<void> renameThread(String threadId, String title) => _dispatch((id) =>
      T3Commands.renameThread(commandId: id, threadId: threadId, title: title));

  Future<void> setThreadArchived(String threadId, {required bool archived}) {
    final build =
        archived ? T3Commands.archiveThread : T3Commands.unarchiveThread;
    return _dispatch((id) => build(commandId: id, threadId: threadId));
  }

  Future<void> setThreadPinned(String threadId, {required bool pinned}) {
    final build = pinned ? T3Commands.pinThread : T3Commands.unpinThread;
    return _dispatch((id) => build(commandId: id, threadId: threadId));
  }

  Future<Uri> buildAuthenticatedWebUiUri({String? threadId}) async {
    final baseUrl = _requireConnection().tunnel!.httpBaseUrl;
    return threadId == null
        ? baseUrl.resolve('/')
        : baseUrl.replace(pathSegments: ['threads', threadId]);
  }

  Future<void> _dispatch(Map<String, Object?> Function(String id) build) async {
    final session = _requireConnection();
    final payload = build(_newId());
    await _command(session, (rpc) => rpc.dispatchCommand(payload));
  }

  Future<void> _command(
    _T3Session session,
    Future<Object?> Function(T3RpcService) send,
  ) async {
    await _commandResult(session, send);
  }

  Future<T> _commandResult<T>(
    _T3Session session,
    Future<T> Function(T3RpcService) send,
  ) async {
    session.commandsInFlight++;
    _changed();
    try {
      _checkSession(session);
      return await send(session.rpc);
    } catch (error) {
      if (error is T3RpcTransportException ||
          session.client?.isClosed == true) {
        await _fail(session, T3ConnectionStage.websocket, error);
      }
      rethrow;
    } finally {
      session.commandsInFlight--;
      if (_session == session) _changed();
    }
  }

  _T3Session _requireConnection() {
    if (!isConnected) throw StateError('T3 is disconnected.');
    return _session!;
  }

  void _checkSession(_T3Session session) {
    if (_session != session) throw StateError('T3 session closed.');
  }

  void _resetProjections() {
    _resumeEnvironmentId = null;
    _shellState = T3ShellState();
    _isShellStale = false;
    _activeThreadId = null;
    _activeThreadState = const T3ThreadStreamState();
    _activeThreadError = null;
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }
}

final class _T3Session {
  _T3Session(this.revision, this.retry, this.host, this.prompt,
      DateTime Function() clock)
      : setup = ConnectionSetup(revision, now: clock);
  final int revision;
  final int retry;
  final HostProfile host;
  final HostKeyPrompt prompt;
  final ConnectionSetup setup;
  T3ConnectionStage stage = T3ConnectionStage.ssh;
  int commandsInFlight = 0;
  SshConnection? ssh;
  T3DiscoveredServer? server;
  T3Tunnel? tunnel;
  T3EnvironmentDescriptor? environment;
  T3AccessToken? token;
  Future<void> Function()? closeRpc;
  T3EffectRpcClient? client;
  late final T3RpcService rpc;
  T3ServerConfig? config;
  StreamSubscription<Map<String, Object?>>? shell;
  int? shellRetriedAfter;
  StreamSubscription<Map<String, Object?>>? thread;
}

// The server wraps live shell buffer overflow in the shell RPC's failure type.
// Effect's Defect codec serializes the nested error with its name.
bool _isShellBufferOverflow(Object error) => switch (error) {
      T3RpcException(
        errorTag: 'OrchestrationV2GetShellSnapshotError',
        rawError: {'cause': {'name': 'LiveStreamBufferError'}},
      ) =>
        true,
      _ => false,
    };

bool _serverNotRunning(Object error) =>
    error is T3DiscoveryException &&
    error.reason == T3DiscoveryFailureReason.serverNotRunning;

bool _isFatalReconnectError(Object error) => switch (error) {
      T3ProtocolMismatchException() ||
      HostKeyMismatchException() ||
      T3RpcAuthorizationException() ||
      T3DiscoveryException(
        reason: T3DiscoveryFailureReason.binaryNotFound ||
            T3DiscoveryFailureReason.serverNotRunning,
      ) ||
      T3AuthException(
        reason: T3AuthFailureReason.unauthorized ||
            T3AuthFailureReason.pairingFailed,
      ) =>
        true,
      _ => false,
    };

bool _lostSocket(_T3Session session, Object error) =>
    session.client?.isClosed == true &&
    error is T3RpcTransportException &&
    (error.reason == T3RpcTransportFailureReason.closed ||
        error.reason == T3RpcTransportFailureReason.pingTimeout);

int _pinnedFirst(DateTime? a, DateTime? b) =>
    (a == null ? 1 : 0).compareTo(b == null ? 1 : 0);

int _compareThreads(T3ThreadShell a, T3ThreadShell b) {
  final pinned = _pinnedFirst(a.pinnedAt, b.pinnedAt);
  return pinned != 0 ? pinned : b.updatedAt.compareTo(a.updatedAt);
}

Future<T3Tunnel> _defaultTunnel(
    {required PortForwardOpener openForward, required int remotePort}) async {
  final tunnel = await T3TunnelSession.open(
      openForward: openForward, remotePort: remotePort);
  return (
    httpBaseUrl: tunnel.httpBaseUrl,
    wsBaseUrl: tunnel.wsBaseUrl,
    close: tunnel.close
  );
}

String _uuid() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex =
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}
