import '../transport/anonymous_workspace.dart';

final class RemoteProject {
  const RemoteProject({
    required this.id,
    required this.hostId,
    required this.name,
    required this.cwd,
    this.remoteId,
    this.additionalRoots = const [],
    this.isDirectoryGroup = false,
  });

  factory RemoteProject.fromJson(Map<String, dynamic> json) => RemoteProject(
        id: json['id'] as String,
        hostId: json['hostId'] as String,
        name: json['name'] as String,
        cwd: json['cwd'] as String,
        remoteId: json['remoteId'] as String?,
        additionalRoots: (json['additionalRoots'] as List<dynamic>? ?? const [])
            .cast<String>(),
        isDirectoryGroup: json['isDirectoryGroup'] == true,
      );

  final String id;
  final String hostId;
  final String name;
  final String cwd;
  final String? remoteId;
  final List<String> additionalRoots;
  final bool isDirectoryGroup;

  Iterable<String> get roots => [cwd, ...additionalRoots];

  bool containsCwd(String path) => roots.any(
        (root) => normalizeRemoteCwd(root) == normalizeRemoteCwd(path),
      );

  RemoteProject copyWith({
    String? id,
    String? hostId,
    String? name,
    String? cwd,
    String? remoteId,
    List<String>? additionalRoots,
  }) =>
      RemoteProject(
        id: id ?? this.id,
        hostId: hostId ?? this.hostId,
        name: name ?? this.name,
        cwd: cwd ?? this.cwd,
        remoteId: remoteId ?? this.remoteId,
        additionalRoots: additionalRoots ?? this.additionalRoots,
        isDirectoryGroup: isDirectoryGroup,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'hostId': hostId,
        'name': name,
        'cwd': cwd,
        if (remoteId != null) 'remoteId': remoteId,
        if (additionalRoots.isNotEmpty) 'additionalRoots': additionalRoots,
        if (isDirectoryGroup) 'isDirectoryGroup': true,
      };

  @override
  bool operator ==(Object other) =>
      other is RemoteProject &&
      other.id == id &&
      other.hostId == hostId &&
      other.name == name &&
      other.cwd == cwd &&
      other.remoteId == remoteId &&
      other.isDirectoryGroup == isDirectoryGroup &&
      _sameRoots(other.additionalRoots, additionalRoots);

  @override
  int get hashCode => Object.hash(id, hostId, name, cwd, remoteId,
      isDirectoryGroup, Object.hashAll(additionalRoots));
}

bool _sameRoots(List<String> a, List<String> b) =>
    a.length == b.length &&
    List.generate(a.length, (index) => a[index] == b[index]).every((v) => v);

List<RemoteProject> mergeRemoteProjects({
  required String hostId,
  required Iterable<RemoteProject> existing,
  required Iterable<String> discoveredCwds,
  Map<String, DateTime> activityByCwd = const {},
}) {
  final normalizedActivity = <String, DateTime>{};
  for (final entry in activityByCwd.entries) {
    final cwd = normalizeRemoteCwd(entry.key);
    if (cwd.isEmpty) continue;
    final current = normalizedActivity[cwd];
    if (current == null || entry.value.isAfter(current)) {
      normalizedActivity[cwd] = entry.value;
    }
  }
  final registered = <String, RemoteProject>{};
  final local = <String, RemoteProject>{};
  for (final project in existing) {
    if (project.hostId != hostId || project.isDirectoryGroup) continue;
    final cwd = normalizeRemoteCwd(project.cwd);
    if (project.remoteId case final remoteId?) {
      registered.putIfAbsent(remoteId, () => project.copyWith(cwd: cwd));
    } else if (cwd.isNotEmpty) {
      local.putIfAbsent(cwd, () => project.copyWith(cwd: cwd));
    }
  }
  final savedProjects = [...registered.values, ...local.values];
  final projectIds = savedProjects.map((project) => project.id).toSet();
  final coveredRoots = savedProjects
      .expand((project) => project.roots)
      .map(normalizeRemoteCwd)
      .toSet();
  for (final rawCwd in discoveredCwds) {
    final cwd = unassignedProjectCwd(rawCwd, null);
    if (cwd == null || !coveredRoots.add(cwd)) continue;
    var id = _automaticProjectId(hostId, cwd);
    // A legacy saved project may have kept its discovery ID after a root edit.
    while (!projectIds.add(id)) {
      id = 'directory:$id';
    }
    local[cwd] = RemoteProject(
      id: id,
      hostId: hostId,
      name: _automaticProjectName(cwd),
      cwd: cwd,
      isDirectoryGroup: true,
    );
  }
  final projects = local.values.toList(growable: false)
    ..sort((first, second) {
      final firstActivity = normalizedActivity[first.cwd];
      final secondActivity = normalizedActivity[second.cwd];
      if (firstActivity != null || secondActivity != null) {
        if (firstActivity == null) return 1;
        if (secondActivity == null) return -1;
        final byActivity = secondActivity.compareTo(firstActivity);
        if (byActivity != 0) return byActivity;
      }
      final byName = first.name.toLowerCase().compareTo(
            second.name.toLowerCase(),
          );
      return byName == 0 ? first.cwd.compareTo(second.cwd) : byName;
    });
  return List.unmodifiable([...registered.values, ...projects]);
}

String? unassignedProjectCwd(String path, String? projectId) {
  if (projectId != null) return null;
  final cwd = normalizeRemoteCwd(path);
  return cwd.isEmpty || isAnonymousWorkspacePath(cwd) ? null : cwd;
}

String normalizeRemoteCwd(String cwd) {
  final normalized = cwd.trim();
  if (normalized.length <= 1) return normalized;
  return normalized.replaceFirst(RegExp(r'/+$'), '');
}

String _automaticProjectId(String hostId, String cwd) =>
    'cwd:${Uri.encodeComponent(hostId)}:${Uri.encodeComponent(cwd)}';

String _automaticProjectName(String cwd) {
  final parts = cwd.split('/').where((part) => part.isNotEmpty);
  return parts.isEmpty ? cwd : parts.last;
}
