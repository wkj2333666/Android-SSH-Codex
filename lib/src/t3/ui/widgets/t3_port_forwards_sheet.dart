import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../ports/port_discovery.dart';
import '../../../ports/port_forward.dart';
import '../../../ports/port_forward_manager.dart';

/// A listening port returned by the shared SSH port discovery service.
typedef DiscoveredPort = ListeningPort;

class T3PortForwardsSheet extends StatefulWidget {
  const T3PortForwardsSheet({
    required this.manager,
    required this.hostId,
    required this.hostLabel,
    required this.connected,
    required this.onOpenUrl,
    this.onDiscoverPorts,
    this.onCopyAddress,
    super.key,
  });

  final PortForwardManager manager;
  final String hostId;
  final String hostLabel;
  final bool connected;
  final Future<List<DiscoveredPort>> Function()? onDiscoverPorts;
  final Future<void> Function(Uri) onOpenUrl;
  final Future<void> Function(String)? onCopyAddress;

  @override
  State<T3PortForwardsSheet> createState() => _T3PortForwardsSheetState();
}

class _T3PortForwardsSheetState extends State<T3PortForwardsSheet> {
  List<DiscoveredPort>? _discovered;
  bool _discovering = false;
  String? _error;

  Future<void> _run(String action, Future<void> Function() run) async {
    setState(() => _error = null);
    try {
      await run();
    } catch (error) {
      if (mounted) setState(() => _error = '$action: $error');
    }
  }

  Future<void> _discover(
      Future<List<DiscoveredPort>> Function() discover) async {
    setState(() {
      _discovering = true;
      _discovered = null;
    });
    await _run('Could not discover ports', () async {
      final ports = await discover();
      if (mounted) setState(() => _discovered = ports);
    });
    if (mounted) setState(() => _discovering = false);
  }

  Future<void> _edit({PortForwardRule? rule, DiscoveredPort? port}) async {
    final form = GlobalKey<FormState>();
    var remoteHost = rule?.remoteHost ?? port?.host ?? '127.0.0.1';
    var remotePort = (rule?.remotePort ?? port?.port)?.toString() ?? '';
    var localPort = (rule?.localPort ?? 0).toString();
    var label = rule?.label ?? '';
    final editing = rule != null;
    final save = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: Text(editing ? 'Edit forwarding rule' : 'Add forwarding rule'),
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              TextFormField(
                initialValue: remoteHost,
                decoration: const InputDecoration(labelText: 'Remote host'),
                validator: _validateHost,
                onChanged: (value) => remoteHost = value,
              ),
              TextFormField(
                initialValue: remotePort,
                decoration: const InputDecoration(labelText: 'Remote port'),
                keyboardType: TextInputType.number,
                validator: (value) => _validatePort(value!, minimum: 1),
                onChanged: (value) => remotePort = value,
              ),
              TextFormField(
                initialValue: localPort,
                decoration:
                    const InputDecoration(labelText: 'Local port (0 = Auto)'),
                keyboardType: TextInputType.number,
                validator: (value) => _validatePort(value!, minimum: 0),
                onChanged: (value) => localPort = value,
              ),
              TextFormField(
                initialValue: label,
                decoration:
                    const InputDecoration(labelText: 'Label (optional)'),
                validator: (value) => value!.trim().length > 120
                    ? 'Use 120 characters or fewer.'
                    : null,
                onChanged: (value) => label = value,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(context, true);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (save != true || !mounted) return;

    await _run('Could not save forwarding rule', () {
      final manager = widget.manager;
      return manager.upsert(PortForwardRule(
        id: rule?.id ?? manager.newId(),
        hostId: widget.hostId,
        remoteHost: remoteHost,
        remotePort: int.parse(remotePort.trim(), radix: 10),
        localPort: int.parse(localPort.trim(), radix: 10),
        label: label.trim(),
        enabled: rule?.enabled ?? true,
        scheme: rule?.scheme ?? 'http',
      ));
    });
  }

  static String? _validateHost(String? value) {
    try {
      normalizeForwardHost(value!);
      return null;
    } on ArgumentError catch (error) {
      return error.message.toString();
    }
  }

  static String? _validatePort(String value, {required int minimum}) {
    final port = int.tryParse(value.trim(), radix: 10);
    if (port != null && port >= minimum && port <= 65535) return null;
    return minimum == 0
        ? 'Enter 0 for Auto or a port from 1 to 65535.'
        : 'Enter a port from 1 to 65535.';
  }

  Future<void> _delete(PortForwardRule rule) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete forwarding rule?'),
        content: Text(rule.remoteAddress),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run('Could not delete forwarding rule',
        () => widget.manager.remove(rule.id));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final discover = widget.onDiscoverPorts;
    final discovered = _discovered;
    final manager = widget.manager;
    return SafeArea(
      top: false,
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.8,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Port forwards · ${widget.hostLabel}',
                  style: theme.textTheme.titleLarge),
              if (!widget.connected) const Text('SSH disconnected'),
              Wrap(
                spacing: 8,
                children: [
                  TextButton.icon(
                    onPressed: () => _edit(),
                    icon: const Icon(Icons.add),
                    label: const Text('Add rule'),
                  ),
                  if (discover != null)
                    TextButton.icon(
                      onPressed: widget.connected && !_discovering
                          ? () => _discover(discover)
                          : null,
                      icon: const Icon(Icons.search),
                      label: const Text('Discover ports'),
                    ),
                ],
              ),
              if (_discovering) const LinearProgressIndicator(),
              if (_error case final error?)
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 96),
                  child: SingleChildScrollView(
                    child: Semantics(
                      liveRegion: true,
                      child: Text(error,
                          style: TextStyle(color: theme.colorScheme.error)),
                    ),
                  ),
                ),
              Expanded(
                child: ListenableBuilder(
                  listenable: manager,
                  builder: (context, _) {
                    final rules = manager.forHost(widget.hostId);
                    return ListView(
                      padding: const EdgeInsets.only(bottom: 12),
                      children: [
                        if (widget.connected && discovered != null) ...[
                          if (discovered.isEmpty)
                            const Text('No listening ports found.')
                          else ...[
                            Text('Listening on ${widget.hostLabel}',
                                style: theme.textTheme.titleSmall),
                            for (final port in discovered)
                              ListTile(
                                title: Text(port.address),
                                trailing: const Icon(Icons.add),
                                onTap: () => _edit(port: port),
                              ),
                          ],
                        ],
                        if (rules.isEmpty)
                          const Text('No forwarding rules for this host.'),
                        for (final rule in rules)
                          _ruleCard(rule, manager.stateFor(rule.id)),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _ruleCard(PortForwardRule rule, PortForwardState state) {
    final theme = Theme.of(context);
    final localPort = state.localPort;
    final address = localPort == null ? null : '127.0.0.1:$localPort';
    final target = address ??
        (rule.localPort == 0 ? 'Auto' : '127.0.0.1:${rule.localPort}');
    final status = switch (state) {
      _ when state.listening => 'Listening',
      _ when state.error != null => 'Forwarding failed',
      _ when rule.enabled && !widget.connected => 'Waiting for SSH',
      _ => 'Stopped',
    };
    return Card(
      key: ValueKey(rule.id),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(rule.label.isEmpty ? rule.remoteAddress : rule.label),
              value: rule.enabled,
              onChanged: (enabled) => _run(
                'Could not update forwarding rule',
                () => widget.manager.upsert(rule.copyWith(enabled: enabled)),
              ),
            ),
            Text('${rule.remoteAddress} → $target'),
            Text('$status · ${state.connections} active connections'),
            if (state.error case final error?)
              Text(error, style: TextStyle(color: theme.colorScheme.error)),
            Wrap(
              spacing: 8,
              children: [
                TextButton(
                  onPressed: address == null
                      ? null
                      : () => _run(
                            'Could not copy local address',
                            () =>
                                widget.onCopyAddress?.call(address) ??
                                Clipboard.setData(ClipboardData(text: address)),
                          ),
                  child: const Text('Copy address'),
                ),
                TextButton(
                  onPressed: localPort == null
                      ? null
                      : () => _run(
                            'Could not open URL',
                            () => widget.onOpenUrl(Uri(
                              scheme: 'http',
                              host: '127.0.0.1',
                              port: localPort,
                              path: '/',
                            )),
                          ),
                  child: const Text('Open HTTP URL'),
                ),
                TextButton(
                  onPressed: () => _edit(rule: rule),
                  child: const Text('Edit'),
                ),
                TextButton(
                  onPressed: () => _delete(rule),
                  child: const Text('Delete'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
